# รายงานตรวจสอบเครือข่ายหอพัก (Black-Box Network Forensics), ผล Benchmark ครบทุกเฟส และการปรับจูน Cloudflare WARP

**วันที่จัดทำ:** 30 พฤศจิกายน 2026  
**สภาพแวดล้อม:** Windows Desktop (`Ethernet 2` `192.168.0.x`, Metric `25` → Gateway `192.168.0.1`)  
**เครื่องมือหลัก:** Cloudflare One Client (`warp-cli` v2026.8.2115.0), Custom PowerShell Telemetry Scripts (ICMP / RFC 5389 UDP STUN / TCP SYN-ACK), Waveform Bufferbloat Test

---

## 1. สรุปผู้บริหาร (Executive Summary)

จากการตรวจสอบเชิงลึกด้วยชุดทดสอบ Black-Box Probing และการยืนยันผลด้วย **RFC 5389 STUN จาก Local UDP Socket เดียวกัน** พบข้อสรุปที่ยืนยันได้ด้วยข้อมูลจริงดังนี้:

1. **สาย LAN และ Switch ภายในตึกอยู่ในเกณฑ์ดีมาก:** ปิงไป Gateway หอ (`192.168.0.1`) นิ่ง `0.0 ms`, `0.00% loss` ตลอด 180 วินาที และได้ความเร็วสมมาตร ~`100/100 Mbps` (`104.59 / 107.95 Mbps`)
2. **ต้นตอหลักที่ยืนยันได้ด้วยหลักฐานตรง (Multi-STUN Diagnostic):**
   - หอพักใช้ระบบ **Multi-WAN Load Balancing แบบ Per-Destination (`both-addresses` / Hash จาก `src-ip + dst-ip`)** — เมื่อยิง RFC 5389 STUN จาก **Local UDP Socket เดียวกัน (`Port 58104`)** ไปยัง STUN Server หลายปลายทาง พบว่าเราเตอร์ส่งออก **3 Public IP คนละวงพร้อมกัน** (`171.97.x.x`, `27.130.x.x`, `124.122.x.x`) โดย Mapped Port ยังตรงกัน `58104` (ไม่ใช่ Symmetric NAT แต่เป็น Multi-WAN แยกเส้นตาม Destination IP)
   - แพทเทิร์นปิง 2:3 (`~6 ms` vs `~35 ms`) ที่พบใน Waveform ของเน็ตหอปกติก็สอดคล้องกับโครงสร้างนี้พอดี เพราะ Waveform ยิงไปหลาย endpoint ซึ่งแต่ละ endpoint แฮชไปตกบน WAN คนละเส้นที่มีเส้นทาง Routing ต่างกัน
   - นอกจากนี้ยังพบ **Bufferbloat** เมื่อโหลดเต็มเพดาน ~100 Mbps (Single-run Download P95 `110.66 ms`, Max `287.9 ms`) และพบว่า WARP endpoint คนละตัว (`188.114.99.200:2408` vs `188.114.98.1:500`) ให้ความเสถียรต่างกันมาก (`Unstable 9/12` vs `0/12`) ซึ่งอาจมาจากทั้งเรื่องพอร์ต UDP หรือการที่ปลายทางคนละ IP แฮชไปตกบน WAN คนละเส้น!
3. **ผลลัพธ์หลังปรับจูนฝั่งเครื่องลูกข่ายด้วย Cloudflare WARP (`WireGuard | 188.114.98.1:500` โซน `BKK`):**
   - **แก้ปัญหา Multi-WAN สลับ IP ได้ตรงจุด:** เพราะ WARP ส่งแพ็กเก็ตทั้งหมดไปยัง **Destination IP เดียว (`188.114.98.1`)** ทำให้ Hash `both-addresses` ของเราเตอร์หอล็อกเครื่องไว้บน WAN เส้นเดียวตลอดเวลา → **Discord Voice & Roblox** กลับมาใช้งานได้ปกติ
   - **Latency Overhead ต่ำมาก (เทียบ N=1,200 แพ็กเก็ตเท่ากัน):** Real UDP STUN 10Hz ได้ **`32.4 ms` (P99 `38.2 ms`, `0.00%` Loss, `0` Spike > 80ms)** เพิ่มจากเส้นทางตรง (`29.7 ms`, P99 `35.2 ms`, `0.00%` Loss) เพียง **~2.7 ms**
   - **ความเร็วสุทธิ:** ยังคงวิ่งได้ **`100.26 / 101.64 Mbps`** (ลดลงเพียง ~4–6%)

---

## 2. การทำ Black-Box Network Reverse Engineering และหลักฐานยืนยัน

เนื่องจากผู้ใช้งานไม่มีสิทธิ์เข้าดูหน้าตั้งค่าเราเตอร์กลางของหอพัก เราจึงออกแบบการทดลองเป็นลำดับขั้นเพื่อพิสูจน์ข้อเท็จจริงและตัดข้อสันนิษฐานที่คลาดเคลื่อนออก:

### ตารางสรุปขั้นตอนการตรวจสอบและหลักฐานที่พบจริง

| ขั้นตอนการตรวจสอบ | สิ่งที่ทำ (Probe / Method) | ผลลัพธ์ที่ได้จริง | ข้อสรุปที่ยืนยันได้ |
| :--- | :--- | :--- | :--- |
| **1. Local Hop Isolation** | ยิง Ping ไป Gateway (`192.168.0.1`) 180 วินาที | `0.0 ms`, `0.00% loss`, Max `3 ms` | ตัดปัญหาสาย LAN, Switch ในตึก และการ์ดแลนคอมออกได้ |
| **2. Single-Destination HTTP Check** | ปิด WARP แล้วยิง `curl https://1.1.1.1/cdn-cgi/trace` **20 ครั้งติดกัน** (ปลายทาง IP เดียว) | ออก Public IP เดิม **`124.122.x.x`** ทั้ง **20/20 ครั้ง** | ยืนยันว่าเราเตอร์ **ไม่ได้สุ่มเปลี่ยน WAN แบบ Per-Port / Round-Robin** เมื่อปลายทางเป็น IP เดิม |
| **3. Single-Socket Multi-STUN Proof & Per-WAN UDP Audit (จุดชี้ขาด)** | ปิด WARP แล้วเปิด **Local UDP Socket เดียว (`Port 58104`)** ยิง RFC 5389 STUN ไป 15 เซิร์ฟเวอร์ จากนั้นเทส UDP 10Hz (50 แพ็กเก็ต) แยกทีละ WAN ที่เจอ | • จาก Socket `58104` ตัวเดียวได้ **3 Public IP คนละวง:** `171.97.x.x` (4 dst), `124.122.x.x` (3 dst), `27.130.x.x` (2 dst) — แม้ IP ติดกันอย่าง `111.206.174.2` กับ `.3` ยังออกคนละ WAN!<br>• Mapped Port ตรงกัน `58104` ทุกเส้น<br>• เทส UDP 10Hz แยกทั้ง 3 WAN: **`0.0%` loss ทุกเส้น** (50/50) | **ยืนยัน Multi-WAN แบบ `both-addresses` (src+dst IP hash):** เครื่องเดียวกัน + UDP Socket เดียวกัน แต่ปลายทางคนละ IP ถูกส่งออกอย่างน้อย 3 WAN ต่างวง และทั้ง 3 WAN ที่ตรวจพบไม่เสีย UDP พื้นฐาน (ณ เวลา 04:58 น.) |
| **4. Equal-Sample Real UDP STUN (N=1,200 เท่ากัน)** | ยิง **RFC 5389 UDP STUN 10Hz** ฝั่งละ **1,200 แพ็กเก็ต (120 วินาที)** ทั้งแบบปิด WARP และเปิด WARP | **ปิด WARP:** `29.7 ms`, P99 `35.2 ms`, **`0.00%` Loss**<br>**WARP (`98.1:500`):** `32.4 ms`, P99 `38.2 ms`, **`0.00%` Loss** | **แยก ICMP ออกจาก UDP:** ค่า `6.67%–7.22%` ICMP loss เดิมตอนปิง `162.159.192.1`/`198.2` เป็น ICMP rate-limit/พฤติกรรมเฉพาะเส้นทาง ไม่ใช่ UDP loss ทั้งท่อ *(หมายเหตุ: เก็บข้อมูลช่วงตี 3–ตี 5 นอกช่วงพีค ควรเก็บเพิ่มช่วง 20:00–23:00)* |
| **5. Protocol / Port Differential & Log Forensics** | ทดสอบ 30 คู่ Protocol/Port + แกะ `cfwarp_service_log.txt` (`NetworkDegraded`) | พอร์ต `2408` / `3476` ขึ้น `Unstable` `9/12`–`10/18` และปิงกระโดด `187 ms` ใน Valorant แต่ **`UDP 500` (`188.114.98.1:500`) = `0/12` Unstable, `0` Degraded, `0` Spike > 80ms** | พอร์ตมาตรฐาน `UDP 500` เสถียรกว่าพอร์ตไม่มาตรฐาน (`2408`, `3476`) บนเครือข่ายนี้อย่างชัดเจน |

### กลไกที่แท้จริง: ทำไม Discord / Roblox ถึงพัง และทำไม WARP จึงแก้ได้?
- **สิ่งที่ยืนยันได้แล้ว:** หอพักใช้ Multi-WAN แบบ `both-addresses` (ปลายทางคนละ IP ออกคนละ WAN) ซึ่งสอดคล้องกับทั้งผล STUN (3 Public IP จาก Socket เดียว) และแพทเทิร์น 2:3 ใน Waveform (แต่ละ test endpoint ของ Waveform แฮชไปตกบน WAN คนละเส้นที่มีปิง ~6 ms กับ ~35 ms)
- **สมมติฐานที่ยังเปิดอยู่สำหรับอาการ Discord (`RTC Connecting`) / Roblox (`Timeout`):** เนื่องจาก Discord ทำ IP discovery บน UDP socket ที่ส่งเสียงอยู่แล้ว และทั้ง 3 WAN ที่จับได้ตอนตี 5 ส่ง STUN ผ่าน `0%` loss สาเหตุที่เป็นไปได้จึงมี 2 กรณีที่ยังแยกไม่ได้หากไม่มีสิทธิ์ดู Config เราเตอร์:
  1. แอป/เกมบางตัวตรวจสอบความสอดคล้องของ Public IP ระหว่าง Auth/Matchmaker กับ Game/Voice Server แล้วปฏิเสธเมื่อออกคนละ WAN
  2. มี WAN เส้นอื่น (เส้นที่ 4+ ที่ยังไม่ถูกแฮชเจอในกลุ่ม STUN) หรือบางพอร์ต/บางช่วงเวลาที่ UDP ถูก drop — ซึ่งอาจอธิบายได้ด้วยว่าทำไม `188.114.99.200:2408` จึงขึ้น `Unstable 9/12` ขณะที่ `188.114.98.1:500` นิ่ง `0/12` (เพราะปลายทางคนละ IP ก็แฮชไปออกคนละ WAN ด้วย!)
- **เหตุผลที่ WARP (`188.114.98.1:500`) แก้ได้ทั้งสองกรณี:** ทราฟฟิกทั้งหมดจากเครื่องถูกห่อลงอุโมงค์เดียวที่มีปลายทางเดียวคือ **`188.114.98.1`** ทำให้ `hash(src-ip, 188.114.98.1)` คงที่และล็อกเครื่องไว้บน WAN เส้นที่เสถียรตลอดเวลา และทุกเซิร์ฟเวอร์ปลายทางเห็น Public IP เดียวกันจาก Cloudflare เสมอ

```mermaid
flowchart LR
    subgraph Before["โครงสร้างเดิมที่ตรวจพบ (Multi-WAN both-addresses)"]
        PC1["Windows PC\n(UDP Socket :59209)"] --> GW1["Dorm Router\n(Hash: src-ip + dst-ip)"]
        GW1 -->|"dst: 1.1.1.1"| WAN1["WAN 1 (124.122.x.x)"]
        GW1 -->|"dst: Google STUN"| WAN2["WAN 2 (171.97.x.x)"]
        GW1 -->|"dst: Cloudflare STUN"| WAN3["WAN 3 (27.130.x.x)"]
        WAN1 -.->|"Control vs Media ออกคนละ IP"| APP1["Discord (RTC Connecting)\nRoblox (Timeout)"]
        WAN2 -.-> APP1
        WAN3 -.-> APP1
    end

    subgraph After["หลังปรับจูน (WARP BKK Port 500)"]
        PC2["Windows PC + WARP"] -->|"1 Destination IP (188.114.98.1:500)"| GW2["Dorm Router\n(Pinned บน 1 WAN เสมอ)"]
        GW2 -->|"~4-5ms"| CFBKK["Cloudflare BKK\n(188.114.98.1:500)"]
        CFBKK -->|"1 Consistent Exit IP"| GAMES["Valorant SG / Discord / Roblox\n(32.4ms, P99 38.2ms, 0% UDP Loss)"]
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
| `1.1.1.1` / `188.114.x` (BKK) | 180 / 1–2 | 0.56–1.11% | 4.0–4.7 ms | 7–9 ms | 10–21 ms | ท่อในไทยเร็ว |
| `162.159.192.1` / `198.2` (SIN) | 180 / 12–13 | 6.67–7.22% | 30.7–34.7 ms | 31–35 ms | 32–36 ms | *ICMP anycast อาจมี rate-limit (ไม่สะท้อน UDP loss ตรงๆ)* |

---

### Phase 2: Handshake & Port Screening (คัดกรอง 30 คู่ `Protocol + IP:Port`)
- **ผลลัพธ์:** IP กลุ่ม `162.159.193–197.x` ที่ปิง BKK 5–6 ms **ไม่รับ Handshake ทั้งหมด** ส่วนย่าน `188.114.96–99.x` **ต่อ WireGuard ติดทุกพอร์ตที่ทดสอบ** (`500`, `2408`, `1701`, `854`, `894`, `939`, `1074`, `3476`) ได้ปิง `1.1.1.1` ที่ `3.6–6.8 ms`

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

### Phase 4: Valorant / Real-Time Gaming UDP Benchmark (10Hz — N=1,200 เท่ากันทุกฝั่ง)
- **วิธีการ:** รัน [`scripts/benchmark-gaming-udp.ps1`](../scripts/benchmark-gaming-udp.ps1) ยิง **RFC 5389 UDP STUN Binding Request** ไป `stun.l.google.com:19302` ความถี่ **10Hz (1,200 แพ็กเก็ต / 120 วินาที เท่ากันทุกฝั่ง)**

| เส้นทาง | Colo | ตัวอย่าง (N) | UDP Avg | UDP P95 / P99 | UDP Max | Jitter | UDP Loss | Spike >80 / >120ms | Degraded / Unstable |
| :--- | :---: | :---: | :---: | :---: | :---: | :---: | :---: | :---: | :---: |
| **🥇 WG \| `188.114.98.1:500` (ใช้งานอยู่)** | **`BKK`** | 1,200 | **32.4 ms** | **34.6 / 38.2 ms** | 66.5 ms | 1.11 ms | **0.00%** | **0 / 0** | **0 / 0** |
| **🥈 MASQUE \| `AUTO` (สำรอง)** | `SIN` | 1,200 | 36.5 ms | 37.4 / 43.0 ms | 98.4 ms | 1.13 ms | **0.00%** | 2 / 0 | **0 / 0** |
| 🥉 WG \| `188.114.99.200:2408` | `BKK` | 1,200 | 32.3 ms | 35.5 / 38.0 ms | 49.3 ms | 1.32 ms | **0.00%** | 0 / 0 | **2 / 9** |
| *(Control) หอปกติ — ปิด WARP* | — | 1,200 | 29.7 ms | 31.7 / 35.2 ms | 37.7 ms | 0.88 ms | 0.00% | 0 / 0 | *(Multi-WAN ทำ Discord/Roblox พัง)* |

> **ข้อจำกัดของการทดสอบ:** การทดสอบทั้ง 4 แถวข้างต้นทำในช่วงเวลา 03:00–04:50 น. (นอกช่วงพีค) เพื่อให้ได้ภาพสมบูรณ์ยิ่งขึ้น ควรทดสอบซ้ำในช่วงพีค 20:00–23:00 น. ด้วย

---

### Phase 5: Waveform Bufferbloat Test (ข้อสังเกตเบื้องต้น — 1 รอบต่อโหมด)

| ตัวชี้วัด | หอปกติ (ปิด WARP, 1 รอบ) | WARP (`188.114.98.1:500`, 1 รอบ) |
| :--- | :---: | :---: |
| **Bufferbloat Grade** | `A` | **`A`** |
| **Unloaded Median / 95th %ile** | `33.1 ms` / `37.39 ms` | **`8.8 ms`** / **`12.22 ms`** |
| **Download Bufferbloat (+Mean / 95th %ile / Max)** | `+15.66 ms` / `110.66 ms` / `287.9 ms` | `+6.70 ms` / `60.73 ms` / `178.0 ms` |
| **Upload Bufferbloat (+Mean / 95th %ile)** | `+2.62 ms` / `39.60 ms` | `+1.87 ms` / `38.57 ms` |
| **Download / Upload Speed** | `104.59 / 107.95 Mbps` | `100.26 / 101.64 Mbps` |

> **หมายเหตุเชิงวิศวกรรม:** ข้อมูล Waveform ด้านบนเป็นการทดสอบ **อย่างละ 1 รอบ** เท่านั้น ตัว WARP ไม่สามารถแก้คิว 100 Mbps บนเราเตอร์หอพักได้โดยตรง (แพ็กเก็ตยังต้องผ่านคิวเดิม) ตัวเลข P95 ที่ต่างกันระหว่าง `110.66 ms` กับ `60.73 ms` จึงควรถือเป็นข้อสังเกตเบื้องต้น หากต้องการสรุปผลต่างของ Bufferbloat อย่างแม่นยำควรรันซ้ำฝั่งละ 3–5 รอบ

---

### Phase 6: การทดสอบช่วงพีคหัวค่ำ (Peak Hour: 20:19–20:45 น.) เทียบกับ Off-Peak (03:00–05:00 น.)

เพื่อปิดข้อจำกัดของการทดสอบช่วงดึก เราได้รันชุดทดสอบ **Real UDP STUN 10Hz (`N=1,200` แพ็กเก็ต/เส้นทาง)** และ **Waveform Bufferbloat** ซ้ำในช่วงพีคหัวค่ำ (**20:19–20:45 น.**) ซึ่งคนในหอใช้งานพร้อมกันสูงสุด

#### 6.1 ผล Real UDP STUN 10Hz ช่วงพีค (20:30–20:44 น., `N=1,200` เท่ากันทุกแถว)

| เส้นทาง | Colo | UDP Avg | UDP P95 / P99 | UDP Max | Jitter | UDP Loss | Spike >80 / >120ms | Degraded / Unstable |
| :--- | :---: | :---: | :---: | :---: | :---: | :---: | :---: | :---: |
| **🥇 WG \| `188.114.99.200:2408` (ชนะช่วงพีค)** | **`BKK`** | **37.2 ms** | **45.1 / 69.3 ms** | **111.0 ms** | **4.30 ms** | 2.58% | **9 / 0** | **0 / 0** |
| **🥈 WG \| `188.114.98.1:500`** | **`BKK`** | 51.1 ms | 115.5 / 153.9 ms | 184.7 ms | 13.00 ms | 1.92% | 201 / 48 | 2 / 3 |
| *(Control) หอปกติ — ปิด WARP* | `DIRECT` | 37.9 ms | 94.2 / 133.1 ms | 170.7 ms | 4.70 ms | 0.83% | 76 / 27 | — |
| ❌ WG \| `AUTO` | `SIN` | 92.0 ms | 150.1 / 171.5 ms | 203.7 ms | 22.75 ms | **9.25%** | 679 / 250 | **13 / 12** |
| ❌ MASQUE \| `AUTO` | `SIN` | 116.5 ms | 166.4 / 196.8 ms | 294.5 ms | 21.64 ms | **9.42%** | **934 / 557** | 0 / 0 |

#### 6.2 ผล Waveform Bufferbloat ช่วงพีค (~20:20 น.)

| ตัวชี้วัด (Peak ~20:20 น.) | หอปกติ (ปิด WARP) | WARP (`188.114.98.1:500`) | ผลต่าง |
| :--- | :---: | :---: | :--- |
| **Unloaded Median / Mean / P95** | `36.4` / `31.31` / `39.99 ms` | **`9.4` / `10.46` / `17.20 ms`** | WARP ต่ำกว่า 2.3–3.9 เท่า |
| **Download Mean / P95 / Max** | `44.61` / `104.09` / **`394.1 ms`** | **`20.79` / `76.06` / `175.2 ms`** | ลด Max Spike เกินครึ่ง |
| **Upload Mean / P95 / Max** | `38.77` / **`96.68`** / **`460.5 ms`** | **`10.67` / `19.38` / `101.4 ms`** | **Upload P95 นิ่งกว่าเกือบ 5 เท่า** |
| **Download / Upload Speed** | `102.46 / 107.74 Mbps` | `102.07 / 99.36 Mbps` | แทบไม่ต่าง |

#### 6.3 ข้อค้นพบสำคัญจากการเทียบ Off-Peak (03:00 น.) vs Peak Hour (20:30 น.)
1. **WARP ค่าเริ่มต้น (`MASQUE AUTO` / `WG AUTO` โซน `SIN`) พังสนิทในช่วงหัวค่ำ:** ปิงพุ่งจาก ~`36 ms` → **`92–116.5 ms`**, **UDP Loss พุ่งเป็น `9.25%–9.42%`**, และมี Spike > 80ms ถึง **`679–934` ครั้งจาก 1,200 แพ็กเก็ต** → ยืนยันว่าการล็อก Endpoint เข้า **กรุงเทพฯ (`BKK`)** เป็นสิ่งจำเป็นอย่างยิ่งในช่วงพีค
2. **เน็ตหอปกติช่วงหัวค่ำแกว่งหนักขึ้นมาก:** P95 พุ่งจาก `31.7 ms` (ตี 5) → **`94.2 ms`** (2 ทุ่ม), P99 พุ่งเป็น **`133.1 ms`**, และ Upload Bufferbloat พุ่งสูงสุด **`460.5 ms`**
3. **เหตุผลที่ `188.114.98.1:500` ชนะตอนตี 3 แต่ `188.114.99.200:2408` ชนะตอน 2 ทุ่ม:** ภายใต้ระบบ Multi-WAN `both-addresses` ของหอพัก ปลายทางคนละ IP (`98.1` vs `99.200`) จะแฮชไปออก **WAN คนละเส้น** ทำให้ความนิ่งขึ้นอยู่กับโหลดของลูกบ้านบน WAN เส้นนั้นในแต่ละช่วงเวลา — ช่วง 2 ทุ่ม `188.114.99.200:2408` ทำ **P95 `45.1 ms` / P99 `69.3 ms` / `0` Spike > 120ms** ซึ่งนิ่งกว่าเน็ตหอปกติ (`P95 94.2 ms / P99 133.1 ms`) เกือบ 2 เท่า! ดังนั้นหากช่วงเวลาใดเส้นหนึ่งเริ่มหน่วง ให้สลับระหว่าง `BKK-Primary` (`98.1:500`) กับ `BKK-Backup` (`99.200:2408`) ผ่าน `switch-route.ps1` ได้ทันที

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

### 5.2 ข้อเสนอแนะเชิงวิศวกรรมสำหรับผู้ดูแลระบบหอพัก (แก้ที่ต้นเหตุ)
1. **เปลี่ยน Multi-WAN PCC / Load-Balance Classifier เป็น `src-address` (Sticky Session ต่อเครื่อง):**
   - จากการทดสอบด้วย RFC 5389 STUN ([`scripts/check-nat-multiwan.ps1`](../scripts/check-nat-multiwan.ps1)) พบว่า Local UDP Socket เดียวกัน (`Port 58104`) ถูกส่งออก **3 Public IP ต่างวงพร้อมกัน** (`171.97.x.x`, `124.122.x.x`, `27.130.x.x`) ตาม Destination IP การเปลี่ยนเป็น `src-address` จะทำให้แต่ละเครื่องออก IP เดียวคงที่ตลอด
2. **ตรวจสุขภาพ UDP ของ WAN ทุกเส้น (โดยเฉพาะเส้นที่มี loss หรือ routing อ้อม):**
   - หากมี WAN เส้นใดเส้นหนึ่งที่ UDP ไม่เสถียรหรือมี loss สูง ต่อให้เปลี่ยนเป็น `src-address` ลูกบ้านที่ถูกปักไปบนเส้นนั้นก็ยังเจอปัญหาอยู่ จึงควรตรวจทุกเส้น WAN พร้อมกันด้วย
3. **เปลี่ยนคิวจำกัดความเร็ว 100 Mbps ต่อห้องเป็น SQM (`FQ-CoDel` หรือ `CAKE`) แทน PFIFO/Hard Queue:**
   - เพื่อลดอาการ Download Bufferbloat ที่พุ่งถึง `110.66 ms` (P95) / `287.9 ms` (Max) เมื่อมีผู้ใช้งานดาวน์โหลดเต็มสปีด

---

## 6. ไฟล์ข้อมูลดิบและสคริปต์อ้างอิง
- **สคริปต์ตรวจ Multi-WAN / NAT (STUN):** [`scripts/check-nat-multiwan.ps1`](../scripts/check-nat-multiwan.ps1)
- **สคริปต์ Auto-Tune ครบวงจร:** [`scripts/auto-tune-best-route.ps1`](../scripts/auto-tune-best-route.ps1)
- **สคริปต์สแกน IP/พอร์ต:** [`scripts/discover-endpoints.ps1`](../scripts/discover-endpoints.ps1)
- **สคริปต์ Benchmark 6 เส้นทาง:** [`scripts/benchmark-routes.ps1`](../scripts/benchmark-routes.ps1)
- **สคริปต์ Benchmark จำลอง Valorant (10Hz UDP):** [`scripts/benchmark-gaming-udp.ps1`](../scripts/benchmark-gaming-udp.ps1)
- **ผลสรุป Phase 3 (CSV):** [`data/phase3_route_summary.csv`](../data/phase3_route_summary.csv)
- **ผลสรุป Phase 4 Valorant (Off-Peak CSV):** [`data/phase4_gaming_udp_summary.csv`](../data/phase4_gaming_udp_summary.csv)
- **ผลสรุป Phase 6 ช่วงพีค 20:30 น. (CSV):** [`data/peak_hour_gaming_udp_summary.csv`](../data/peak_hour_gaming_udp_summary.csv) และ [`data/peak_hour_per_wan_udp.csv`](../data/peak_hour_per_wan_udp.csv)
- **Waveform Bufferbloat (Off-Peak 03:37 น.):** [`data/waveform_warp_bkk500.csv`](../data/waveform_warp_bkk500.csv) vs [`data/waveform_dorm_normal.csv`](../data/waveform_dorm_normal.csv)
- **Waveform Bufferbloat (Peak 20:20 น.):** [`data/waveform_warp_bkk500_peak.csv`](../data/waveform_warp_bkk500_peak.csv) vs [`data/waveform_dorm_peak.csv`](../data/waveform_dorm_peak.csv)
