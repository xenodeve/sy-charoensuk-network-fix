<#
.SYNOPSIS
    Valorant / Real-Time UDP Gaming Benchmark for Cloudflare WARP Routes
.DESCRIPTION
    Simulates real gaming & Discord Voice UDP traffic:
      - 10Hz (every 100ms, 1,200 packets/route) real UDP STUN round-trips (stun.l.google.com:19302)
      - 2Hz (every 500ms, 240 probes/route) TCP SYN-ACK to AWS Singapore (dynamodb.ap-southeast-1.amazonaws.com:443)
      - Captures P50/P95/P99/Max/Jitter, Spike counts (>80ms, >120ms), Max consecutive UDP drops,
        WARP NetworkDegraded events, auto-applies the winner, and saves CSVs to ./results/.
#>

param(
    [int]$DurationSec = 120
)

$ErrorActionPreference = "Continue"
$w = "C:\Program Files\Cloudflare\Cloudflare WARP\warp-cli.exe"
$logPath = "C:\ProgramData\Cloudflare\cfwarp_service_log.txt"
$repoRoot = Split-Path -Parent $PSScriptRoot
$resultsDir = Join-Path $repoRoot "results"
New-Item -ItemType Directory -Force -Path $resultsDir | Out-Null

$tsStamp = (Get-Date).ToString("yyyyMMdd_HHmmss")
$rawCsvPath = Join-Path $resultsDir "warp_gaming_udp_raw_$tsStamp.csv"
$summaryCsvPath = Join-Path $resultsDir "warp_gaming_udp_summary_$tsStamp.csv"

$routes = @(
    @{ Name = "MASQUE_AUTO";            Proto = "MASQUE";    Endpoint = "AUTO" },
    @{ Name = "WG_188.114.99.200_2408"; Proto = "WireGuard"; Endpoint = "188.114.99.200:2408" },
    @{ Name = "WG_188.114.98.1_500";    Proto = "WireGuard"; Endpoint = "188.114.98.1:500" }
)

function Connect-WarpRoute {
    param([string]$Proto, [string]$Endpoint)
    & $w disconnect | Out-Null
    Start-Sleep -Seconds 1
    & $w tunnel protocol set $Proto | Out-Null
    Start-Sleep -Seconds 2
    if ($Endpoint -eq "AUTO") { & $w tunnel endpoint reset | Out-Null } else { & $w tunnel endpoint set $Endpoint | Out-Null }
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

function Send-StunUdpProbe {
    param([System.Net.Sockets.UdpClient]$Client, [System.Net.IPEndPoint]$RemoteEP, [byte[]]$ReqBuf)
    $rng = Get-Random -Minimum 0 -Maximum 2147483647
    $b = [BitConverter]::GetBytes($rng)
    [Array]::Copy($b, 0, $ReqBuf, 16, 4)
    $sw = [System.Diagnostics.Stopwatch]::StartNew()
    try {
        [void]$Client.Send($ReqBuf, $ReqBuf.Length, $RemoteEP)
        $anyEP = New-Object System.Net.IPEndPoint([System.Net.IPAddress]::Any, 0)
        $resp = $Client.Receive([ref]$anyEP)
        $sw.Stop()
        if ($resp.Length -ge 20) { return [math]::Round($sw.Elapsed.TotalMilliseconds, 1) }
    } catch { $sw.Stop() }
    return -1.0
}

function Send-TcpSynProbe {
    param([string]$TargetIP, [int]$Port)
    $tcp = New-Object System.Net.Sockets.TcpClient
    $sw = [System.Diagnostics.Stopwatch]::StartNew()
    try {
        $ar = $tcp.BeginConnect($TargetIP, $Port, $null, $null)
        $ok = $ar.AsyncWaitHandle.WaitOne(800, $false)
        $sw.Stop()
        if ($ok -and $tcp.Connected) { $tcp.EndConnect($ar); $tcp.Close(); return [math]::Round($sw.Elapsed.TotalMilliseconds, 1) }
    } catch { $sw.Stop() }
    try { $tcp.Close() } catch {}
    return -1.0
}

function Parse-ServiceLogDegraded {
    param([datetime]$StartUtc, [datetime]$EndUtc)
    $events = 0; $maxLoss = 0.0
    if (-not (Test-Path $logPath)) { return [PSCustomObject]@{ Events = 0; MaxLossPct = 0.0 } }
    $lines = Get-Content $logPath -Tail 10000 -ErrorAction SilentlyContinue
    foreach ($line in $lines) {
        if ($line -match "Network degraded detected.*loss_percent:\s*([0-9\.]+)") {
            $lossVal = [double]$Matches[1]
            if ($line -match "^(\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}\.\d+Z)") {
                try {
                    $dt = [datetime]::Parse($Matches[1], [System.Globalization.CultureInfo]::InvariantCulture, [System.Globalization.DateTimeStyles]::AdjustToUniversal)
                    if ($dt -ge $StartUtc -and $dt -le $EndUtc) {
                        $events++; if ($lossVal -gt $maxLoss) { $maxLoss = $lossVal }
                    }
                } catch {}
            }
        }
    }
    return [PSCustomObject]@{ Events = $events; MaxLossPct = [math]::Round($maxLoss, 2) }
}

$allRaw = [System.Collections.ArrayList]::new()
$summaries = [System.Collections.ArrayList]::new()
$totalTicks = $DurationSec * 10

Write-Output "=== VALORANT / GAMING UDP BENCHMARK STARTED (3 routes x ${DurationSec}s @ 10Hz UDP + 2Hz SG TCP) ==="

foreach ($r in $routes) {
    Write-Output ""
    Write-Output ">>> [$((Get-Date).ToString('HH:mm:ss'))] Switching to $($r.Name) ($($r.Proto) | $($r.Endpoint))..."
    if (-not (Connect-WarpRoute -Proto $r.Proto -Endpoint $r.Endpoint)) { Write-Output "    FAILED — skipping."; continue }

    $traceText = (curl.exe -s --max-time 6 https://1.1.1.1/cdn-cgi/trace) -join "`n"
    $colo = if ($traceText -match "colo=(\w+)") { $Matches[1] } else { "unknown" }

    $stunIP = ([System.Net.Dns]::GetHostAddresses("stun.l.google.com") | Where-Object { $_.AddressFamily -eq "InterNetwork" } | Select-Object -First 1).IPAddressToString
    $sgIP = ([System.Net.Dns]::GetHostAddresses("dynamodb.ap-southeast-1.amazonaws.com") | Where-Object { $_.AddressFamily -eq "InterNetwork" } | Select-Object -First 1).IPAddressToString

    $udpClient = New-Object System.Net.Sockets.UdpClient
    $udpClient.Client.ReceiveTimeout = 600
    $stunEP = New-Object System.Net.IPEndPoint([System.Net.IPAddress]::Parse($stunIP), 19302)
    $reqBuf = [byte[]](0x00,0x01, 0x00,0x00, 0x21,0x12,0xA4,0x42, 0x11,0x22,0x33,0x44, 0x55,0x66,0x77,0x88, 0x00,0x00,0x00,0x01)

    $winStartUtc = (Get-Date).ToUniversalTime()
    $udpRtts = [System.Collections.ArrayList]::new()
    $sgRtts = [System.Collections.ArrayList]::new()
    $udpSent = 0; $udpLost = 0; $curConsecLoss = 0; $maxConsecLoss = 0
    $sgSent = 0; $sgLost = 0; $spikes80 = 0; $spikes120 = 0; $sgSpikes100 = 0
    $unstableCount = 0; $maxEstLoss = 0.0; $curHealth = "healthy"; $curEstLoss = "0"

    for ($tick = 1; $tick -le $totalTicks; $tick++) {
        $swTick = [System.Diagnostics.Stopwatch]::StartNew()
        $tsNow = (Get-Date).ToString("HH:mm:ss.fff")

        $udpSent++
        $uRtt = Send-StunUdpProbe -Client $udpClient -RemoteEP $stunEP -ReqBuf $reqBuf
        if ($uRtt -ge 0) {
            [void]$udpRtts.Add($uRtt); $curConsecLoss = 0
            if ($uRtt -ge 80) { $spikes80++ }
            if ($uRtt -ge 120) { $spikes120++ }
        } else {
            $udpLost++; $curConsecLoss++
            if ($curConsecLoss -gt $maxConsecLoss) { $maxConsecLoss = $curConsecLoss }
        }

        $tRtt = -1.0
        if ($tick % 5 -eq 0) {
            $sgSent++
            $tRtt = Send-TcpSynProbe -TargetIP $sgIP -Port 443
            if ($tRtt -ge 0) { [void]$sgRtts.Add($tRtt); if ($tRtt -ge 100) { $sgSpikes100++ } } else { $sgLost++ }
        }

        if ($tick % 100 -eq 0) {
            $stNow = (& $w status) -join " | "
            $curHealth = if ($stNow -match "Network:\s*(\w+)") { $Matches[1] } else { "unknown" }
            if ($curHealth -ne "healthy") { $unstableCount++ }
            $tsOut = (& $w tunnel stats) -join "`n"
            if ($tsOut -match "Estimated loss:\s*([0-9\.]+)%") {
                $curEstLoss = $Matches[1]
                if ([double]$Matches[1] -gt $maxEstLoss) { $maxEstLoss = [double]$Matches[1] }
            }
        }

        [void]$allRaw.Add([PSCustomObject]@{
            Time = $tsNow; Route = $r.Name; Colo = $colo; Tick = $tick
            UdpStunMs = $uRtt; SgTcpMs = $tRtt; Health = $curHealth; EstLossPct = $curEstLoss
        })

        $swTick.Stop()
        $sleepMs = [math]::Max(0, 100 - $swTick.ElapsedMilliseconds)
        if ($sleepMs -gt 0) { Start-Sleep -Milliseconds $sleepMs }
    }

    $udpClient.Close()
    $winEndUtc = (Get-Date).ToUniversalTime()
    $deg = Parse-ServiceLogDegraded -StartUtc $winStartUtc -EndUtc $winEndUtc

    $udpLossPct = [math]::Round(($udpLost / $udpSent) * 100, 2)
    $uSorted = @($udpRtts | Sort-Object)
    $uAvg = if ($uSorted.Count -gt 0) { [math]::Round(($uSorted | Measure-Object -Average).Average, 1) } else { 999 }
    $uP95 = if ($uSorted.Count -gt 0) { $uSorted[[math]::Floor(($uSorted.Count - 1) * 0.95)] } else { 999 }
    $uP99 = if ($uSorted.Count -gt 0) { $uSorted[[math]::Floor(($uSorted.Count - 1) * 0.99)] } else { 999 }
    $uMax = if ($uSorted.Count -gt 0) { $uSorted[-1] } else { 999 }
    $uJitter = 0.0
    if ($udpRtts.Count -gt 1) {
        $diffs = @(); for ($i = 1; $i -lt $udpRtts.Count; $i++) { $diffs += [math]::Abs($udpRtts[$i] - $udpRtts[$i-1]) }
        $uJitter = [math]::Round(($diffs | Measure-Object -Average).Average, 2)
    }

    $sgLossPct = [math]::Round(($sgLost / $sgSent) * 100, 2)
    $sSorted = @($sgRtts | Sort-Object)
    $sAvg = if ($sSorted.Count -gt 0) { [math]::Round(($sSorted | Measure-Object -Average).Average, 1) } else { 999 }
    $sP99 = if ($sSorted.Count -gt 0) { $sSorted[[math]::Floor(($sSorted.Count - 1) * 0.99)] } else { 999 }
    $sMax = if ($sSorted.Count -gt 0) { $sSorted[-1] } else { 999 }

    [void]$summaries.Add([PSCustomObject]@{
        Route = $r.Name; Proto = $r.Proto; TargetEndpoint = $r.Endpoint; Colo = $colo
        DegradedEvents = $deg.Events; UnstableSamples = $unstableCount; MaxEstLossPct = [math]::Round($maxEstLoss, 2)
        UdpLossPct = $udpLossPct; MaxConsecUdpLoss = $maxConsecLoss; UdpSpikes_gt80ms = $spikes80; UdpSpikes_gt120ms = $spikes120
        UdpAvgMs = $uAvg; UdpP95Ms = $uP95; UdpP99Ms = $uP99; UdpMaxMs = $uMax; UdpJitterMs = $uJitter
        SgTcpAvgMs = $sAvg; SgTcpP99Ms = $sP99; SgTcpMaxMs = $sMax; SgSpikes_gt100ms = $sgSpikes100; SgTcpLossPct = $sgLossPct
    })
    $allRaw | Export-Csv -Path $rawCsvPath -NoTypeInformation
}

$ranked = $summaries | Sort-Object `
    @{ Expression = { $_.DegradedEvents }; Ascending = $true }, `
    @{ Expression = { $_.UnstableSamples }; Ascending = $true }, `
    @{ Expression = { $_.UdpSpikes_gt120ms + $_.SgSpikes_gt100ms }; Ascending = $true }, `
    @{ Expression = { $_.UdpLossPct }; Ascending = $true }, `
    @{ Expression = { $_.SgTcpP99Ms }; Ascending = $true }, `
    @{ Expression = { $_.UdpP99Ms }; Ascending = $true }

$ranked | Export-Csv -Path $summaryCsvPath -NoTypeInformation
$ranked | Select-Object Route, Colo, DegradedEvents, UnstableSamples, UdpLossPct, UdpSpikes_gt80ms, UdpSpikes_gt120ms, UdpAvgMs, UdpP99Ms, UdpMaxMs | Format-Table -AutoSize

$winner = $ranked | Select-Object -First 1
if ($null -ne $winner) {
    Write-Output "=== APPLYING GAMING WINNER: $($winner.Route) ($($winner.Proto) | $($winner.TargetEndpoint)) ==="
    if (-not (Connect-WarpRoute -Proto $winner.Proto -Endpoint $winner.TargetEndpoint)) {
        & $w disconnect | Out-Null; & $w tunnel endpoint reset | Out-Null; & $w tunnel protocol reset | Out-Null; & $w connect | Out-Null
    }
}
Write-Output "Saved Raw:     $rawCsvPath"
Write-Output "Saved Summary: $summaryCsvPath"
