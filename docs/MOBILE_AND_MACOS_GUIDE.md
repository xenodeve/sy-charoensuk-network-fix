# คู่มือติดตั้งและจูน Cloudflare WARP สำหรับ Android, iOS / iPadOS และ macOS

เนื่องจากระบบเครือข่ายหอพักใช้ **Multi-WAN Load Balancing แบบ `both-addresses`** (ส่งออกคนละ Public IP ตาม Destination IP) อุปกรณ์มือถือ แท็บเล็ต และ Mac ที่ต่อ Wi-Fi/LAN ในหอจึงเจอปัญหา **Discord Voice (`RTC Connecting`)** และ **Roblox (`Timeout`)** เช่นเดียวกับ Windows

---

## 1. macOS (MacBook / iMac / Mac mini)

macOS รองรับ **`warp-cli`** แบบเดียวกับ Windows จึงสามารถล็อก Endpoint ไปที่ **`188.114.98.1:500` (`BKK`)** ได้โดยตรงผ่าน Terminal:

### วิธีติดตั้งและจูนใน 1 คำสั่ง
1. เปิด **Terminal** แล้วเข้าไปในโฟลเดอร์ Repo นี้
2. รันคำสั่ง:
   ```bash
   chmod +x ./scripts/macos-install-and-apply-warp.sh
   ./scripts/macos-install-and-apply-warp.sh
   ```
   *(หากไม่มี Homebrew ให้ดาวน์โหลดและติดตั้ง Cloudflare WARP จาก https://one.one.one.one/ ก่อน แล้วค่อยรันคำสั่งด้านบนซ้ำ)*

### การสลับโปรไฟล์บน macOS
```bash
./scripts/macos-install-and-apply-warp.sh BKK-Primary   # 188.114.98.1:500 (แนะนำ)
./scripts/macos-install-and-apply-warp.sh BKK-Backup    # 188.114.99.200:2408
./scripts/macos-install-and-apply-warp.sh SIN-MASQUE    # รีเซ็ตกลับ MASQUE Auto
```

---

## 2. Android และ iOS / iPadOS

เลือกใช้งานได้ **2 วิธี** ตามความสะดวก:

### วิธี A: ง่ายที่สุด (1 นาที ไม่ต้องใช้คอม) — ใช้แอป `1.1.1.1 + WARP` ทางการ
> **ข้อดี:** ติดตั้งง่ายสุด แก้ปัญหา Discord Voice / Roblox / Multi-WAN ได้ทันที  
> **ข้อจำกัด:** แอป 1.1.1.1 บนมือถือไม่ให้กำหนด Endpoint เอง จึงมักเชื่อมต่อผ่านสิงคโปร์ (`SIN`, ปิงเข้าไทย ~33 ms แต่ปิงเกมฝั่งสิงคโปร์ยังอยู่ที่ ~35–40 ms)

1. ดาวน์โหลดแอป **1.1.1.1: Faster Internet** (Cloudflare) จาก Google Play Store หรือ Apple App Store
2. เปิดแอป → กดเปิดสวิตช์ **WARP** (ยอมรับการสร้าง VPN Profile)
3. *(แนะนำ)* เข้าเมนู `≡` → **Advanced** → **Connection options** → **DNS settings** → **1.1.1.1 for Families** → เลือก **Block Malware**

---

### วิธี B: ปิงต่ำสุดเข้ากรุงเทพฯ `BKK (~5 ms)` — ใช้แอป `WireGuard` + โปรไฟล์ที่จูนแล้ว
> **ข้อดี:** ล็อกเข้า **`188.114.98.1:500` (`colo=BKK`)** + **`1.1.1.2` Block Malware** ได้เหมือนบน Windows/macOS, ประหยัดแบตกว่าแอป 1.1.1.1  
> **สิ่งที่ต้องใช้:** เครื่อง Windows 1 ครั้งเพื่อรันสคริปต์สร้างไฟล์ `.conf`

#### ขั้นตอนที่ 1: สร้างไฟล์ `.conf` และรูป QR Code แบบ Offline บน Windows
รันคำสั่งนี้ใน PowerShell (สร้างแยกคีย์ให้อัตโนมัติทั้ง Android และ iPad เพื่อไม่ให้ 2 เครื่องเตะกันหลุด):
```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File ".\scripts\generate-mobile-wireguard.ps1"
```
*(หรือระบุชื่ออุปกรณ์เองได้ เช่น `-Devices android,ipad,iphone`)*

สคริปต์จะดาวน์โหลด `wgcf` อัตโนมัติ, สร้างคีย์แยกให้แต่ละเครื่อง, ตั้งค่า `Endpoint = 188.114.98.1:500`, `DNS = 1.1.1.2, 1.0.0.2`, `MTU = 1280` และสร้างรูป QR Code บนเครื่องของคุณเอง (หากมี Python จะติดตั้งไลบรารี `segno` ผ่าน `pip` อัตโนมัติในครั้งแรก โดยไม่มีการส่ง `PrivateKey` ออกไปยังเว็บสร้าง QR ภายนอก) บันทึกไว้ในโฟลเดอร์:
- `results\mobile-profiles\warp-bkk-android.conf` + `qr-android.png`
- `results\mobile-profiles\warp-bkk-ipad.conf` + `qr-ipad.png`

#### ขั้นตอนที่ 2: นำเข้าแอป WireGuard บนมือถือ / iPad
1. ติดตั้งแอป **WireGuard** (ทางการ) จาก:
   - **Android:** Google Play Store → ค้นหา `WireGuard`
   - **iOS / iPadOS:** App Store → ค้นหา `WireGuard`
2. เปิดรูป **`qr-android.png`** หรือ **`qr-ipad.png`** บนจอ PC
3. เปิดแอป **WireGuard** → กดปุ่ม **`+`** → เลือก **Scan from QR code** (Android) / **Create from QR code** (iOS/iPadOS) แล้วสแกนจากหน้าจอได้เลย *(หรือนำเข้าไฟล์ `.conf` โดยตรงก็ได้)*
4. กดเปิดสวิตช์เชื่อมต่อ แล้วทดสอบเปิดเว็บ `https://1.1.1.1/cdn-cgi/trace` เพื่อเช็กว่าขึ้น **`warp=on`** และ **`colo=BKK`**

#### แก้ปัญหาที่พบบ่อยบน Android
- **ขึ้นข้อความ `Error bringing up tunnel: VPN service not authorized by user`:**
  - เกิดจากมีแอป VPN อื่น (เช่น แอป `1.1.1.1` / Cloudflare WARP เดิม) เปิดทำงานหรือเปิด **Always-on VPN** ค้างไว้อยู่
  - **วิธีแก้:** ไปที่ **การตั้งค่า (Settings)** → ค้นหา **`VPN`** → ปิดการเชื่อมต่อและปิด **Always-on VPN** ของแอป `1.1.1.1` / VPN อื่นก่อน แล้วค่อยกลับมาเปิดสวิตช์ในแอป **WireGuard** ใหม่

> **คำเตือนด้านความปลอดภัย:** ไฟล์ `.conf` และรูป QR Code มี `PrivateKey` ประจำอุปกรณ์ของคุณ ห้ามอัปโหลดขึ้น GitHub หรือแชร์ให้คนอื่น (ควรสร้าง 1 ไฟล์ต่อ 1 อุปกรณ์)
