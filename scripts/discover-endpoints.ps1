<#
.SYNOPSIS
    Phase 1 & 2: Discover Lowest-Latency Cloudflare WARP IPs & Screen Viable Ports
.DESCRIPTION
    1. Disconnects WARP and runs an async parallel ICMP sweep across 220 sample IPs in
       Cloudflare WARP ranges (162.159.192-198.0/24 and 188.114.96-99.0/24).
    2. Optionally runs a 3-minute parallel baseline ping against your local gateway + top IPs
       to check if your dorm/ISP network drops packets natively (-RunBaseline).
    3. Screens handshake & port viability across MASQUE AUTO, WireGuard AUTO, and the top
       discovered low-latency IPs across common WARP UDP ports (500, 2408, 3476, 1701, 4500).
    4. Saves results to ./results/.
#>

param(
    [switch]$RunBaseline,
    [int]$BaselineSec = 180
)

$ErrorActionPreference = "Continue"
$w = "C:\Program Files\Cloudflare\Cloudflare WARP\warp-cli.exe"
$repoRoot = Split-Path -Parent $PSScriptRoot
$resultsDir = Join-Path $repoRoot "results"
New-Item -ItemType Directory -Force -Path $resultsDir | Out-Null
$tsStamp = (Get-Date).ToString("yyyyMMdd_HHmmss")

if (-not (Test-Path $w)) {
    Write-Error "warp-cli.exe not found at $w. Run .\scripts\install-and-apply-warp.ps1 first."
    exit 1
}

Write-Host "=== PHASE 1: PARALLEL IP DISCOVERY (220 IPs) ===" -ForegroundColor Cyan
& $w disconnect | Out-Null
Start-Sleep -Seconds 3

$subnets = @(
    "162.159.192", "162.159.193", "162.159.194", "162.159.195",
    "162.159.196", "162.159.197", "162.159.198",
    "188.114.96", "188.114.97", "188.114.98", "188.114.99"
)
$octets = @(1,2,3,4,5,6,7,8,9,10,11,12,13,14,15,50,100,150,200,250)
$allIps = foreach ($s in $subnets) { foreach ($o in $octets) { "$s.$o" } }

$stats = @{}
foreach ($ip in $allIps) {
    $stats[$ip] = [PSCustomObject]@{ IP = $ip; Sent = 0; Recv = 0; Rtts = [System.Collections.ArrayList]::new() }
}

for ($round = 1; $round -le 3; $round++) {
    $tasks = foreach ($ip in $allIps) {
        $p = New-Object System.Net.NetworkInformation.Ping
        [PSCustomObject]@{ IP = $ip; Ping = $p; Task = $p.SendPingAsync($ip, 800) }
    }
    [System.Threading.Tasks.Task]::WaitAll(($tasks | ForEach-Object { $_.Task }))
    foreach ($item in $tasks) {
        $st = $stats[$item.IP]; $st.Sent++
        try {
            $res = $item.Task.Result
            if ($res.Status -eq "Success") { $st.Recv++; [void]$st.Rtts.Add([int]$res.RoundtripTime) }
        } catch {}
        $item.Ping.Dispose()
    }
    Start-Sleep -Milliseconds 300
}

$sweep = foreach ($ip in $allIps) {
    $st = $stats[$ip]
    if ($st.Recv -gt 0) {
        $avg = [math]::Round(($st.Rtts | Measure-Object -Average).Average, 1)
        $loss = [math]::Round((($st.Sent - $st.Recv) / $st.Sent) * 100, 1)
        [PSCustomObject]@{
            IP = $ip
            Subnet = ($ip -replace '\.\d+$', '.0/24')
            AvgMs = $avg
            LossPct = $loss
            Recv = "$($st.Recv)/$($st.Sent)"
        }
    }
}
$sweep = $sweep | Sort-Object AvgMs, IP
$sweepCsv = Join-Path $resultsDir "phase1_ip_sweep_$tsStamp.csv"
$sweep | Export-Csv -Path $sweepCsv -NoTypeInformation

Write-Host "Top 15 Lowest-Latency IPs:" -ForegroundColor Green
$sweep | Select-Object -First 15 | Format-Table -AutoSize

if ($RunBaseline) {
    Import-Module (Join-Path $PSScriptRoot "lib\WarpCommon.psm1") -Force
    $gw = Get-PhysicalGatewayIp
    $topBkk = @($sweep | Where-Object { $_.LossPct -eq 0 } | Group-Object Subnet | ForEach-Object { $_.Group | Sort-Object AvgMs | Select-Object -First 1 } | Select-Object -First 3 | ForEach-Object { $_.IP })
    $targets = @($gw, "1.1.1.1") + $topBkk + @("162.159.198.2", "162.159.192.1") | Where-Object { $_ } | Select-Object -Unique
    Write-Host "=== RUNNING ${BaselineSec}s BASELINE PING ON: $($targets -join ', ') ===" -ForegroundColor Cyan
    $rows = [System.Collections.ArrayList]::new()
    for ($sec = 1; $sec -le $BaselineSec; $sec++) {
        $sw = [System.Diagnostics.Stopwatch]::StartNew()
        $tasks = foreach ($ip in $targets) {
            $p = New-Object System.Net.NetworkInformation.Ping
            [PSCustomObject]@{ IP = $ip; Ping = $p; Task = $p.SendPingAsync($ip, 900) }
        }
        [System.Threading.Tasks.Task]::WaitAll(($tasks | ForEach-Object { $_.Task }))
        foreach ($item in $tasks) {
            $ok = $false; $rtt = -1
            try { if ($item.Task.Result.Status -eq "Success") { $ok = $true; $rtt = [int]$item.Task.Result.RoundtripTime } } catch {}
            $item.Ping.Dispose()
            [void]$rows.Add([PSCustomObject]@{ Sec = $sec; Target = $item.IP; Success = $ok; RttMs = $rtt })
        }
        $sw.Stop()
        $sleepMs = [math]::Max(0, 1000 - $sw.ElapsedMilliseconds)
        if ($sleepMs -gt 0) { Start-Sleep -Milliseconds $sleepMs }
    }
    $baseCsv = Join-Path $resultsDir "phase1_baseline_$tsStamp.csv"
    $rows | Export-Csv -Path $baseCsv -NoTypeInformation
    $baseSummary = foreach ($ip in $targets) {
        $r = @($rows | Where-Object { $_.Target -eq $ip })
        $okR = @($r | Where-Object { $_.Success })
        $loss = if ($r.Count -gt 0) { [math]::Round((($r.Count - $okR.Count) / $r.Count) * 100, 2) } else { 100 }
        $rtts = @($okR | ForEach-Object { $_.RttMs } | Sort-Object)
        $avg = if ($rtts.Count -gt 0) { [math]::Round(($rtts | Measure-Object -Average).Average, 1) } else { -1 }
        [PSCustomObject]@{ Target = $ip; Sent = $r.Count; Lost = ($r.Count - $okR.Count); LossPct = "$loss%"; AvgMs = $avg }
    }
    $baseSummary | Format-Table -AutoSize
}

Write-Host "=== PHASE 2: HANDSHAKE & PORT SCREENING ===" -ForegroundColor Cyan
$best188 = @($sweep | Where-Object { $_.IP -like "188.114.*" -and $_.LossPct -eq 0 } | Group-Object Subnet | ForEach-Object { $_.Group | Sort-Object AvgMs | Select-Object -First 1 } | ForEach-Object { $_.IP })

$candidates = @(
    @{ Proto = "MASQUE";    Endpoint = "AUTO" },
    @{ Proto = "WireGuard"; Endpoint = "AUTO" }
)
foreach ($ip in $best188) {
    $candidates += @{ Proto = "WireGuard"; Endpoint = "${ip}:500" }
    $candidates += @{ Proto = "WireGuard"; Endpoint = "${ip}:2408" }
}
if ($best188.Count -gt 0) {
    $candidates += @{ Proto = "WireGuard"; Endpoint = "$($best188[0]):3476" }
    $candidates += @{ Proto = "WireGuard"; Endpoint = "$($best188[0]):1701" }
    $candidates += @{ Proto = "WireGuard"; Endpoint = "$($best188[0]):4500" }
}

$screenRows = [System.Collections.ArrayList]::new()
$curProto = ""
foreach ($c in $candidates) {
    Write-Host ">>> Screening $($c.Proto) | $($c.Endpoint)..."
    & $w disconnect | Out-Null
    Start-Sleep -Milliseconds 700
    if ($c.Proto -ne $curProto) { & $w tunnel protocol set $c.Proto | Out-Null; Start-Sleep -Seconds 2; $curProto = $c.Proto }
    if ($c.Endpoint -eq "AUTO") { & $w tunnel endpoint reset | Out-Null } else { & $w tunnel endpoint set $c.Endpoint | Out-Null }
    Start-Sleep -Milliseconds 500
    & $w connect | Out-Null
    Start-Sleep -Seconds 8

    $st = (& $w status) -join " | "
    $ok = ($st -match "Status update: Connected")
    $colo = ""; $warpOn = ""; $pingAvg = -1
    if ($ok) {
        $rtts = @()
        for ($i = 0; $i -lt 5; $i++) {
            $p = New-Object System.Net.NetworkInformation.Ping
            try { $res = $p.Send("1.1.1.1", 1200); if ($res.Status -eq "Success") { $rtts += [int]$res.RoundtripTime } } catch {}
            $p.Dispose(); Start-Sleep -Milliseconds 150
        }
        if ($rtts.Count -gt 0) { $pingAvg = [math]::Round(($rtts | Measure-Object -Average).Average, 1) }
        $trace = (curl.exe -s --max-time 6 https://1.1.1.1/cdn-cgi/trace) -join "`n"
        if ($trace -match "warp=(\w+)") { $warpOn = $Matches[1] }
        if ($trace -match "colo=(\w+)") { $colo = $Matches[1] }
    }
    [void]$screenRows.Add([PSCustomObject]@{
        Proto = $c.Proto; Endpoint = $c.Endpoint; Connected = $ok; WarpOn = $warpOn; Colo = $colo; Ping1111Ms = $pingAvg
    })
}

$screenCsv = Join-Path $resultsDir "phase2_screen_$tsStamp.csv"
$screenRows | Export-Csv -Path $screenCsv -NoTypeInformation
Write-Host "=== VIABLE ROUTES ===" -ForegroundColor Green
$screenRows | Where-Object { $_.Connected -and $_.WarpOn -eq "on" } | Sort-Object Ping1111Ms | Format-Table -AutoSize
Write-Host "Saved Phase 1 Sweep: $sweepCsv"
Write-Host "Saved Phase 2 Screen: $screenCsv"
