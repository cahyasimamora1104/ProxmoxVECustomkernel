# Proxmox VE Custom Kernel - Phantomic Rev3 Universal Edition

Repositori ini berisi konfigurasi, script otomasi kompilasi, serta **Runtime Dynamic Architecture & Memory Overcommit Tuner (`phantomic-tuner`)** untuk membangun dan mendeploy **Kernel Proxmox VE Kustom (Phantomic Rev3 Universal)**.

Rev3 dibangun sebagai **Kernel Universal (AMD Zen 1–Zen 5, Intel Haswell+, Baremetal Proxmox Host, & VM Guests)** dengan kompilasi binary portable dan penyesuaian profil otomatis saat runtime.

---

## 🔮 Arsitektur Phantomic Rev3 Universal

```text
       ┌─────────────────────────────────────────────────────────┐
       │   Phantomic Rev3 Universal Kernel Binary (x86-64-v3)    │
       └────────────────────────────┬────────────────────────────┘
                                    │ (Booting)
                                    ▼
       ┌─────────────────────────────────────────────────────────┐
       │  Dynamic Tuner Engine (/usr/local/bin/phantomic-tuner)  │
       └──────┬─────────────────────┬─────────────────────┬──────┘
              │                     │                     │
              ▼                     ▼                     ▼
     [Auto-Detect CPU]    [Auto-Detect Env]      [Overcommit Memory Engine]
     - AMD Zen 1 s/d 5   - Baremetal Host       - ZRAM + LZ4 (Ratio 1:1.5 Sweet Spot)
     - Intel Haswell+     - Proxmox PVE Host     - Swappiness 120, Page-Cluster 0
     - Virtual VM Guest   - KVM / VDS Guest      - Disable ZSWAP (No Double Compression)
```

---

## ⚡ Fitur Utama Rev3

### 1. 🌐 Universal CPU Compatibility (No Architecture Lock)
* **Target Arsitektur:** AMD Zen 1 (Ryzen 1000/Naples), Zen+ (2000), Zen 2 (3000/Rome), Zen 3 (5000/Milan), Zen 4 (7000/Genoa), Zen 5 (9000/Turin), serta Intel Haswell+.
* **Generic Binary Baseline:** Di-compile dengan `CONFIG_GENERIC_CPU=y` tanpa flag `-march=znver4/znver5` sehingga aman di-deploy ke semua generasi hardware dan hypervisor tanpa resiko `Kernel Panic`.

### 2. ⚡ Memory Overcommit System (ZRAM + LZ4)
* **ZRAM LZ4 Engine:** Menjadikan ZRAM ber-algoritma LZ4 (latensi ultra-rendah, overhead CPU minim) sebagai primary swap in-memory.
* **No Double Compression:** ZSWAP secara otomatis dimatikan saat ZRAM aktif untuk mencegah kompresi ganda yang membuang *cycle* CPU.
* **Tuning Sysctl Memory:** `vm.swappiness=120`, `vm.page-cluster=0`, `vm.watermark_scale_factor=200`, `vm.compaction_proactiveness=20`.
* **Rasio Memory Overcommit:**
  * **1:1 (Balanced):** Swappiness 80, ZRAM 25% RAM.
  * **1:1.5 (Production Sweet Spot):** Swappiness 120, ZRAM 67% RAM (~32GB pada 48GB RAM), KSM aktif.
  * **1:2 (Extreme Aggressive):** Swappiness 150, ZRAM 100% RAM, KSM + VirtIO Ballooning + PSI Watchdog.

### 3. 🛠️ Dynamic Tuner Service (`phantomic-tuner`)
Engine Python yang berjalan otomatis saat boot sebagai `phantomic-tuner.service`:
* Mengidentifikasi Vendor CPU, Generasi Zen, dan ketersediaan flag CPU (`AVX2`, `BMI2`, `SVM`, `VMX`, `AMD-PState`).
* Mendeteksi lingkungan (Baremetal, Proxmox Host, KVM/QEMU VDS, VMware, Hyper-V).
* Menerapkan profil sysctl, CPU governor, `amd_pstate`, dan ZRAM overcommit yang aman secara instan.

---

## 📂 Struktur Repositori

```text
├── config.extra                      # Konfigurasi core kernel Rev3 (Generic CPU, ZRAM, MGLRU, KVM, VirtIO)
├── configs/
│   ├── update-pve-custom-kernel.sh   # Script otomasi build kernel (.deb) Rev3 Universal
│   ├── phantomic-tuner.py            # Dynamic Auto-Detection & Tuning Engine
│   ├── phantomic-tuner.service       # Service systemd tuner
│   └── profiles/                     # Profil tuning (memory overcommit & hardware env)
│       ├── memory-balanced.conf
│       ├── memory-overcommit.conf
│       ├── memory-extreme.conf
│       ├── proxmox-host.conf
│       └── vds-kvm-guest.conf
├── deploy-baremetal.sh               # Script installer lokal / remote deployment
└── README.md                         # Dokumentasi ini
```

---

## 🚀 Cara Penggunaan

### 1. Uji Deteksi Tuner Engine (Dry-Run)
Untuk melihat hasil auto-deteksi CPU, hypervisor, dan kalkulasi ZRAM tanpa mengubah sistem:
```bash
python3 configs/phantomic-tuner.py --dry-run
```

### 2. Membangun Kernel Rev3 Universal (.deb)
```bash
chmod +x configs/update-pve-custom-kernel.sh
./configs/update-pve-custom-kernel.sh
```

### 3. Deploy & Pasang Lokal (Kernel + Tuner Engine)
```bash
chmod +x deploy-baremetal.sh
./deploy-baremetal.sh --local
```

### 4. Deploy Remote ke Server Baremetal Lain
```bash
./deploy-baremetal.sh --remote IP_SERVER_TARGET
```

---
*Created and Optimized by Phantomic Host Team.*
