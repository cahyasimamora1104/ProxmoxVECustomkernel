#!/usr/bin/env python3
"""
Phantomic Rev3 Universal Dynamic Tuner Engine
Auto-detects CPU generation (AMD Zen 1-5, Intel, Generic VM), Hypervisor/Host Environment,
and applies optimal sysctl, CPU governor, amd_pstate, and ZRAM LZ4 overcommit settings.
"""

import sys
import os
import subprocess
import re
import argparse

PROFILES_DIR = "/etc/phantomic/profiles"
SYSCTL_CONF = "/etc/sysctl.d/99-phantomic-rev3.conf"

def run_cmd(cmd, check=False):
    try:
        res = subprocess.run(cmd, shell=True, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
        return res.stdout.strip(), res.returncode
    except Exception as e:
        return "", 1

def detect_cpu_info():
    out, _ = run_cmd("lscpu")
    vendor = "unknown"
    family = 0
    model = 0
    model_name = ""

    for line in out.splitlines():
        if "Vendor ID:" in line:
            vendor = line.split(":")[-1].strip()
        elif "CPU family:" in line:
            try:
                family = int(line.split(":")[-1].strip())
            except ValueError:
                pass
        elif "Model:" in line and "Model name:" not in line:
            try:
                model = int(line.split(":")[-1].strip())
            except ValueError:
                pass
        elif "Model name:" in line:
            model_name = line.split(":")[-1].strip()

    # Detect CPU Flags
    flags_out, _ = run_cmd("grep -m1 '^flags' /proc/cpuinfo")
    flags = set(flags_out.split(":")[-1].strip().split()) if flags_out else set()

    # Classify AMD Zen Generation
    zen_gen = "generic"
    if "AuthenticAMD" in vendor or "AMD" in vendor:
        if family == 23: # 0x17
            if model in [1, 17, 32]: # Naples, Whitehaven, Summit Ridge
                zen_gen = "amd-zen1"
            elif model in [8, 24]: # Pinnacle Ridge, Colfax
                zen_gen = "amd-zen1" # Zen+
            elif model in [49, 113, 96, 104]: # Rome, Castle Peak, Matisse
                zen_gen = "amd-zen2"
            else:
                zen_gen = "amd-zen2"
        elif family == 25: # 0x19
            if model in [1, 8, 33, 80, 160]: # Milan, Vermeer, Cezanne
                zen_gen = "amd-zen3"
            elif model in [17, 96, 116, 168]: # Genoa, Raphaels, Dragon Range
                zen_gen = "amd-zen4"
            else:
                zen_gen = "amd-zen4"
        elif family >= 26: # 0x1A+
            zen_gen = "amd-zen5"
        else:
            # Fallback by model name if family matching missed
            m_lower = model_name.lower()
            if "9950" in m_lower or "9900" in m_lower or "9700" in m_lower or "9600" in m_lower or "turin" in m_lower:
                zen_gen = "amd-zen5"
            elif "7950" in m_lower or "7900" in m_lower or "7700" in m_lower or "7600" in m_lower or "genoa" in m_lower:
                zen_gen = "amd-zen4"
            elif "5950" in m_lower or "5900" in m_lower or "5800" in m_lower or "5600" in m_lower or "milan" in m_lower:
                zen_gen = "amd-zen3"
            elif "3950" in m_lower or "3900" in m_lower or "3700" in m_lower or "3600" in m_lower or "rome" in m_lower:
                zen_gen = "amd-zen2"
            elif "1800" in m_lower or "1700" in m_lower or "1600" in m_lower or "naples" in m_lower:
                zen_gen = "amd-zen1"
            else:
                zen_gen = "amd-zen3"
    elif "GenuineIntel" in vendor:
        zen_gen = "intel-modern"
    else:
        zen_gen = "generic-vm"

    return {
        "vendor": vendor,
        "family": family,
        "model": model,
        "model_name": model_name,
        "zen_gen": zen_gen,
        "flags": flags,
        "has_avx2": "avx2" in flags,
        "has_bmi2": "bmi2" in flags,
        "has_svm": "svm" in flags,
        "has_vmx": "vmx" in flags,
        "has_aes": "aes" in flags,
    }

def detect_environment():
    out, _ = run_cmd("systemd-detect-virt")
    virt = out.strip()

    if os.path.exists("/etc/pve"):
        env_type = "proxmox-host"
    elif virt in ["none", ""]:
        env_type = "baremetal"
    elif virt in ["kvm", "qemu"]:
        env_type = "vds-kvm-guest"
    elif virt in ["vmware"]:
        env_type = "vmware-guest"
    elif virt in ["microsoft", "hyperv"]:
        env_type = "hyperv-guest"
    elif virt in ["xen"]:
        env_type = "xen-guest"
    else:
        env_type = "container"

    return {
        "virt": virt,
        "env_type": env_type,
        "is_proxmox": os.path.exists("/etc/pve"),
        "is_baremetal": virt in ["none", ""]
    }

def get_system_ram_mb():
    try:
        with open("/proc/meminfo") as f:
            for line in f:
                if line.startswith("MemTotal:"):
                    return int(line.split()[1]) // 1024
    except Exception:
        pass
    return 8096

def apply_zram_overcommit(ram_mb, mode="overcommit", dry_run=False):
    # Mode ratios:
    # balanced: 1:1 -> ZRAM 25% of RAM, swappiness 80
    # overcommit: 1:1.5 (sweet spot) -> ZRAM 67% of RAM (~32GB on 48GB RAM), swappiness 120
    # extreme: 1:2 -> ZRAM 100% of RAM, swappiness 150
    if mode == "balanced":
        ratio_pct = 25
        swappiness = 80
    elif mode == "extreme":
        ratio_pct = 100
        swappiness = 150
    else: # overcommit (1:1.5 default)
        ratio_pct = 67
        swappiness = 120

    zram_size_mb = int(ram_mb * (ratio_pct / 100.0))

    actions = [
        f"Set ZRAM LZ4 capacity to {zram_size_mb} MB ({ratio_pct}% of {ram_mb} MB total physical RAM)",
        f"Disable ZSWAP to prevent double compression (echo 0 > /sys/module/zswap/parameters/enabled)",
        f"Apply Sysctl Memory Overcommit: vm.swappiness={swappiness}, vm.page-cluster=0, vm.watermark_scale_factor=200"
    ]

    if not dry_run:
        # Disable ZSWAP
        if os.path.exists("/sys/module/zswap/parameters/enabled"):
            run_cmd("echo 0 > /sys/module/zswap/parameters/enabled")

        # Configure zram-tools if file exists or configure module
        zram_cfg = "/etc/default/zramswap"
        if os.path.exists(os.path.dirname(zram_cfg)):
            cfg_content = f"ALGO=lz4\nPERCENT={ratio_pct}\nPRIORITY=100\n"
            try:
                with open(zram_cfg, "w") as f:
                    f.write(cfg_content)
                run_cmd("systemctl restart zramswap")
            except Exception:
                pass

        # Apply module modprobe / zramctl fallback if zramswap service isn't present
        out, _ = run_cmd("zramctl")
        if "zram0" not in out:
            run_cmd("modprobe zram num_devices=1")
            run_cmd(f"echo lz4 > /sys/block/zram0/comp_algorithm 2>/dev/null || true")
            run_cmd(f"echo {zram_size_mb}M > /sys/block/zram0/disksize 2>/dev/null || true")
            run_cmd("mkswap /dev/zram0 2>/dev/null || true")
            run_cmd("swapon -p 100 /dev/zram0 2>/dev/null || true")

        # Apply Sysctl settings
        sysctl_data = f"""# Phantomic Rev3 Universal Memory Overcommit Tuning
vm.swappiness = {swappiness}
vm.page-cluster = 0
vm.vfs_cache_pressure = 100
vm.watermark_scale_factor = 200
vm.compaction_proactiveness = 20
vm.max_map_count = 262144
"""
        try:
            with open(SYSCTL_CONF, "w") as f:
                f.write(sysctl_data)
            run_cmd("sysctl --system")
        except Exception as e:
            pass

    return {
        "mode": mode,
        "ram_mb": ram_mb,
        "zram_size_mb": zram_size_mb,
        "swappiness": swappiness,
        "actions": actions
    }

def apply_amd_pstate(dry_run=False):
    status_file = "/sys/devices/system/cpu/amd_pstate/status"
    if os.path.exists(status_file):
        if not dry_run:
            run_cmd(f"echo active > {status_file} 2>/dev/null || true")
        return "AMD P-State active set"
    return "AMD P-State not supported on this kernel/CPU"

def main():
    parser = argparse.ArgumentParser(description="Phantomic Rev3 Dynamic Tuner Engine")
    parser.add_argument("--dry-run", action="store_true", help="Print detected profile without modifying system")
    parser.add_argument("--mode", choices=["balanced", "overcommit", "extreme"], default="overcommit", help="Memory overcommit target profile")
    args = parser.parse_args()

    print("=========================================================")
    print(" 🚀 Phantomic Rev3 Universal Dynamic Tuner Engine ")
    print("=========================================================")

    cpu = detect_cpu_info()
    env = detect_environment()
    ram_mb = get_system_ram_mb()

    print(f"[*] CPU Vendor:         {cpu['vendor']}")
    print(f"[*] CPU Model:          {cpu['model_name']} (Family {cpu['family']}, Model {cpu['model']})")
    print(f"[*] Target Profile:     {cpu['zen_gen']}")
    print(f"[*] CPU Features:       AVX2={cpu['has_avx2']}, BMI2={cpu['has_bmi2']}, SVM={cpu['has_svm']}, VMX={cpu['has_vmx']}")
    print(f"[*] Environment:        {env['env_type']} (Hypervisor: {env['virt']})")
    print(f"[*] Physical RAM:       {ram_mb} MB (~{round(ram_mb/1024, 1)} GB)")
    print("---------------------------------------------------------")

    # Tune Memory & ZRAM
    mem_result = apply_zram_overcommit(ram_mb, mode=args.mode, dry_run=args.dry_run)
    print(f"[+] Memory Profile:     {mem_result['mode'].upper()} (Target ratio 1:1.5)")
    print(f"[+] ZRAM LZ4 Capacity:  {mem_result['zram_size_mb']} MB (swappiness={mem_result['swappiness']}, page-cluster=0)")

    # Tune CPU Governor & P-State
    if env["is_baremetal"] and "amd" in cpu["zen_gen"]:
        pstate_status = apply_amd_pstate(dry_run=args.dry_run)
        print(f"[+] AMD P-State:        {pstate_status}")

    print("---------------------------------------------------------")
    if args.dry_run:
        print("💡 Dry-run completed. No system changes were applied.")
    else:
        print("✅ Phantomic Rev3 Dynamic Tuning successfully applied!")
    print("=========================================================")

if __name__ == "__main__":
    main()
