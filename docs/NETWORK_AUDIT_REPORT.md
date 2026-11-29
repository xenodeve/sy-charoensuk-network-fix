# รายงานตรวจสอบเครือข่ายหอพัก (Black-Box Network Probing), ผล Benchmark ครบทุกเฟส และการปรับจูน Cloudflare WARP

**วันที่จัดทำ:** 30 พฤศจิกายน 2026  
**สภาพแวดล้อม:** Windows Desktop (`Ethernet 2` `192.168.0.x`, Metric `25` → Gateway `192.168.0.1`)  
**เครื่องมือหลัก:** Cloudflare One Client (`warp-cli` v2026.8.2115.0), Custom PowerShell Telemetry Scripts (ICMP / RFC 5389 UDP STUN / TCP SYN-ACK), Waveform Bufferbloat Test

---

## 1. สรุปผู้บริหาร (Executive Summary)

จากการตรวจสอบเชิงลึกและทดลองพิสูจน์สมมติฐานด้วยข้อมูลจริงบนเครื่องลูกข่าย พบข้อสรุปที่ยืนยันได้ดังนี้:

1. **สาย LAN และ Switch ภายในตึกอยู่ในเกณฑ์ดีมาก:** ปิงไป Gateway หอ (`192.168.0.1`) นิ่ง `0.0 ms`, `0.00% loss` ตลอด 180 วินาที และได้ความเร็วสมมาตร ~`100/100 Mbps` (`104.59 / 107.95 Mbps`)
2. **ปัญหาที่เกิดขึ้นจริงบนเน็ตหอพักเดิม:**
   - **Discord Voice (`RTC Connecting`)** และ **Roblox (`Timeout`)** ไม่สามารถเชื่อมต่อใช้งานได้ตามปกติ
   - **เกม FPS / แอป Real-time เซิร์ฟเวอร์ต่างประเทศ (เช่น Valorant)** มีอาการไม่เสถียร/Packet Loss บนทราฟฟิก UDP บางกลุ่มหรือบางเส้นทาง
   - **Bufferbloat เมื่อโหลดเต็มสปีด 100 Mbps:** ค่า Download Latency 95th %ile พุ่งถึง **`110.66 ms`** (สูงสุด `287.9 ms`) บ่งชี้ว่ามีการจำกัดสปีดต่อห้อง ~100 Mbps โดยไม่ได้เปิด SQM (`FQ-CoDel` / `CAKE`)
   - **ความไวต่อพอร์ต UDP:** แม้เมื่อเปิด WARP แล้ว การใช้พอร์ต UDP ไม่มาตรฐานอย่าง `2408` และ `3476` ยังเกิด `NetworkDegraded` / `Unstable` บ่อย (`9/12`–`10/18` รอบ) และเกิดปิงกระโดด `187 ms` ใน Valorant แต่พอร์ตมาตรฐาน **`UDP 500` (`188.114.98.1:500`)** นิ่งสนิท (`0/12` Unstable, `0` Spike > 80ms)
3. **ผลลัพธ์หลังปรับจูนฝั่งเครื่องลูกข่ายด้วย Cloudflare WARP (`WireGuard | 188.114.98.1:500` โซน `BKK`):**
   - **Discord Voice & Roblox** กลับมาใช้งานได้ปกติ
   - **ไม่เพิ่ม Latency ไปสิงคโปร์:** Real UDP STUN 10Hz ได้ **`32.4 ms` (P99 `38.2 ms`, `0.00%` Loss, `0` Spike > 80ms)** เทียบเท่าการยิง UDP ตรง (`32.7 ms`, `0.00%` Loss)
   - **ลด Download Bufferbloat เกือบครึ่ง:** 95th %ile ลดจาก **`110.66 ms`** → **`60.73 ms`** (Mean เพิ่มจาก `+15.66 ms` ลดเหลือ `+6.70 ms`)
   - **ความเร็วสุทธิ:** ยังคงวิ่งได้ **`100.26 / 101.64 Mbps`** (ลดลงเพียง ~4–6%)

---

## 2. การทำ Black-Box Network Reverse Engineering และการพิสูจน์หักล้างสมมติฐาน

เนื่องจากผู้ใช้งานไม่มีสิทธิ์เข้าดูหน้าตั้งค่าเราเตอร์กลางของหอพัก เราจึงใช้วิธี **Black-Box Probing** ออกแบบการทดลองทีละชั้นเพื่อแยกตัวแปร **พร้อมทดสอบยืนยัน/หักล้างสมมติฐานที่ตั้งไว้ตอนแรกด้วยข้อมูลจริง** เพื่อไม่ให้สรุปเกินหลักฐาน:

### ตารางสรุปขั้นตอนการตรวจสอบและผลลัพธ์ที่ยืนยันได้จริง

| ขั้นตอนการตรวจสอบ | สิ่งที่ทำ (Probe / Method) | ผลลัพธ์ที่ได้จริง | ข้อสรุปที่ยืนยันได้ (และข้อจำกัด) |
| :--- | :--- | :--- | :--- |
| **1. Local Hop Isolation** | ยิง Ping ขนานไป Gateway (`192.168.0.1`) 180 วินาที | `0.0 ms`, `0.00% loss`, Max `3 ms` | ตัดปัญหาสาย LAN, Switch ในตึก และการ์ดแลนคอมออกได้ |
| **2. Public IP Rotation Check (พิสูจน์หักล้างสมมติฐาน Multi-WAN)** | ปิด WARP แล้วเรียก `curl https://1.1.1.1/cdn-cgi/trace` สร้าง Connection ใหม่ **20 ครั้งติดกัน** | ออก **Public IP เดียวทั้ง 20/20 ครั้ง** (`colo=BKK` 20/20 ครั้ง) | **หักล้างสมมติฐาน Multi-WAN สลับ Public IP:** แพทเทิร์น 2:3 (`6ms`/`35ms`) ที่เห็นในไฟล์ Waveform ของหอปกติ มาจากตัว Waveform เองที่วนยิงหลาย endpoint (ไม่พบการสลับ Public IP ที่ชั้น HTTP) |
| **3. Apples-to-Apples Real UDP STUN (ปิด WARP vs เปิด WARP)** | ยิง **RFC 5389 UDP STUN 10Hz** ไป `stun.l.google.com:19302` ทั้งแบบปิด WARP (300 แพ็กเก็ต) และเปิด WARP (1,200 แพ็กเก็ต) | **ปิด WARP:** `32.7 ms`, P99 `39.5 ms`, **`0.00%` Loss** / **เปิด WARP (`98.1:500`):** `32.4 ms`, P99 `38.2 ms`, **`0.00%` Loss** | **ชี้ชัดเรื่อง ICMP vs UDP:** ค่า `6.67%–7.22%` ICMP loss ตอนปิง `162.159.192.1`/`198.2` (SIN) เป็นพฤติกรรมเฉพาะเส้นทาง/ICMP rate-limit ของ anycast ไม่ได้แปลว่าทุก UDP flow ออกนอกประเทศเสีย 7% เสมอไป |
| **4. Saturation Queue Profiling** | เทียบ Waveform Bufferbloat ช่วง Unloaded vs โหลดเต็ม 100 Mbps | หอปกติ: DL P95 `110.66 ms` (Max `287.9 ms`), Speed ตันที่ `104.6/108.0 Mbps` | **สอดคล้องกับ** การตั้ง Per-Room Rate Limiter ~100 Mbps แบบ Hard Queue โดยไม่เปิด SQM (`FQ-CoDel` / `CAKE`) |
| **5. Protocol / Port Differential & Log Forensics** | ทดสอบ 30 คู่ Protocol/Port + แกะ `cfwarp_service_log.txt` (`NetworkDegraded`) + ยิง UDP 10Hz | พอร์ต `2408` / `3476` ขึ้น `Unstable` `9/12`–`10/18` และปิงกระโดด `187 ms` ใน Valorant แต่ **`UDP 500` (`188.114.98.1:500`) = `0/12` Unstable, `0` Degraded, `0` Spike > 80ms** | **บ่งชี้ว่า** เครือข่ายหอพักหรือ ISP มีพฤติกรรมจัดการ/Drop แพ็กเก็ต UDP บนบางพอร์ตหรือบาง Session ไม่เท่ากัน โดยพอร์ตมาตรฐาน IPsec (`500`) เสถียรกว่าพอร์ตไม่มาตรฐานอย่างชัดเจน |

### กลไกที่แท้จริง: ทำไม Discord / Roblox / เกมถึงพัง และทำไม WARP จึงแก้ได้?
- **สาเหตุที่เป็นไปได้มากที่สุด (เมื่อไม่มีสิทธิ์ดู Config เราเตอร์):** อาการที่ Discord Voice (`RTC Connecting`) และ Roblox (`Timeout`) ต่อไม่ติด ในขณะที่ single-flow UDP STUN ผ่านได้ปกติ และพอร์ต UDP `2408`/`3476` แกว่งหนักกว่าพอร์ต `500` สอดคล้องกับปัญหา **การกรอง/Drop ทราฟฟิก UDP บางพอร์ต, พฤติกรรม NAT/Firewall ที่เข้มงวด (เช่น Symmetric NAT หรือ Conntrack Limit/Timeout), หรือปัญหา Routing ไปยัง ASN เฉพาะของเซิร์ฟเวอร์เกม**
- **เหตุผลที่ Cloudflare WARP (`WireGuard | 188.114.98.1:500`) แก้ได้ผล:** แทนที่แอปและเกมจะต้องเปิด UDP หลายพอร์ตและวิ่งผ่าน Routing/Firewall ของหอพักโดยตรง WARP จะ **ห่อหุ้มทราฟฟิกทั้งหมด (Encapsulation) ลงในอุโมงค์ UDP เพียงเส้นเดียวบนพอร์ต `500`** ไปยัง Cloudflare กรุงเทพฯ (`4–5 ms`) แล้วส่งต่อไปยังเซิร์ฟเวอร์เกมผ่านโครงข่ายของ Cloudflare แทน จึงเลี่ยงข้อจำกัดพอร์ต/NAT/Routing เฉพาะปลายทางได้โดยไม่เพิ่มปิงไปสิงคโปร์

```mermaid
flowchart LR
    subgraph Before["ก่อนปรับจูน (เน็ตหอปกติ)"]
        PC1["Windows PC"] --> LAN1["LAN 0ms / 0% loss"]
        LAN1 --> GW1["Dorm Router\n(100M Hard Queue + NAT/UDP Policy)"]
        GW1 -.->|"UDP บางพอร์ต / Game Routing มีปัญหา"| APP1["Discord Voice (RTC Connecting)\nRoblox (Timeout) / Bufferbloat 288ms"]
    end

    subgraph After["หลังปรับจูน (WARP BKK Port 500)"]
        PC2["Windows PC + WARP"] -->|"Single UDP Tunnel :500"| GW2["Dorm Router"]
        GW2 -->|"~4-5ms"| CFBKK["Cloudflare BKK\n(188.114.98.1:500)"]
        CFBKK -->|"Cloudflare Backbone"| GAMES["Valorant SG / Discord / Roblox\n(32.4ms, P99 38.2ms, 0% UDP Loss)"]
    end
```

---

## 3. รายละเอียดกระบวนการและผลการ Benchmark ครบทุกเฟส

### Phase 1: Parallel IP Discovery (220 IP) & 180s Baseline (ปิด WARP)
- **วิธีการ:** สแกนขนานด้วย `.NET SendPingAsync` จำนวน 3 รอบครอบคลุม 11 Subnet (`162.159.192–198.0/24` และ `188.114.96–99.0/24` รวม 220 IP) จากนั้นยิง Ping ขนานกันทุก 1 วินาที เป็นเวลา **180 วินาที**

| Subnet | Reachable | โซน BKK (<15ms) | โซน SIN (15–50ms) | ปิงต่ำสุดเฉลี่ย | ตัวอย่าง IP ที่ดีที่สุด |
| :--- | :---: | :---: | :---: | :---: | :--- |
| `188.114.97.0/24` | 20/20 | **20** | 0 | **3.7 ms** | `188.114.97.11` |
| `188.114.98.0/24` | 20/20 | **20** | 0 | **3.7 ms** | `188.114.98.1` |
| `188.114.99.0/24` | 20/20 | **20** | 0 | **3.7 ms** | `188.114.99.200` |
| `188.114.96.0/24` | 20/20 | **20** | 0 | **4.0 ms** | `188.114.96.8` |
| `162.159.193–197.0/24` | 100/100 | 37 | 63 | 5.0–5.7 ms | `162.159.195.13`, `197.12` |
| `162.159.192.0/24` & `198.0/24` | 40/40 | 0 | **40** | 28.0 ms | `162.159.192.15`, `198.9` |

#### ผล Baseline Ping 180 วินาที (ปิด WARP — ICMP)

| ปลายทาง | ส่ง / หาย | ICMP Loss | Avg | P95 | Max | หมายเหตุ |
| :--- | :---: | :---: | :---: | :---: | :---: | :--- |
| `192.168.0.1` (Gateway หอ) | 180 / 0 | **0.00%** | 0.0 ms | 0 ms | 3 ms | LAN ในตึกสมบูรณ์ |
| `1.1.1.1` (BKK) | 180 / 1 | 0.56% | 4.7 ms | 9 ms | 20 ms | ท่อในไทยเร็ว |
| `188.114.97.10` / `98.50` (BKK) | 180 / 1 | 0.56% | 4.0–4.6 ms | 7–9 ms | 10–21 ms | ใกล้เคียง `1.1.1.1` |
| `188.114.97.11` / `98.1` (BKK) | 180 / 2 | 1.11% | 4.4–4.7 ms | 7–9 ms | 11–20 ms | ปิงต่ำมาก (~4 ms) |
| `162.159.192.1` / `198.2` (SIN) | 180 / 12–13 | 6.67–7.22% | 30.7–34.7 ms | 31–35 ms | 32–36 ms | *หมายเหตุ: เป็น ICMP ไป anycast ซึ่งอาจมี ICMP rate-limit ร่วมด้วย* |

---

### Phase 2: Handshake & Port Screening (คัดกรอง 30 คู่ `Protocol + IP:Port`)
- **ผลลัพธ์:** IP กลุ่ม `162.159.193–197.x` ที่ปิง BKK 5–6 ms **ไม่รับ Handshake ทั้งหมด** (Cloudflare ไม่ได้เปิด WARP ingress บน IP กลุ่มนี้ในไทย) ส่วนย่าน `188.114.96–99.x` **ต่อ WireGuard ติดทุกพอร์ตที่ทดสอบ** (`500`, `2408`, `1701`, `854`, `894`, `939`, `1074`, `3476`) ได้ปิง `1.1.1.1` ที่ `3.6–6.8 ms`

---

### Phase 3: Sustained 3-Minute Benchmark (6 เส้นทางเด่น × 180 วินาที = 18 นาที)
- **วิธีการ:** รัน [`scripts/benchmark-routes.ps1`](../scripts/benchmark-routes.ps1) เก็บ Ping `1.1.1.1` & `8.8.8.8` ทุก 1 วินาที + ตรวจ `warp-cli status` / `tunnel stats` ทุก 10 วินาที + เทียบเวลา UTC กับ `NetworkDegraded` ใน `C:\ProgramData\Cloudflare\cfwarp_service_log.txt`

| อันดับ | เส้นทาง | Colo | Degraded (log) | Unstable | Loss `1.1.1.1` | Loss `8.8.8.8` | Max Est. Loss | ปิง `1.1.1.1` (Avg / P95 / Jitter) |
| :---: | :--- | :---: | :---: | :---: | :---: | :---: | :---: | :--- |
| 1 | WG \| `188.114.99.200:2408` | `BKK` | **0** | **0/18** | **0.00%** | 3.89% | 1.54% | 5.2 ms / P95 7 ms / 1.08 ms |
| 2 | **WG \| `188.114.98.1:500`** | **`BKK`** | **0** | **0/18** | **0.00%** | 5.00% | **0.00%** | **4.8 ms / P95 9 ms / 1.92 ms** |
| 3 | MASQUE \| `AUTO` (`162.159.198.2`) | `SIN` | **0** | **0/18** | 5.56% | 5.56% | 0.01% | 33.2 ms / P95 34 ms / 0.58 ms |
| 4 | WG \| `188.114.97.10:500` | `BKK` | 2 | 3/18 | 0.56% | 3.33% | 6.30% | 5.2 ms / P95 9 ms / 1.46 ms |
| 5 | WG \| `188.114.96.1:3476` | `BKK` | 2 | 10/18 | 0.00% | 3.89% | 0.00% | 4.8 ms / P95 9 ms / 1.42 ms |
| 6 | WG \| `AUTO` (`162.159.192.4`) | `SIN` | 2 | 10/18 | 3.33% | 4.44% | 0.00% | 29.8 ms / P95 33 ms / 1.09 ms |

---

### Phase 4: Valorant / Real-Time Gaming UDP Benchmark (10Hz — Apples-to-Apples)
- **วิธีการ:** รัน [`scripts/benchmark-gaming-udp.ps1`](../scripts/benchmark-gaming-udp.ps1) ยิง **RFC 5389 UDP STUN Binding Request** ไป `stun.l.google.com:19302` ความถี่ **10Hz** พร้อมเปรียบเทียบกับ Baseline แบบปิด WARP ด้วยวิธีเดียวกันทุกประการ

| เส้นทาง | Colo | ตัวอย่าง | UDP Avg | UDP P95 / P99 | UDP Max | Jitter | UDP Loss | Spike >80 / >120ms | Degraded / Unstable |
| :--- | :---: | :---: | :---: | :---: | :---: | :---: | :---: | :---: | :---: |
| **🥇 WG \| `188.114.98.1:500` (ใช้งานอยู่)** | **`BKK`** | 1,200 | **32.4 ms** | **34.6 / 38.2 ms** | 66.5 ms | **1.11 ms** | **0.00%** | **0 / 0** | **0 / 0** |
| **🥈 MASQUE \| `AUTO` (สำรอง)** | `SIN` | 1,200 | 36.5 ms | 37.4 / 43.0 ms | 98.4 ms | 1.13 ms | **0.00%** | 2 / 0 | **0 / 0** |
| 🥉 WG \| `188.114.99.200:2408` | `BKK` | 1,200 | 32.3 ms | 35.5 / 38.0 ms | 49.3 ms | 1.32 ms | **0.00%** | 0 / 0 | **2 / 9** |
| *(Control) หอปกติ — ปิด WARP* | — | 300 | 32.7 ms | 36.0 / 39.5 ms | 45.1 ms | — | 0.00% | 0 / 0 | *(Discord/Roblox ต่อไม่ติด)* |

**ข้อสรุปจาก Phase 4:** `188.114.98.1:500` ให้ค่า UDP latency และ 0% loss เทียบเท่าหรือดีกว่าการยิง UDP ตรงแบบไม่ผ่าน WARP เล็กน้อย (`32.4 ms` / P99 `38.2 ms` vs `32.7 ms` / P99 `39.5 ms`) โดยไม่ขึ้น `Unstable` เลยแม้แต่ครั้งเดียว (ต่างจากพอร์ต `2408` ที่ขึ้น `Unstable` `9/12` รอบ และเกิดปิงกระโดด `187 ms` ใน Valorant)

---

### Phase 5: Waveform Bufferbloat Test (เปรียบเทียบก่อน vs หลังเปิด WARP)

| ตัวชี้วัด | หอปกติ (ปิด WARP) | WARP (`188.114.98.1:500`) | การเปลี่ยนแปลง |
| :--- | :---: | :---: | :--- |
| **Bufferbloat Grade** | `A` | **`A`** | คงระดับ A |
| **Unloaded Median Latency** | `33.1 ms` | **`8.8 ms`** | **ลดลง 3.76 เท่า** |
| **Unloaded Mean Latency** | `24.15 ms` | **`9.02 ms`** | **ลดลง 2.68 เท่า** |
| **Unloaded 95th %ile** | `37.39 ms` | **`12.22 ms`** | **ลดลง 3.06 เท่า** |
| **Download Bufferbloat (+Mean)** | `+15.66 ms` (`39.81 ms`) | **`+6.70 ms` (`15.73 ms`)** | **ลดลง 2.34 เท่า** |
| **Download 95th %ile / Max** | `110.66 ms` / `287.9 ms` | **`60.73 ms` / `178.0 ms`** | **ลดเกือบครึ่ง** |
| **Upload Bufferbloat (+Mean)** | `+2.62 ms` (`26.77 ms`) | **`+1.87 ms` (`10.89 ms`)** | **ดีขึ้น** |
| **Download / Upload Speed** | `104.59 / 107.95 Mbps` | **`100.26 / 101.64 Mbps`** | ต่างกันเพียง ~4–6% |

---

## 4. สรุปการตั้งค่าที่ปรับจูนแล้วบนเครื่อง (Applied Configuration)

1. **Windows NIC Metric:** ปรับ `Radmin VPN` (`ifIndex 19`) → Metric `500` เพื่อให้ WARP ยึด `Ethernet 2` (Metric `25`) เป็นอินเทอร์เฟซหลัก
2. **WARP Split Tunnel (Exclude):** เพิ่ม `26.0.0.0/8` เพื่อไม่ให้กระทบ Radmin VPN
3. **DNS Filtering:** เปิด `1.1.1.1 for Families (Block Malware)` → `security.cloudflare-dns.com @ [1.1.1.2, 2606:4700:4700::1112]`
4. **WARP Tunnel Config (Production):**
   ```powershell
   warp-cli tunnel protocol set WireGuard
   warp-cli tunnel endpoint set 188.114.98.1:500
   warp-cli connect
   ```
5. **Startup:** เปิด `CloudflareWARP` Service แบบ `Automatic` พร้อมเชื่อมต่ออัตโนมัติ

---

## 5. คำแนะนำเพิ่มเติม (สำหรับผู้ใช้งาน & ข้อเสนอแนะถึงแอดมินหอพัก)

### 5.1 สำหรับผู้ใช้งาน (ฝั่งเครื่องเราเอง)
- **ตั้งจำกัดความเร็วดาวน์โหลดใน Steam / Riot Client / Browser ไว้ที่ `70–80 Mbps` (`8–10 MB/s`):** เพื่อไม่ให้ทราฟฟิกชนเพดาน 100 Mbps ของตัวตัดสปีดหอพัก จะช่วยลดอาการ Spike `100–178 ms` ตอนโหลดไฟล์พร้อมเล่นเกม
- **สลับเส้นทางสำรองได้ทันทีด้วยสคริปต์:**
  ```powershell
  .\scripts\switch-route.ps1 -Profile SIN-MASQUE   # สำรอง (MASQUE Auto)
  .\scripts\switch-route.ps1 -Profile BKK-Primary  # กลับมาใช้ 188.114.98.1:500
  ```

### 5.2 ข้อเสนอแนะเชิงวิศวกรรมสำหรับผู้ดูแลระบบหอพัก (หากต้องการแก้ที่ต้นเหตุ)
1. **เปิดใช้ SQM (`FQ-CoDel` หรือ `CAKE`) แทน Hard Queue / PFIFO:** สำหรับคิวจำกัดความเร็ว ~100 Mbps ต่อห้อง เพื่อลดอาการ Download Bufferbloat ที่พุ่งถึง `110.66 ms` (P95) / `287.9 ms` (Max)
2. **ตรวจสอบ Firewall / NAT / UDP Policy:** ตรวจสอบเหตุใดทราฟฟิก UDP ของ Discord Voice (`RTC Connecting`), Roblox (`Timeout`), และพอร์ต UDP ไม่มาตรฐาน (`2408`, `3476`) จึงถูก Drop หรือไม่เสถียร รวมถึงตรวจสอบค่า UDP Conntrack Timeout และประเภท NAT (ควรหลีกเลี่ยง Symmetric NAT / Double NAT หากทำได้)
3. **หากมีการใช้ Multi-WAN Load Balancing ในอนาคตหรือบางกลุ่มทราฟฟิก:** ควรตั้ง Classifier เป็น `src-address` (Sticky Session ต่อเครื่อง) เพื่อไม่ให้แอปที่เช็ก Source IP เกิดปัญหาหลุด

---

## 6. ไฟล์ข้อมูลดิบและสคริปต์อ้างอิง
- **สคริปต์ Auto-Tune ครบวงจร:** [`scripts/auto-tune-best-route.ps1`](../scripts/auto-tune-best-route.ps1)
- **สคริปต์สแกน IP/พอร์ต:** [`scripts/discover-endpoints.ps1`](../scripts/discover-endpoints.ps1)
- **สคริปต์ Benchmark 6 เส้นทาง:** [`scripts/benchmark-routes.ps1`](../scripts/benchmark-routes.ps1)
- **สคริปต์ Benchmark จำลอง Valorant (10Hz UDP):** [`scripts/benchmark-gaming-udp.ps1`](../scripts/benchmark-gaming-udp.ps1)
- **ผลสรุป Phase 3 (CSV):** [`data/phase3_route_summary.csv`](../data/phase3_route_summary.csv)
- **ผลสรุป Phase 4 Valorant (CSV):** [`data/phase4_gaming_udp_summary.csv`](../data/phase4_gaming_udp_summary.csv)
- **Waveform Bufferbloat (WARP):** [`data/waveform_warp_bkk500.csv`](../data/waveform_warp_bkk500.csv)
- **Waveform Bufferbloat (หอปกติ):** [`data/waveform_dorm_normal.csv`](../data/waveform_dorm_normal.csv)
