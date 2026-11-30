<#
.SYNOPSIS
    S.Y. Charoensuk Network Fix — Interactive Central Hub
.DESCRIPTION
    Central interactive menu launcher for all Cloudflare WARP installation,
    dorm WAN-line mapping (TTL=3/4), instant cleanest-WAN selection, mobile QR generation
    (Android/iPad/iOS), Multi-WAN STUN diagnostics, and gaming UDP benchmarks.
#>

$ErrorActionPreference = "Continue"
$repoRoot = $PSScriptRoot
$scriptsDir = Join-Path $repoRoot "scripts"
$wanJson = Join-Path $repoRoot "results\wan-profiles.json"
$warpExe = "C:\Program Files\Cloudflare\Cloudflare WARP\warp-cli.exe"

function Show-Banner {
    Clear-Host
    Write-Host "==================================================================" -ForegroundColor Cyan
    Write-Host "   S.Y. Charoensuk Network Fix — Cloudflare WARP Control Hub      " -ForegroundColor White
    Write-Host "==================================================================" -ForegroundColor Cyan
    if (Test-Path $warpExe) {
        $st = (& $warpExe status 2>$null) -join " | "
        $ep = ((& $warpExe tunnel stats 2>$null) | Select-String "Endpoints:") -join ""
        Write-Host "  WARP Status : $st" -ForegroundColor Green
        if ($ep) { Write-Host "  Active Edge : $($ep.Trim())" -ForegroundColor DarkCyan }
    } else {
        Write-Host "  WARP Status : Not Installed (Choose [1] to install)" -ForegroundColor Yellow
    }
    if (Test-Path $wanJson) {
        try {
            $wd = Get-Content $wanJson -Raw | ConvertFrom-Json
            $summary = ($wd.Profiles | ForEach-Object { "$($_.Profile)=$($_.Endpoint)" }) -join " | "
            Write-Host "  Mapped WANs : $summary" -ForegroundColor DarkGray
        } catch {}
    }
    Write-Host "------------------------------------------------------------------" -ForegroundColor DarkGray
    Write-Host ""
    Write-Host "  [Daily Use & WAN Selector]" -ForegroundColor Yellow
    Write-Host "    1) Install & Tune WARP on Windows (First-Time Setup)"
    Write-Host "    2) Quick-Pick Cleanest Dorm WAN Right Now (~50s)  [RECOMMENDED]"
    Write-Host "    3) Switch Dorm WAN Manually (BKK-WAN1 / WAN2 / WAN3 / MASQUE)"
    Write-Host "    4) Re-Map Dorm WAN Lines for Current LAN IP (TTL=3/4, ~15s)"
    Write-Host "    5) Generate WireGuard + QR Code for Android / iPad / iPhone"
    Write-Host ""
    Write-Host "  [Deep Diagnostics & Benchmarks]" -ForegroundColor Yellow
    Write-Host "    6) Full Auto-Tune Across All Subnets (~7 min, Any Dorm / ISP)"
    Write-Host "    7) Check Multi-WAN / NAT Type & Per-WAN UDP Health (STUN)"
    Write-Host "    8) Benchmark 6 Routes x 3 Min + Service Log Audit (~18 min)"
    Write-Host "    9) Benchmark Gaming / Valorant Real UDP 10Hz (~6.5 min)"
    Write-Host ""
    Write-Host "  [Status & Docs]" -ForegroundColor Yellow
    Write-Host "   10) Live Check (Status, Trace colo=BKK, Ping 1.1.1.1)"
    Write-Host "   11) Open Mobile / macOS Guide & Network Audit Report"
    Write-Host "    0) Exit"
    Write-Host ""
}

function Pause-Return {
    Write-Host ""
    Read-Host "Press Enter to return to Hub" | Out-Null
}

while ($true) {
    Show-Banner
    $choice = Read-Host "Select an option [0-11]"

    switch ($choice.Trim()) {
        "1" {
            Write-Host ""
            & (Join-Path $scriptsDir "install-and-apply-warp.ps1")
            Pause-Return
        }
        "2" {
            Write-Host ""
            & (Join-Path $scriptsDir "switch-route.ps1") -Profile "BKK-Best-Now"
            Pause-Return
        }
        "3" {
            Write-Host ""
            Write-Host "  1) BKK-WAN1     (Mapped Dorm WAN Line #1)"
            Write-Host "  2) BKK-WAN2     (Mapped Dorm WAN Line #2)"
            Write-Host "  3) BKK-WAN3     (Mapped Dorm WAN Line #3)"
            Write-Host "  4) BKK-Primary  (Fixed 188.114.98.1:500)"
            Write-Host "  5) BKK-Backup   (Fixed 188.114.99.200:2408)"
            Write-Host "  6) SIN-MASQUE   (Cloudflare Default MASQUE Auto)"
            $pChoice = Read-Host "Choose profile [1-6]"
            $prof = switch ($pChoice.Trim()) {
                "1" { "BKK-WAN1" }
                "2" { "BKK-WAN2" }
                "3" { "BKK-WAN3" }
                "4" { "BKK-Primary" }
                "5" { "BKK-Backup" }
                "6" { "SIN-MASQUE" }
                default { $null }
            }
            if ($prof) { & (Join-Path $scriptsDir "switch-route.ps1") -Profile $prof }
            else { Write-Warning "Invalid profile choice." }
            Pause-Return
        }
        "4" {
            Write-Host ""
            & (Join-Path $scriptsDir "map-bkk-to-wans.ps1")
            Pause-Return
        }
        "5" {
            Write-Host ""
            Write-Host "Examples: 'android,ipad' or 'android' or 'ipad,iphone'" -ForegroundColor DarkGray
            $devInput = Read-Host "Enter device names separated by comma (Enter = android,ipad)"
            if ([string]::IsNullOrWhiteSpace($devInput)) {
                & (Join-Path $scriptsDir "generate-mobile-wireguard.ps1")
            } else {
                $devList = $devInput -split "," | ForEach-Object { $_.Trim() } | Where-Object { $_ }
                & (Join-Path $scriptsDir "generate-mobile-wireguard.ps1") -Devices $devList
            }
            $outFolder = Join-Path $repoRoot "results\mobile-profiles"
            if (Test-Path $outFolder) {
                $openExp = Read-Host "Open output folder with QR codes now? (Y/n)"
                if ($openExp -ne "n" -and $openExp -ne "N") { Start-Process explorer.exe $outFolder }
            }
            Pause-Return
        }
        "6" {
            Write-Host ""
            $secInput = Read-Host "Benchmark seconds per route (press Enter for default 90s)"
            if ($secInput -match "^\d+$" -and [int]$secInput -ge 30) {
                & (Join-Path $scriptsDir "auto-tune-best-route.ps1") -BenchmarkSec ([int]$secInput)
            } else {
                & (Join-Path $scriptsDir "auto-tune-best-route.ps1")
            }
            Pause-Return
        }
        "7" {
            Write-Host ""
            $disc = Read-Host "Temporarily disconnect WARP during STUN test and reconnect after? (Y/n)"
            $wasConn = $false
            if (($disc -ne "n" -and $disc -ne "N") -and (Test-Path $warpExe)) {
                $stNow = (& $warpExe status 2>$null) -join " "
                if ($stNow -match "Connected") { $wasConn = $true; & $warpExe disconnect | Out-Null; Start-Sleep -Seconds 3 }
            }
            & (Join-Path $scriptsDir "check-nat-multiwan.ps1")
            if ($wasConn) {
                Write-Host "Reconnecting WARP..." -ForegroundColor Cyan
                & $warpExe connect | Out-Null; Start-Sleep -Seconds 6; & $warpExe status
            }
            Pause-Return
        }
        "8" {
            Write-Host ""
            & (Join-Path $scriptsDir "benchmark-routes.ps1")
            Pause-Return
        }
        "9" {
            Write-Host ""
            & (Join-Path $scriptsDir "benchmark-gaming-udp.ps1")
            Pause-Return
        }
        "10" {
            Write-Host ""
            if (Test-Path $warpExe) {
                & $warpExe status
                & $warpExe tunnel stats | Select-String "Endpoints:|Estimated latency:|Estimated loss:"
                & $warpExe settings | Select-String "WARP tunnel protocol|Override WARP endpoint|Resolve via"
            }
            Write-Host "--- Cloudflare Trace ---" -ForegroundColor Cyan
            curl.exe -s --max-time 6 https://1.1.1.1/cdn-cgi/trace | Select-String "ip=|loc=|colo=|warp="
            Write-Host "--- Ping 1.1.1.1 ---" -ForegroundColor Cyan
            ping -n 4 1.1.1.1 | Select-String "Reply|Lost|Average"
            Pause-Return
        }
        "11" {
            Write-Host ""
            Write-Host "  1) Mobile & macOS Guide (docs/MOBILE_AND_MACOS_GUIDE.md)"
            Write-Host "  2) Full Network Audit Report (docs/NETWORK_AUDIT_REPORT.md)"
            $dChoice = Read-Host "Open which doc? [1-2]"
            if ($dChoice -eq "1") { Start-Process (Join-Path $repoRoot "docs\MOBILE_AND_MACOS_GUIDE.md") }
            elseif ($dChoice -eq "2") { Start-Process (Join-Path $repoRoot "docs\NETWORK_AUDIT_REPORT.md") }
            Pause-Return
        }
        "0" {
            Write-Host "Bye!" -ForegroundColor Cyan
            break
        }
        default {
            Write-Warning "Invalid option. Please enter 0-11."
            Start-Sleep -Seconds 1
        }
    }
}
