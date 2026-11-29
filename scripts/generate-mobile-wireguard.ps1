<#
.SYNOPSIS
    Generate Separate Ready-to-Import WireGuard Profiles (.conf) + Offline QR Codes (.png)
    for Android, iOS, iPadOS & macOS
.DESCRIPTION
    Creates an isolated Cloudflare WARP WireGuard keypair per device (so multiple devices
    can stay connected simultaneously without kicking each other off), patches each profile with:
      - Endpoint = 188.114.98.1:500 (Bangkok BKK)
      - DNS      = 1.1.1.2, 1.0.0.2 (Block Malware)
      - MTU      = 1280
    And if Python is installed, generates offline scannable QR code PNGs (never sends PrivateKeys online).
    All outputs are saved inside ./results/mobile-profiles/ (gitignored for private key safety).
.EXAMPLE
    .\scripts\generate-mobile-wireguard.ps1
    .\scripts\generate-mobile-wireguard.ps1 -Devices android,ipad,macbook
    .\scripts\generate-mobile-wireguard.ps1 -Devices android -Endpoint "188.114.99.200:2408"
#>

param(
    [string[]]$Devices = @("android", "ipad"),
    [string]$Endpoint = "188.114.98.1:500",
    [string]$Dns = "1.1.1.2, 1.0.0.2",
    [int]$Mtu = 1280,
    [switch]$SkipQr
)

$ErrorActionPreference = "Stop"
$repoRoot = Split-Path -Parent $PSScriptRoot
$resultsDir = Join-Path $repoRoot "results"
$outDir = Join-Path $resultsDir "mobile-profiles"
$workBase = Join-Path $resultsDir "wgcf-work"
New-Item -ItemType Directory -Force -Path $outDir, $workBase | Out-Null

$wgcfExe = Join-Path $workBase "wgcf.exe"

Write-Host "=== Multi-Device WireGuard Profile & Offline QR Generator ===" -ForegroundColor Cyan
Write-Host "Target Devices: $($Devices -join ', ')"
Write-Host "Endpoint: $Endpoint | DNS: $Dns | MTU: $Mtu"

# 1. Download wgcf if not present
if (-not (Test-Path $wgcfExe)) {
    Write-Host "[1/3] Downloading latest wgcf release from GitHub..." -ForegroundColor Yellow
    $release = Invoke-RestMethod -Uri "https://api.github.com/repos/ViRb3/wgcf/releases/latest" -Headers @{ "User-Agent" = "PowerShell" }
    $asset = $release.assets | Where-Object { $_.name -match "windows_amd64\.exe$" } | Select-Object -First 1
    if (-not $asset) {
        throw "Could not find windows_amd64.exe asset in ViRb3/wgcf latest release."
    }
    Invoke-WebRequest -Uri $asset.browser_download_url -OutFile $wgcfExe
    Write-Host "      Downloaded $($asset.name)" -ForegroundColor Green
} else {
    Write-Host "[1/3] Found existing wgcf.exe" -ForegroundColor Green
}

# 2. Generate isolated WireGuard keypair & patched .conf per device
Write-Host "[2/3] Generating isolated WireGuard profiles..." -ForegroundColor Cyan
$createdConfs = @()

foreach ($dev in $Devices) {
    $safeDev = ($dev -replace '[^a-zA-Z0-9_-]', '').ToLower()
    if (-not $safeDev) { continue }
    $devWork = Join-Path $workBase $safeDev
    New-Item -ItemType Directory -Force -Path $devWork | Out-Null

    Push-Location $devWork
    try {
        if (-not (Test-Path (Join-Path $devWork "wgcf-account.toml"))) {
            Write-Host "      [$safeDev] Registering new Cloudflare WARP identity..." -ForegroundColor Yellow
            & $wgcfExe register --accept-tos | Out-Null
        } else {
            Write-Host "      [$safeDev] Reusing existing wgcf-account.toml" -ForegroundColor DarkGray
        }
        & $wgcfExe generate | Out-Null
    } finally {
        Pop-Location
    }

    $rawConf = Join-Path $devWork "wgcf-profile.conf"
    if (-not (Test-Path $rawConf)) { throw "wgcf-profile.conf was not generated for $safeDev." }

    $content = Get-Content $rawConf -Raw
    $content = $content -replace "(?m)^Endpoint\s*=.*$", "Endpoint = $Endpoint"
    $content = $content -replace "(?m)^DNS\s*=.*$", "DNS = $Dns"
    $content = $content -replace "(?m)^MTU\s*=.*$", "MTU = $Mtu"

    $outConf = Join-Path $outDir "warp-bkk-$safeDev.conf"
    [System.IO.File]::WriteAllText($outConf, $content, (New-Object System.Text.UTF8Encoding($false)))
    $createdConfs += [PSCustomObject]@{ Device = $safeDev; ConfPath = $outConf }
    Write-Host "      [$safeDev] Saved: $outConf" -ForegroundColor Green
}

# 3. Generate offline QR codes (PNG) using Python + segno if available
if (-not $SkipQr) {
    $pyCmd = Get-Command python -ErrorAction SilentlyContinue
    if ($pyCmd) {
        Write-Host "[3/3] Generating offline QR codes (PNG) via Python + segno..." -ForegroundColor Cyan
        $ErrorActionPreference = "Continue"
        & python -c "import segno" 2>$null
        if ($LASTEXITCODE -ne 0) {
            Write-Host "      Installing lightweight 'segno' QR library..." -ForegroundColor Yellow
            & python -m pip install --quiet segno
        }
        foreach ($item in $createdConfs) {
            $qrOut = Join-Path $outDir "qr-$($item.Device).png"
            & python -c "import segno, pathlib; txt = pathlib.Path(r'$($item.ConfPath)').read_text(encoding='utf-8'); segno.make(txt, error='m').save(r'$qrOut', scale=8, border=4)"
            if (Test-Path $qrOut) {
                Write-Host "      [$($item.Device)] Saved QR: $qrOut" -ForegroundColor Green
            }
        }
    } else {
        Write-Host "[3/3] Python not found — skipping QR PNG generation (you can still import the .conf files directly)." -ForegroundColor Yellow
    }
}

Write-Host ""
Write-Host "=== ALL DONE ===" -ForegroundColor Green
Write-Host "Output folder: $outDir"
Write-Host "Install the official 'WireGuard' app on Android / iOS / iPadOS -> '+' -> Scan QR code (or Import .conf)."
Write-Host "Android Tip: If you see 'VPN service not authorized by user', disable Always-on VPN in Android Settings -> VPN (e.g. Cloudflare 1.1.1.1 app) first." -ForegroundColor Yellow
Write-Host "SECURITY NOTE: Never share or upload your .conf / QR files (they contain your private WireGuard keys)." -ForegroundColor Yellow
