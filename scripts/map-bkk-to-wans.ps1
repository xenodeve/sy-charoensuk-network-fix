<#
.SYNOPSIS
    Map Cloudflare BKK Endpoints (188.114.96-99.x) to Specific Dorm WAN Lines via TTL=3/4 Fingerprinting
.DESCRIPTION
    Because Multi-WAN PCC (both-addresses) hashes (src-ip + dst-ip), each room's LAN IP maps
    different 188.114.x.x IPs to different dorm WAN lines.
    This script probes 24 Cloudflare BKK IPs using TTL=3 (and TTL=4 when Hop 3 is hidden),
    groups them by distinct upstream ISP Gateway, picks the best low-latency BKK IPs per WAN,
    and saves personalized BKK-WAN1..N profiles (with both :500 and :2408 candidates) to
    ./results/wan-profiles.json.
.EXAMPLE
    .\scripts\map-bkk-to-wans.ps1
#>

param(
    [int]$DefaultPort = 500,
    [switch]$KeepDisconnected
)

$ErrorActionPreference = "Continue"
$w = "C:\Program Files\Cloudflare\Cloudflare WARP\warp-cli.exe"
$repoRoot = Split-Path -Parent $PSScriptRoot
$resultsDir = Join-Path $repoRoot "results"
New-Item -ItemType Directory -Force -Path $resultsDir | Out-Null
$outJson = Join-Path $resultsDir "wan-profiles.json"

$wasConnected = $false
if (Test-Path $w) {
    $stNow = (& $w status 2>$null) -join " "
    if ($stNow -match "Status update: Connected") {
        $wasConnected = $true
        Write-Host "Temporarily disconnecting WARP to probe physical dorm WAN gateways..." -ForegroundColor Yellow
        & $w disconnect | Out-Null
        Start-Sleep -Seconds 3
    }
}

# Detect current primary LAN IPv4
$lanIp = (Get-NetRoute -DestinationPrefix "0.0.0.0/0" -ErrorAction SilentlyContinue |
    Sort-Object RouteMetric | Select-Object -First 1 |
    ForEach-Object { (Get-NetIPAddress -InterfaceIndex $_.ifIndex -AddressFamily IPv4 -ErrorAction SilentlyContinue | Select-Object -First 1).IPAddress })
if (-not $lanIp) { $lanIp = "unknown" }

Write-Host "=== Mapping Cloudflare BKK IPs to Dorm WAN Lines (LAN IP: $lanIp) ===" -ForegroundColor Cyan

$ips = @(
    "188.114.96.1","188.114.96.2","188.114.96.3","188.114.96.4","188.114.96.5","188.114.96.8",
    "188.114.97.1","188.114.97.2","188.114.97.3","188.114.97.4","188.114.97.10","188.114.97.11",
    "188.114.98.1","188.114.98.2","188.114.98.3","188.114.98.4","188.114.98.10","188.114.98.50",
    "188.114.99.1","188.114.99.2","188.114.99.3","188.114.99.4","188.114.99.100","188.114.99.200"
)

$rows = foreach ($ip in $ips) {
    $out3 = (ping.exe -n 1 -w 400 -i 3 $ip) -join " "
    $h3 = if ($out3 -match "Reply from ([0-9\.]+):") { $Matches[1] } else { "*" }

    $sig = $h3
    if ($h3 -eq "*") {
        $out4 = (ping.exe -n 1 -w 400 -i 4 $ip) -join " "
        $h4 = if ($out4 -match "Reply from ([0-9\.]+):") { "hop4:" + $Matches[1] } else { "hidden-hop3-4" }
        $sig = $h4
    }

    $outF = (ping.exe -n 1 -w 400 $ip) -join " "
    $rtt = if ($outF -match "time[=<](\d+)ms") { [int]$Matches[1] } else { 999 }
    [PSCustomObject]@{ IP = $ip; WanSignature = $sig; DirectRttMs = $rtt }
}

$reachable = $rows | Where-Object { $_.DirectRttMs -lt 999 }
$groups = $reachable | Group-Object WanSignature | Sort-Object Count -Descending

$profiles = @()
$idx = 1
foreach ($g in $groups) {
    $sorted = $g.Group | Sort-Object DirectRttMs, IP
    $best = $sorted | Select-Object -First 1
    $alt  = $sorted | Select-Object -Skip 1 -First 1
    $altIp = if ($alt) { $alt.IP } else { $best.IP }
    $profiles += [PSCustomObject]@{
        Profile      = "BKK-WAN$idx"
        WanSignature = $g.Name
        Endpoint     = "$($best.IP):$DefaultPort"
        Endpoint500  = "$($best.IP):500"
        Endpoint2408 = "${altIp}:2408"
        DirectRttMs  = $best.DirectRttMs
        SampleCount  = $g.Count
        AllIPs       = @($sorted | ForEach-Object { $_.IP })
    }
    $idx++
}

$payload = [PSCustomObject]@{
    LanIP     = $lanIp
    Timestamp = (Get-Date).ToString("yyyy-MM-dd HH:mm:ss")
    Profiles  = $profiles
}
$payload | ConvertTo-Json -Depth 4 | Set-Content -Path $outJson -Encoding UTF8

Write-Host ""
Write-Host "=== DISCOVERED DORM WAN PROFILES (Saved to results/wan-profiles.json) ===" -ForegroundColor Green
$profiles | Select-Object Profile, WanSignature, Endpoint500, Endpoint2408, DirectRttMs, SampleCount | Format-Table -AutoSize

if ($wasConnected -and -not $KeepDisconnected) {
    Write-Host "Reconnecting WARP..." -ForegroundColor Cyan
    & $w connect | Out-Null
    Start-Sleep -Seconds 6
    & $w status
}
