<#
.SYNOPSIS
    Game- & Voice-Call-Aware Passive WARP Watchdog (Alert-Only by Default)
.DESCRIPTION
    Passively monitors WARP 1.1.1.1 (every 3s, < 1 Kbps) and warp-cli health (every 9s).
    - Respects manual user disconnection (does NOT force-reconnect if WARP is Disconnected).
    - Uses a single persistent Windows Tray NotifyIcon (disposed cleanly on exit) so balloon
      alerts remain readable even when the console is minimized.
    - DEFAULT MODE (Alert-Only): Never disconnects your tunnel!
    - OPT-IN -AutoSwitch MODE: Automatically invokes auto-run-guard.ps1 when degraded >= 60s,
      defers cleanly every 30s if busy in a game/mic call (exit code 2), and continues retrying
      after CooldownMinutes if an outage persists (never permanently wedges).
.EXAMPLE
    .\scripts\warp-watchdog.ps1                  # Safe Alert-Only mode (recommended)
    .\scripts\warp-watchdog.ps1 -AutoSwitch      # Auto-switch ONLY when idle (retries after match ends)
#>

param(
    [switch]$AutoSwitch,
    [int]$DegradedThresholdSec = 60,
    [int]$CooldownMinutes = 15
)

$ErrorActionPreference = "Continue"
Import-Module (Join-Path $PSScriptRoot "lib\WarpCommon.psm1") -Force

$warpExe = Get-WarpCliPath
$guardScript = Join-Path $PSScriptRoot "auto-run-guard.ps1"

$modeStr = if ($AutoSwitch) { "AUTO-SWITCH WHEN IDLE (Game & Mic Protected, ${CooldownMinutes}m cooldown)" } else { "ALERT-ONLY (Never disconnects tunnel)" }
Write-Host "=== WARP Watchdog Started — Mode: $modeStr ===" -ForegroundColor Cyan
Write-Host "Threshold: ${DegradedThresholdSec}s sustained degradation | Press Ctrl+C to stop." -ForegroundColor DarkGray

# Create ONE persistent NotifyIcon so tray balloons stay visible for the full 5 seconds
$notifyIcon = $null
try {
    Add-Type -AssemblyName System.Windows.Forms -ErrorAction Stop
    Add-Type -AssemblyName System.Drawing -ErrorAction Stop
    $notifyIcon = New-Object System.Windows.Forms.NotifyIcon
    $notifyIcon.Icon = [System.Drawing.SystemIcons]::Warning
    $notifyIcon.Text = "WARP Watchdog"
    $notifyIcon.Visible = $true
} catch {}

function Show-WindowsAlert {
    param([string]$Title, [string]$Body)
    Write-Host "!!! ALERT [$((Get-Date).ToString('HH:mm:ss'))] $Title — $Body" -ForegroundColor Red
    try { [console]::Beep(880, 180) } catch {}
    if ($notifyIcon) {
        try {
            $notifyIcon.BalloonTipTitle = $Title
            $notifyIcon.BalloonTipText  = $Body
            $notifyIcon.ShowBalloonTip(5000)
        } catch {}
    }
}

$tick = 0
$degradedSec = 0
$lastSwitchTime = [datetime]::MinValue
$lastCooldownWarn = [datetime]::MinValue
$curHealth = "healthy"; $curEp = ""; $curEstLoss = "0.00"; $isConnected = $true
$alertedCurrentEpisode = $false

try {
    while ($true) {
        $tick++
        $sw = [System.Diagnostics.Stopwatch]::StartNew()

        if ($tick % 3 -eq 1 -and (Test-Path $warpExe)) {
            $st = (& $warpExe status 2>$null) -join " | "
            $isConnected = ($st -match "Status update: Connected")
            $curHealth = if ($st -match "Network:\s*(\w+)") { $Matches[1] } else { "unknown" }
            if ($isConnected) {
                $tsOut = (& $warpExe tunnel stats 2>$null) -join "`n"
                if ($tsOut -match "Endpoints:\s*([^,\r\n]+)") { $curEp = $Matches[1].Trim() }
                if ($tsOut -match "Estimated loss:\s*([0-9\.]+)%") { $curEstLoss = $Matches[1] }
            }
        }

        # Respect manual user disconnection — never force-reconnect if user turned WARP off!
        if (-not $isConnected) {
            $degradedSec = 0
            $alertedCurrentEpisode = $false
            if ($tick % 20 -eq 1) {
                Write-Host "[$((Get-Date).ToString('HH:mm:ss'))] WARP is Disconnected (paused watchdog until reconnected)." -ForegroundColor DarkGray
            }
            Start-Sleep -Seconds 3
            continue
        }

        $p = New-Object System.Net.NetworkInformation.Ping
        $cfMs = -1
        try {
            $res = $p.Send("1.1.1.1", 800)
            if ($res.Status -eq "Success") { $cfMs = [int]$res.RoundtripTime }
        } catch {}
        $p.Dispose()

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

        if ($degradedSec -ge $DegradedThresholdSec) {
            if ($AutoSwitch) {
                $sinceSwitch = ((Get-Date) - $lastSwitchTime).TotalMinutes
                if ($sinceSwitch -ge $CooldownMinutes) {
                    Write-Host "[$((Get-Date).ToString('HH:mm:ss'))] Degradation >= ${DegradedThresholdSec}s — invoking guarded BKK-Best-Now..." -ForegroundColor Yellow
                    & powershell.exe -NoProfile -ExecutionPolicy Bypass -File $guardScript -Trigger Manual -CooldownMinutes $CooldownMinutes
                    $code = $LASTEXITCODE
                    if ($code -eq 0) {
                        Show-WindowsAlert -Title "WARP Switched Route" -Body "Auto-switched away from degraded tunnel ($curEp) via BKK-Best-Now."
                        $lastSwitchTime = Get-Date
                        $degradedSec = 0
                    } elseif ($code -eq 2) {
                        Write-Host "[$((Get-Date).ToString('HH:mm:ss'))] Deferred: User in game/voice call. Re-checking in 30s..." -ForegroundColor Yellow
                        $degradedSec = [math]::Max(0, $DegradedThresholdSec - 30)
                    } else {
                        # Exit 1 (failed) or 3 (lock/cooldown) — retry in 60s without wedging forever
                        $degradedSec = 0
                    }
                } elseif (((Get-Date) - $lastCooldownWarn).TotalMinutes -ge 5) {
                    $lastCooldownWarn = Get-Date
                    Show-WindowsAlert -Title "WARP Still Degraded ($curEp)" -Body "Auto-switch waiting for ${CooldownMinutes}m cooldown ($([math]::Round($sinceSwitch,1))m elapsed)."
                }
            } elseif (-not $alertedCurrentEpisode) {
                $alertedCurrentEpisode = $true
                Show-WindowsAlert -Title "WARP Degraded >= ${DegradedThresholdSec}s ($curEp)" -Body "Run START.bat -> [2] BKK-Best-Now after your match/call to switch to a cleaner dorm WAN."
            }
        }

        $sw.Stop()
        $sleepMs = [math]::Max(0, 3000 - $sw.ElapsedMilliseconds)
        if ($sleepMs -gt 0) { Start-Sleep -Milliseconds $sleepMs }
    }
} finally {
    if ($notifyIcon) {
        $notifyIcon.Visible = $false
        $notifyIcon.Dispose()
    }
}
