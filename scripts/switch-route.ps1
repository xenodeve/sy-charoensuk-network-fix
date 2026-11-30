<#
.SYNOPSIS
    Deterministic Dorm WAN Switcher & Loss-Aware Cleanest WAN Selector for Cloudflare WARP
.DESCRIPTION
    Supports:
      - BKK-Best-Now  : Auto-maps dorm WAN lines via TTL=3/4 only if missing or physical LAN IP changed,
                        tests :500 and :2408 on each WAN using a 20Hz verified RFC 5389 UDP STUN burst
                        (default 150 packets = 7.5s, with fast early-exit when a clean 0% loss / P95 < 45ms
                        candidate is found), ranks by lowest measured Real UDP Loss -> 0 Degraded ->
                        fewest Spikes -> lowest P95/Avg, falls back cleanly to MASQUE AUTO on failure,
                        and returns non-zero exit code if final status is not Connected.
      - BKK-WAN1/2/3  : Intentionally pin WARP to a specific mapped dorm WAN line.
      - BKK-Primary   : 188.114.98.1:500
      - BKK-Backup    : 188.114.99.200:2408
      - SIN-MASQUE    : Cloudflare default MASQUE Auto
.EXAMPLE
    .\scripts\switch-route.ps1 -Profile BKK-Best-Now
    .\scripts\switch-route.ps1 -Profile BKK-WAN1
    .\scripts\switch-route.ps1 -Profile BKK-Backup
#>

param(
    [Parameter(Mandatory = $true)]
    [ValidateSet("BKK-Best-Now", "BKK-WAN1", "BKK-WAN2", "BKK-WAN3", "BKK-Primary", "BKK-Backup", "SIN-MASQUE")]
    [string]$Profile,
    [int]$ProbePackets = 150,
    [switch]$NoShortCircuit
)

$ErrorActionPreference = "Continue"
Import-Module (Join-Path $PSScriptRoot "lib\WarpCommon.psm1") -Force

$warpExe = Get-WarpCliPath
$repoRoot = Split-Path -Parent $PSScriptRoot
$mapScript = Join-Path $PSScriptRoot "map-bkk-to-wans.ps1"
$wanJson = Join-Path $repoRoot "results\wan-profiles.json"

if (-not (Test-Path $warpExe)) {
    Write-Error "warp-cli.exe not found at $warpExe"
    exit 1
}

function Ensure-WanProfiles {
    $needMap = $false
    if (-not (Test-Path $wanJson)) {
        $needMap = $true
    } else {
        try {
            $data = Get-Content $wanJson -Raw | ConvertFrom-Json
            $curLan = Get-PhysicalLanIp
            if ($curLan -ne "unknown" -and $data.LanIP -ne $curLan) {
                Write-Host "Detected physical LAN IP change ($($data.LanIP) -> $curLan). Re-mapping dorm WANs..." -ForegroundColor Yellow
                $needMap = $true
            }
            $profs = @($data.Profiles)
            if ($profs.Count -eq 0 -or -not $profs[0].Endpoint500) { $needMap = $true }
        } catch { $needMap = $true }
    }
    if ($needMap) {
        & $mapScript -KeepDisconnected
        if ($LASTEXITCODE -ne 0 -and -not (Test-Path $wanJson)) {
            return $null
        }
    }
    if (-not (Test-Path $wanJson)) { return $null }
    try { return (Get-Content $wanJson -Raw | ConvertFrom-Json) } catch { return $null }
}

function Test-GamingUdpBurst {
    param([int]$Packets = 150)
    $stunIp = Resolve-Ipv4Safe -HostName "stun.l.google.com"
    if (-not $stunIp) {
        return [PSCustomObject]@{
            Health = "unknown"; Degraded = 1; UdpLossPct = 100.0; EstLossPct = 100.0
            Spikes80 = 0; Spikes120 = 0; AvgMs = 999.0; P95Ms = 999.0; P99Ms = 999.0; MaxMs = 999.0
        }
    }

    $udp = New-Object System.Net.Sockets.UdpClient
    $ep = New-Object System.Net.IPEndPoint([System.Net.IPAddress]::Parse($stunIp), 19302)
    $reqBuf = [byte[]](0x00,0x01, 0x00,0x00, 0x21,0x12,0xA4,0x42, 0x11,0x22,0x33,0x44, 0x55,0x66,0x77,0x88, 0x00,0x00,0x00,0x01)

    $winStartUtc = (Get-Date).ToUniversalTime()
    $rtts = [System.Collections.ArrayList]::new()
    $lost = 0; $spikes80 = 0; $spikes120 = 0

    for ($i = 1; $i -le $Packets; $i++) {
        $tickSw = [System.Diagnostics.Stopwatch]::StartNew()
        $ms = Send-VerifiedStunProbe -Client $udp -RemoteEP $ep -ReqBuf $reqBuf -TimeoutMs 500
        if ($ms -ge 0) {
            [void]$rtts.Add($ms)
            if ($ms -ge 80) { $spikes80++ }
            if ($ms -ge 120) { $spikes120++ }
        } else {
            $lost++
        }
        $tickSw.Stop()
        $sleepMs = [math]::Max(0, 50 - $tickSw.ElapsedMilliseconds)
        if ($sleepMs -gt 0) { Start-Sleep -Milliseconds $sleepMs }
    }
    $udp.Close()

    Start-Sleep -Seconds 2
    $stFinal = (& $warpExe status 2>$null) -join " | "
    $health = if ($stFinal -match "Network:\s*(\w+)") { $Matches[1] } else { "unknown" }
    $tsFinal = (& $warpExe tunnel stats 2>$null) -join "`n"
    $finalEstLoss = if ($tsFinal -match "Estimated loss:\s*([0-9\.]+)%") { [double]$Matches[1] } else { 0.0 }

    $winEndUtc = (Get-Date).ToUniversalTime()
    $degInfo = Count-DegradedEventsInWindow -StartUtc $winStartUtc -EndUtc $winEndUtc
    $lat = Get-LatencySummary -Samples ([double[]]$rtts.ToArray())
    $udpLossPct = [math]::Round(($lost / $Packets) * 100, 2)

    return [PSCustomObject]@{
        Health     = $health
        Degraded   = $degInfo.Events
        UdpLossPct = $udpLossPct
        EstLossPct = [math]::Round($finalEstLoss, 2)
        Spikes80   = $spikes80
        Spikes120  = $spikes120
        AvgMs      = $lat.Avg
        P95Ms      = $lat.P95
        P99Ms      = $lat.P99
        MaxMs      = $lat.Max
    }
}

$appliedOk = $false

if ($Profile -eq "BKK-Best-Now") {
    Write-Host "=== Loss-Aware Cleanest Dorm WAN & Port Selector (20Hz Verified UDP STUN) ===" -ForegroundColor Cyan
    $wanData = Ensure-WanProfiles
    $scores = @()
    $lastConnectedEp = ""
    $shortCircuited = $false

    if ($wanData -and @($wanData.Profiles).Count -gt 0) {
        foreach ($p in @($wanData.Profiles)) {
            if ($shortCircuited) { break }
            $pair = @(
                @{ Label = "$($p.Profile):500";  Endpoint = $p.Endpoint500 },
                @{ Label = "$($p.Profile):2408"; Endpoint = $p.Endpoint2408 }
            )
            foreach ($cand in $pair) {
                Write-Host ">>> Testing $($cand.Label) ($($cand.Endpoint) | GW=$($p.WanSignature))..." -ForegroundColor Yellow
                if (Invoke-WarpConnect -Proto "WireGuard" -Endpoint $cand.Endpoint) {
                    $lastConnectedEp = $cand.Endpoint
                    $m = Test-GamingUdpBurst -Packets $ProbePackets
                    $row = [PSCustomObject]@{
                        Candidate    = $cand.Label
                        Endpoint     = $cand.Endpoint
                        WanSignature = $p.WanSignature
                        Health       = $m.Health
                        Degraded     = $m.Degraded
                        UdpLossPct   = $m.UdpLossPct
                        EstLossPct   = $m.EstLossPct
                        Spikes80     = $m.Spikes80
                        Spikes120    = $m.Spikes120
                        AvgMs        = $m.AvgMs
                        P95Ms        = $m.P95Ms
                        P99Ms        = $m.P99Ms
                        MaxMs        = $m.MaxMs
                    }
                    $scores += $row
                    Write-Host ("    Health={0} Deg={1} | UdpLoss={2}% EstLoss={3}% | Avg={4}ms P95={5}ms P99={6}ms Max={7}ms Spikes>80/120={8}/{9}" -f `
                        $m.Health, $m.Degraded, $m.UdpLossPct, $m.EstLossPct, $m.AvgMs, $m.P95Ms, $m.P99Ms, $m.MaxMs, $m.Spikes80, $m.Spikes120) -ForegroundColor Gray

                    # Fast early-exit if candidate is already pristine (0% loss, 0 degraded, 0 spikes, P95 < 45ms)
                    if (-not $NoShortCircuit -and $m.UdpLossPct -eq 0 -and $m.Degraded -eq 0 -and $m.Spikes80 -eq 0 -and $m.P95Ms -lt 45 -and $m.Health -eq "healthy") {
                        Write-Host "    PRISTINE ROUTE FOUND (0% UDP loss, 0 spikes, P95=$($m.P95Ms)ms) — short-circuiting remaining probes!" -ForegroundColor Green
                        $shortCircuited = $true
                        break
                    }
                } else {
                    Write-Warning "    Failed handshake on $($cand.Endpoint)"
                }
            }
        }
    }

    $ranked = @($scores | Sort-Object `
        @{ Expression = { $_.UdpLossPct }; Ascending = $true }, `
        @{ Expression = { $_.Degraded }; Ascending = $true }, `
        @{ Expression = { $_.Spikes120 }; Ascending = $true }, `
        @{ Expression = { $_.Spikes80 }; Ascending = $true }, `
        @{ Expression = { $_.P95Ms }; Ascending = $true }, `
        @{ Expression = { $_.AvgMs }; Ascending = $true }, `
        @{ Expression = { $_.EstLossPct }; Ascending = $true })

    if ($ranked.Count -gt 0) {
        Write-Host ""
        Write-Host "=== LOSS-AWARE LIVE WAN & PORT RANKING ===" -ForegroundColor Green
        $ranked | Select-Object Candidate, Endpoint, WanSignature, Health, Degraded, UdpLossPct, EstLossPct, Spikes80, Spikes120, AvgMs, P95Ms, P99Ms | Format-Table -AutoSize

        foreach ($candWin in $ranked) {
            if ($lastConnectedEp -eq $candWin.Endpoint) {
                $stCheck = (& $warpExe status 2>$null) -join " | "
                if ($stCheck -match "Status update: Connected") {
                    Write-Host ">>> Already connected to winning route: $($candWin.Candidate) ($($candWin.Endpoint)) — no reconnect needed!" -ForegroundColor Green
                    $appliedOk = $true
                    break
                }
            }
            Write-Host ">>> Applying winning route: $($candWin.Candidate) ($($candWin.Endpoint))" -ForegroundColor Green
            if (Invoke-WarpConnect -Proto "WireGuard" -Endpoint $candWin.Endpoint) {
                Write-Host ">>> Running 4s post-apply verification burst (80 packets @ 20Hz)..." -ForegroundColor Cyan
                $ver = Test-GamingUdpBurst -Packets 80
                Write-Host ("    VERIFIED: Health={0} Deg={1} | UdpLoss={2}% EstLoss={3}% | Avg={4}ms P95={5}ms Max={6}ms" -f `
                    $ver.Health, $ver.Degraded, $ver.UdpLossPct, $ver.EstLossPct, $ver.AvgMs, $ver.P95Ms, $ver.MaxMs) -ForegroundColor Green
                $appliedOk = $true
                break
            }
            Write-Warning "    Reconnect failed on $($candWin.Endpoint) — trying next ranked candidate..."
        }
    }

    if (-not $appliedOk) {
        Write-Warning "No BKK candidate connected cleanly — rolling back to Cloudflare default (MASQUE AUTO)..."
        $appliedOk = Invoke-WarpConnect -Proto "RESET" -Endpoint ""
    }
} elseif ($Profile -match "^BKK-WAN(\d+)$") {
    $wanData = Ensure-WanProfiles
    $target = if ($wanData) { @($wanData.Profiles) | Where-Object { $_.Profile -eq $Profile } | Select-Object -First 1 } else { $null }
    if (-not $target) {
        Write-Error "Profile $Profile not found in wan-profiles.json."
        exit 1
    }
    Write-Host ">>> Switching to $($target.Profile): $($target.Endpoint) (Upstream: $($target.WanSignature))" -ForegroundColor Cyan
    $appliedOk = Invoke-WarpConnect -Proto "WireGuard" -Endpoint $target.Endpoint
    if (-not $appliedOk -and $target.Endpoint2408) {
        Write-Warning "    :500 failed — trying fallback $($target.Endpoint2408)..."
        $appliedOk = Invoke-WarpConnect -Proto "WireGuard" -Endpoint $target.Endpoint2408
    }
} elseif ($Profile -eq "BKK-Primary") {
    Write-Host ">>> Switching to BKK-Primary (188.114.98.1:500)" -ForegroundColor Cyan
    $appliedOk = Invoke-WarpConnect -Proto "WireGuard" -Endpoint "188.114.98.1:500"
} elseif ($Profile -eq "BKK-Backup") {
    Write-Host ">>> Switching to BKK-Backup (188.114.99.200:2408)" -ForegroundColor Cyan
    $appliedOk = Invoke-WarpConnect -Proto "WireGuard" -Endpoint "188.114.99.200:2408"
} elseif ($Profile -eq "SIN-MASQUE") {
    Write-Host ">>> Switching to SIN-MASQUE (Cloudflare Default)" -ForegroundColor Cyan
    $appliedOk = Invoke-WarpConnect -Proto "RESET" -Endpoint ""
}

Write-Host "=== Active Status ===" -ForegroundColor Green
& $warpExe status
& $warpExe tunnel stats | Select-String "Endpoints:|Estimated latency:|Estimated loss:"
curl.exe -s --max-time 6 https://1.1.1.1/cdn-cgi/trace | Select-String "ip=|loc=|colo=|warp="

$finalStatus = (& $warpExe status 2>$null) -join " | "
if (-not $appliedOk -or $finalStatus -notmatch "Status update: Connected") {
    Write-Error "WARP failed to reach Connected state!"
    exit 1
}
exit 0
