# PVE Custom Kernel Source & Patch Inventory

## 1. Upstream Source Information
*   **Harness Repository:** `https://git.proxmox.com/git/pve-kernel.git`
*   **Target Branch:** `master`
*   **HEAD Commit:** `f8413d6c0b87d0d8f0565315e5d5082f81c010bd` ("update ABI file for 7.0.14-5-pve (amd64)")
*   **Base Kernel Version:** `7.0.14-5` (corresponds to Debian Trixie / PVE 9.x development baseline)

## 2. Git Submodules Version Registry
*   **Base Linux Kernel Source (`submodules/ubuntu-kernel`):**
    *   **Commit:** `176218573332c6033483e6a89bc7a6695f645290`
    *   **Upstream Tag:** `Ubuntu-7.0.0-28.28` (based on Ubuntu 24.10 / kernel 7.0 base)
*   **ZFS on Linux Source (`submodules/zfsonlinux`):**
    *   **Commit:** `298507edc13e70981353a9297c1924cdabe21463`
    *   **ZFS Upstream Version:** `2.4.3` (native Proxmox ZFS package integration)

## 3. Patch Inventory (`patches/` directory)
*   No third-party CPU schedulers (like XanMod or CachyOS) are applied to the core source tree at this stage to avoid kernel ABI mismatch and unstable preemption.
*   The build relies entirely on Proxmox's official packaging patches (contained inside `patches/kernel/` subfolder, which include essential KVM virtualization updates and virtualization bridges overrides) to maintain maximal stability.

## 4. Compiler Toolchain & Target Specifications
*   **GCC Version:** `14.2.0` (active system compiler)
*   **Target CPU Spec:** Compiled using target flags defined by Proxmox build system to guarantee safety in virtualization (no aggressive `-march=znver5` applied to the core kernel to allow portability and guard against VM migratability issues; generic `-march=x86-64-v3` is kept).
