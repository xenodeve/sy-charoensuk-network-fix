<#
.SYNOPSIS
    Detect Multi-WAN Per-Destination Load Balancing, NAT Type & Per-WAN UDP Health via RFC 5389 STUN
.DESCRIPTION
    1. Opens ONE single local UDP socket and sends RFC 5389 STUN Binding Requests to multiple
       public STUN servers across different destination IPs.
    2. Groups responses by External Mapped Public IP to reveal how many WAN lines are active
       and whether per-destination Multi-WAN (both-addresses PCC) or Symmetric NAT is in use.
    3. Runs a 50-packet (10Hz) UDP health check on EACH discovered WAN line to identify if any
       specific WAN line suffers UDP packet loss or high latency.
#>

$ErrorActionPreference = "Continue"

function Parse-StunMappedAddress {
    param([byte[]]$Resp)
    if ($Resp.Length -lt 20) { return $null }
    $msgLen = ([int]$Resp[2] -shl 8) -bor [int]$Resp[3]
    $pos = 20; $end = [math]::Min($Resp.Length, 20 + $msgLen)
    while ($pos + 4 -le $end) {
        $attrType = ([int]$Resp[$pos] -shl 8) -bor [int]$Resp[$pos + 1]
        $attrLen  = ([int]$Resp[$pos + 2] -shl 8) -bor [int]$Resp[$pos + 3]
        $valStart = $pos + 4
        if ($valStart + $attrLen -gt $Resp.Length) { break }
        if ($attrType -eq 0x0020 -and $attrLen -ge 8 -and $Resp[$valStart + 1] -eq 0x01) {
            $xPort = (([int]$Resp[$valStart + 2] -shl 8) -bor [int]$Resp[$valStart + 3]) -bxor 0x2112
            $ipBytes = [byte[]](
                ($Resp[$valStart + 4] -bxor 0x21), ($Resp[$valStart + 5] -bxor 0x12),
                ($Resp[$valStart + 6] -bxor 0xA4), ($Resp[$valStart + 7] -bxor 0x42)
            )
            return [PSCustomObject]@{ IP = ([System.Net.IPAddress]::new($ipBytes)).ToString(); Port = $xPort }
        }
        if ($attrType -eq 0x0001 -and $attrLen -ge 8 -and $Resp[$valStart + 1] -eq 0x01) {
            $mPort = ([int]$Resp[$valStart + 2] -shl 8) -bor [int]$Resp[$valStart + 3]
            $ipBytes = [byte[]]($Resp[$valStart + 4], $Resp[$valStart + 5], $Resp[$valStart + 6], $Resp[$valStart + 7])
            return [PSCustomObject]@{ IP = ([System.Net.IPAddress]::new($ipBytes)).ToString(); Port = $mPort }
        }
        $pos = $valStart + $attrLen + ((4 - ($attrLen % 4)) % 4)
    }
    return $null
}

$stunList = @(
    @{ Host = "stun.l.google.com";        Port = 19302 },
    @{ Host = "stun1.l.google.com";       Port = 19302 },
    @{ Host = "stun2.l.google.com";       Port = 19302 },
    @{ Host = "stun.cloudflare.com";      Port = 3478 },
    @{ Host = "stun.miwifi.com";          Port = 3478 },
    @{ Host = "stun.nextcloud.com";       Port = 443 },
    @{ Host = "stun.sipnet.net";          Port = 3478 },
    @{ Host = "stun.voip.blackberry.com"; Port = 3478 },
    @{ Host = "stun.freeswitch.org";      Port = 3478 },
    @{ Host = "stun.twilio.com";          Port = 3478 }
)

Write-Host "=== [1/3] Multi-WAN & NAT Type Discovery (Single Local UDP Socket) ===" -ForegroundColor Cyan
$udp = New-Object System.Net.Sockets.UdpClient(0)
$udp.Client.ReceiveTimeout = 1200
$localPort = $udp.Client.LocalEndPoint.Port
Write-Host "Local UDP Socket Port: $localPort"

$discovered = @(); $seenDst = @{}
foreach ($s in $stunList) {
    try {
        $addrs = [System.Net.Dns]::GetHostAddresses($s.Host) | Where-Object { $_.AddressFamily -eq "InterNetwork" }
        foreach ($a in ($addrs | Select-Object -First 2)) {
            $dstIp = $a.IPAddressToString; $key = "${dstIp}:$($s.Port)"
            if ($seenDst.ContainsKey($key)) { continue }
            $seenDst[$key] = $true
            $ep = New-Object System.Net.IPEndPoint([System.Net.IPAddress]::Parse($dstIp), $s.Port)
            $buf = [byte[]](0x00,0x01, 0x00,0x00, 0x21,0x12,0xA4,0x42, 0x11,0x22,0x33,0x44, 0x55,0x66,0x77,0x88, 0x00,0x00,0x00,0x01)
            $b = [BitConverter]::GetBytes((Get-Random -Minimum 0 -Maximum 2147483647))
            [Array]::Copy($b, 0, $buf, 16, 4)
            $sw = [System.Diagnostics.Stopwatch]::StartNew()
            try {
                [void]$udp.Send($buf, $buf.Length, $ep)
                $any = New-Object System.Net.IPEndPoint([System.Net.IPAddress]::Any, 0)
                $resp = $udp.Receive([ref]$any)
                $sw.Stop()
                $m = Parse-StunMappedAddress -Resp $resp
                if ($m) { $discovered += [PSCustomObject]@{ Host = $s.Host; Dst = $key; MappedIP = $m.IP; MappedPort = $m.Port; RttMs = [math]::Round($sw.Elapsed.TotalMilliseconds, 1) } }
            } catch {
                $sw.Stop()
                $discovered += [PSCustomObject]@{ Host = $s.Host; Dst = $key; MappedIP = "TIMEOUT"; MappedPort = -1; RttMs = -1 }
            }
        }
    } catch {}
}
$udp.Close()
$discovered | Format-Table -AutoSize

$valid = @($discovered | Where-Object { $_.MappedPort -gt 0 })
$wanGroups = @($valid | Group-Object MappedIP)
$uniquePorts = @($valid | Select-Object -ExpandProperty MappedPort -Unique).Count

Write-Host "=== [2/3] Discovered WAN Public IPs from Same UDP Socket ($localPort) ===" -ForegroundColor Green
$wanGroups | Select-Object Name, Count | Format-Table -AutoSize

Write-Host "=== [3/3] Per-WAN UDP Health Audit (50 packets @ 10Hz per WAN) ===" -ForegroundColor Cyan
$wanHealth = foreach ($g in $wanGroups) {
    $sample = $g.Group | Sort-Object RttMs | Select-Object -First 1
    $parts = $sample.Dst -split ":"
    $ep = New-Object System.Net.IPEndPoint([System.Net.IPAddress]::Parse($parts[0]), [int]$parts[1])
    $u = New-Object System.Net.Sockets.UdpClient; $u.Client.ReceiveTimeout = 600
    $buf = [byte[]](0x00,0x01, 0x00,0x00, 0x21,0x12,0xA4,0x42, 0x11,0x22,0x33,0x44, 0x55,0x66,0x77,0x88, 0x00,0x00,0x00,0x01)
    $rtts = @(); $lost = 0
    for ($i = 1; $i -le 50; $i++) {
        $swT = [System.Diagnostics.Stopwatch]::StartNew()
        $b = [BitConverter]::GetBytes((Get-Random -Minimum 0 -Maximum 2147483647)); [Array]::Copy($b, 0, $buf, 16, 4)
        $sw = [System.Diagnostics.Stopwatch]::StartNew()
        try {
            [void]$u.Send($buf, $buf.Length, $ep)
            $any = New-Object System.Net.IPEndPoint([System.Net.IPAddress]::Any, 0)
            $resp = $u.Receive([ref]$any); $sw.Stop()
            if ($resp.Length -ge 20) { $rtts += [math]::Round($sw.Elapsed.TotalMilliseconds, 1) } else { $lost++ }
        } catch { $sw.Stop(); $lost++ }
        $swT.Stop()
        $sl = [math]::Max(0, 100 - $swT.ElapsedMilliseconds)
        if ($sl -gt 0) { Start-Sleep -Milliseconds $sl }
    }
    $u.Close()
    $avg = if ($rtts.Count -gt 0) { [math]::Round(($rtts | Measure-Object -Average).Average, 1) } else { -1 }
    $rSorted = @($rtts | Sort-Object)
    $max = if ($rSorted.Count -gt 0) { $rSorted[-1] } else { -1 }
    [PSCustomObject]@{ WanPublicIP = $g.Name; TestTarget = "$($sample.Host) ($($sample.Dst))"; Sent = 50; Lost = $lost; LossPct = "$([math]::Round(($lost / 50) * 100, 1))%"; AvgMs = $avg; MaxMs = $max }
}
$wanHealth | Format-Table -AutoSize

if ($wanGroups.Count -gt 1) {
    Write-Host "VERDICT: MULTI-WAN PER-DESTINATION ROUTING ($($wanGroups.Count) distinct Public IPs from 1 UDP socket)" -ForegroundColor Red
} elseif ($uniquePorts -gt 1) {
    Write-Host "VERDICT: SYMMETRIC NAT (Different external ports from 1 UDP socket)" -ForegroundColor Red
} else {
    Write-Host "VERDICT: Single Public IP + Cone NAT" -ForegroundColor Green
}
