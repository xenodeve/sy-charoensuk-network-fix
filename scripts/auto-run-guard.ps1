<#
.SYNOPSIS
    Safe Guarded Wrapper for Automated BKK-Best-Now Execution (Task Scheduler Target)
.DESCRIPTION
    Protects against:
      1. Infinite loops caused by CloudflareWARP virtual adapter firing NetworkProfile Event 10000
         (uses a lock file + 10-minute cooldown + ignores virtual adapter events).
      2. Interrupting active gameplay (checks common FPS/game processes).
      3. Dropping active Discord / Zoom / Teams voice calls (checks Windows Microphone active state
         in CapabilityAccessManager\ConsentStore\microphone\NonPackaged where LastUsedTimeStop == 0,
         avoiding Chromium/Electron idle QUIC UDP false positives).
    Exit Codes:
      0 = Ran BKK-Best-Now successfully
      2 = Skipped because user is busy (active game or active voice call)
      3 = Skipped due to lock, cooldown, or virtual adapter Event 10000
.EXAMPLE
    .\scripts\auto-run-guard.ps1 -Trigger Logon
    .\scripts\auto-run-guard.ps1 -Trigger NetworkChange
    .\scripts\auto-run-guard.ps1 -Trigger Manual -Force
#>

param(
    [ValidateSet("Logon", "NetworkChange", "Manual")]
    [string]$Trigger = "Manual",
    [int]$CooldownMinutes = 10,
    [switch]$Force
)

$ErrorActionPreference = "Continue"
$repoRoot = Split-Path -Parent $PSScriptRoot
$resultsDir = Join-Path $repoRoot "results"
New-Item -ItemType Directory -Force -Path $resultsDir | Out-Null

$lockFile = Join-Path $resultsDir "bkk-best-now.lock"
$stampFile = Join-Path $resultsDir "last-autotune.txt"
$logFile = Join-Path $resultsDir "auto-scheduler.log"
$switchScript = Join-Path $PSScriptRoot "switch-route.ps1"

function Write-GuardLog {
    param([string]$Msg)
    $line = "[$((Get-Date).ToString('yyyy-MM-dd HH:mm:ss'))] [$Trigger] $Msg"
    $line | Add-Content -Path $logFile -Encoding UTF8
    Write-Host $line
}

function Test-BusyUserActivity {
    # 1. Check active games (never interrupt mid-match)
    $gameProcs = @(
        "VALORANT-Win64-Shipping", "RobloxPlayerBeta", "cs2", "r5apex",
        "Overwatch", "League of Legends", "dota2", "FortniteClient-Win64-Shipping",
        "TslGame", "RainbowSix", "bf2042", "cod"
    )
    $runningGames = Get-Process -Name $gameProcs -ErrorAction SilentlyContinue
    if ($runningGames) {
        return "Active game detected: $(($runningGames | Select-Object -ExpandProperty ProcessName -Unique) -join ', ')"
    }

    # 2. Check active voice call via Windows Microphone ConsentStore (LastUsedTimeStop == 0 means mic is actively open)
    $micReg = "HKCU:\Software\Microsoft\Windows\CurrentVersion\CapabilityAccessManager\ConsentStore\microphone\NonPackaged"
    if (Test-Path $micReg) {
        $activeVoice = Get-ChildItem $micReg -ErrorAction SilentlyContinue |
            Where-Object { $_.PSChildName -match "Discord|Zoom|Teams" } |
            ForEach-Object {
                $p = Get-ItemProperty $_.PSPath -ErrorAction SilentlyContinue
                if ($p -and $p.LastUsedTimeStart -gt 0 -and $p.LastUsedTimeStop -eq 0) {
                    $_.PSChildName
                }
            } | Select-Object -First 1
        if ($activeVoice) {
            return "Active voice call detected (Microphone open by $activeVoice)"
        }
    }

    return $null
}

# 1. Prevent concurrent overlapping runs (stale lock > 5 min is auto-cleared)
if (Test-Path $lockFile) {
    $lockAgeMin = ((Get-Date) - (Get-Item $lockFile).LastWriteTime).TotalMinutes
    if ($lockAgeMin -lt 5) {
        Write-GuardLog "SKIP: Another auto-tune instance is already running (lock age $([math]::Round($lockAgeMin,1))m)."
        exit 3
    }
    Remove-Item $lockFile -Force -ErrorAction SilentlyContinue
}

# 2. Enforce cooldown to prevent Event 10000 / CloudflareWARP virtual NIC loops
if (-not $Force -and (Test-Path $stampFile)) {
    try {
        $lastRun = [datetime]::Parse((Get-Content $stampFile -Raw).Trim())
        $elapsed = ((Get-Date) - $lastRun).TotalMinutes
        if ($elapsed -lt $CooldownMinutes) {
            Write-GuardLog "SKIP: Cooldown active ($([math]::Round($elapsed,1))m < ${CooldownMinutes}m)."
            exit 3
        }
    } catch {}
}

# 3. On NetworkChange (Event 10000), ignore events fired by CloudflareWARP or Radmin virtual adapters
if ($Trigger -eq "NetworkChange" -and -not $Force) {
    try {
        $ev = Get-WinEvent -FilterHashtable @{ LogName = "Microsoft-Windows-NetworkProfile/Operational"; Id = 10000 } -MaxEvents 1 -ErrorAction SilentlyContinue
        if ($ev -and ($ev.Message -match "CloudflareWARP|WARP|Radmin|Loopback|vEthernet")) {
            Write-GuardLog "SKIP: Event 10000 originated from virtual adapter ($($ev.Message.Split("`n")[0].Trim()))."
            exit 3
        }
    } catch {}
    Start-Sleep -Seconds 10
} elseif ($Trigger -eq "Logon" -and -not $Force) {
    Start-Sleep -Seconds 20
}

# 4. Never disconnect while gaming or in an active voice call
if (-not $Force) {
    $busyReason = Test-BusyUserActivity
    if ($busyReason) {
        Write-GuardLog "SKIP (BUSY): $busyReason — refusing to disconnect tunnel."
        exit 2
    }
}

# 5. Acquire lock, run BKK-Best-Now, record cooldown stamp
try {
    Set-Content -Path $lockFile -Value "$PID" -Encoding UTF8
    # Stamp BEFORE switching so WARP's own Event 10000 during reconnect is immediately blocked by cooldown
    (Get-Date).ToString("o") | Set-Content -Path $stampFile -Encoding UTF8

    Write-GuardLog "START: Running BKK-Best-Now..."
    & $switchScript -Profile "BKK-Best-Now"
    (Get-Date).ToString("o") | Set-Content -Path $stampFile -Encoding UTF8
    Write-GuardLog "DONE: BKK-Best-Now finished."
    exit 0
} finally {
    Remove-Item $lockFile -Force -ErrorAction SilentlyContinue
}
