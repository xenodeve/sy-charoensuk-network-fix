<#
.SYNOPSIS
    One-Click Installer & Adaptive Tuner for Cloudflare WARP (S.Y. Charoensuk / Multi-WAN Dorm Fix)
.DESCRIPTION
    1. Installs Cloudflare WARP via winget if not already installed.
    2. Registers WARP (if not yet registered).
    3. Detects Radmin VPN (if installed), lowers its InterfaceMetric to 500 (when run as Admin),
       and adds 26.0.0.0/8 to WARP Split Tunnel Exclude so Radmin VPN keeps working.
    4. Enables 1.1.1.1 for Families (Block Malware: 1.1.1.2).
    5. Runs BKK-Best-Now (TTL=3/4 WAN mapping + 20Hz UDP test across all reachable dorm WANs)
       to automatically pick the cleanest BKK WireGuard endpoint for YOUR LAN IP & time of day
       (or uses a fixed -Endpoint if explicitly specified).
    6. Optionally installs Windows Task Scheduler automation (-InstallScheduler).
#>

param(
    [string]$Endpoint = "",
    [switch]$SkipMalwareDns,
    [switch]$SkipRadminFix,
    [switch]$InstallScheduler
)

$ErrorActionPreference = "Continue"
Import-Module (Join-Path $PSScriptRoot "lib\WarpCommon.psm1") -Force
$warpExe = Get-WarpCliPath
$switchScript = Join-Path $PSScriptRoot "switch-route.ps1"
$schedScript  = Join-Path $PSScriptRoot "install-auto-scheduler.ps1"
$isAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)

Write-Host "=== S.Y. Charoensuk Network Fix — Cloudflare WARP Installer & Adaptive Tuner ===" -ForegroundColor Cyan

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

# Ensure CloudflareWARP Windows service starts automatically (when elevated)
if ($isAdmin) {
    Set-Service -Name "CloudflareWARP" -StartupType Automatic -ErrorAction SilentlyContinue
}

# 5. Select & Apply Optimal BKK Endpoint (Adaptive BKK-Best-Now by default)
$routeOk = $false
if ([string]::IsNullOrWhiteSpace($Endpoint)) {
    Write-Host "[5/6] Running BKK-Best-Now to auto-map YOUR dorm WANs and pick the cleanest route right now..." -ForegroundColor Cyan
    & $switchScript -Profile "BKK-Best-Now"
    $routeOk = ($LASTEXITCODE -eq 0)
} else {
    Write-Host "[5/6] Configuring WireGuard + Fixed Endpoint $Endpoint..." -ForegroundColor Cyan
    $routeOk = Invoke-WarpConnect -Proto "WireGuard" -Endpoint $Endpoint -SettleSeconds 8
    & $warpExe status
    curl.exe -s --max-time 6 https://1.1.1.1/cdn-cgi/trace | Select-String "ip=|loc=|colo=|warp="
}

# 6. Optional: Auto-Scheduler setup
if ($InstallScheduler) {
    Write-Host "[6/6] Installing Windows Task Scheduler automation (Logon + Event 10000)..." -ForegroundColor Cyan
    & $schedScript
} else {
    Write-Host "[6/6] Tip: To auto-select the cleanest WAN on logon/network change, run:" -ForegroundColor DarkGray
    Write-Host "      .\scripts\install-auto-scheduler.ps1" -ForegroundColor DarkGray
}

Write-Host ""
if ($routeOk) {
    Write-Host "Done! Your Cloudflare WARP BKK tunnel is connected." -ForegroundColor Green
    exit 0
} else {
    Write-Warning "WARP setup finished, but tunnel connection could not be verified. Run START.bat -> [2] or [11] to check."
    exit 1
}
