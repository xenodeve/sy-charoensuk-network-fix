# S.Y. Charoensuk Network Fix (Cloudflare WARP BKK Tuning)

ชุดสคริปต์และคู่มือแก้ปัญหาเน็ตหอพัก **S.Y. Charoensuk** (รวมถึงหอพัก/เครือข่ายอื่นที่มีปัญหา **Multi-WAN Load Balancing สลับ IP กลางอากาศ**, **Discord Voice ติด `RTC Connecting`**, **Roblox ติด `Timeout`**, และ **Packet Loss ออกต่างประเทศ ~7%**) ด้วยการจูน **Cloudflare WARP (WireGuard → Bangkok `BKK` UDP Port `500`)**

> **ใครที่โดนผลกระทบหนักที่สุดบนเน็ตหอเดิม?**
> **Valorant, เกมแนว FPS (CS2, Apex, Overwatch ฯลฯ) และโปรแกรมที่ใช้เซิร์ฟเวอร์ต่างประเทศแบบ Real-time วินาทีต่อวินาที** โดนหนักที่สุดครับ — บนเน็ตหอเดิมมี **Packet Loss ออกสิงคโปร์แทบตลอด (`6.67%–7.22%` แม้เวลาตี 2)** บวกกับการสลับ IP กลางอากาศจากระบบ Multi-WAN ทำให้ **ไม่สามารถเล่นหรือใช้งานจริงได้เลย** (ยิงไม่โดน, วาร์ป, หลุด, เสียง Discord ขาด/ต่อไม่ติด)

> **ที่มาของวิธีแก้ (Black-Box Network Reverse Engineering):**
> เนื่องจากเราไม่มีสิทธิ์เข้าดูตั้งค่าเราเตอร์กลางของหอพัก จึงใช้วิธี **Reverse Engineering โครงสร้างเครือข่ายจากข้อมูลวัดผลจริง** (สแกน 220 IP, Ping ขนาน 180 วิ, วิเคราะห์ลำดับ Latency ทีละมิลลิวินาทีจาก Waveform, แกะ Log `NetworkDegraded` ของ WARP, และยิง Real UDP STUN 10Hz จำลองเกม FPS) จนพบต้นตอทั้งหมดและออกแบบชุดแก้ที่ตรงจุด 100% — อ่านรายละเอียดครบใน [`docs/NETWORK_AUDIT_REPORT.md`](docs/NETWORK_AUDIT_REPORT.md)

> **ผลลัพธ์จริงที่วัดได้ก่อน vs หลังใช้ชุดจูนนี้:**
> - **Discord Voice & Roblox:** จากเข้าไม่ได้ (`RTC Connecting` / `Timeout`) → **ใช้งานได้ปกติ 100%**
> - **Packet Loss เกม/สิงคโปร์ (Real UDP 10Hz):** จาก `6.67%–7.22%` → **`0.00%`** (0 Spike > 80ms จาก 1,200 แพ็กเก็ต)
> - **Unloaded Median Latency:** จาก `33.1 ms` (แกว่ง 6 ↔ 37 ms) → **`8.8 ms`** (เร็วขึ้น 3.76 เท่า)
> - **Download Bufferbloat (P95):** จาก `110.66 ms` (พุ่งสุด `287.9 ms`) → **`60.73 ms`**
> - **ความเร็ว:** ยังวิ่งเต็มท่อ ~**`100 / 100 Mbps`** (ฟรี 100% ไม่ต้องจ่ายค่า VPN/ExitLag)

---

## Quick Start (เลือกได้ 2 แบบ — Windows)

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
| [`scripts/install-and-apply-warp.ps1`](scripts/install-and-apply-warp.ps1) | ติดตั้ง Cloudflare WARP (ถ้ายังไม่มี) + จูนค่าแนะนำ (`188.114.98.1:500`) ให้จบในครั้งเดียว |
| [`scripts/auto-tune-best-route.ps1`](scripts/auto-tune-best-route.ps1) | **สคริปต์ Auto-Tune ครบวงจร:** สแกน 220 IP → คัดกรองพอร์ต → เทส Real UDP 10Hz + เช็ก log `NetworkDegraded` → **เลือกและตั้งค่าเส้นทางที่ดีที่สุดให้อัตโนมัติ** (ใช้ได้กับทุกหอ/ทุก ISP) |
| [`scripts/discover-endpoints.ps1`](scripts/discover-endpoints.ps1) | สแกน 220 IP Cloudflare (Phase 1) + เทส Baseline Ping 3 นาที (`-RunBaseline`) + คัดกรอง Handshake/Port (Phase 2) |
| [`scripts/switch-route.ps1`](scripts/switch-route.ps1) | สลับเส้นทางเร็วระหว่าง `BKK-Primary` (`188.114.98.1:500`), `BKK-Backup` (`188.114.99.200:2408`) และ `SIN-MASQUE` (ค่าเริ่มต้นที่เสถียร) |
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

- **ตั้งจำกัดสปีดดาวน์โหลดใน Steam / Riot Client / Browser ไว้ที่ `70–80 Mbps` (`8–10 MB/s`):** เนื่องจากเราเตอร์หอพักล็อกสปีดต่อห้องไว้ที่ ~100 Mbps แบบไม่มี SQM การเว้นช่องว่าง ~20% จะช่วยกันไม่ให้เกิด Latency Spike (`100–178 ms`) เวลาโหลดแพตช์พร้อมเล่นเกม
- **เปิด Cloudflare WARP ค้างไว้ตลอดเวลา:** นอกจากแก้ Discord/Roblox แล้วยังทำให้เว็บทั่วไปโหลดไวและนิ่งกว่าเน็ตหอปกติเกือบ 4 เท่า

---

## รายงานฉบับเต็ม & ข้อมูลดิบ

- รายงานวิเคราะห์โครงสร้างพื้นฐาน (Infrastructure Forensics) และผล Benchmark ครบทั้ง 5 เฟส: **[`docs/NETWORK_AUDIT_REPORT.md`](docs/NETWORK_AUDIT_REPORT.md)**
- ข้อมูล CSV ผลทดสอบทั้งหมด: ดูได้ในโฟลเดอร์ [`data/`](data/)

## License

MIT License — สามารถนำไปใช้ซ้ำ ปรับแก้ หรือแชร์ให้เพื่อนร่วมหอได้อิสระครับ
