<#
.SYNOPSIS
    End-to-End Automatic Cloudflare WARP Route Discovery, Gaming UDP Benchmark & Auto-Tuner
.DESCRIPTION
    Works on ANY dorm or ISP network (no hardcoded IPs required!):
      1. Sweeps 60 Cloudflare WARP IPs across 5 WireGuard subnets (188.114.96-99.0/24 & 162.159.192.0/24)
         to discover the fastest local low-latency endpoints for YOUR ISP.
      2. Screens handshake viability across MASQUE AUTO + top discovered WireGuard endpoints (ports 500, 2408).
      3. Benchmarks the top surviving routes (MASQUE AUTO control + top 3 WireGuard candidates) using
         real-time 10Hz UDP STUN probes (simulating Valorant / Discord Voice) + cfwarp_service_log.txt NetworkDegraded tracking.
      4. Ranks strictly by stability (0 Degraded, 0 Unstable, 0 Spikes >120ms, 0% UDP Loss) then lowest P99/Avg latency.
      5. Automatically applies the winning route (or rolls back to MASQUE AUTO on failure), verifies Connected / healthy / warp=on, and saves CSV reports to ./results/.
.EXAMPLE
    .\scripts\auto-tune-best-route.ps1
    .\scripts\auto-tune-best-route.ps1 -BenchmarkSec 120
#>

param(
    [int]$BenchmarkSec = 90,
    [int]$TopWireGuardCount = 3
)

$ErrorActionPreference = "Continue"
$w = "C:\Program Files\Cloudflare\Cloudflare WARP\warp-cli.exe"
$logPath = "C:\ProgramData\Cloudflare\cfwarp_service_log.txt"
$repoRoot = Split-Path -Parent $PSScriptRoot
$resultsDir = Join-Path $repoRoot "results"
New-Item -ItemType Directory -Force -Path $resultsDir | Out-Null

$tsStamp = (Get-Date).ToString("yyyyMMdd_HHmmss")
$rawCsvPath = Join-Path $resultsDir "autotune_udp_raw_$tsStamp.csv"
$summaryCsvPath = Join-Path $resultsDir "autotune_summary_$tsStamp.csv"

if (-not (Test-Path $w)) {
    Write-Error "warp-cli.exe not found at $w. Please run .\scripts\install-and-apply-warp.ps1 first."
    exit 1
}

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

# ==============================================================================
# STEP 1: DISCOVER LOWEST-LATENCY CLOUDFLARE IPS ON THIS NETWORK
# ==============================================================================
Write-Host "=== [STEP 1/4] Discovering lowest-latency Cloudflare WARP IPs (60 IPs across 5 WG subnets) ===" -ForegroundColor Cyan
& $w disconnect | Out-Null
Start-Sleep -Seconds 3

$subnets = @("188.114.96", "188.114.97", "188.114.98", "188.114.99", "162.159.192")
$octets = @(1,2,4,8,10,12,15,50,100,150,200,250)
$allIps = @(foreach ($s in $subnets) { foreach ($o in $octets) { "$s.$o" } })

$ipStats = @{}
foreach ($ip in $allIps) { $ipStats[$ip] = [PSCustomObject]@{ IP = $ip; Sent = 0; Recv = 0; Rtts = [System.Collections.ArrayList]::new() } }

for ($round = 1; $round -le 3; $round++) {
    $tasks = foreach ($ip in $allIps) {
        $p = New-Object System.Net.NetworkInformation.Ping
        [PSCustomObject]@{ IP = $ip; Ping = $p; Task = $p.SendPingAsync($ip, 800) }
    }
    [System.Threading.Tasks.Task]::WaitAll(($tasks | ForEach-Object { $_.Task }))
    foreach ($item in $tasks) {
        $st = $ipStats[$item.IP]; $st.Sent++
        try { if ($item.Task.Result.Status -eq "Success") { $st.Recv++; [void]$st.Rtts.Add([int]$item.Task.Result.RoundtripTime) } } catch {}
        $item.Ping.Dispose()
    }
    Start-Sleep -Milliseconds 250
}

$bestPerSubnet = foreach ($ip in $allIps) {
    $st = $ipStats[$ip]
    if ($st.Recv -eq 3) {
        $avg = [math]::Round(($st.Rtts | Measure-Object -Average).Average, 1)
        [PSCustomObject]@{ IP = $ip; Subnet = ($ip -replace '\.\d+$', '.0/24'); AvgMs = $avg }
    }
}
$topLocalIps = $bestPerSubnet | Where-Object { $_.IP -like "188.114.*" -or $_.IP -like "162.159.192.*" } |
    Group-Object Subnet | ForEach-Object { $_.Group | Sort-Object AvgMs | Select-Object -First 1 } |
    Sort-Object AvgMs | Select-Object -First 4

Write-Host "Top discovered IPs per subnet:" -ForegroundColor Green
$topLocalIps | Format-Table -AutoSize

# ==============================================================================
# STEP 2: FAST HANDSHAKE & PORT SCREENING
# ==============================================================================
Write-Host "=== [STEP 2/4] Screening WireGuard ports (500, 2408) on top discovered IPs ===" -ForegroundColor Cyan
$screenTargets = @()
foreach ($row in $topLocalIps) {
    $screenTargets += @{ Name = "WG_$($row.IP)_500";  Proto = "WireGuard"; Endpoint = "$($row.IP):500" }
    $screenTargets += @{ Name = "WG_$($row.IP)_2408"; Proto = "WireGuard"; Endpoint = "$($row.IP):2408" }
}

$viableWg = [System.Collections.ArrayList]::new()
foreach ($t in $screenTargets) {
    Write-Host "  Testing $($t.Endpoint)..." -NoNewline
    if (Connect-WarpRoute -Proto $t.Proto -Endpoint $t.Endpoint) {
        $rtts = @()
        for ($i = 0; $i -lt 5; $i++) {
            $p = New-Object System.Net.NetworkInformation.Ping
            try { $res = $p.Send("1.1.1.1", 1000); if ($res.Status -eq "Success") { $rtts += [int]$res.RoundtripTime } } catch {}
            $p.Dispose(); Start-Sleep -Milliseconds 120
        }
        $trace = (curl.exe -s --max-time 5 https://1.1.1.1/cdn-cgi/trace) -join "`n"
        $warpOn = if ($trace -match "warp=(\w+)") { $Matches[1] } else { "off" }
        $colo = if ($trace -match "colo=(\w+)") { $Matches[1] } else { "?" }
        $avg = if ($rtts.Count -gt 0) { [math]::Round(($rtts | Measure-Object -Average).Average, 1) } else { 999 }
        if ($warpOn -eq "on" -and $avg -lt 999) {
            Write-Host " OK (colo=$colo, 1.1.1.1=${avg}ms)" -ForegroundColor Green
            [void]$viableWg.Add([PSCustomObject]@{ Name = $t.Name; Proto = $t.Proto; Endpoint = $t.Endpoint; PingMs = $avg; Colo = $colo })
        } else {
            Write-Host " connected but trace failed" -ForegroundColor Yellow
        }
    } else {
        Write-Host " failed handshake" -ForegroundColor DarkGray
    }
}

# Build final benchmark list: MASQUE AUTO control + top N unique-port/IP WireGuard candidates
$selectedWg = $viableWg | Sort-Object PingMs | Select-Object -First $TopWireGuardCount
$benchRoutes = @( @{ Name = "MASQUE_AUTO"; Proto = "MASQUE"; Endpoint = "AUTO" } )
foreach ($s in $selectedWg) {
    $benchRoutes += @{ Name = $s.Name; Proto = $s.Proto; Endpoint = $s.Endpoint }
}

# ==============================================================================
# STEP 3: REAL-TIME 10Hz UDP GAMING BENCHMARK ON TOP CANDIDATES
# ==============================================================================
$totalTicks = $BenchmarkSec * 10
Write-Host ""
Write-Host "=== [STEP 3/4] Running 10Hz Real-UDP Gaming Benchmark ($($benchRoutes.Count) routes x ${BenchmarkSec}s) ===" -ForegroundColor Cyan

$allRaw = [System.Collections.ArrayList]::new()
$summaries = [System.Collections.ArrayList]::new()

foreach ($r in $benchRoutes) {
    Write-Host ">>> Benchmarking $($r.Name) ($($r.Proto) | $($r.Endpoint)) for ${BenchmarkSec}s..." -ForegroundColor Yellow
    if (-not (Connect-WarpRoute -Proto $r.Proto -Endpoint $r.Endpoint)) { Write-Warning "  Could not connect — skipping."; continue }

    $traceText = (curl.exe -s --max-time 6 https://1.1.1.1/cdn-cgi/trace) -join "`n"
    $colo = if ($traceText -match "colo=(\w+)") { $Matches[1] } else { "unknown" }
    $stunIP = ([System.Net.Dns]::GetHostAddresses("stun.l.google.com") | Where-Object { $_.AddressFamily -eq "InterNetwork" } | Select-Object -First 1).IPAddressToString

    $udpClient = New-Object System.Net.Sockets.UdpClient
    $udpClient.Client.ReceiveTimeout = 600
    $stunEP = New-Object System.Net.IPEndPoint([System.Net.IPAddress]::Parse($stunIP), 19302)
    $reqBuf = [byte[]](0x00,0x01, 0x00,0x00, 0x21,0x12,0xA4,0x42, 0x11,0x22,0x33,0x44, 0x55,0x66,0x77,0x88, 0x00,0x00,0x00,0x01)

    $winStartUtc = (Get-Date).ToUniversalTime()
    $udpRtts = [System.Collections.ArrayList]::new()
    $udpSent = 0; $udpLost = 0; $curConsec = 0; $maxConsec = 0
    $spikes80 = 0; $spikes120 = 0; $unstableCount = 0; $maxEstLoss = 0.0
    $curHealth = "healthy"; $curEstLoss = "0"

    for ($tick = 1; $tick -le $totalTicks; $tick++) {
        $swTick = [System.Diagnostics.Stopwatch]::StartNew()
        $udpSent++
        $uRtt = Send-StunUdpProbe -Client $udpClient -RemoteEP $stunEP -ReqBuf $reqBuf
        if ($uRtt -ge 0) {
            [void]$udpRtts.Add($uRtt); $curConsec = 0
            if ($uRtt -ge 80) { $spikes80++ }
            if ($uRtt -ge 120) { $spikes120++ }
        } else {
            $udpLost++; $curConsec++
            if ($curConsec -gt $maxConsec) { $maxConsec = $curConsec }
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
            Route = $r.Name; Colo = $colo; Tick = $tick; UdpStunMs = $uRtt; Health = $curHealth; EstLossPct = $curEstLoss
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

    [void]$summaries.Add([PSCustomObject]@{
        Route = $r.Name; Proto = $r.Proto; Endpoint = $r.Endpoint; Colo = $colo
        DegradedEvents = $deg.Events; UnstableSamples = $unstableCount; MaxEstLossPct = [math]::Round($maxEstLoss, 2)
        UdpLossPct = $udpLossPct; MaxConsecLoss = $maxConsec; Spikes_gt80ms = $spikes80; Spikes_gt120ms = $spikes120
        UdpAvgMs = $uAvg; UdpP95Ms = $uP95; UdpP99Ms = $uP99; UdpMaxMs = $uMax; UdpJitterMs = $uJitter
    })
    $allRaw | Export-Csv -Path $rawCsvPath -NoTypeInformation
}

# ==============================================================================
# STEP 4: RANK & AUTO-APPLY WINNER
# ==============================================================================
$ranked = $summaries | Sort-Object `
    @{ Expression = { $_.DegradedEvents }; Ascending = $true }, `
    @{ Expression = { $_.UnstableSamples }; Ascending = $true }, `
    @{ Expression = { $_.Spikes_gt120ms }; Ascending = $true }, `
    @{ Expression = { $_.UdpLossPct }; Ascending = $true }, `
    @{ Expression = { $_.Spikes_gt80ms }; Ascending = $true }, `
    @{ Expression = { $_.UdpP99Ms }; Ascending = $true }, `
    @{ Expression = { $_.UdpAvgMs }; Ascending = $true }

$ranked | Export-Csv -Path $summaryCsvPath -NoTypeInformation

Write-Host ""
Write-Host "=== [STEP 4/4] AUTO-TUNE RANKING ===" -ForegroundColor Green
$ranked | Select-Object Route, Colo, DegradedEvents, UnstableSamples, UdpLossPct, Spikes_gt80ms, Spikes_gt120ms, UdpAvgMs, UdpP99Ms, UdpMaxMs, UdpJitterMs | Format-Table -AutoSize

$winner = $ranked | Select-Object -First 1
if ($null -ne $winner) {
    Write-Host ">>> APPLYING OPTIMAL ROUTE: $($winner.Route) ($($winner.Proto) | $($winner.Endpoint))" -ForegroundColor Green
    if (-not (Connect-WarpRoute -Proto $winner.Proto -Endpoint $winner.Endpoint)) {
        Write-Warning "Winner failed to reconnect — rolling back to MASQUE AUTO..."
        & $w disconnect | Out-Null; & $w tunnel endpoint reset | Out-Null; & $w tunnel protocol reset | Out-Null; & $w connect | Out-Null
        Start-Sleep -Seconds 8
    }
} else {
    Write-Warning "No viable candidate found — rolling back to MASQUE AUTO..."
    & $w disconnect | Out-Null; & $w tunnel endpoint reset | Out-Null; & $w tunnel protocol reset | Out-Null; & $w connect | Out-Null
    Start-Sleep -Seconds 8
}

Write-Host "=== FINAL VERIFICATION ===" -ForegroundColor Cyan
& $w status
& $w tunnel stats | Select-String "Endpoints:|Estimated latency:|Estimated loss:"
curl.exe -s --max-time 6 https://1.1.1.1/cdn-cgi/trace | Select-String "ip=|loc=|colo=|warp="
Write-Host "Saved Raw:     $rawCsvPath"
Write-Host "Saved Summary: $summaryCsvPath"
