# S.Y. Charoensuk Network Fix (Cloudflare WARP BKK Tuning)

ชุดสคริปต์และคู่มือแก้ปัญหาเน็ตหอพัก **S.Y. Charoensuk** (รวมถึงหอพัก/เครือข่ายอื่นที่มีปัญหา **Discord Voice ติด `RTC Connecting`**, **Roblox ติด `Timeout`**, **Valorant โดนดีดไปเซิร์ฟมุมไบ / เสี่ยงค้างโหลดแมพ AFK**, และ **Bufferbloat ตอนโหลดเต็มสปีด**) ด้วยการจูน **Cloudflare WARP (WireGuard → Bangkok `BKK`) + ระบบเลือกสาย WAN อัตโนมัติ (`TTL=3/4` + `BKK-Best-Now`)**

> **ทำไมต้องใช้ชุดจูนนี้? (ผลตรวจสอบจากข้อมูลจริง):**
> - **ต้นตอที่ยืนยันได้จาก Multi-STUN + `TTL=3/4` Fingerprinting:** หอพักใช้ **Multi-WAN Load Balancing แบบ `both-addresses` (Hash จาก `src-ip + dst-ip`)** โดยพบ 3 สาย WAN ที่ต่อ WireGuard ได้ (`100.98.160.1`, `100.97.224.1`, `10.168.122.69`) **และสาย `hop4:58.64.111.49/.51` ที่ยืนยันว่าบล็อก/Drop WireGuard Handshake** *(ส่วน UDP ทั่วไปยังไม่ได้เทสแยก)*
> - **ข้อดีจริงของ WARP (`BKK`) + `BKK-Best-Now` (เทียบอย่างตรงไปตรงมา):**
>   - **แก้ปัญหาไม่ต้องลุ้นว่าปลายทางจะแฮชไปตกสายที่มีปัญหา:** จบอาการ Discord (`RTC Connecting`), Roblox (`Timeout`), และ Valorant โดนดีดไปเซิร์ฟมุมไบ (ห้ามใช้ค่าเริ่มต้น `SIN` เพราะตอน 2 ทุ่มพังหนักถึง `116.5 ms` / `9.42%` UDP loss!)
>   - **ทำไมต้องใช้ `BKK-Best-Now` + Auto-Scheduler แทนการปัก IP เดียวตายตัว:** ช่วงพีค 20:30 น. เส้น `98.1:500` แกว่งกว่าไม่ใช้ WARP (`P95 115.5 ms`, 48 Spike >120ms vs หอตรง `P95 94.2 ms`, 27 Spike, `0.83%` STUN loss) **แต่** เส้น `99.200:2408` ทำ **P95 `45.1 ms` / `0` Spike >120ms** (นิ่งกว่าหอตรงเกือบ 2 เท่า แม้ Raw STUN loss ช่วง 20:41 จะ `2.58%` และลงเหลือ `0.00%` ตอน 21:20) — พอมีระบบเลือกสายอัตโนมัติ (กันลูป Event 10000 + ไม่ตัดตอนเล่นเกมหรือคุย Discord Voice) จึงได้สาย WAN ที่โล่งที่สุดตามเวลาจริงเสมอ
>   - **ผล Monitor เล่น Valorant จริง ~34 นาทีช่วงพีค (`21:27:24–22:01:08`, `N=1,008` ตัวอย่าง):** ปิงอุโมงค์เข้าไทย **`4.5 ms`** (P95 `9 ms`, `0` Drop, `0` Spike ≥ 20ms), สถานะ `healthy` **94.6%** (`954/1,008`; โดย `699/1,008` หรือ `69.3%` มี `EstLoss = 0.00%` และอีก 255 แถวอยู่ในช่วง `0.01%–2.00%`), ในเกมลงสิงคโปร์ตลอด **`35–37 ms` / `0%` Packet Loss**

---

## Quick Start (เปิด Hub กลาง — ง่ายที่สุด!)

**ดับเบิลคลิกไฟล์ [`START.bat`](START.bat)** (หรือรัน `.\start.ps1` ใน PowerShell) เพื่อเปิดหน้าเมนูรวม **Control Hub** ที่เลือกใช้งานทุกฟีเจอร์ได้จากที่เดียว:
- `[1]` ติดตั้ง & จูน Cloudflare WARP บน Windows แบบ Adaptive (`BKK-Best-Now`)
- `[2]` **Quick-Pick Cleanest Dorm WAN Right Now (`BKK-Best-Now`) [แนะนำใช้งานประจำวัน]:** สแกน `TTL=3/4` แยกสาย WAN ของหอพักสำหรับเครื่องคุณ → คัดสายที่บล็อก WireGuard ทิ้ง → ยิง Real UDP 20Hz เทียบทั้ง `:500` และ `:2408` (หยุดเร็วอัตโนมัติถ้าเจอเส้น `0%` loss / P95 < 45ms) → **สลับไปสาย WAN ที่โล่งและ Loss ต่ำที่สุด ณ เวลานั้น**
- `[3]` สลับสาย WAN แบบจงใจ (`BKK-WAN1` / `BKK-WAN2` / `BKK-WAN3` / `SIN-MASQUE`)
- `[4]` รีแมปสาย WAN ใหม่ด้วย `TTL=3/4` (~15 วิ)
- `[5]` ติดตั้ง / ถอน **Auto-Scheduler** (Logon + Event 10000, มี OS Mutex + Cooldown 10 นาที + กันหลุดกลางเกม/ไมค์)
- `[6]` เปิด **Passive Watchdog** (ค่าเริ่มต้น Alert-Only แจ้งเตือนผ่าน Windows Tray; รองรับ `-AutoSwitch` เมื่อว่าง)
- `[7]` สร้างโปรไฟล์ WireGuard + **QR Code แบบ Local** สำหรับ **Android / iPad / iPhone**
- `[8–10]` Auto-Tune ครบทุก Subnet (~7 นาที), ตรวจ Multi-WAN STUN, และ Benchmark ระดับละเอียด
- `[11–12]` เช็กสถานะสด (`colo=BKK` / Ping) และเปิดคู่มือ/รายงาน

---

## หรือรันคำสั่งแยกโดยตรง (CLI)

### แบบที่ 1: คนอยู่หอ S.Y. Charoensuk (ติดตั้ง + รัน `BKK-Best-Now` หาสาย WAN ที่ดีที่สุดให้อัตโนมัติ)
1. เปิด **PowerShell** (แนะนำคลิกขวา → **Run as Administrator** เพื่อตั้ง `CloudflareWARP` Service เป็น Automatic, ปรับ Metric ของ Radmin VPN และรองรับ `-InstallScheduler`)
2. รันคำสั่ง:
   ```powershell
   powershell -NoProfile -ExecutionPolicy Bypass -File ".\scripts\install-and-apply-warp.ps1"
   ```
   *(เพิ่ม `-InstallScheduler` ต่อท้ายหากต้องการเปิด Task Scheduler อัตโนมัติด้วยเลย หรือระบุ `-Endpoint "188.114.99.200:2408"` หากต้องการปัก Endpoint เอง)*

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
| [`scripts/install-and-apply-warp.ps1`](scripts/install-and-apply-warp.ps1) | **(Windows)** ติดตั้ง Cloudflare WARP + แก้ Radmin VPN + รัน **`BKK-Best-Now`** อัตโนมัติ (รองรับ `-InstallScheduler`) |
| [`scripts/install-auto-scheduler.ps1`](scripts/install-auto-scheduler.ps1) | **ติดตั้ง/ถอน Windows Task Scheduler:** รัน `BKK-Best-Now` อัตโนมัติตอน Logon & Network Change (`Event 10000`) ผ่านตัวกันลูป *(หมายเหตุ: หากย้ายโฟลเดอร์ Repo ให้รันสคริปต์นี้ซ้ำเพื่ออัปเดต path)* |
| [`scripts/auto-run-guard.ps1`](scripts/auto-run-guard.ps1) | **ตัวกันลูปและกันหลุดกลางเกม:** กรอง virtual adapter (`CloudflareWARP`), ล็อกไฟล์ + Cooldown 10 นาที, เช็กโปรเซสเกม และเช็กไมโครโฟนที่เปิดใช้งานอยู่ของ Discord/Zoom/Teams ผ่าน Windows `ConsentStore` |
| [`scripts/warp-watchdog.ps1`](scripts/warp-watchdog.ps1) | **Passive Watchdog (< 1 Kbps):** แจ้งเตือนผ่าน Windows Notification เมื่อ WARP แย่เกิน 60 วิ (ค่าเริ่มต้น Alert-Only; รองรับ `-AutoSwitch` เฉพาะตอนไม่ได้เล่นเกม/ไม่ใช้ไมค์ และรอสลับให้หลังจบแมตช์อัตโนมัติ) |
| [`scripts/macos-install-and-apply-warp.sh`](scripts/macos-install-and-apply-warp.sh) | **(macOS)** ติดตั้ง WARP (ผ่าน Homebrew) + จูน BKK + สลับโปรไฟล์ได้ในตัวเดียว |
| [`scripts/generate-mobile-wireguard.ps1`](scripts/generate-mobile-wireguard.ps1) | **(Android / iOS / iPadOS)** สร้างไฟล์ `.conf` แยกคีย์ต่อเครื่อง + **QR Code PNG แบบ Offline** สำหรับแอป WireGuard |
| [`scripts/map-bkk-to-wans.ps1`](scripts/map-bkk-to-wans.ps1) | **สแกน `TTL=3/4` (~15 วิ):** จับคู่ IP `188.114.96–99.x` เข้ากับสาย WAN จริงของหอพักเฉพาะ LAN IP ของเครื่องนั้น (ทั้ง `:500` และ `:2408`) |
| [`scripts/switch-route.ps1`](scripts/switch-route.ps1) | **สวิตช์เลือกสาย WAN แบบจงใจ:** รองรับ `-Profile BKK-Best-Now` (ยิง Real UDP 20Hz คัดสายเสียทิ้งและเลือกสายที่ Loss ต่ำสุด), `BKK-WAN1/2/3`, `BKK-Primary`, `BKK-Backup`, และ `SIN-MASQUE` |
| [`scripts/auto-tune-best-route.ps1`](scripts/auto-tune-best-route.ps1) | **สคริปต์ Auto-Tune ครบวงจร:** สแกน IP → คัดกรองพอร์ต → เทส Real UDP 10Hz + เช็ก log `NetworkDegraded` → เลือกเส้นทางที่ดีที่สุดอัตโนมัติ (ใช้ได้กับทุกหอ/ทุก ISP) |
| [`scripts/check-nat-multiwan.ps1`](scripts/check-nat-multiwan.ps1) | ตรวจจับ **Multi-WAN `both-addresses` / Symmetric NAT** + เทส UDP แยกทีละสาย WAN ด้วย RFC 5389 STUN |
| [`scripts/discover-endpoints.ps1`](scripts/discover-endpoints.ps1) | สแกน 220 IP Cloudflare (Phase 1) + เทส Baseline Ping 3 นาที (`-RunBaseline`) + คัดกรอง Handshake/Port (Phase 2) |
| [`scripts/benchmark-routes.ps1`](scripts/benchmark-routes.ps1) | ทดสอบ 6 เส้นทาง (เส้นทางละ 3 นาที) + เช็ก `NetworkDegraded` ใน Log + **ตั้งค่าเส้นทางที่ชนะให้อัตโนมัติ** (หรือ rollback กลับ MASQUE) |
| [`scripts/benchmark-gaming-udp.ps1`](scripts/benchmark-gaming-udp.ps1) | จำลองแพ็กเก็ตเกมจริง (Valorant / Discord Voice) ด้วย **Real UDP STUN 10Hz** (1,200 แพ็กเก็ต/เส้นทาง) + **ตั้งค่าเส้นทางที่ชนะให้อัตโนมัติ** |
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
