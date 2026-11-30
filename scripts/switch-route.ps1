<#
.SYNOPSIS
    Deterministic Dorm WAN Switcher & Quick-Pick Cleanest WAN Selector for Cloudflare WARP
.DESCRIPTION
    Supports:
      - BKK-WAN1 / BKK-WAN2 / BKK-WAN3 : Intentionally pin WARP to a specific dorm WAN line
                                         (auto-maps via TTL=3/4 if wan-profiles.json is missing or LAN IP changed).
      - BKK-Best-Now                   : Tests ALL mapped dorm WAN lines (~15s each via 50 real UDP STUN probes)
                                         and automatically connects to whichever WAN line is cleanest RIGHT NOW.
      - BKK-Primary                    : 188.114.98.1:500
      - BKK-Backup                     : 188.114.99.200:2408
      - SIN-MASQUE                     : Cloudflare default MASQUE Auto
.EXAMPLE
    .\scripts\switch-route.ps1 -Profile BKK-Best-Now
    .\scripts\switch-route.ps1 -Profile BKK-WAN1
    .\scripts\switch-route.ps1 -Profile BKK-WAN2
    .\scripts\switch-route.ps1 -Profile BKK-WAN3
#>

param(
    [Parameter(Mandatory = $true)]
    [ValidateSet("BKK-Best-Now", "BKK-WAN1", "BKK-WAN2", "BKK-WAN3", "BKK-Primary", "BKK-Backup", "SIN-MASQUE")]
    [string]$Profile
)

$ErrorActionPreference = "Continue"
$warpExe = "C:\Program Files\Cloudflare\Cloudflare WARP\warp-cli.exe"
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

function Test-QuickUdpHealth {
    param([int]$Packets = 50)
    $stunIP = ([System.Net.Dns]::GetHostAddresses("stun.l.google.com") | Where-Object { $_.AddressFamily -eq "InterNetwork" } | Select-Object -First 1).IPAddressToString
    $udp = New-Object System.Net.Sockets.UdpClient
    $udp.Client.ReceiveTimeout = 600
    $ep = New-Object System.Net.IPEndPoint([System.Net.IPAddress]::Parse($stunIP), 19302)
    $buf = [byte[]](0x00,0x01, 0x00,0x00, 0x21,0x12,0xA4,0x42, 0x11,0x22,0x33,0x44, 0x55,0x66,0x77,0x88, 0x00,0x00,0x00,0x01)

    $rtts = @(); $lost = 0; $sp80 = 0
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
                $rtts += $ms
                if ($ms -ge 80) { $sp80++ }
            } else { $lost++ }
        } catch { $sw.Stop(); $lost++ }
        $swT.Stop()
        $sl = [math]::Max(0, 100 - $swT.ElapsedMilliseconds)
        if ($sl -gt 0) { Start-Sleep -Milliseconds $sl }
    }
    $udp.Close()

    $stNow = (& $warpExe status) -join " | "
    $health = if ($stNow -match "Network:\s*(\w+)") { $Matches[1] } else { "unknown" }
    $sorted = $rtts | Sort-Object
    $avg = if ($sorted.Count -gt 0) { [math]::Round(($sorted | Measure-Object -Average).Average, 1) } else { 999 }
    $p95 = if ($sorted.Count -gt 0) { $sorted[[math]::Floor(($sorted.Count - 1) * 0.95)] } else { 999 }
    $max = if ($sorted.Count -gt 0) { $sorted[-1] } else { 999 }
    $lossPct = [math]::Round(($lost / $Packets) * 100, 1)

    return [PSCustomObject]@{ Health = $health; LossPct = $lossPct; Spikes80 = $sp80; AvgMs = $avg; P95Ms = $p95; MaxMs = $max }
}

if ($Profile -eq "BKK-Best-Now") {
    Write-Host "=== Quick-Pick Cleanest Dorm WAN Right Now (~50s) ===" -ForegroundColor Cyan
    $wanData = Ensure-WanProfiles
    $scores = @()
    foreach ($p in $wanData.Profiles) {
        Write-Host ">>> Testing $($p.Profile) ($($p.Endpoint) | GW=$($p.WanSignature))..." -ForegroundColor Yellow
        if (Apply-WarpEndpoint -Proto "WireGuard" -Endpoint $p.Endpoint) {
            $m = Test-QuickUdpHealth -Packets 50
            $scores += [PSCustomObject]@{
                Profile      = $p.Profile
                Endpoint     = $p.Endpoint
                WanSignature = $p.WanSignature
                Health       = $m.Health
                LossPct      = $m.LossPct
                Spikes80     = $m.Spikes80
                AvgMs        = $m.AvgMs
                P95Ms        = $m.P95Ms
                MaxMs        = $m.MaxMs
            }
            Write-Host ("    Health={0} | UDP Avg={1}ms P95={2}ms Max={3}ms Loss={4}% Spikes>80={5}" -f $m.Health, $m.AvgMs, $m.P95Ms, $m.MaxMs, $m.LossPct, $m.Spikes80) -ForegroundColor Gray
        } else {
            Write-Warning "    Failed to connect $($p.Profile)"
        }
    }

    $ranked = $scores | Sort-Object `
        @{ Expression = { if ($_.Health -eq "healthy") { 0 } else { 1 } }; Ascending = $true }, `
        @{ Expression = { $_.Spikes80 }; Ascending = $true }, `
        @{ Expression = { $_.LossPct }; Ascending = $true }, `
        @{ Expression = { $_.P95Ms }; Ascending = $true }, `
        @{ Expression = { $_.AvgMs }; Ascending = $true }

    Write-Host ""
    Write-Host "=== LIVE WAN RANKING ===" -ForegroundColor Green
    $ranked | Format-Table -AutoSize

    $best = $ranked | Select-Object -First 1
    if ($best) {
        Write-Host ">>> Applying cleanest WAN right now: $($best.Profile) ($($best.Endpoint))" -ForegroundColor Green
        [void](Apply-WarpEndpoint -Proto "WireGuard" -Endpoint $best.Endpoint)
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
