<#
.SYNOPSIS
    Generate a Ready-to-Import WireGuard Profile (.conf) for Android, iOS, iPadOS & macOS
.DESCRIPTION
    Because the mobile Cloudflare 1.1.1.1 app does not support custom endpoints (e.g., 188.114.98.1:500),
    this script uses wgcf (open-source Cloudflare WARP WireGuard generator) to create a standard
    WireGuard .conf file pre-configured with:
      - Endpoint = 188.114.98.1:500 (Bangkok BKK)
      - DNS      = 1.1.1.2, 1.0.0.2 (Block Malware)
      - MTU      = 1280
    Output is saved to ./results/warp-bkk-mobile.conf (gitignored for private key safety).
.EXAMPLE
    .\scripts\generate-mobile-wireguard.ps1
    .\scripts\generate-mobile-wireguard.ps1 -Endpoint "188.114.99.200:2408"
#>

param(
    [string]$Endpoint = "188.114.98.1:500",
    [string]$Dns = "1.1.1.2, 1.0.0.2",
    [int]$Mtu = 1280
)

$ErrorActionPreference = "Stop"
$repoRoot = Split-Path -Parent $PSScriptRoot
$resultsDir = Join-Path $repoRoot "results"
$workDir = Join-Path $resultsDir "wgcf-work"
New-Item -ItemType Directory -Force -Path $workDir | Out-Null

$wgcfExe = Join-Path $workDir "wgcf.exe"
$outConf = Join-Path $resultsDir "warp-bkk-mobile.conf"

Write-Host "=== Mobile WireGuard Profile Generator (Android / iOS / iPadOS / macOS) ===" -ForegroundColor Cyan

# 1. Download wgcf if not present
if (-not (Test-Path $wgcfExe)) {
    Write-Host "[1/4] Downloading latest wgcf release from GitHub..." -ForegroundColor Yellow
    $release = Invoke-RestMethod -Uri "https://api.github.com/repos/ViRb3/wgcf/releases/latest" -Headers @{ "User-Agent" = "PowerShell" }
    $asset = $release.assets | Where-Object { $_.name -match "windows_amd64\.exe$" } | Select-Object -First 1
    if (-not $asset) {
        throw "Could not find windows_amd64.exe asset in ViRb3/wgcf latest release."
    }
    Invoke-WebRequest -Uri $asset.browser_download_url -OutFile $wgcfExe
    Write-Host "      Downloaded $($asset.name)" -ForegroundColor Green
} else {
    Write-Host "[1/4] Found existing wgcf.exe" -ForegroundColor Green
}

Push-Location $workDir
try {
    # 2. Register account if not already registered
    if (-not (Test-Path (Join-Path $workDir "wgcf-account.toml"))) {
        Write-Host "[2/4] Registering new Cloudflare WARP WireGuard identity..." -ForegroundColor Cyan
        & $wgcfExe register --accept-tos
    } else {
        Write-Host "[2/4] Reusing existing wgcf-account.toml" -ForegroundColor Green
    }

    # 3. Generate WireGuard profile
    Write-Host "[3/4] Generating WireGuard profile..." -ForegroundColor Cyan
    & $wgcfExe generate
} finally {
    Pop-Location
}

$rawConf = Join-Path $workDir "wgcf-profile.conf"
if (-not (Test-Path $rawConf)) {
    throw "wgcf-profile.conf was not generated."
}

# 4. Patch Endpoint, DNS (Block Malware), and MTU
Write-Host "[4/4] Patching Endpoint -> $Endpoint | DNS -> $Dns | MTU -> $Mtu..." -ForegroundColor Cyan
$content = Get-Content $rawConf -Raw
$content = $content -replace "(?m)^Endpoint\s*=.*$", "Endpoint = $Endpoint"
$content = $content -replace "(?m)^DNS\s*=.*$", "DNS = $Dns"
$content = $content -replace "(?m)^MTU\s*=.*$", "MTU = $Mtu"

[System.IO.File]::WriteAllText($outConf, $content, (New-Object System.Text.UTF8Encoding($false)))

Write-Host ""
Write-Host "SUCCESS! WireGuard profile saved to:" -ForegroundColor Green
Write-Host "  $outConf" -ForegroundColor White
Write-Host ""
Write-Host "How to use on Android / iOS / iPadOS / macOS:" -ForegroundColor Cyan
Write-Host "  1. Install the official 'WireGuard' app from Google Play / Apple App Store."
Write-Host "  2. Transfer 'warp-bkk-mobile.conf' to your phone/tablet/Mac (AirDrop, USB, or private chat)."
Write-Host "  3. Open WireGuard -> '+' -> 'Import from file or archive' -> select 'warp-bkk-mobile.conf' -> Toggle ON."
Write-Host ""
Write-Host "SECURITY NOTE: Keep warp-bkk-mobile.conf private (it contains your device's WireGuard PrivateKey)." -ForegroundColor Yellow
