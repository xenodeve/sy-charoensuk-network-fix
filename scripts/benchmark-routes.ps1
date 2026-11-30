<#
.SYNOPSIS
    Autonomous Cloudflare WARP Multi-Minute Route Benchmark & Auto-Apply Script
.DESCRIPTION
    Tests top BKK + SIN (MASQUE & WireGuard) routes over sustained windows (default 180s each),
    cross-checks cfwarp_service_log.txt for NetworkDegraded events, ranks them by stability & latency,
    applies the winner, and exports raw + summary CSVs to ./results/.
#>

param(
    [int]$DurationSec = 180
)

$ErrorActionPreference = "Continue"
$w = "C:\Program Files\Cloudflare\Cloudflare WARP\warp-cli.exe"
$logPath = "C:\ProgramData\Cloudflare\cfwarp_service_log.txt"
$repoRoot = Split-Path -Parent $PSScriptRoot
$resultsDir = Join-Path $repoRoot "results"
New-Item -ItemType Directory -Force -Path $resultsDir | Out-Null

$tsStamp = (Get-Date).ToString("yyyyMMdd_HHmmss")
$rawCsvPath = Join-Path $resultsDir "warp_route_benchmark_$tsStamp.csv"
$summaryCsvPath = Join-Path $resultsDir "warp_route_summary_$tsStamp.csv"

$routes = @(
    @{ Name = "MASQUE_AUTO";            Proto = "MASQUE";    Endpoint = "AUTO" },
    @{ Name = "WG_AUTO";                Proto = "WireGuard"; Endpoint = "AUTO" },
    @{ Name = "WG_188.114.96.1_3476";   Proto = "WireGuard"; Endpoint = "188.114.96.1:3476" },
    @{ Name = "WG_188.114.97.10_500";   Proto = "WireGuard"; Endpoint = "188.114.97.10:500" },
    @{ Name = "WG_188.114.98.1_500";    Proto = "WireGuard"; Endpoint = "188.114.98.1:500" },
    @{ Name = "WG_188.114.99.200_2408"; Proto = "WireGuard"; Endpoint = "188.114.99.200:2408" }
)

function Connect-WarpRoute {
    param([string]$Proto, [string]$Endpoint)
    & $w disconnect | Out-Null
    Start-Sleep -Seconds 1
    & $w tunnel protocol set $Proto | Out-Null
    Start-Sleep -Seconds 2
    if ($Endpoint -eq "AUTO") {
        & $w tunnel endpoint reset | Out-Null
    } else {
        & $w tunnel endpoint set $Endpoint | Out-Null
    }
    Start-Sleep -Seconds 1
    & $w connect | Out-Null
    Start-Sleep -Seconds 8
    $st = (& $w status) -join " | "
    if ($st -notmatch "Status update: Connected") {
        & $w connect | Out-Null
        Start-Sleep -Seconds 8
        $st = (& $w status) -join " | "
    }
    return ($st -match "Status update: Connected")
}

function Parse-ServiceLogDegraded {
    param([datetime]$StartUtc, [datetime]$EndUtc)
    $events = 0; $maxLoss = 0.0
    if (-not (Test-Path $logPath)) { return [PSCustomObject]@{ Events = 0; MaxLossPct = 0.0 } }
    $lines = Get-Content $logPath -Tail 15000 -ErrorAction SilentlyContinue
    foreach ($line in $lines) {
        if ($line -match "Network degraded detected.*loss_percent:\s*([0-9\.]+)") {
            $lossVal = [double]$Matches[1]
            if ($line -match "^(\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}\.\d+Z)") {
                try {
                    $dt = [datetime]::Parse($Matches[1], [System.Globalization.CultureInfo]::InvariantCulture, [System.Globalization.DateTimeStyles]::AdjustToUniversal)
                    if ($dt -ge $StartUtc -and $dt -le $EndUtc) {
                        $events++
                        if ($lossVal -gt $maxLoss) { $maxLoss = $lossVal }
                    }
                } catch {}
            }
        }
    }
    return [PSCustomObject]@{ Events = $events; MaxLossPct = [math]::Round($maxLoss, 2) }
}

$allRawRows = [System.Collections.ArrayList]::new()
$routeSummaries = [System.Collections.ArrayList]::new()

Write-Output "=== WARP MULTI-MINUTE BENCHMARK STARTED ($($routes.Count) routes x ${DurationSec}s) ==="
Write-Output "Raw CSV: $rawCsvPath"

foreach ($r in $routes) {
    Write-Output ""
    Write-Output ">>> [$((Get-Date).ToString('HH:mm:ss'))] Switching to $($r.Name) ($($r.Proto) | $($r.Endpoint))..."
    if (-not (Connect-WarpRoute -Proto $r.Proto -Endpoint $r.Endpoint)) {
        Write-Output "    FAILED to connect $($r.Name) — skipping."
        continue
    }

    $traceText = (curl.exe -s --max-time 6 https://1.1.1.1/cdn-cgi/trace) -join "`n"
    $warpOn = if ($traceText -match "warp=(\w+)") { $Matches[1] } else { "unknown" }
    $colo = if ($traceText -match "colo=(\w+)") { $Matches[1] } else { "unknown" }
    $statsInit = (& $w tunnel stats) -join "`n"
    $actualEp = if ($statsInit -match "Endpoints:\s*([^\r\n]+)") { $Matches[1].Trim() } else { "" }

    Write-Output "    Connected! warp=$warpOn colo=$colo actual=$actualEp — sampling for ${DurationSec}s..."

    $winStartUtc = (Get-Date).ToUniversalTime()
    $rtts1111 = [System.Collections.ArrayList]::new()
    $rtts8888 = [System.Collections.ArrayList]::new()
    $sent1111 = 0; $recv1111 = 0
    $sent8888 = 0; $recv8888 = 0
    $unstableCount = 0
    $estLatList = [System.Collections.ArrayList]::new()
    $estLossList = [System.Collections.ArrayList]::new()
    $curHealth = "healthy"; $curEstLat = ""; $curEstLoss = ""; $curHandshake = ""

    for ($sec = 1; $sec -le $DurationSec; $sec++) {
        $sw = [System.Diagnostics.Stopwatch]::StartNew()
        $tsNow = (Get-Date).ToString("yyyy-MM-dd HH:mm:ss")

        $p1 = New-Object System.Net.NetworkInformation.Ping
        $p2 = New-Object System.Net.NetworkInformation.Ping
        $t1 = $p1.SendPingAsync("1.1.1.1", 900)
        $t2 = $p2.SendPingAsync("8.8.8.8", 900)
        [System.Threading.Tasks.Task]::WaitAll(@($t1, $t2))

        $sent1111++; $rtt1 = -1
        try { if ($t1.Result.Status -eq "Success") { $recv1111++; $rtt1 = [int]$t1.Result.RoundtripTime; [void]$rtts1111.Add($rtt1) } } catch {}
        $sent8888++; $rtt2 = -1
        try { if ($t2.Result.Status -eq "Success") { $recv8888++; $rtt2 = [int]$t2.Result.RoundtripTime; [void]$rtts8888.Add($rtt2) } } catch {}
        $p1.Dispose(); $p2.Dispose()

        if ($sec % 10 -eq 0) {
            $null = curl.exe -s -o NUL --max-time 4 https://1.1.1.1/cdn-cgi/trace
            $stNow = (& $w status) -join " | "
            $curHealth = if ($stNow -match "Network:\s*(\w+)") { $Matches[1] } else { "unknown" }
            if ($curHealth -ne "healthy") { $unstableCount++ }

            $tsOut = (& $w tunnel stats) -join "`n"
            if ($tsOut -match "Estimated latency:\s*(\d+)ms") { $curEstLat = $Matches[1]; [void]$estLatList.Add([int]$Matches[1]) }
            if ($tsOut -match "Estimated loss:\s*([0-9\.]+)%") { $curEstLoss = $Matches[1]; [void]$estLossList.Add([double]$Matches[1]) }
            if ($tsOut -match "Time since last handshake:\s*([^\r\n]+)") { $curHandshake = $Matches[1].Trim() }
        }

        [void]$allRawRows.Add([PSCustomObject]@{
            Timestamp = $tsNow; Route = $r.Name; Proto = $r.Proto; TargetEndpoint = $r.Endpoint
            ActualEndpoint = $actualEp; Colo = $colo; Sec = $sec; Ping1111Ms = $rtt1; Ping8888Ms = $rtt2
            Health = $curHealth; EstLatMs = $curEstLat; EstLossPct = $curEstLoss; LastHandshake = $curHandshake
        })

        $sw.Stop()
        $sleepMs = [math]::Max(0, 1000 - $sw.ElapsedMilliseconds)
        if ($sleepMs -gt 0) { Start-Sleep -Milliseconds $sleepMs }
    }

    $winEndUtc = (Get-Date).ToUniversalTime()
    $deg = Parse-ServiceLogDegraded -StartUtc $winStartUtc -EndUtc $winEndUtc

    $loss1111 = [math]::Round((($sent1111 - $recv1111) / $sent1111) * 100, 2)
    $sorted1 = @($rtts1111 | Sort-Object)
    $avg1 = if ($sorted1.Count -gt 0) { [math]::Round(($sorted1 | Measure-Object -Average).Average, 1) } else { 999 }
    $p95_1 = if ($sorted1.Count -gt 0) { $sorted1[[math]::Floor(($sorted1.Count - 1) * 0.95)] } else { 999 }
    $max1 = if ($sorted1.Count -gt 0) { $sorted1[-1] } else { 999 }
    $jitter1 = 0.0
    if ($rtts1111.Count -gt 1) {
        $diffs = @(); for ($i = 1; $i -lt $rtts1111.Count; $i++) { $diffs += [math]::Abs($rtts1111[$i] - $rtts1111[$i-1]) }
        $jitter1 = [math]::Round(($diffs | Measure-Object -Average).Average, 2)
    }

    $loss8888 = [math]::Round((($sent8888 - $recv8888) / $sent8888) * 100, 2)
    $sorted2 = @($rtts8888 | Sort-Object)
    $avg2 = if ($sorted2.Count -gt 0) { [math]::Round(($sorted2 | Measure-Object -Average).Average, 1) } else { 999 }
    $p95_2 = if ($sorted2.Count -gt 0) { $sorted2[[math]::Floor(($sorted2.Count - 1) * 0.95)] } else { 999 }
    $avgEstLat = if ($estLatList.Count -gt 0) { [math]::Round(($estLatList | Measure-Object -Average).Average, 1) } else { -1 }
    $maxEstLoss = if ($estLossList.Count -gt 0) { [math]::Round(($estLossList | Measure-Object -Maximum).Maximum, 2) } else { 0.0 }

    [void]$routeSummaries.Add([PSCustomObject]@{
        Route = $r.Name; Proto = $r.Proto; TargetEndpoint = $r.Endpoint; ActualEndpoint = $actualEp
        Colo = $colo; WarpOn = $warpOn; DegradedEvents = $deg.Events; LogMaxLossPct = $deg.MaxLossPct
        UnstableSamples = $unstableCount; Ping1111LossPct = $loss1111; Ping8888LossPct = $loss8888
        MaxEstLossPct = $maxEstLoss; Ping1111AvgMs = $avg1; Ping1111P95Ms = $p95_1; Ping1111MaxMs = $max1
        Ping1111JitterMs = $jitter1; Ping8888AvgMs = $avg2; Ping8888P95Ms = $p95_2; AvgEstLatMs = $avgEstLat
    })

    $allRawRows | Export-Csv -Path $rawCsvPath -NoTypeInformation
}

$ranked = $routeSummaries | Where-Object { $_.WarpOn -eq "on" } | Sort-Object `
    @{ Expression = { $_.DegradedEvents }; Ascending = $true }, `
    @{ Expression = { $_.UnstableSamples }; Ascending = $true }, `
    @{ Expression = { [math]::Round($_.Ping1111LossPct + $_.Ping8888LossPct, 2) }; Ascending = $true }, `
    @{ Expression = { $_.MaxEstLossPct }; Ascending = $true }, `
    @{ Expression = { $_.Ping1111AvgMs }; Ascending = $true }, `
    @{ Expression = { $_.Ping1111P95Ms }; Ascending = $true }, `
    @{ Expression = { if ($_.Colo -eq "BKK") { 0 } else { 1 } }; Ascending = $true }

$ranked | Export-Csv -Path $summaryCsvPath -NoTypeInformation
$ranked | Select-Object Route, Colo, DegradedEvents, UnstableSamples, Ping1111LossPct, Ping8888LossPct, MaxEstLossPct, Ping1111AvgMs, Ping1111P95Ms | Format-Table -AutoSize

$winner = $ranked | Select-Object -First 1
if ($null -ne $winner) {
    Write-Output "=== APPLYING WINNER: $($winner.Route) ($($winner.Proto) | $($winner.TargetEndpoint)) ==="
    if (-not (Connect-WarpRoute -Proto $winner.Proto -Endpoint $winner.TargetEndpoint)) {
        Write-Warning "Winner failed to reconnect — rolling back to MASQUE AUTO..."
        & $w disconnect | Out-Null; & $w tunnel endpoint reset | Out-Null; & $w tunnel protocol reset | Out-Null; & $w connect | Out-Null
    }
}
Write-Output "Saved Raw:     $rawCsvPath"
Write-Output "Saved Summary: $summaryCsvPath"
