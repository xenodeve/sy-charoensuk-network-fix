<#
.SYNOPSIS
    Safe Guarded Wrapper for Automated BKK-Best-Now Execution (Task Scheduler Target)
.DESCRIPTION
    Protects against:
      1. Infinite loops caused by CloudflareWARP virtual adapter firing NetworkProfile Event 10000
         (uses a lock file + 10-minute cooldown + ignores virtual adapter events).
      2. Interrupting active gameplay (checks common FPS/game processes).
      3. Dropping active Discord Voice calls (checks active UDP sockets owned by Discord.exe).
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

    # 2. Check active Discord Voice (Discord only opens high ephemeral UDP sockets when in Voice/Call)
    $discordPids = @(Get-Process -Name "Discord", "DiscordPTB", "DiscordCanary" -ErrorAction SilentlyContinue | Select-Object -ExpandProperty Id)
    if ($discordPids.Count -gt 0) {
        $voiceUdp = Get-NetUDPEndpoint -ErrorAction SilentlyContinue | Where-Object {
            $discordPids -contains $_.OwningProcess -and $_.LocalPort -ge 50000
        }
        if ($voiceUdp) {
            return "Active Discord Voice UDP socket detected (port $($voiceUdp[0].LocalPort))"
        }
    }

    return $null
}

# 1. Prevent concurrent overlapping runs (stale lock > 5 min is auto-cleared)
if (Test-Path $lockFile) {
    $lockAgeMin = ((Get-Date) - (Get-Item $lockFile).LastWriteTime).TotalMinutes
    if ($lockAgeMin -lt 5) {
        Write-GuardLog "SKIP: Another auto-tune instance is already running (lock age $([math]::Round($lockAgeMin,1))m)."
        exit 0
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
            exit 0
        }
    } catch {}
}

# 3. On NetworkChange (Event 10000), ignore events fired by CloudflareWARP or Radmin virtual adapters
if ($Trigger -eq "NetworkChange" -and -not $Force) {
    try {
        $ev = Get-WinEvent -FilterHashtable @{ LogName = "Microsoft-Windows-NetworkProfile/Operational"; Id = 10000 } -MaxEvents 1 -ErrorAction SilentlyContinue
        if ($ev -and ($ev.Message -match "CloudflareWARP|WARP|Radmin|Loopback|vEthernet")) {
            Write-GuardLog "SKIP: Event 10000 originated from virtual adapter ($($ev.Message.Split("`n")[0].Trim()))."
            exit 0
        }
    } catch {}
    # Wait 10s for physical NIC DHCP to settle before probing
    Start-Sleep -Seconds 10
} elseif ($Trigger -eq "Logon" -and -not $Force) {
    # Wait 20s after Windows logon for WARP service and NIC to initialize
    Start-Sleep -Seconds 20
}

# 4. Never disconnect while gaming or in Discord Voice
if (-not $Force) {
    $busyReason = Test-BusyUserActivity
    if ($busyReason) {
        Write-GuardLog "SKIP: $busyReason — refusing to disconnect tunnel."
        exit 0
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
} finally {
    Remove-Item $lockFile -Force -ErrorAction SilentlyContinue
}
