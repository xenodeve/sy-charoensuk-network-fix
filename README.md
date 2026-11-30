# S.Y. Charoensuk Network Fix (Cloudflare WARP BKK Tuning)

ชุดสคริปต์และคู่มือแก้ปัญหาเน็ตหอพัก **S.Y. Charoensuk** (รวมถึงหอพัก/เครือข่ายอื่นที่มีปัญหา **Discord Voice ติด `RTC Connecting`**, **Roblox ติด `Timeout`**, **Valorant / เกม FPS เซิร์ฟเวอร์ต่างประเทศกระตุกหรือมี Packet Loss**, และ **Bufferbloat ตอนโหลดเต็มสปีด**) ด้วยการจูน **Cloudflare WARP (WireGuard → Bangkok `BKK` UDP Port `500`)**

> **ทำไมต้องใช้ชุดจูนนี้? (ผลตรวจสอบจากข้อมูลจริง):**
> - **ต้นตอที่ยืนยันได้จาก Multi-STUN Diagnostic:** เมื่อยิง RFC 5389 STUN จาก **Local UDP Socket เดียวกัน (`Port 58104`)** ไปยัง STUN Server หลายปลายทาง พบว่าเราเตอร์หอส่งออก **3 Public IP คนละวงพร้อมกัน** (แม้แต่ IP ติดกันอย่าง `111.206.174.2` กับ `.3` ก็ถูกส่งออกคนละ WAN!) โดย Mapped Port ยังตรงกัน `58104` ชี้ชัดว่ามีการทำ **Multi-WAN Load Balancing แบบ `both-addresses` (Hash จาก `src-ip + dst-ip`)** ไม่ใช่ `src-address`
> - **สิ่งที่ WARP (`WireGuard | BKK`) ช่วยแก้:** รวบการเชื่อมต่อทั้งหมดส่งไปยัง **Destination IP เดียวในกรุงเทพฯ** ทำให้เราเตอร์หอล็อกเครื่องเราไว้บน WAN เส้นเดียวตลอดเวลา แก้ปัญหา Discord/Roblox ได้ทันที และ **สำคัญมากในช่วงพีคหัวค่ำ (20:30 น.):**
  - **WARP ค่าเริ่มต้น (`SIN`) พังหนักตอน 2 ทุ่ม:** ปิงพุ่ง **`116.5 ms`** + **UDP Loss `9.42%`** (`934` Spike > 80ms จาก 1,200 แพ็กเก็ต)
  - **WARP ล็อก `BKK` (`188.114.99.200:2408` / `188.114.98.1:500`) เอาอยู่ตอน 2 ทุ่ม:** ปิง **`37.2 ms`**, P95 **`45.1 ms`** (นิ่งกว่าเน็ตหอปกติที่ P95 `94.2 ms` เกือบ 2 เท่า), `0` Spike > 120ms, และ Upload Bufferbloat P95 ลดจาก `96.68 ms` → **`19.38 ms`** *(หากช่วงไหนเส้นหนึ่งเริ่มแน่น สลับระหว่าง `BKK-Primary` กับ `BKK-Backup` ได้ทันทีเพราะแฮชออกคนละ WAN)*

---

## Quick Start (เปิด Hub กลาง — ง่ายที่สุด!)

**ดับเบิลคลิกไฟล์ [`START.bat`](START.bat)** (หรือรัน `.\start.ps1` ใน PowerShell) เพื่อเปิดหน้าเมนูรวม **Control Hub** ที่เลือกใช้งานทุกฟีเจอร์ได้จากที่เดียว:
- `[1]` ติดตั้ง & จูน Cloudflare WARP บน Windows (First-Time Setup)
- `[2]` **Quick-Pick Cleanest Dorm WAN Right Now (~50 วิ) [แนะนำใช้งานประจำวัน]:** สแกน `TTL=3/4` แยกสาย WAN ของหอพักสำหรับเครื่องคุณ (`BKK-WAN1` / `WAN2` / `WAN3`) → ยิง Real UDP เทสทุกสาย → **สลับไปสาย WAN ที่โล่งที่สุด ณ เวลานั้นให้อัตโนมัติ** (แก้ปัญหาคนในหอแย่งโหลดช่วงหัวค่ำ & รองรับเมื่อ DHCP เปลี่ยน LAN IP อัตโนมัติ)
- `[3]` สลับสาย WAN แบบจงใจ (`BKK-WAN1` / `BKK-WAN2` / `BKK-WAN3` / `SIN-MASQUE`)
- `[4]` รีแมปสาย WAN ใหม่ด้วย `TTL=3/4` (~15 วิ)
- `[5]` สร้างโปรไฟล์ WireGuard + **QR Code แบบ Offline** สำหรับ **Android / iPad / iPhone**
- `[6–9]` Auto-Tune เต็มรูปแบบ (~7 นาที), ตรวจ Multi-WAN STUN, และ Benchmark ระดับละเอียด

---

## หรือรันคำสั่งแยกโดยตรง (CLI)

### แบบที่ 1: คนอยู่หอ S.Y. Charoensuk (ติดตั้ง + ใช้ค่าที่จูนไว้แล้ว จบใน 1 นาที)
1. เปิด **PowerShell** (แนะนำคลิกขวา → **Run as Administrator** หากต้องการให้ปรับ Metric ของ Radmin VPN อัตโนมัติด้วย)
2. รันคำสั่ง:
   ```powershell
   powershell -NoProfile -ExecutionPolicy Bypass -File ".\scripts\install-and-apply-warp.ps1"
   ```

### แบบที่ 2: คนอยู่หออื่น / ISP อื่น (สแกน + เทส UDP จริง + เลือกเส้นทางที่ดีที่สุดให้อัตโนมัติ)
หากอยากให้ระบบสแกนหา IP Cloudflare ที่เร็วที่สุดสำหรับเน็ตของคุณเอง, ทดสอบยิง Real UDP 10Hz, เช็ก `NetworkDegraded` และตั้งค่าเส้นทางผู้ชนะให้อัตโนมัติ (ใช้เวลา ~6–8 นาที):
```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File ".\scripts\auto-tune-best-route.ps1"
```

### แบบที่ 3: macOS / Android / iOS / iPadOS
- **macOS:** รัน `./scripts/macos-install-and-apply-warp.sh` ใน Terminal (ล็อก `188.114.98.1:500` อัตโนมัติเหมือน Windows)
- **Android / iOS / iPadOS:**
  - *แบบง่าย:* ใช้แอป **1.1.1.1 + WARP** ทางการได้เลย
  - *แบบปิงต่ำ BKK (`~5 ms`):* รัน `.\scripts\generate-mobile-wireguard.ps1` บน Windows เพื่อสร้างไฟล์ `warp-bkk-mobile.conf` แล้วนำเข้าแอป **WireGuard**
  - อ่านคู่มือเต็มทีละขั้นได้ที่ **[`docs/MOBILE_AND_MACOS_GUIDE.md`](docs/MOBILE_AND_MACOS_GUIDE.md)**

สคริปต์ `install-and-apply-warp.ps1` จะทำให้อัตโนมัติทั้งหมด:
- ตรวจสอบและติดตั้ง **Cloudflare WARP** ผ่าน `winget` (หากยังไม่มี)
- ลงทะเบียนและตั้งค่า **1.1.1.1 for Families (Block Malware — `1.1.1.2`)**
- หากตรวจพบ **Radmin VPN** ในเครื่อง จะปรับ InterfaceMetric เป็น `500` และเพิ่ม `26.0.0.0/8` เข้า Split Tunnel Exclude ให้โดยอัตโนมัติ (ไม่ชนกัน)
- ตั้งค่าโปรโตคอลเป็น **`WireGuard`** และล็อก Endpoint ไปที่ **`188.114.98.1:500`** (`colo=BKK`)
- เชื่อมต่อและตรวจสอบ `warp=on`, `colo=BKK`, `Network: healthy`

---

## สคริปต์ทั้งหมดใน Repo

| ไฟล์ | หน้าที่ |
| :--- | :--- |
| [`scripts/install-and-apply-warp.ps1`](scripts/install-and-apply-warp.ps1) | **(Windows)** ติดตั้ง Cloudflare WARP (ถ้ายังไม่มี) + จูนค่าแนะนำ (`188.114.98.1:500`) ให้จบในครั้งเดียว |
| [`scripts/macos-install-and-apply-warp.sh`](scripts/macos-install-and-apply-warp.sh) | **(macOS)** ติดตั้ง WARP (ผ่าน Homebrew) + จูน `188.114.98.1:500` + สลับโปรไฟล์ได้ในตัวเดียว |
| [`scripts/generate-mobile-wireguard.ps1`](scripts/generate-mobile-wireguard.ps1) | **(Android / iOS / iPadOS)** สร้างไฟล์ `warp-bkk-mobile.conf` (`188.114.98.1:500` + `1.1.1.2`) สำหรับนำเข้าแอป WireGuard |
| [`scripts/auto-tune-best-route.ps1`](scripts/auto-tune-best-route.ps1) | **สคริปต์ Auto-Tune ครบวงจร:** สแกน IP → คัดกรองพอร์ต → เทส Real UDP 10Hz + เช็ก log `NetworkDegraded` → **เลือกและตั้งค่าเส้นทางที่ดีที่สุดให้อัตโนมัติ** (ใช้ได้กับทุกหอ/ทุก ISP) |
| [`scripts/check-nat-multiwan.ps1`](scripts/check-nat-multiwan.ps1) | ตรวจจับ **Multi-WAN `both-addresses` / Symmetric NAT** ด้วย RFC 5389 STUN จาก Local UDP Socket เดียวกัน (ใช้เวลา 3 วินาที) |
| [`scripts/discover-endpoints.ps1`](scripts/discover-endpoints.ps1) | สแกน 220 IP Cloudflare (Phase 1) + เทส Baseline Ping 3 นาที (`-RunBaseline`) + คัดกรอง Handshake/Port (Phase 2) |
| [`scripts/map-bkk-to-wans.ps1`](scripts/map-bkk-to-wans.ps1) | **สแกน `TTL=3/4` (~15 วิ):** จับคู่ IP `188.114.96–99.x` เข้ากับสาย WAN จริงของหอพัก (`BKK-WAN1`, `BKK-WAN2`, `BKK-WAN3`) เฉพาะ LAN IP ของเครื่องนั้น บันทึกลง `results/wan-profiles.json` |
| [`scripts/switch-route.ps1`](scripts/switch-route.ps1) | **สวิตช์เลือกสาย WAN แบบจงใจ:** รองรับ `-Profile BKK-Best-Now` (เทสทุกสาย WAN แล้วเลือกสายที่โล่งสุดใน ~50 วิ), `BKK-WAN1/2/3`, `BKK-Primary`, `BKK-Backup`, และ `SIN-MASQUE` |
| [`scripts/benchmark-routes.ps1`](scripts/benchmark-routes.ps1) | ทดสอบ 6 เส้นทาง (เส้นทางละ 3 นาที) + เช็ก `NetworkDegraded` ใน Log + จัดอันดับและเลือกตัวที่ชนะอัตโนมัติ |
| [`scripts/benchmark-gaming-udp.ps1`](scripts/benchmark-gaming-udp.ps1) | จำลองแพ็กเก็ตเกมจริง (Valorant / Discord Voice) ด้วย **Real UDP STUN 10Hz** (1,200 แพ็กเก็ต/เส้นทาง) เพื่อวัด P99, Jitter และ Spike |

---

## การสลับเส้นทางสำรอง / ยกเลิกการจูน (Rollback)

```powershell
# ค่าหลักที่แนะนำ (WireGuard BKK Port 500 — ปิงต่ำสุดและนิ่งสุด)
.\scripts\switch-route.ps1 -Profile BKK-Primary

# เส้นทางสำรอง BKK (WireGuard Port 2408)
.\scripts\switch-route.ps1 -Profile BKK-Backup

# กลับไปใช้ค่าเริ่มต้นของ Cloudflare (MASQUE Auto — เสถียร 0 Degraded แต่ปิงไทย ~33ms)
.\scripts\switch-route.ps1 -Profile SIN-MASQUE
```

---

## ทริคเพิ่มเติมสำหรับคนเล่นเกมในหอ

- **ตั้งจำกัดความเร็วดาวน์โหลดใน Steam / Riot Client / Browser ไว้ที่ `70–80 Mbps` (`8–10 MB/s`):** เนื่องจากเราเตอร์หอพักล็อกสปีดต่อห้องไว้ที่ ~100 Mbps แบบไม่มี SQM การเว้นช่องว่าง ~20% จะช่วยกันไม่ให้เกิด Latency Spike (`100–178 ms`) เวลาโหลดแพตช์พร้อมเล่นเกม
- **เปิด Cloudflare WARP ค้างไว้ตลอดเวลา:** ช่วยแก้ปัญหา Discord/Roblox และลด Bufferbloat โดยเสียสปีดไปเพียง ~4–6 Mbps

---

## รายงานฉบับเต็ม & ข้อมูลดิบ

- รายงานการตรวจสอบเครือข่าย (Black-Box Network Probing), การตั้งสมมติฐานและพิสูจน์หักล้างด้วยข้อมูลจริง, และผล Benchmark ครบทุกเฟส: **[`docs/NETWORK_AUDIT_REPORT.md`](docs/NETWORK_AUDIT_REPORT.md)**
- ข้อมูล CSV ผลทดสอบทั้งหมด: ดูได้ในโฟลเดอร์ [`data/`](data/)

## License

MIT License — สามารถนำไปใช้ซ้ำ ปรับแก้ หรือแชร์ให้เพื่อนร่วมหอได้อิสระครับ
