<#
.SYNOPSIS
    Quickly switch between verified Cloudflare WARP profiles.
.EXAMPLE
    .\scripts\switch-route.ps1 -Profile BKK-Primary
    .\scripts\switch-route.ps1 -Profile BKK-Backup
    .\scripts\switch-route.ps1 -Profile SIN-MASQUE
#>

param(
    [Parameter(Mandatory = $true)]
    [ValidateSet("BKK-Primary", "BKK-Backup", "SIN-MASQUE")]
    [string]$Profile
)

$ErrorActionPreference = "Continue"
$warpExe = "C:\Program Files\Cloudflare\Cloudflare WARP\warp-cli.exe"

if (-not (Test-Path $warpExe)) {
    Write-Error "warp-cli.exe not found at $warpExe"
    exit 1
}

Write-Host ">>> Switching Cloudflare WARP to profile: $Profile" -ForegroundColor Cyan
& $warpExe disconnect | Out-Null
Start-Sleep -Seconds 1

switch ($Profile) {
    "BKK-Primary" {
        & $warpExe tunnel protocol set WireGuard | Out-Null
        Start-Sleep -Seconds 2
        & $warpExe tunnel endpoint set 188.114.98.1:500 | Out-Null
    }
    "BKK-Backup" {
        & $warpExe tunnel protocol set WireGuard | Out-Null
        Start-Sleep -Seconds 2
        & $warpExe tunnel endpoint set 188.114.99.200:2408 | Out-Null
    }
    "SIN-MASQUE" {
        & $warpExe tunnel endpoint reset | Out-Null
        & $warpExe tunnel protocol reset | Out-Null
        Start-Sleep -Seconds 2
    }
}

Start-Sleep -Seconds 1
& $warpExe connect | Out-Null
Start-Sleep -Seconds 8

Write-Host "=== Status ===" -ForegroundColor Green
& $warpExe status
& $warpExe tunnel stats | Select-String "Endpoints:|Estimated latency:|Estimated loss:"
curl.exe -s --max-time 6 https://1.1.1.1/cdn-cgi/trace | Select-String "ip=|loc=|colo=|warp="
