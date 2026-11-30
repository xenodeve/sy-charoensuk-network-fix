<#
.SYNOPSIS
    Install or Uninstall Windows Task Scheduler Automation for Cloudflare WARP BKK-Best-Now
.DESCRIPTION
    Creates two OS-mutex & loop-protected scheduled tasks (via scripts/auto-run-guard.ps1):
      1. SYCharoensuk_WARP_OnLogon         : Runs 20s after user logon.
      2. SYCharoensuk_WARP_OnNetworkChange : Runs on NetworkProfile Event ID 10000 (10-min cooldown,
                                             OS Mutex, physical NIC filter, and Game/Mic guard).
    Note: If you move or rename this repository folder, re-run this script to update the task path.
.EXAMPLE
    .\scripts\install-auto-scheduler.ps1
    .\scripts\install-auto-scheduler.ps1 -Uninstall
#>

param(
    [switch]$Uninstall
)

$ErrorActionPreference = "Stop"
$guardScript = Join-Path $PSScriptRoot "auto-run-guard.ps1"
$taskLogon = "SYCharoensuk_WARP_OnLogon"
$taskNet   = "SYCharoensuk_WARP_OnNetworkChange"

if ($Uninstall) {
    Write-Host "=== Uninstalling WARP Auto-Scheduler Tasks ===" -ForegroundColor Yellow
    foreach ($t in @($taskLogon, $taskNet)) {
        if (Get-ScheduledTask -TaskName $t -ErrorAction SilentlyContinue) {
            Unregister-ScheduledTask -TaskName $t -Confirm:$false
            Write-Host "  Removed: $t" -ForegroundColor Green
        } else {
            Write-Host "  Not found: $t" -ForegroundColor DarkGray
        }
    }
    exit 0
}

Write-Host "=== Installing WARP Auto-Scheduler Tasks (Mutex, Loop & Game/Mic Protected) ===" -ForegroundColor Cyan

$settings = New-ScheduledTaskSettingsSet `
    -AllowStartIfOnBatteries `
    -DontStopIfGoingOnBatteries `
    -MultipleInstances IgnoreNew `
    -ExecutionTimeLimit (New-TimeSpan -Minutes 10)

$userId = if ($env:USERDOMAIN) { "$env:USERDOMAIN\$env:USERNAME" } else { $env:USERNAME }

# 1. Task: On User Logon
try {
    $actLogon = New-ScheduledTaskAction -Execute "powershell.exe" -Argument "-NoProfile -WindowStyle Hidden -ExecutionPolicy Bypass -File `"$guardScript`" -Trigger Logon"
    $trigLogon = New-ScheduledTaskTrigger -AtLogOn -User $userId
    Register-ScheduledTask -TaskName $taskLogon -Action $actLogon -Trigger $trigLogon -Settings $settings -Description "Auto-select cleanest Cloudflare WARP BKK WAN on logon (mutex, game & mic safe)." -Force | Out-Null
    Write-Host "  Installed: $taskLogon (Triggers on Windows Logon for $userId)" -ForegroundColor Green
} catch {
    Write-Warning "  Could not register Logon task: $($_.Exception.Message)"
}

# 2. Task: On NetworkProfile Event ID 10000 (Network Connected)
$actNet = New-ScheduledTaskAction -Execute "powershell.exe" -Argument "-NoProfile -WindowStyle Hidden -ExecutionPolicy Bypass -File `"$guardScript`" -Trigger NetworkChange"
$cimClass = Get-CimClass -ClassName MSFT_TaskEventTrigger -Namespace Root/Microsoft/Windows/TaskScheduler
$trigNet = New-CimInstance -CimClass $cimClass -ClientOnly
$trigNet.Enabled = $true
$trigNet.Subscription = '<QueryList><Query Id="0" Path="Microsoft-Windows-NetworkProfile/Operational"><Select Path="Microsoft-Windows-NetworkProfile/Operational">*[System[Provider[@Name=''Microsoft-Windows-NetworkProfile''] and EventID=10000]]</Select></Query></QueryList>'

try {
    Register-ScheduledTask -TaskName $taskNet -Action $actNet -Trigger $trigNet -Settings $settings -Description "Auto-select cleanest Cloudflare WARP BKK WAN on physical network change (mutex + 10-min cooldown + game/mic safe)." -Force | Out-Null
    Write-Host "  Installed: $taskNet (Triggers on NetworkProfile Event 10000)" -ForegroundColor Green
} catch {
    Write-Warning "  Could not register Event 10000 trigger (may require Run as Administrator): $($_.Exception.Message)"
    Write-Host "  Logon task ($taskLogon) is independent — re-run as Admin if you also want Event 10000." -ForegroundColor Yellow
}

Write-Host ""
Write-Host "Done! Logs will be written to: results\auto-scheduler.log" -ForegroundColor Cyan
Write-Host "Note: If you move this repo folder later, re-run this script to refresh the path." -ForegroundColor DarkGray
Write-Host "To remove later, run: .\scripts\install-auto-scheduler.ps1 -Uninstall" -ForegroundColor DarkGray
