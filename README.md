# S.Y. Charoensuk Network Fix (Cloudflare WARP BKK Tuning)

ชุดสคริปต์และคู่มือแก้ปัญหาเน็ตหอพัก **S.Y. Charoensuk** (รวมถึงหอพัก/เครือข่ายอื่นที่มีปัญหา **Discord Voice ติด `RTC Connecting`**, **Roblox ติด `Timeout`**, **Valorant โดนดีดไปเซิร์ฟมุมไบ / เสี่ยงค้างโหลดแมพ AFK**, และ **Bufferbloat ตอนโหลดเต็มสปีด**) ด้วยการจูน **Cloudflare WARP (WireGuard → Bangkok `BKK`) + ระบบเลือกสาย WAN อัตโนมัติ (`TTL=3/4` + `BKK-Best-Now`)**

> **ทำไมต้องใช้ชุดจูนนี้? (ผลตรวจสอบจากข้อมูลจริง):**
> - **ต้นตอที่ยืนยันได้จาก Multi-STUN + `TTL=3/4` Fingerprinting:** หอพักใช้ **Multi-WAN Load Balancing แบบ `both-addresses` (Hash จาก `src-ip + dst-ip`)** โดยพบอย่างน้อย 3 สาย WAN ที่ใช้งานได้ (`100.98.160.1`, `100.97.224.1`, `10.168.122.69`) **และพบสาย WAN ที่บล็อก/Drop UDP Handshake (`hop4:58.64.111.49/.51`)** ซึ่งเป็นสาเหตุให้ Discord (`RTC Connecting`), Roblox (`Timeout`), และ **Valorant โดนดีดไปเซิร์ฟมุมไบ / เสี่ยงค้างโหลดแมพ AFK**
> - **สิ่งที่ WARP (`WireGuard | BKK`) + `BKK-Best-Now` ช่วยแก้:** คัดสาย `58.64.111.x` ทิ้งอัตโนมัติ แล้วล็อกการเชื่อมต่อทั้งหมดส่งไปยัง **Destination IP เดียวในกรุงเทพฯ** บนสาย WAN ที่โล่งที่สุด ณ เวลานั้น:
>   - **WARP ค่าเริ่มต้น (`SIN`) พังหนักตอน 2 ทุ่ม:** ปิงพุ่ง **`116.5 ms`** + **UDP Loss `9.42%`** (`934` Spike > 80ms จาก 1,200 แพ็กเก็ต)
>   - **WARP ล็อก `BKK` เอาอยู่ตอน 2–4 ทุ่ม (Monitor เล่น Valorant จริง 31 นาที):** ปิงอุโมงค์เข้าไทย **`4.5 ms`** (P95 `9 ms`, **`0`** Drop, **`0`** Spike ≥ 20ms จาก 931 ตัวอย่าง), ในเกม Valorant ลงสิงคโปร์ตลอดที่ **`35–37 ms` / `0%` Packet Loss** (`94.2%` ของเวลานิ่ง `healthy`), และ Upload Bufferbloat P95 ลดจาก `96.68 ms` → **`19.38 ms`**

---

## Quick Start (เปิด Hub กลาง — ง่ายที่สุด!)

**ดับเบิลคลิกไฟล์ [`START.bat`](START.bat)** (หรือรัน `.\start.ps1` ใน PowerShell) เพื่อเปิดหน้าเมนูรวม **Control Hub** ที่เลือกใช้งานทุกฟีเจอร์ได้จากที่เดียว:
- `[1]` ติดตั้ง & จูน Cloudflare WARP บน Windows (First-Time Setup)
- `[2]` **Quick-Pick Cleanest Dorm WAN Right Now [แนะนำใช้งานประจำวัน]:** สแกน `TTL=3/4` แยกสาย WAN ของหอพักสำหรับเครื่องคุณ → คัดสายที่บล็อก UDP ทิ้ง → ยิง Real UDP 20Hz เทียบทั้ง `:500` และ `:2408` → **สลับไปสาย WAN ที่โล่งและ Loss ต่ำที่สุด ณ เวลานั้นให้อัตโนมัติ** (รองรับเมื่อ DHCP เปลี่ยน LAN IP อัตโนมัติ)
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
  - *แบบปิงต่ำ BKK (`~5 ms`):* รัน `.\scripts\generate-mobile-wireguard.ps1` บน Windows เพื่อสร้างไฟล์ `.conf` แยกคีย์ต่อเครื่อง + **QR Code PNG แบบ Offline** แล้วสแกนเข้าแอป **WireGuard**
  - อ่านคู่มือเต็มทีละขั้นได้ที่ **[`docs/MOBILE_AND_MACOS_GUIDE.md`](docs/MOBILE_AND_MACOS_GUIDE.md)**

---

## สคริปต์ทั้งหมดใน Repo

| ไฟล์ | หน้าที่ |
| :--- | :--- |
| [`START.bat`](START.bat) / [`start.ps1`](start.ps1) | **Control Hub กลาง:** ดับเบิลคลิกเพื่อเลือกใช้งานทุกสคริปต์จากเมนูเดียว |
| [`scripts/install-and-apply-warp.ps1`](scripts/install-and-apply-warp.ps1) | **(Windows)** ติดตั้ง Cloudflare WARP (ถ้ายังไม่มี) + จูนค่าแนะนำ + แก้ Radmin VPN อัตโนมัติ |
| [`scripts/macos-install-and-apply-warp.sh`](scripts/macos-install-and-apply-warp.sh) | **(macOS)** ติดตั้ง WARP (ผ่าน Homebrew) + จูน BKK + สลับโปรไฟล์ได้ในตัวเดียว |
| [`scripts/generate-mobile-wireguard.ps1`](scripts/generate-mobile-wireguard.ps1) | **(Android / iOS / iPadOS)** สร้างไฟล์ `.conf` แยกคีย์ต่อเครื่อง + **QR Code PNG แบบ Offline** สำหรับแอป WireGuard |
| [`scripts/map-bkk-to-wans.ps1`](scripts/map-bkk-to-wans.ps1) | **สแกน `TTL=3/4` (~15 วิ):** จับคู่ IP `188.114.96–99.x` เข้ากับสาย WAN จริงของหอพักเฉพาะ LAN IP ของเครื่องนั้น (ทั้ง `:500` และ `:2408`) |
| [`scripts/switch-route.ps1`](scripts/switch-route.ps1) | **สวิตช์เลือกสาย WAN แบบจงใจ:** รองรับ `-Profile BKK-Best-Now` (ยิง Real UDP 20Hz คัดสายเสียทิ้งและเลือกสายที่ Loss ต่ำสุด), `BKK-WAN1/2/3`, `BKK-Primary`, `BKK-Backup`, และ `SIN-MASQUE` |
| [`scripts/auto-tune-best-route.ps1`](scripts/auto-tune-best-route.ps1) | **สคริปต์ Auto-Tune ครบวงจร:** สแกน IP → คัดกรองพอร์ต → เทส Real UDP 10Hz + เช็ก log `NetworkDegraded` → เลือกเส้นทางที่ดีที่สุดอัตโนมัติ (ใช้ได้กับทุกหอ/ทุก ISP) |
| [`scripts/check-nat-multiwan.ps1`](scripts/check-nat-multiwan.ps1) | ตรวจจับ **Multi-WAN `both-addresses` / Symmetric NAT** + เทส UDP แยกทีละสาย WAN ด้วย RFC 5389 STUN |
| [`scripts/discover-endpoints.ps1`](scripts/discover-endpoints.ps1) | สแกน 220 IP Cloudflare (Phase 1) + เทส Baseline Ping 3 นาที (`-RunBaseline`) + คัดกรอง Handshake/Port (Phase 2) |
| [`scripts/benchmark-routes.ps1`](scripts/benchmark-routes.ps1) | ทดสอบ 6 เส้นทาง (เส้นทางละ 3 นาที) + เช็ก `NetworkDegraded` ใน Log + จัดอันดับอัตโนมัติ |
| [`scripts/benchmark-gaming-udp.ps1`](scripts/benchmark-gaming-udp.ps1) | จำลองแพ็กเก็ตเกมจริง (Valorant / Discord Voice) ด้วย **Real UDP STUN 10Hz** (1,200 แพ็กเก็ต/เส้นทาง) |
| [`scripts/monitor-gaming-live.ps1`](scripts/monitor-gaming-live.ps1) | **Live Gaming Monitor แบบ Zero-Impact (< 1 Kbps):** เฝ้าดู Gateway + `1.1.1.1` + WARP stats ระหว่างเล่นเกมและบันทึก CSV ลง `./results/` โดยไม่รบกวนเกม |

---

## การสลับเส้นทางสำรอง / ยกเลิกการจูน (Rollback)

```powershell
# เลือกสาย WAN ที่โล่งและ Loss ต่ำที่สุด ณ เวลานั้นอัตโนมัติ (แนะนำ)
.\scripts\switch-route.ps1 -Profile BKK-Best-Now

# สลับสาย WAN แบบจงใจ (หลังแมปแล้ว)
.\scripts\switch-route.ps1 -Profile BKK-WAN1
.\scripts\switch-route.ps1 -Profile BKK-WAN2

# กลับไปใช้ค่าเริ่มต้นของ Cloudflare (MASQUE Auto)
.\scripts\switch-route.ps1 -Profile SIN-MASQUE
```

---

## ทริคเพิ่มเติมสำหรับคนเล่นเกมในหอ

- **ตั้งจำกัดสปีดดาวน์โหลดใน Steam / Riot Client / Browser ไว้ที่ `70–80 Mbps` (`8–10 MB/s`):** เนื่องจากเราเตอร์หอพักล็อกสปีดต่อห้องไว้ที่ ~100 Mbps แบบไม่มี SQM การเว้นช่องว่าง ~20% จะช่วยกันไม่ให้เกิด Latency Spike (`100–178 ms`) เวลาโหลดแพตช์พร้อมเล่นเกม
- **ใน Valorant:** แนะนำตั้ง **Settings → General → Network Buffering = `Moderate`** (+7.8 ms) เพื่อซับ jitter เล็กๆ และแพ็กเก็ตหล่นเดี่ยวๆ ช่วงพีคโดยไม่เสียเปรียบการยิง
- **ห้าม Split Tunnel เอา Valorant ออกนอก WARP:** เพราะเกมสุ่ม IP เซิร์ฟเวอร์ใหม่ทุกแมตช์ ถ้าวิ่งตรงแล้วแฮชไปตกสาย WAN ที่บล็อก UDP (`58.64.111.x`) จะค้างหน้าโหลดแมพ/โดนแบน AFK หรือโดนดีดไปเซิร์ฟมุมไบได้
- **เปิด Cloudflare WARP ค้างไว้ตลอดเวลา:** และกด `[2]` (`BKK-Best-Now`) ใน `START.bat` ก่อนเข้าเกมช่วงหัวค่ำเพื่อให้ระบบเลือกสาย WAN ที่โล่งที่สุด ณ เวลานั้นให้อัตโนมัติ

---

## รายงานฉบับเต็ม & ข้อมูลดิบ

- รายงานการตรวจสอบเครือข่าย (Black-Box Network Probing), ผล Benchmark **Off-Peak vs Peak Hour**, ผล Monitor เล่น Valorant จริง 31 นาที, และข้อเสนอแนะถึงแอดมินหอพัก: **[`docs/NETWORK_AUDIT_REPORT.md`](docs/NETWORK_AUDIT_REPORT.md)**
- ข้อมูล CSV ผลทดสอบทั้งหมด: ดูได้ในโฟลเดอร์ [`data/`](data/)

## License

MIT License — สามารถนำไปใช้ซ้ำ ปรับแก้ หรือแชร์ให้เพื่อนร่วมหอได้อิสระครับ
