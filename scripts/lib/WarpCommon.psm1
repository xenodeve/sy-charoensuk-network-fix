<#
.SYNOPSIS
    Shared PowerShell 5.1+ Module for S.Y. Charoensuk Network Fix
.DESCRIPTION
    Centralizes WARP CLI lookup, physical NIC/LAN/Gateway resolution (filtering out
    CloudflareWARP/Radmin/virtual adapters and sorting by effective metric), verified
    RFC 5389 STUN UDP probing (checking Transaction IDs to ignore late packets),
    PS 5.1-safe percentile math, and cfwarp_service_log.txt NetworkDegraded parsing.
#>

function Get-WarpCliPath {
    $defaultPath = Join-Path $env:ProgramFiles "Cloudflare\Cloudflare WARP\warp-cli.exe"
    if (Test-Path $defaultPath) { return $defaultPath }
    $cmd = Get-Command warp-cli -ErrorAction SilentlyContinue
    if ($cmd) { return $cmd.Source }
    return $defaultPath
}

function Get-WarpLogPath {
    return (Join-Path $env:ProgramData "Cloudflare\cfwarp_service_log.txt")
}

function Get-PhysicalDefaultRoute {
    return (Get-NetRoute -DestinationPrefix "0.0.0.0/0" -ErrorAction SilentlyContinue |
        Where-Object {
            $_.NextHop -ne "0.0.0.0" -and
            $_.InterfaceAlias -notmatch "CloudflareWARP|WARP|Radmin|vEthernet|Loopback|Tailscale|ZeroTier|WireGuard"
        } |
        Sort-Object { $_.RouteMetric + $_.InterfaceMetric } |
        Select-Object -First 1)
}

function Get-PhysicalLanIp {
    $route = Get-PhysicalDefaultRoute
    if ($route) {
        $ip = (Get-NetIPAddress -InterfaceIndex $route.ifIndex -AddressFamily IPv4 -ErrorAction SilentlyContinue |
            Where-Object { $_.IPAddress -notmatch "^169\.254\." } |
            Select-Object -First 1).IPAddress
        if ($ip) { return $ip }
    }
    return "unknown"
}

function Get-PhysicalGatewayIp {
    $route = Get-PhysicalDefaultRoute
    if ($route -and $route.NextHop) { return $route.NextHop }
    return "192.168.0.1"
}

function Invoke-WarpConnect {
    param(
        [string]$Proto,
        [string]$Endpoint = "",
        [int]$SettleSeconds = 7
    )
    $warpExe = Get-WarpCliPath
    if (-not (Test-Path $warpExe)) { return $false }

    & $warpExe disconnect | Out-Null
    Start-Sleep -Seconds 1

    if ($Proto -eq "RESET") {
        & $warpExe tunnel endpoint reset | Out-Null
        & $warpExe tunnel protocol reset | Out-Null
        Start-Sleep -Seconds 2
    } else {
        & $warpExe tunnel protocol set $Proto | Out-Null
        Start-Sleep -Seconds 2
        if ($Endpoint -eq "AUTO" -or [string]::IsNullOrWhiteSpace($Endpoint)) {
            & $warpExe tunnel endpoint reset | Out-Null
        } else {
            & $warpExe tunnel endpoint set $Endpoint | Out-Null
        }
    }

    Start-Sleep -Seconds 1
    & $warpExe connect | Out-Null
    Start-Sleep -Seconds $SettleSeconds

    $st = (& $warpExe status 2>$null) -join " | "
    if ($st -notmatch "Status update: Connected") {
        & $warpExe connect | Out-Null
        Start-Sleep -Seconds $SettleSeconds
        $st = (& $warpExe status 2>$null) -join " | "
    }
    return ($st -match "Status update: Connected")
}

function Resolve-Ipv4Safe {
    param([string]$HostName)
    try {
        $addr = [System.Net.Dns]::GetHostAddresses($HostName) |
            Where-Object { $_.AddressFamily -eq "InterNetwork" } |
            Select-Object -First 1
        if ($addr) { return $addr.IPAddressToString }
    } catch {}
    return $null
}

function Send-VerifiedStunProbe {
    param(
        [System.Net.Sockets.UdpClient]$Client,
        [System.Net.IPEndPoint]$RemoteEP,
        [byte[]]$ReqBuf,
        [int]$TimeoutMs = 500
    )
    # Randomize 4-byte Transaction ID suffix (bytes 16..19)
    $txBytes = [BitConverter]::GetBytes((Get-Random -Minimum 0 -Maximum 2147483647))
    [Array]::Copy($txBytes, 0, $ReqBuf, 16, 4)

    $sw = [System.Diagnostics.Stopwatch]::StartNew()
    try {
        [void]$Client.Send($ReqBuf, $ReqBuf.Length, $RemoteEP)
        while ($sw.ElapsedMilliseconds -lt $TimeoutMs) {
            $rem = [int][math]::Max(1, $TimeoutMs - $sw.ElapsedMilliseconds)
            $Client.Client.ReceiveTimeout = $rem
            $anyEP = New-Object System.Net.IPEndPoint([System.Net.IPAddress]::Any, 0)
            $resp = $Client.Receive([ref]$anyEP)
            # Verify Transaction ID bytes 16..19 match current request (discard stale late packets!)
            if ($resp.Length -ge 20 -and
                $resp[16] -eq $txBytes[0] -and $resp[17] -eq $txBytes[1] -and
                $resp[18] -eq $txBytes[2] -and $resp[19] -eq $txBytes[3]) {
                $sw.Stop()
                return [math]::Round($sw.Elapsed.TotalMilliseconds, 1)
            }
        }
    } catch {}
    $sw.Stop()
    return -1.0
}

function Get-LatencySummary {
    param([double[]]$Samples)
    $sorted = @($Samples | Sort-Object)
    if ($sorted.Count -eq 0) {
        return [PSCustomObject]@{ Avg = 999.0; P95 = 999.0; P99 = 999.0; Max = 999.0; Jitter = 999.0 }
    }
    $avg = [math]::Round(($sorted | Measure-Object -Average).Average, 1)
    $p95 = $sorted[[math]::Floor(($sorted.Count - 1) * 0.95)]
    $p99 = $sorted[[math]::Floor(($sorted.Count - 1) * 0.99)]
    $max = $sorted[-1]
    $jitter = 0.0
    if ($Samples.Count -gt 1) {
        $diffs = @()
        for ($i = 1; $i -lt $Samples.Count; $i++) {
            $diffs += [math]::Abs($Samples[$i] - $Samples[$i - 1])
        }
        $jitter = [math]::Round(($diffs | Measure-Object -Average).Average, 2)
    }
    return [PSCustomObject]@{ Avg = $avg; P95 = $p95; P99 = $p99; Max = $max; Jitter = $jitter }
}

function Count-DegradedEventsInWindow {
    param([datetime]$StartUtc, [datetime]$EndUtc)
    $logPath = Get-WarpLogPath
    $events = 0; $maxLoss = 0.0
    if (-not (Test-Path $logPath)) { return [PSCustomObject]@{ Events = 0; MaxLossPct = 0.0 } }
    $lines = Get-Content $logPath -Tail 8000 -ErrorAction SilentlyContinue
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

Export-ModuleMember -Function Get-WarpCliPath, Get-WarpLogPath, Get-PhysicalDefaultRoute, Get-PhysicalLanIp, Get-PhysicalGatewayIp, Invoke-WarpConnect, Resolve-Ipv4Safe, Send-VerifiedStunProbe, Get-LatencySummary, Count-DegradedEventsInWindow
