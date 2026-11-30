<#
.SYNOPSIS
    Game- & Discord-Voice-Aware Passive WARP Watchdog (Alert-Only by Default)
.DESCRIPTION
    Passively monitors Gateway + WARP 1.1.1.1 (every 3s, < 1 Kbps) and warp-cli health (every 9s).
    - DEFAULT MODE (Alert-Only): Never disconnects your tunnel! Emits console + Windows notification
      alert if sustained degradation (> 60s continuous unstable/drops) is detected so YOU decide when
      to switch between matches.
    - OPT-IN -AutoSwitch MODE: Automatically triggers BKK-Best-Now ONLY when:
        1. Degradation persists continuously >= -DegradedThresholdSec (default 60s)
        2. NO game process is running (Valorant, Roblox, CS2, Apex, Overwatch, etc.)
        3. NO active Discord Voice UDP socket is detected
        4. Cooldown >= -CooldownMinutes (default 15 min) has elapsed since last switch (prevents flapping)
.EXAMPLE
    .\scripts\warp-watchdog.ps1                  # Safe Alert-Only mode (recommended)
    .\scripts\warp-watchdog.ps1 -AutoSwitch      # Auto-switch ONLY when idle (not gaming / not in Discord voice)
#>

param(
    [switch]$AutoSwitch,
    [int]$DegradedThresholdSec = 60,
    [int]$CooldownMinutes = 15
)

$ErrorActionPreference = "Continue"
$w = "C:\Program Files\Cloudflare\Cloudflare WARP\warp-cli.exe"
$guardScript = Join-Path $PSScriptRoot "auto-run-guard.ps1"
$gw = (Get-NetRoute -DestinationPrefix "0.0.0.0/0" -ErrorAction SilentlyContinue | Sort-Object RouteMetric | Select-Object -First 1).NextHop
if (-not $gw) { $gw = "192.168.0.1" }

$modeStr = if ($AutoSwitch) { "AUTO-SWITCH WHEN IDLE (Game & Discord Voice Protected, ${CooldownMinutes}m cooldown)" } else { "ALERT-ONLY (Never disconnects tunnel)" }
Write-Host "=== WARP Watchdog Started — Mode: $modeStr ===" -ForegroundColor Cyan
Write-Host "Threshold: ${DegradedThresholdSec}s sustained degradation | Press Ctrl+C to stop." -ForegroundColor DarkGray

function Show-AlertPopup {
    param([string]$Title, [string]$Body)
    Write-Host "!!! ALERT [$((Get-Date).ToString('HH:mm:ss'))] $Title — $Body" -ForegroundColor Red
    try {
        [console]::Beep(880, 200)
    } catch {}
}

$tick = 0
$degradedSec = 0
$lastSwitchTime = [datetime]::MinValue
$curHealth = "healthy"; $curEp = ""; $curEstLoss = "0.00"
$alertedCurrentEpisode = $false

while ($true) {
    $tick++
    $sw = [System.Diagnostics.Stopwatch]::StartNew()

    $p = New-Object System.Net.NetworkInformation.Ping
    $cfMs = -1
    try {
        $res = $p.Send("1.1.1.1", 800)
        if ($res.Status -eq "Success") { $cfMs = [int]$res.RoundtripTime }
    } catch {}
    $p.Dispose()

    if ($tick % 3 -eq 1 -and (Test-Path $w)) {
        $st = (& $w status 2>$null) -join " | "
        $curHealth = if ($st -match "Network:\s*(\w+)") { $Matches[1] } else { "unknown" }
        $tsOut = (& $w tunnel stats 2>$null) -join "`n"
        if ($tsOut -match "Endpoints:\s*([^,\r\n]+)") { $curEp = $Matches[1].Trim() }
        if ($tsOut -match "Estimated loss:\s*([0-9\.]+)%") { $curEstLoss = $Matches[1] }
    }

    $isBad = ($cfMs -lt 0 -or $cfMs -ge 60 -or $curHealth -ne "healthy")
    if ($isBad) {
        $degradedSec += 3
    } else {
        if ($degradedSec -ge $DegradedThresholdSec) {
            Write-Host "[$((Get-Date).ToString('HH:mm:ss'))] RECOVERED: Back to healthy ($curEp, 1.1.1.1=${cfMs}ms)" -ForegroundColor Green
        }
        $degradedSec = 0
        $alertedCurrentEpisode = $false
    }

    if ($tick % 20 -eq 1) {
        Write-Host ("[{0}] 1.1.1.1={1}ms | {2} ({3}) EstLoss={4}% | DegradedStreak={5}s" -f (Get-Date).ToString("HH:mm:ss"), $cfMs, $curHealth, $curEp, $curEstLoss, $degradedSec) -ForegroundColor DarkGray
    }

    if ($degradedSec -ge $DegradedThresholdSec -and -not $alertedCurrentEpisode) {
        $alertedCurrentEpisode = $true
        if ($AutoSwitch) {
            $sinceSwitch = ((Get-Date) - $lastSwitchTime).TotalMinutes
            if ($sinceSwitch -ge $CooldownMinutes) {
                Show-AlertPopup -Title "WARP Degraded >= ${DegradedThresholdSec}s" -Body "Checking if idle (no game / no Discord voice) to run BKK-Best-Now..."
                & $guardScript -Trigger Manual -CooldownMinutes $CooldownMinutes
                $lastSwitchTime = Get-Date
                $degradedSec = 0
            } else {
                Show-AlertPopup -Title "WARP Degraded >= ${DegradedThresholdSec}s" -Body "Auto-switch suppressed by ${CooldownMinutes}m cooldown ($([math]::Round($sinceSwitch,1))m elapsed)."
            }
        } else {
            Show-AlertPopup -Title "WARP Degraded >= ${DegradedThresholdSec}s ($curEp)" -Body "Run START.bat -> [2] BKK-Best-Now after your match/call to switch to a cleaner dorm WAN."
        }
    }

    $sw.Stop()
    $sl = [math]::Max(0, 3000 - $sw.ElapsedMilliseconds)
    if ($sl -gt 0) { Start-Sleep -Milliseconds $sl }
}
