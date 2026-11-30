<#
.SYNOPSIS
    Safe Guarded Wrapper for Automated BKK-Best-Now Execution (Task Scheduler Target)
.DESCRIPTION
    Protects against:
      1. Boot/Logon TOCTOU races between OnLogon and OnNetworkChange tasks using a named OS Mutex
         acquired AFTER trigger stabilization sleeps (and checking cooldown inside the mutex).
      2. Infinite loops caused by CloudflareWARP virtual adapter firing NetworkProfile Event 10000
         (scans recent events + 10-minute cooldown stamped before reconnect).
      3. Interrupting active gameplay (checks common FPS/game processes).
      4. Dropping active voice calls (checks BOTH Packaged/MSIX apps like New Teams AND
         NonPackaged desktop apps like Discord/Zoom/browsers in Windows Microphone ConsentStore
         where LastUsedTimeStop == 0).
    Exit Codes:
      0 = Ran BKK-Best-Now successfully and verified Connected
      1 = BKK-Best-Now failed to leave WARP Connected
      2 = Skipped because user is busy (active game or active microphone/voice call)
      3 = Skipped due to mutex contention, cooldown, or virtual adapter Event 10000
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
    $runningGames = @(Get-Process -Name $gameProcs -ErrorAction SilentlyContinue)
    if ($runningGames.Count -gt 0) {
        return "Active game detected: $(($runningGames | Select-Object -ExpandProperty ProcessName -Unique) -join ', ')"
    }

    # 2. Check ANY active microphone usage across BOTH Packaged (New Teams MSIX, etc.)
    #    and NonPackaged (Discord, Zoom, Chrome/Edge browser calls, etc.)
    $micRoots = @(
        "HKCU:\Software\Microsoft\Windows\CurrentVersion\CapabilityAccessManager\ConsentStore\microphone",
        "HKCU:\Software\Microsoft\Windows\CurrentVersion\CapabilityAccessManager\ConsentStore\microphone\NonPackaged"
    )
    foreach ($root in $micRoots) {
        if (-not (Test-Path $root)) { continue }
        $activeMic = Get-ChildItem $root -ErrorAction SilentlyContinue |
            Where-Object { $_.PSChildName -ne "NonPackaged" } |
            ForEach-Object {
                $p = Get-ItemProperty $_.PSPath -ErrorAction SilentlyContinue
                if ($p -and $p.LastUsedTimeStart -gt 0 -and $p.LastUsedTimeStop -eq 0) {
                    $_.PSChildName
                }
            } | Select-Object -First 1
        if ($activeMic) {
            return "Active microphone/voice session detected ($activeMic)"
        }
    }

    return $null
}

# 1. Perform trigger stabilization sleep FIRST (before acquiring mutex to prevent TOCTOU race!)
if ($Trigger -eq "NetworkChange" -and -not $Force) {
    # Inspect last 5 Event 10000 records; skip only if none are from a physical network
    try {
        $recentEvs = @(Get-WinEvent -FilterHashtable @{ LogName = "Microsoft-Windows-NetworkProfile/Operational"; Id = 10000 } -MaxEvents 5 -ErrorAction SilentlyContinue |
            Where-Object { $_.TimeCreated -gt (Get-Date).AddSeconds(-15) })
        if ($recentEvs.Count -gt 0) {
            $nonVirtual = @($recentEvs | Where-Object { $_.Message -notmatch "CloudflareWARP|WARP|Radmin|Loopback|vEthernet" })
            if ($nonVirtual.Count -eq 0) {
                Write-GuardLog "SKIP: Recent Event 10000s originated only from virtual adapters."
                exit 3
            }
        }
    } catch {}
    Start-Sleep -Seconds 10
} elseif ($Trigger -eq "Logon" -and -not $Force) {
    Start-Sleep -Seconds 20
}

# 2. Acquire OS-level Named Mutex (atomic — eliminates cross-task race & stale lockfiles!)
$mutex = New-Object System.Threading.Mutex($false, "Local\SYCharoensuk_WARP_AutoTune")
$acquired = $false
try {
    try {
        $acquired = $mutex.WaitOne(0, $false)
    } catch [System.Threading.AbandonedMutexException] {
        $acquired = $true
    }
    if (-not $acquired) {
        Write-GuardLog "SKIP: Another auto-tune instance holds the mutex."
        exit 3
    }

    # 3. Check cooldown INSIDE the mutex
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

    # 4. Never disconnect while gaming or in an active voice call
    if (-not $Force) {
        $busyReason = Test-BusyUserActivity
        if ($busyReason) {
            Write-GuardLog "SKIP (BUSY): $busyReason — refusing to disconnect tunnel."
            exit 2
        }
    }

    # 5. Stamp cooldown BEFORE switching so WARP's own reconnect Event 10000 is blocked
    (Get-Date).ToString("o") | Set-Content -Path $stampFile -Encoding UTF8
    Write-GuardLog "START: Running BKK-Best-Now..."
    & powershell.exe -NoProfile -ExecutionPolicy Bypass -File $switchScript -Profile "BKK-Best-Now"
    $switchCode = $LASTEXITCODE

    if ($switchCode -eq 0) {
        (Get-Date).ToString("o") | Set-Content -Path $stampFile -Encoding UTF8
        Write-GuardLog "DONE: BKK-Best-Now succeeded (exit 0)."
        exit 0
    } else {
        Write-GuardLog "ERROR: BKK-Best-Now exited with code $switchCode."
        exit 1
    }
} finally {
    if ($acquired) { try { $mutex.ReleaseMutex() } catch {} }
    $mutex.Dispose()
}
