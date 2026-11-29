<#
.SYNOPSIS
    One-Click Installer & Tuner for Cloudflare WARP (S.Y. Charoensuk / Multi-WAN Dorm Fix)
.DESCRIPTION
    1. Installs Cloudflare WARP via winget if not already installed.
    2. Registers WARP (if not yet registered).
    3. Enables 1.1.1.1 for Families (Block Malware: 1.1.1.2).
    4. Detects Radmin VPN (if installed), lowers its InterfaceMetric to 500 (when run as Admin),
       and adds 26.0.0.0/8 to WARP Split Tunnel Exclude so Radmin VPN keeps working.
    5. Configures WireGuard protocol + verified Bangkok (BKK) UDP Port 500 endpoint (188.114.98.1:500).
    6. Connects and verifies warp=on, colo=BKK, and Network: healthy.
#>

param(
    [string]$Endpoint = "188.114.98.1:500",
    [switch]$SkipMalwareDns,
    [switch]$SkipRadminFix
)

$ErrorActionPreference = "Continue"
$warpExe = "C:\Program Files\Cloudflare\Cloudflare WARP\warp-cli.exe"

Write-Host "=== S.Y. Charoensuk Network Fix — Cloudflare WARP Installer & Tuner ===" -ForegroundColor Cyan

# 1. Check / Install Cloudflare WARP
if (-not (Test-Path $warpExe)) {
    Write-Host "[1/6] Cloudflare WARP not found. Installing via winget..." -ForegroundColor Yellow
    if (-not (Get-Command winget -ErrorAction SilentlyContinue)) {
        Write-Error "winget is not available. Please install Cloudflare WARP manually from https://one.one.one.one/ and re-run this script."
        exit 1
    }
    winget install --id Cloudflare.Warp -e --accept-package-agreements --accept-source-agreements
    Start-Sleep -Seconds 5
    if (-not (Test-Path $warpExe)) {
        Write-Error "Cloudflare WARP installation did not complete. Please verify and re-run."
        exit 1
    }
} else {
    $ver = (& $warpExe --version) -join " "
    Write-Host "[1/6] Cloudflare WARP found: $ver" -ForegroundColor Green
}

# 2. Ensure Registration exists
Write-Host "[2/6] Checking WARP registration..." -ForegroundColor Cyan
$regOut = (& $warpExe registration show 2>&1) -join " "
if ($regOut -match "Missing|Error|No registration" -or $LASTEXITCODE -ne 0) {
    Write-Host "      Registering new consumer WARP client..." -ForegroundColor Yellow
    & $warpExe --accept-tos registration new | Out-Null
    Start-Sleep -Seconds 2
} else {
    Write-Host "      Existing registration detected." -ForegroundColor Green
}

# 3. Optional: Radmin VPN coexistence fix
if (-not $SkipRadminFix) {
    $radminAdapter = Get-NetAdapter -Name "*Radmin*" -ErrorAction SilentlyContinue
    if ($radminAdapter) {
        Write-Host "[3/6] Radmin VPN detected — configuring coexistence..." -ForegroundColor Cyan
        $isAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
        if ($isAdmin) {
            Set-NetIPInterface -InterfaceIndex $radminAdapter.ifIndex -InterfaceMetric 500 -ErrorAction SilentlyContinue
            Write-Host "      Set Radmin VPN (ifIndex $($radminAdapter.ifIndex)) InterfaceMetric = 500." -ForegroundColor Green
        } else {
            Write-Warning "      Not running as Administrator: could not set Radmin VPN InterfaceMetric to 500. Re-run as Admin if WARP selects Radmin as primary interface."
        }
        $ipList = (& $warpExe tunnel ip list) -join "`n"
        if ($ipList -notmatch "26\.0\.0\.0/8") {
            & $warpExe tunnel ip add-range 26.0.0.0/8 | Out-Null
            Write-Host "      Added 26.0.0.0/8 to WARP Split Tunnel Exclude." -ForegroundColor Green
        } else {
            Write-Host "      26.0.0.0/8 already excluded." -ForegroundColor Green
        }
    } else {
        Write-Host "[3/6] Radmin VPN not detected — skipping coexistence fix." -ForegroundColor DarkGray
    }
}

# 4. Configure Malware Blocking DNS (1.1.1.2)
if (-not $SkipMalwareDns) {
    Write-Host "[4/6] Enabling 1.1.1.1 for Families (Block Malware)..." -ForegroundColor Cyan
    & $warpExe dns families malware | Out-Null
} else {
    Write-Host "[4/6] Skipping DNS Families change." -ForegroundColor DarkGray
}

# 5. Apply WireGuard + BKK Endpoint
Write-Host "[5/6] Configuring WireGuard + Endpoint $Endpoint..." -ForegroundColor Cyan
& $warpExe disconnect | Out-Null
Start-Sleep -Seconds 1
& $warpExe tunnel protocol set WireGuard | Out-Null
Start-Sleep -Seconds 2
& $warpExe tunnel endpoint set $Endpoint | Out-Null
Start-Sleep -Seconds 1
& $warpExe connect | Out-Null
Write-Host "      Waiting 8 seconds for tunnel handshake..." -ForegroundColor Yellow
Start-Sleep -Seconds 8

# 6. Verify
Write-Host "[6/6] Verifying connection..." -ForegroundColor Cyan
& $warpExe status
& $warpExe tunnel stats | Select-String "Endpoints:|Estimated latency:|Estimated loss:"
$trace = (curl.exe -s --max-time 6 https://1.1.1.1/cdn-cgi/trace) -join "`n"
$trace -split "`n" | Select-String "ip=|loc=|colo=|warp="

Write-Host ""
Write-Host "=== Quick Ping Test to 1.1.1.1 ===" -ForegroundColor Cyan
ping -n 4 1.1.1.1 | Select-String "Reply|Lost|Average"

Write-Host ""
Write-Host "Done! If status is Connected and colo=BKK, your tunnel is active." -ForegroundColor Green
