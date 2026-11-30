<#
.SYNOPSIS
    Map Cloudflare BKK Endpoints (188.114.96-99.x) to Specific Dorm WAN Lines via TTL=3/4 Fingerprinting
.DESCRIPTION
    Probes 24 Cloudflare BKK IPs using TTL=3 (and TTL=4 when Hop 3 is hidden), groups them by
    distinct upstream ISP Gateway (locale-independent IP extraction), picks the best low-latency
    BKK IPs per WAN, and saves personalized BKK-WAN1..N profiles (:500 & :2408) to
    ./results/wan-profiles.json. Never overwrites existing profiles on 0-result offline runs.
.EXAMPLE
    .\scripts\map-bkk-to-wans.ps1
#>

param(
    [int]$DefaultPort = 500,
    [switch]$KeepDisconnected
)

$ErrorActionPreference = "Continue"
Import-Module (Join-Path $PSScriptRoot "lib\WarpCommon.psm1") -Force

$warpExe = Get-WarpCliPath
$repoRoot = Split-Path -Parent $PSScriptRoot
$resultsDir = Join-Path $repoRoot "results"
New-Item -ItemType Directory -Force -Path $resultsDir | Out-Null
$outJson = Join-Path $resultsDir "wan-profiles.json"

function Get-HopIpLocaleAgnostic {
    param([string]$TargetIp, [int]$Ttl)
    $lines = @(ping.exe -n 1 -w 400 -i $Ttl $TargetIp 2>$null)
    foreach ($line in $lines) {
        # Skip header line mentioning the target IP without a hop reply; grab any distinct IPv4 replying
        $matches = [regex]::Matches($line, '\b(\d{1,3}(?:\.\d{1,3}){3})\b')
        foreach ($m in $matches) {
            $cand = $m.Groups[1].Value
            if ($cand -ne $TargetIp) { return $cand }
        }
    }
    return "*"
}

$wasConnected = $false
if (Test-Path $warpExe) {
    $stNow = (& $warpExe status 2>$null) -join " "
    if ($stNow -match "Status update: Connected") {
        $wasConnected = $true
        Write-Host "Temporarily disconnecting WARP to probe physical dorm WAN gateways..." -ForegroundColor Yellow
        & $warpExe disconnect | Out-Null
        Start-Sleep -Seconds 3
    }
}

$lanIp = Get-PhysicalLanIp
Write-Host "=== Mapping Cloudflare BKK IPs to Dorm WAN Lines (Physical LAN IP: $lanIp) ===" -ForegroundColor Cyan

$ips = @(
    "188.114.96.1","188.114.96.2","188.114.96.3","188.114.96.4","188.114.96.5","188.114.96.8",
    "188.114.97.1","188.114.97.2","188.114.97.3","188.114.97.4","188.114.97.10","188.114.97.11",
    "188.114.98.1","188.114.98.2","188.114.98.3","188.114.98.4","188.114.98.10","188.114.98.50",
    "188.114.99.1","188.114.99.2","188.114.99.3","188.114.99.4","188.114.99.100","188.114.99.200"
)

$rows = @(foreach ($ip in $ips) {
    $hop3 = Get-HopIpLocaleAgnostic -TargetIp $ip -Ttl 3
    $sig = $hop3
    if ($hop3 -eq "*") {
        $hop4 = Get-HopIpLocaleAgnostic -TargetIp $ip -Ttl 4
        $sig = if ($hop4 -ne "*") { "hop4:$hop4" } else { "hidden-hop3-4" }
    }

    $rtt = 999
    $p = New-Object System.Net.NetworkInformation.Ping
    try {
        $res = $p.Send($ip, 400)
        if ($res.Status -eq "Success") { $rtt = [int]$res.RoundtripTime }
    } catch {}
    $p.Dispose()

    [PSCustomObject]@{ IP = $ip; WanSignature = $sig; DirectRttMs = $rtt }
})

$reachable = @($rows | Where-Object { $_.DirectRttMs -lt 999 })
if ($reachable.Count -eq 0) {
    Write-Warning "No Cloudflare BKK IPs were reachable (network offline or captive portal). Keeping any existing wan-profiles.json intact."
    if ($wasConnected -and -not $KeepDisconnected) {
        Write-Host "Reconnecting WARP..." -ForegroundColor Cyan
        & $warpExe connect | Out-Null
        Start-Sleep -Seconds 6
    }
    exit 1
}

$groups = @($reachable | Group-Object WanSignature | Sort-Object Count -Descending)
$profiles = @()
$idx = 1
foreach ($g in $groups) {
    $sorted = @($g.Group | Sort-Object DirectRttMs, IP)
    $best = $sorted[0]
    $altIp = if ($sorted.Count -gt 1) { $sorted[1].IP } else { $best.IP }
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
    & $warpExe connect | Out-Null
    Start-Sleep -Seconds 6
    & $warpExe status
}
exit 0
