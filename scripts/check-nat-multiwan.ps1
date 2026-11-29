<#
.SYNOPSIS
    Detect Multi-WAN Per-Destination Load Balancing & Symmetric NAT via RFC 5389 STUN
.DESCRIPTION
    Sends STUN Binding Requests from ONE single local UDP socket to multiple STUN servers
    and compares the returned XOR-MAPPED-ADDRESS (External IP:Port), plus checks HTTP Public IP.
    Reveals whether a dorm/router maps different destination IPs to different Public IPs (both-addresses PCC)
    or different external ports (Symmetric NAT).
#>

$ErrorActionPreference = "Continue"

function Parse-StunMappedAddress {
    param([byte[]]$Resp)
    if ($Resp.Length -lt 20) { return $null }
    $msgLen = ([int]$Resp[2] -shl 8) -bor [int]$Resp[3]
    $pos = 20
    $end = [math]::Min($Resp.Length, 20 + $msgLen)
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
            return [PSCustomObject]@{ Type = "XOR-MAPPED"; IP = ([System.Net.IPAddress]::new($ipBytes)).ToString(); Port = $xPort }
        }
        if ($attrType -eq 0x0001 -and $attrLen -ge 8 -and $Resp[$valStart + 1] -eq 0x01) {
            $mPort = ([int]$Resp[$valStart + 2] -shl 8) -bor [int]$Resp[$valStart + 3]
            $ipBytes = [byte[]]($Resp[$valStart + 4], $Resp[$valStart + 5], $Resp[$valStart + 6], $Resp[$valStart + 7])
            return [PSCustomObject]@{ Type = "MAPPED"; IP = ([System.Net.IPAddress]::new($ipBytes)).ToString(); Port = $mPort }
        }
        $pos = $valStart + $attrLen + ((4 - ($attrLen % 4)) % 4)
    }
    return $null
}

Write-Host "=== Multi-WAN & NAT Type Diagnostic (Single Local UDP Socket) ===" -ForegroundColor Cyan

$httpTrace = (curl.exe -s --max-time 5 https://1.1.1.1/cdn-cgi/trace) -join "`n"
$httpIp = if ($httpTrace -match "ip=([^\r\n]+)") { $Matches[1] } else { "err" }
Write-Host "HTTP Public IP (to 1.1.1.1:443): $httpIp" -ForegroundColor Yellow

$stunServers = @(
    @{ Name = "Google_STUN";     Host = "stun.l.google.com";   Port = 19302 },
    @{ Name = "Cloudflare_STUN"; Host = "stun.cloudflare.com"; Port = 3478 }
)

$udp = New-Object System.Net.Sockets.UdpClient(0)
$udp.Client.ReceiveTimeout = 1500
$localPort = $udp.Client.LocalEndPoint.Port
Write-Host "Local UDP Socket Port: $localPort"

$rows = @()
foreach ($s in $stunServers) {
    $ip = ([System.Net.Dns]::GetHostAddresses($s.Host) | Where-Object { $_.AddressFamily -eq "InterNetwork" } | Select-Object -First 1).IPAddressToString
    $ep = New-Object System.Net.IPEndPoint([System.Net.IPAddress]::Parse($ip), $s.Port)
    $buf = [byte[]](0x00,0x01, 0x00,0x00, 0x21,0x12,0xA4,0x42, 0x11,0x22,0x33,0x44, 0x55,0x66,0x77,0x88, 0x00,0x00,0x00,0x01)
    $b = [BitConverter]::GetBytes((Get-Random -Minimum 0 -Maximum 2147483647))
    [Array]::Copy($b, 0, $buf, 16, 4)
    try {
        [void]$udp.Send($buf, $buf.Length, $ep)
        $any = New-Object System.Net.IPEndPoint([System.Net.IPAddress]::Any, 0)
        $resp = $udp.Receive([ref]$any)
        $m = Parse-StunMappedAddress -Resp $resp
        $rows += [PSCustomObject]@{ Server = $s.Name; Target = "${ip}:$($s.Port)"; MappedIP = $m.IP; MappedPort = $m.Port }
    } catch {
        $rows += [PSCustomObject]@{ Server = $s.Name; Target = "${ip}:$($s.Port)"; MappedIP = "TIMEOUT"; MappedPort = -1 }
    }
}
$udp.Close()
$rows | Format-Table -AutoSize

$allIps = @($httpIp) + ($rows | Where-Object { $_.MappedPort -gt 0 } | ForEach-Object { $_.MappedIP }) | Select-Object -Unique
$allPorts = $rows | Where-Object { $_.MappedPort -gt 0 } | Select-Object -ExpandProperty MappedPort -Unique

if ($allIps.Count -gt 1) {
    Write-Host "VERDICT: MULTI-WAN PER-DESTINATION ROUTING DETECTED ($($allIps.Count) distinct Public IPs: $($allIps -join ', '))" -ForegroundColor Red
    Write-Host "         Fix on Router: Change PCC/Load-Balance classifier to src-address (Sticky Session)." -ForegroundColor Yellow
    Write-Host "         Fix on Client: Use Cloudflare WARP to pin all traffic to 1 destination IP." -ForegroundColor Green
} elseif ($allPorts.Count -gt 1) {
    Write-Host "VERDICT: SYMMETRIC NAT DETECTED (Different external ports from same local UDP socket)" -ForegroundColor Red
} else {
    Write-Host "VERDICT: Single Public IP + Cone NAT (Endpoint-Independent Mapping)" -ForegroundColor Green
}
