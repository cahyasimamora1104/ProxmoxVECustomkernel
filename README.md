# Proxmox VE Custom Kernel - Phantomic Rev2

Repositori ini berisi konfigurasi dan script otomatis untuk membangun serta mendeploy **Kernel Proxmox VE Kustom (Phantomic-rev2)** yang dioptimalkan untuk performa virtualisasi tinggi pada platform CPU AMD Zen (Ryzen, EPYC, Threadripper) & Intel modern.

## 🔮 Formula Optimasi (70% Performa / 30% Keamanan)

### ⚡ Fitur Performa (70%)
*   **x86-64-v3 Architecture Baseline**: Kompatibel penuh dan dioptimalkan secara global untuk seluruh instruksi modern pada CPU AMD Zen series dan Intel Haswell+.
*   **Full Tickless System (`CONFIG_NO_HZ_FULL=y`)**: Menghentikan interupsi clock timer ke core CPU yang sedang memproses VM, mereduksi jitter dan latensi.
*   **1000Hz Timer frequency & Full Preemption (`CONFIG_PREEMPT=y`)**: Respon penjadwalan CPU virtual yang instan untuk menangani I/O VM dengan latensi ultra rendah.
*   **Multi-Gen LRU (MGLRU)**: Mengurangi penggunaan CPU saat manajemen alokasi RAM penuh dan secara dramatis meminimalkan **I/O Delay spikes**.
*   **AMD P-State CPPC**: Manajemen power dan frekuensi native untuk akselerasi clock speed AMD Ryzen/EPYC yang responsif.
*   **BBR TCP Congestion Control**: Diaktifkan secara default untuk throughput jaringan VM dan migrasi data tercepat.
*   **IOMMU v2 & AMD AVIC Active**: Interupsi hardware dilewatkan langsung ke VM (nested virtualization) bypass hypervisor exit trap.

### 🛡️ Fitur Keamanan (30%)
*   **Strict Kernel & Module memory write protection** (`STRICT_KERNEL_RWX`, `STRICT_MODULE_RWX`).
*   **Stack Protector Strong** (`STACKPROTECTOR_STRONG`) & **VMAP Stack** (`VMAP_STACK`) untuk mengamankan host dari exploit buffer overflow memori.
*   **Landlock & Yama LSM** untuk sandboxing dan kontrol trace sistem host.

---

## 📂 Struktur Repositori

```text
├── configs/
│   ├── update-pve-custom-kernel.sh   # Script otomasi clone, patching, & build kernel (.deb)
│   ├── sysctl-phantomic.conf         # Tuning sysctl (network, virtual memory, dirty ratio)
│   └── kvm-phantomic.conf            # Parameter modprobe KVM untuk AMD & Intel
├── config.extra                      # Konfigurasi kernel core kustom
├── deploy-baremetal.sh               # Script installasi lokal dan remote deployment via SSH
└── README.md                         # Dokumentasi ini
```

---

## 🚀 Cara Penggunaan

### 1. Membangun Kernel Kustom (.deb)
Untuk mendownload source upstream Proxmox terbaru dan meng-compile dengan injeksi konfigurasi Phantomic secara otomatis:
```bash
./configs/update-pve-custom-kernel.sh
```

### 2. Deploy & Installasi Lokal ke Host
Untuk menerapkan konfigurasi sysctl, KVM, menyetel GRUB, serta memasang file `.deb` hasil kompilasi ke sistem host ini:
```bash
chmod +x deploy-baremetal.sh
./deploy-baremetal.sh --local
```
Setelah selesai, lakukan **reboot** host untuk mengaktifkan kernel.

### 3. Deploy Remote ke Host Baremetal Lain
Jika Anda mem-build di VM/VDS dan ingin mengirim serta memasang kernel ini langsung ke server baremetal lain melalui SSH:
```bash
./deploy-baremetal.sh --remote IP_SERVER_TARGET
```

---
*Created and Optimized by Phantomic Host Team.*
