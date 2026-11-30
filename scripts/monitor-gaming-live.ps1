<#
.SYNOPSIS
    Zero-Impact Live Gaming Monitor (Gateway + WARP 1.1.1.1 + warp-cli stats)
.DESCRIPTION
    Passively monitors your LAN gateway, WARP tunnel latency to 1.1.1.1 (every 2s),
    and warp-cli health / Estimated Loss (every 6s) using < 1 Kbps bandwidth so it does
    not affect Valorant or other FPS games. Logs second-by-second telemetry to ./results/.
    Press Ctrl+C to stop and print a full session summary.
#>

$ErrorActionPreference = "Continue"
$w = "C:\Program Files\Cloudflare\Cloudflare WARP\warp-cli.exe"
$repoRoot = Split-Path -Parent $PSScriptRoot
$resultsDir = Join-Path $repoRoot "results"
New-Item -ItemType Directory -Force -Path $resultsDir | Out-Null

$gw = (Get-NetRoute -DestinationPrefix "0.0.0.0/0" -ErrorAction SilentlyContinue | Sort-Object RouteMetric | Select-Object -First 1).NextHop
if (-not $gw) { $gw = "192.168.0.1" }

$tsStamp = (Get-Date).ToString("yyyyMMdd_HHmmss")
$csvPath = Join-Path $resultsDir "live_gaming_monitor_$tsStamp.csv"
"Timestamp,GwMs,Cf1111Ms,Health,Endpoint,EstLatMs,EstLossPct,Alert" | Set-Content -Path $csvPath -Encoding UTF8

Write-Host "=== ZERO-IMPACT LIVE GAMING MONITOR STARTED ($((Get-Date).ToString('HH:mm:ss'))) ===" -ForegroundColor Cyan
Write-Host "Gateway: $gw | Log CSV: $csvPath"
Write-Host "Press Ctrl+C to stop." -ForegroundColor DarkGray

$tick = 0
$curHealth = "healthy"; $curEp = ""; $curEstLat = ""; $curEstLoss = ""

try {
    while ($true) {
        $tick++
        $ts = (Get-Date).ToString("HH:mm:ss")
        $sw = [System.Diagnostics.Stopwatch]::StartNew()

        $p1 = New-Object System.Net.NetworkInformation.Ping
        $p2 = New-Object System.Net.NetworkInformation.Ping
        $t1 = $p1.SendPingAsync($gw, 800)
        $t2 = $p2.SendPingAsync("1.1.1.1", 800)
        [System.Threading.Tasks.Task]::WaitAll(@($t1, $t2))

        $gwMs = -1; try { if ($t1.Result.Status -eq "Success") { $gwMs = [int]$t1.Result.RoundtripTime } } catch {}
        $cfMs = -1; try { if ($t2.Result.Status -eq "Success") { $cfMs = [int]$t2.Result.RoundtripTime } } catch {}
        $p1.Dispose(); $p2.Dispose()

        if ($tick % 3 -eq 1 -and (Test-Path $w)) {
            $st = (& $w status 2>$null) -join " | "
            $curHealth = if ($st -match "Network:\s*(\w+)") { $Matches[1] } else { "unknown" }
            $tsOut = (& $w tunnel stats 2>$null) -join "`n"
            if ($tsOut -match "Endpoints:\s*([^,\r\n]+)") { $curEp = $Matches[1].Trim() }
            if ($tsOut -match "Estimated latency:\s*(\d+)ms") { $curEstLat = $Matches[1] }
            if ($tsOut -match "Estimated loss:\s*([0-9\.]+)%") { $curEstLoss = $Matches[1] }
        }

        $alerts = @()
        if ($gwMs -lt 0) { $alerts += "GW_DROP" } elseif ($gwMs -ge 20) { $alerts += "GW_SPIKE(${gwMs}ms)" }
        if ($cfMs -lt 0) { $alerts += "WARP_DROP" } elseif ($cfMs -ge 40) { $alerts += "WARP_SPIKE(${cfMs}ms)" }
        if ($curHealth -ne "healthy") { $alerts += "UNSTABLE" }
        $alertStr = $alerts -join ";"

        "$ts,$gwMs,$cfMs,$curHealth,$curEp,$curEstLat,$curEstLoss,$alertStr" | Add-Content -Path $csvPath -Encoding UTF8

        if ($alertStr -match "DROP|SPIKE" -or $tick % 15 -eq 1) {
            $color = if ($alertStr) { "Yellow" } else { "Gray" }
            Write-Host ("[{0}] GW={1}ms | 1.1.1.1={2}ms | {3} ({4}) EstLat={5}ms EstLoss={6}% {7}" -f $ts, $gwMs, $cfMs, $curHealth, $curEp, $curEstLat, $curEstLoss, $alertStr) -ForegroundColor $color
        }

        $sw.Stop()
        $sl = [math]::Max(0, 2000 - $sw.ElapsedMilliseconds)
        if ($sl -gt 0) { Start-Sleep -Milliseconds $sl }
    }
} finally {
    Write-Host ""
    Write-Host "Monitor stopped. Full log saved to: $csvPath" -ForegroundColor Green
}
