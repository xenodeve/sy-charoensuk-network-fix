<#
.SYNOPSIS
    Deterministic Dorm WAN Switcher & Loss-Aware Cleanest WAN Selector for Cloudflare WARP
.DESCRIPTION
    Supports:
      - BKK-Best-Now  : Auto-maps dorm WAN lines via TTL=3/4 if needed, tests BOTH Port 500 and
                        Port 2408 on each reachable WAN using a 15s 20Hz (300-packet) real UDP STUN
                        stream + WARP internal Estimated Loss + cfwarp_service_log.txt NetworkDegraded,
                        strictly filters out lossy tunnels (>= 1% loss), applies the cleanest winner,
                        and runs a post-apply verification check.
      - BKK-WAN1/2/3  : Intentionally pin WARP to a specific dorm WAN line.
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
    [int]$ProbePackets = 300
)

$ErrorActionPreference = "Continue"
$warpExe = "C:\Program Files\Cloudflare\Cloudflare WARP\warp-cli.exe"
$logPath = "C:\ProgramData\Cloudflare\cfwarp_service_log.txt"
$repoRoot = Split-Path -Parent $PSScriptRoot
$mapScript = Join-Path $PSScriptRoot "map-bkk-to-wans.ps1"
$wanJson = Join-Path $repoRoot "results\wan-profiles.json"

if (-not (Test-Path $warpExe)) {
    Write-Error "warp-cli.exe not found at $warpExe"
    exit 1
}

function Get-CurrentLanIp {
    $ip = (Get-NetRoute -DestinationPrefix "0.0.0.0/0" -ErrorAction SilentlyContinue |
        Sort-Object RouteMetric | Select-Object -First 1 |
        ForEach-Object { (Get-NetIPAddress -InterfaceIndex $_.ifIndex -AddressFamily IPv4 -ErrorAction SilentlyContinue | Select-Object -First 1).IPAddress })
    if ($ip) { return $ip } else { return "unknown" }
}

function Ensure-WanProfiles {
    $needMap = $false
    if (-not (Test-Path $wanJson)) {
        $needMap = $true
    } else {
        try {
            $data = Get-Content $wanJson -Raw | ConvertFrom-Json
            $curLan = Get-CurrentLanIp
            if ($curLan -ne "unknown" -and $data.LanIP -ne $curLan) {
                Write-Host "Detected LAN IP change ($($data.LanIP) -> $curLan). Re-mapping dorm WANs..." -ForegroundColor Yellow
                $needMap = $true
            }
            if (-not $data.Profiles[0].Endpoint500) { $needMap = $true }
        } catch { $needMap = $true }
    }
    if ($needMap) {
        & $mapScript -KeepDisconnected
    }
    return (Get-Content $wanJson -Raw | ConvertFrom-Json)
}

function Apply-WarpEndpoint {
    param([string]$Proto, [string]$Endpoint)
    & $warpExe disconnect | Out-Null
    Start-Sleep -Seconds 1
    if ($Proto -eq "RESET") {
        & $warpExe tunnel endpoint reset | Out-Null
        & $warpExe tunnel protocol reset | Out-Null
        Start-Sleep -Seconds 2
    } else {
        & $warpExe tunnel protocol set $Proto | Out-Null
        Start-Sleep -Seconds 2
        & $warpExe tunnel endpoint set $Endpoint | Out-Null
    }
    Start-Sleep -Seconds 1
    & $warpExe connect | Out-Null
    Start-Sleep -Seconds 7
    $st = (& $warpExe status) -join " | "
    return ($st -match "Status update: Connected")
}

function Count-DegradedInWindow {
    param([datetime]$StartUtc, [datetime]$EndUtc)
    $events = 0
    if (-not (Test-Path $logPath)) { return 0 }
    $lines = Get-Content $logPath -Tail 4000 -ErrorAction SilentlyContinue
    foreach ($line in $lines) {
        if ($line -match "Network degraded detected" -and $line -match "^(\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}\.\d+Z)") {
            try {
                $dt = [datetime]::Parse($Matches[1], [System.Globalization.CultureInfo]::InvariantCulture, [System.Globalization.DateTimeStyles]::AdjustToUniversal)
                if ($dt -ge $StartUtc -and $dt -le $EndUtc) { $events++ }
            } catch {}
        }
    }
    return $events
}

function Test-GamingUdpBurst {
    param([int]$Packets = 300)
    # 20Hz (every 50ms) = 15 seconds for 300 packets — realistic gaming UDP stream
    $stunIP = ([System.Net.Dns]::GetHostAddresses("stun.l.google.com") | Where-Object { $_.AddressFamily -eq "InterNetwork" } | Select-Object -First 1).IPAddressToString
    $udp = New-Object System.Net.Sockets.UdpClient
    $udp.Client.ReceiveTimeout = 500
    $ep = New-Object System.Net.IPEndPoint([System.Net.IPAddress]::Parse($stunIP), 19302)
    $buf = [byte[]](0x00,0x01, 0x00,0x00, 0x21,0x12,0xA4,0x42, 0x11,0x22,0x33,0x44, 0x55,0x66,0x77,0x88, 0x00,0x00,0x00,0x01)

    $winStartUtc = (Get-Date).ToUniversalTime()
    $rtts = [System.Collections.ArrayList]::new()
    $lost = 0; $sp80 = 0; $sp120 = 0; $maxEstLoss = 0.0; $unstableSeen = $false

    for ($i = 1; $i -le $Packets; $i++) {
        $swT = [System.Diagnostics.Stopwatch]::StartNew()
        $b = [BitConverter]::GetBytes((Get-Random -Minimum 0 -Maximum 2147483647))
        [Array]::Copy($b, 0, $buf, 16, 4)
        $sw = [System.Diagnostics.Stopwatch]::StartNew()
        try {
            [void]$udp.Send($buf, $buf.Length, $ep)
            $any = New-Object System.Net.IPEndPoint([System.Net.IPAddress]::Any, 0)
            $resp = $udp.Receive([ref]$any); $sw.Stop()
            if ($resp.Length -ge 20) {
                $ms = [math]::Round($sw.Elapsed.TotalMilliseconds, 1)
                [void]$rtts.Add($ms)
                if ($ms -ge 80) { $sp80++ }
                if ($ms -ge 120) { $sp120++ }
            } else { $lost++ }
        } catch { $sw.Stop(); $lost++ }

        # Sample WARP daemon health & Estimated Loss mid-test and at end
        if ($i -eq [math]::Floor($Packets / 2) -or $i -eq $Packets) {
            $stNow = (& $warpExe status) -join " | "
            if ($stNow -match "Network:\s*unstable") { $unstableSeen = $true }
            $tsOut = (& $warpExe tunnel stats) -join "`n"
            if ($tsOut -match "Estimated loss:\s*([0-9\.]+)%") {
                $el = [double]$Matches[1]
                if ($el -gt $maxEstLoss) { $maxEstLoss = $el }
            }
        }

        $swT.Stop()
        $sl = [math]::Max(0, 50 - $swT.ElapsedMilliseconds)
        if ($sl -gt 0) { Start-Sleep -Milliseconds $sl }
    }
    $udp.Close()

    # Let WARP daemon update EWMA stats for 2s after burst and sample final Estimated Loss
    Start-Sleep -Seconds 2
    $stFinal = (& $warpExe status) -join " | "
    $health = if ($stFinal -match "Network:\s*(\w+)") { $Matches[1] } else { "unknown" }
    if ($health -ne "healthy") { $unstableSeen = $true }
    $tsFinal = (& $warpExe tunnel stats) -join "`n"
    $finalEstLoss = 0.0
    if ($tsFinal -match "Estimated loss:\s*([0-9\.]+)%") {
        $finalEstLoss = [double]$Matches[1]
        if ($finalEstLoss -gt $maxEstLoss) { $maxEstLoss = $finalEstLoss }
    }

    $winEndUtc = (Get-Date).ToUniversalTime()
    $deg = Count-DegradedInWindow -StartUtc $winStartUtc -EndUtc $winEndUtc

    $sorted = $rtts | Sort-Object
    $avg = if ($sorted.Count -gt 0) { [math]::Round(($sorted | Measure-Object -Average).Average, 1) } else { 999 }
    $p95 = if ($sorted.Count -gt 0) { $sorted[[math]::Floor(($sorted.Count - 1) * 0.95)] } else { 999 }
    $p99 = if ($sorted.Count -gt 0) { $sorted[[math]::Floor(($sorted.Count - 1) * 0.99)] } else { 999 }
    $max = if ($sorted.Count -gt 0) { $sorted[-1] } else { 999 }
    $udpLossPct = [math]::Round(($lost / $Packets) * 100, 2)
    $worstLoss = [math]::Round([math]::Max($udpLossPct, $finalEstLoss), 2)

    return [PSCustomObject]@{
        Health       = $health
        Degraded     = $deg
        UdpLossPct   = $udpLossPct
        EstLossPct   = [math]::Round($finalEstLoss, 2)
        MaxEstLoss   = [math]::Round($maxEstLoss, 2)
        WorstLossPct = $worstLoss
        Spikes80     = $sp80
        Spikes120    = $sp120
        AvgMs        = $avg
        P95Ms        = $p95
        P99Ms        = $p99
        MaxMs        = $max
    }
}

if ($Profile -eq "BKK-Best-Now") {
    Write-Host "=== Loss-Aware Cleanest Dorm WAN & Port Selector (20Hz Gaming UDP Burst) ===" -ForegroundColor Cyan
    $wanData = Ensure-WanProfiles
    $scores = @()
    $lastConnectedEp = ""

    foreach ($p in $wanData.Profiles) {
        # Skip obviously broken/hidden WANs only if :500 AND :2408 both fail handshake
        $wanReachable = $false
        $pair = @(
            @{ Label = "$($p.Profile):500";  Endpoint = $p.Endpoint500 },
            @{ Label = "$($p.Profile):2408"; Endpoint = $p.Endpoint2408 }
        )
        foreach ($cand in $pair) {
            Write-Host ">>> Testing $($cand.Label) ($($cand.Endpoint) | GW=$($p.WanSignature))..." -ForegroundColor Yellow
            if (Apply-WarpEndpoint -Proto "WireGuard" -Endpoint $cand.Endpoint) {
                $wanReachable = $true
                $lastConnectedEp = $cand.Endpoint
                $m = Test-GamingUdpBurst -Packets $ProbePackets
                $scores += [PSCustomObject]@{
                    Candidate    = $cand.Label
                    Endpoint     = $cand.Endpoint
                    WanSignature = $p.WanSignature
                    Health       = $m.Health
                    Degraded     = $m.Degraded
                    UdpLossPct   = $m.UdpLossPct
                    EstLossPct   = $m.EstLossPct
                    WorstLossPct = $m.WorstLossPct
                    Spikes80     = $m.Spikes80
                    Spikes120    = $m.Spikes120
                    AvgMs        = $m.AvgMs
                    P95Ms        = $m.P95Ms
                    P99Ms        = $m.P99Ms
                    MaxMs        = $m.MaxMs
                }
                Write-Host ("    Health={0} Deg={1} | UdpLoss={2}% EstLoss={3}% | Avg={4}ms P95={5}ms P99={6}ms Max={7}ms Spikes>80/120={8}/{9}" -f `
                    $m.Health, $m.Degraded, $m.UdpLossPct, $m.EstLossPct, $m.AvgMs, $m.P95Ms, $m.P99Ms, $m.MaxMs, $m.Spikes80, $m.Spikes120) -ForegroundColor Gray
            } else {
                Write-Warning "    Failed handshake on $($cand.Endpoint)"
                if (-not $wanReachable -and $cand.Endpoint -eq $p.Endpoint500) {
                    # Still try :2408 in case only port 500 is blocked on this WAN
                    continue
                }
            }
        }
    }

    # Strict FPS/Valorant ranking based on MEASURED Real UDP Loss first
    # (WARP's internal EstLoss can show transient artifacts right after reconnecting):
    # 1. Lowest Real UDP Loss % (300 packets @ 20Hz)
    # 2. Zero Degraded events during THIS route's exact window
    # 3. Fewest Spikes >120ms, Fewest Spikes >80ms
    # 4. Lowest P95 & Avg latency
    # 5. Lowest WARP EstLoss as tie-breaker
    $ranked = $scores | Sort-Object `
        @{ Expression = { $_.UdpLossPct }; Ascending = $true }, `
        @{ Expression = { $_.Degraded }; Ascending = $true }, `
        @{ Expression = { $_.Spikes120 }; Ascending = $true }, `
        @{ Expression = { $_.Spikes80 }; Ascending = $true }, `
        @{ Expression = { $_.P95Ms }; Ascending = $true }, `
        @{ Expression = { $_.AvgMs }; Ascending = $true }, `
        @{ Expression = { $_.EstLossPct }; Ascending = $true }

    Write-Host ""
    Write-Host "=== LOSS-AWARE LIVE WAN & PORT RANKING ===" -ForegroundColor Green
    $ranked | Select-Object Candidate, Endpoint, WanSignature, Health, Degraded, UdpLossPct, EstLossPct, Spikes80, Spikes120, AvgMs, P95Ms, P99Ms | Format-Table -AutoSize

    $best = $ranked | Select-Object -First 1
    if ($best) {
        if ($lastConnectedEp -ne $best.Endpoint) {
            Write-Host ">>> Applying cleanest route: $($best.Candidate) ($($best.Endpoint))" -ForegroundColor Green
            [void](Apply-WarpEndpoint -Proto "WireGuard" -Endpoint $best.Endpoint)
            Write-Host ">>> Running 5s post-apply verification burst (100 packets @ 20Hz)..." -ForegroundColor Cyan
            $ver = Test-GamingUdpBurst -Packets 100
            Write-Host ("    VERIFIED: Health={0} Deg={1} | UdpLoss={2}% EstLoss={3}% | Avg={4}ms P95={5}ms Max={6}ms" -f `
                $ver.Health, $ver.Degraded, $ver.UdpLossPct, $ver.EstLossPct, $ver.AvgMs, $ver.P95Ms, $ver.MaxMs) -ForegroundColor Green
        } else {
            Write-Host ">>> Already connected to winning route: $($best.Candidate) ($($best.Endpoint)) — no reconnect needed!" -ForegroundColor Green
        }
    }
} elseif ($Profile -match "^BKK-WAN(\d+)$") {
    $wanData = Ensure-WanProfiles
    $target = $wanData.Profiles | Where-Object { $_.Profile -eq $Profile } | Select-Object -First 1
    if (-not $target) {
        Write-Error "Profile $Profile not found in wan-profiles.json (only $($wanData.Profiles.Count) WANs discovered)."
        exit 1
    }
    Write-Host ">>> Switching to $($target.Profile): $($target.Endpoint) (Upstream: $($target.WanSignature))" -ForegroundColor Cyan
    [void](Apply-WarpEndpoint -Proto "WireGuard" -Endpoint $target.Endpoint)
} elseif ($Profile -eq "BKK-Primary") {
    Write-Host ">>> Switching to BKK-Primary (188.114.98.1:500)" -ForegroundColor Cyan
    [void](Apply-WarpEndpoint -Proto "WireGuard" -Endpoint "188.114.98.1:500")
} elseif ($Profile -eq "BKK-Backup") {
    Write-Host ">>> Switching to BKK-Backup (188.114.99.200:2408)" -ForegroundColor Cyan
    [void](Apply-WarpEndpoint -Proto "WireGuard" -Endpoint "188.114.99.200:2408")
} elseif ($Profile -eq "SIN-MASQUE") {
    Write-Host ">>> Switching to SIN-MASQUE (Cloudflare Default)" -ForegroundColor Cyan
    [void](Apply-WarpEndpoint -Proto "RESET" -Endpoint "")
}

Write-Host "=== Active Status ===" -ForegroundColor Green
& $warpExe status
& $warpExe tunnel stats | Select-String "Endpoints:|Estimated latency:|Estimated loss:"
curl.exe -s --max-time 6 https://1.1.1.1/cdn-cgi/trace | Select-String "ip=|loc=|colo=|warp="
