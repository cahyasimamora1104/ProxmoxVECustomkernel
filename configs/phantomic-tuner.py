#!/usr/bin/env python3
"""
Phantomic Rev4.1 Adaptive Universal Tuner Engine
Implements runtime state machine (NORMAL, BUSY, SATURATED, RECOVERY),
adaptive KVM halt polling, pressure-aware KSM, ZRAM health monitoring,
presentation layer bypass, and rollback capabilities.
"""

import sys
import os
import time
import json
import subprocess
import re
import argparse
import logging
from datetime import datetime, timezone

# Ensure LD_PRELOAD is cleared for tuner processes to bypass wrappers
os.environ.pop("LD_PRELOAD", None)

TUNER_CONF = "/etc/phantomic/tuner.conf"
PROFILE_CONF = "/etc/phantomic/profile.conf"
PROFILES_DIR = "/etc/phantomic/profiles"
SYSCTL_CONF = "/etc/sysctl.d/99-phantomic-rev4.conf"
STATE_FILE = "/var/run/phantomic-active-profile"
TUNER_STATE_FILE = "/var/run/phantomic-tuner-state.json"

# Logging setup
logging.basicConfig(
    level=logging.INFO,
    format='[%(asctime)s] [%(levelname)s] [phantomic-tuner] %(message)s',
    handlers=[
        logging.StreamHandler(sys.stdout)
    ]
)
logger = logging.getLogger("phantomic-tuner")

def setup_event_logging(event_log_path):
    os.makedirs(os.path.dirname(event_log_path), exist_ok=True)
    file_handler = logging.FileHandler(event_log_path)
    file_handler.setFormatter(logging.Formatter('[%(asctime)s] [%(levelname)s] %(message)s'))
    logger.addHandler(file_handler)

def run_cmd(cmd):
    try:
        res = subprocess.run(cmd, shell=True, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
        return res.stdout.strip(), res.returncode
    except Exception as e:
        return "", 1

# --- Hardware & Environment Detection ---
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

    flags_out, _ = run_cmd("grep -m1 '^flags' /proc/cpuinfo")
    flags = set(flags_out.split(":")[-1].strip().split()) if flags_out else set()

    zen_gen = "generic"
    if "AuthenticAMD" in vendor or "AMD" in vendor:
        if family == 23:
            if model in [1, 8, 17, 24, 32, 49, 96, 104, 113]:
                zen_gen = "amd-zen1" if model < 48 else "amd-zen2"
            else:
                zen_gen = "amd-zen2"
        elif family == 25:
            if model in [1, 8, 33, 80, 160]:
                zen_gen = "amd-zen3"
            elif model in [17, 96, 116, 168]:
                zen_gen = "amd-zen4"
            else:
                zen_gen = "amd-zen4"
        elif family >= 26:
            zen_gen = "amd-zen5"
        else:
            m_lower = model_name.lower()
            if "9950" in m_lower or "9900" in m_lower or "9700" in m_lower or "9600" in m_lower or "turin" in m_lower:
                zen_gen = "amd-zen5"
            elif "7950" in m_lower or "7900" in m_lower or "7700" in m_lower or "7600" in m_lower or "genoa" in m_lower:
                zen_gen = "amd-zen4"
            elif "5950" in m_lower or "5900" in m_lower or "5800" in m_lower or "5600" in m_lower or "milan" in m_lower:
                zen_gen = "amd-zen3"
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
    }

def detect_environment():
    out, _ = run_cmd("systemd-detect-virt")
    virt = out.strip()

    is_proxmox = os.path.exists("/etc/pve")
    if is_proxmox:
        env_type = "proxmox-host"
    elif virt in ["none", ""]:
        env_type = "baremetal"
    elif virt in ["kvm", "qemu"]:
        env_type = "vds-kvm-guest"
    else:
        env_type = "generic-vm"

    return {
        "virt": virt,
        "env_type": env_type,
        "is_proxmox": is_proxmox,
        "is_baremetal": virt in ["none", ""]
    }

# --- Presentation Layer Audit ---
def audit_presentation_layer():
    preload_path = "/etc/ld.so.preload"
    env_preload = os.environ.get("LD_PRELOAD", "")
    has_proxmorph = False
    details = []

    if os.path.exists(preload_path):
        try:
            with open(preload_path, "r") as f:
                content = f.read()
                if "proxmorph" in content or "core.so" in content:
                    has_proxmorph = True
                    details.append(f"Found reference in {preload_path}")
        except Exception:
            pass

    if "proxmorph" in env_preload or "core.so" in env_preload:
        has_proxmorph = True
        details.append("Found reference in current LD_PRELOAD env")

    lscpu_wrapper_path = "/usr/local/bin/lscpu"
    if os.path.exists(lscpu_wrapper_path):
        try:
            with open(lscpu_wrapper_path, "r") as f:
                content = f.read()
                if "LD_PRELOAD" in content or "proxmorph" in content:
                    has_proxmorph = True
                    details.append(f"Found wrapper at {lscpu_wrapper_path}")
        except Exception:
            pass

    return {
        "detected": has_proxmorph,
        "details": details
    }

# --- Telemetry Collector ---
def parse_psi_file(path):
    res = {"some": {}, "full": {}}
    if not os.path.exists(path):
        return res
    try:
        with open(path, "r") as f:
            for line in f:
                parts = line.strip().split()
                if not parts:
                    continue
                kind = parts[0]
                metrics = {}
                for p in parts[1:]:
                    k, v = p.split("=")
                    metrics[k] = float(v)
                res[kind] = metrics
    except Exception:
        pass
    return res

def get_cpu_psi():
    # Returns some avg10
    psi = parse_psi_file("/proc/pressure/cpu")
    return psi.get("some", {}).get("avg10", 0.0)

def get_mem_psi():
    psi = parse_psi_file("/proc/pressure/memory")
    return psi.get("some", {}).get("avg10", 0.0)

def get_io_psi():
    psi = parse_psi_file("/proc/pressure/io")
    return psi.get("some", {}).get("avg10", 0.0)

def get_ksm_stats():
    res = {"sharing": 0, "pages_to_scan": 0, "sleep_millisecs": 0, "run": 0}
    paths = {
        "sharing": "/sys/kernel/mm/ksm/pages_sharing",
        "pages_to_scan": "/sys/kernel/mm/ksm/pages_to_scan",
        "sleep_millisecs": "/sys/kernel/mm/ksm/sleep_millisecs",
        "run": "/sys/kernel/mm/ksm/run"
    }
    for k, path in paths.items():
        if os.path.exists(path):
            try:
                with open(path, "r") as f:
                    res[k] = int(f.read().strip())
            except Exception:
                pass
    return res

def get_zram_stats():
    res = {"allocated_mb": 0, "orig_size_mb": 0, "compr_size_mb": 0, "ratio": 0.0, "swap_in": 0, "swap_out": 0, "major_faults": 0}
    # Parse mm_stat
    mm_stat_path = "/sys/block/zram0/mm_stat"
    if os.path.exists(mm_stat_path):
        try:
            with open(mm_stat_path, "r") as f:
                parts = f.read().strip().split()
                if len(parts) >= 3:
                    res["orig_size_mb"] = int(parts[0]) // (1024*1024)
                    res["compr_size_mb"] = int(parts[1]) // (1024*1024)
                    res["allocated_mb"] = int(parts[2]) // (1024*1024)
                    if res["compr_size_mb"] > 0:
                        res["ratio"] = round(res["orig_size_mb"] / res["compr_size_mb"], 2)
        except Exception:
            pass

    # Parse vmstat for swaps
    vmstat_path = "/proc/vmstat"
    if os.path.exists(vmstat_path):
        try:
            with open(vmstat_path, "r") as f:
                for line in f:
                    if line.startswith("pswpin"):
                        res["swap_in"] = int(line.split()[1])
                    elif line.startswith("pswpout"):
                        res["swap_out"] = int(line.split()[1])
                    elif line.startswith("pgmajfault"):
                        res["major_faults"] = int(line.split()[1])
        except Exception:
            pass
    return res

def get_ksmd_cpu_jiffies():
    # Find ksmd PID
    try:
        out, _ = run_cmd("pgrep -x ksmd")
        pid = out.strip().splitlines()[0]
        stat_path = f"/proc/{pid}/stat"
        if os.path.exists(stat_path):
            with open(stat_path, "r") as f:
                parts = f.read().split()
                # utime=13, stime=14
                return int(parts[13]) + int(parts[14])
    except Exception:
        pass
    return 0

# --- State Engine & Controller ---
class PhantomicController:
    def __init__(self, config_path):
        self.config = {
            "CPU_PSI_NORMAL_THRESHOLD": 30.0,
            "CPU_PSI_BUSY_THRESHOLD": 55.0,
            "CPU_PSI_RECOVERY_THRESHOLD": 25.0,
            "SATURATED_DURATION_SECS": 30,
            "RECOVERY_DURATION_SECS": 120,
            "TICK_INTERVAL_SECS": 5,
            "TELEMETRY_LOG": "/var/log/phantomic/observer-telemetry.json",
            "EVENT_LOG": "/var/log/phantomic/events.log"
        }
        self.load_tuner_config(config_path)
        setup_event_logging(self.config["EVENT_LOG"])
        
        self.state = "NORMAL"
        self.history = []
        self.zram_history = []
        self.prev_ksmd_jiffies = 0
        self.prev_zram_stats = None
        self.prev_ksmd_time = time.time()
        self.cooldown_until = 0

    def load_tuner_config(self, path):
        if not os.path.exists(path):
            return
        try:
            with open(path, "r") as f:
                for line in f:
                    if "=" in line and not line.strip().startswith("#"):
                        k, v = line.strip().split("=", 1)
                        k = k.strip()
                        v = v.strip()
                        if k in self.config:
                            if k.endswith("_THRESHOLD"):
                                self.config[k] = float(v)
                            elif k.endswith("_SECS") or k.endswith("_INTERVAL_SECS"):
                                self.config[k] = int(v)
                            else:
                                self.config[k] = v
        except Exception as e:
            logger.error(f"Error loading tuner config: {e}")

    def update_state(self, cpu_psi):
        now = time.time()
        self.history.append((now, cpu_psi))
        
        # Keep history matching recovery duration + safety buffer
        max_history_len = (self.config["RECOVERY_DURATION_SECS"] // self.config["TICK_INTERVAL_SECS"]) + 5
        if len(self.history) > max_history_len:
            self.history.pop(0)

        # Hysteresis transitions
        sat_samples = self.config["SATURATED_DURATION_SECS"] // self.config["TICK_INTERVAL_SECS"]
        rec_samples = self.config["RECOVERY_DURATION_SECS"] // self.config["TICK_INTERVAL_SECS"]

        recent_psi = [h[1] for h in self.history]
        
        # Check transition conditions
        if len(recent_psi) >= sat_samples and all(p > self.config["CPU_PSI_BUSY_THRESHOLD"] for p in recent_psi[-sat_samples:]):
            new_state = "SATURATED"
        elif len(recent_psi) >= rec_samples and all(p < self.config["CPU_PSI_RECOVERY_THRESHOLD"] for p in recent_psi[-rec_samples:]):
            new_state = "RECOVERY"
        elif cpu_psi > self.config["CPU_PSI_NORMAL_THRESHOLD"]:
            new_state = "BUSY"
        else:
            new_state = "NORMAL"

        # Apply state recovery normalization
        if new_state == "RECOVERY" and self.state == "SATURATED":
            # Valid state transition
            pass
        elif new_state == "RECOVERY" and self.state == "NORMAL":
            # Normal is already recovered
            new_state = "NORMAL"

        if new_state != self.state:
            logger.info(f"State transition: {self.state} -> {new_state} (CPU PSI: {cpu_psi:.2f}%)")
            self.log_event("STATE_CHANGE", f"Transitioned from {self.state} to {new_state}", self.state, new_state)
            self.state = new_state
            return True
        return False

    def log_event(self, action, message, old_val, new_val, health_res="OK"):
        event = {
            "timestamp": datetime.now(timezone.utc).isoformat(),
            "active_profile": self.get_active_profile_name(),
            "action": action,
            "message": message,
            "old_value": old_val,
            "new_value": new_val,
            "health_result": health_res
        }
        logger.info(f"Event: {action} | {message} | {old_val} -> {new_val}")
        try:
            with open(self.config["EVENT_LOG"], "a") as f:
                f.write(json.dumps(event) + "\n")
        except Exception:
            pass

    def get_active_profile_name(self):
        if os.path.exists(STATE_FILE):
            try:
                with open(STATE_FILE, "r") as f:
                    return f.read().strip()
            except Exception:
                pass
        return "safe-default"

    def get_profile_data(self):
        pname = self.get_active_profile_name()
        profile_file = f"{PROFILES_DIR}/{pname}.conf"
        if not os.path.exists(profile_file):
            profile_file = f"/root/customkernel/configs/profiles/{pname}.conf"
        
        res = {}
        if os.path.exists(profile_file):
            try:
                with open(profile_file, "r") as f:
                    for line in f:
                        if "=" in line and not line.strip().startswith("#"):
                            k, v = line.strip().split("=", 1)
                            res[k.strip()] = v.strip()
            except Exception:
                pass
        return res

    def classify_zram(self, zram, mem_psi):
        now = time.time()
        self.zram_history.append((now, zram))
        if len(self.zram_history) > 10:
            self.zram_history.pop(0)

        if len(self.zram_history) < 2:
            return "ZRAM_STABLE"

        prev_t, prev_z = self.zram_history[-2]
        curr_t, curr_z = self.zram_history[-1]
        dt = curr_t - prev_t

        if dt <= 0:
            return "ZRAM_STABLE"

        swap_in_rate = (curr_z["swap_in"] - prev_z["swap_in"]) / dt
        swap_out_rate = (curr_z["swap_out"] - prev_z["swap_out"]) / dt
        faults_rate = (curr_z["major_faults"] - prev_z["major_faults"]) / dt

        # Threshold rules
        if faults_rate > 50 and (swap_in_rate + swap_out_rate) > 100 and mem_psi > 40:
            return "ZRAM_THRASHING"
        elif swap_in_rate > 10 or swap_out_rate > 10:
            return "ZRAM_ACTIVE"
        else:
            return "ZRAM_STABLE"

    def tune_halt_polling(self, dry_run=False):
        node = "/sys/module/kvm/parameters/halt_poll_ns"
        if not os.path.exists(node):
            return

        profile = self.get_profile_data()
        try:
            default_val = int(profile.get("HALT_POLL_NS_DEFAULT", 150000))
        except ValueError:
            default_val = 150000

        try:
            with open(node, "r") as f:
                curr_val = int(f.read().strip())
        except Exception:
            curr_val = default_val

        # Decide new target
        if self.state == "NORMAL":
            target = default_val
        elif self.state == "BUSY":
            target = 50000
        elif self.state == "SATURATED":
            target = 0
        elif self.state == "RECOVERY":
            # Scale up recovery
            target = min(default_val, max(50000, curr_val + 20000))
        else:
            target = default_val

        if curr_val != target:
            logger.info(f"Tuning halt_poll_ns: {curr_val} -> {target} (State: {self.state})")
            if not dry_run:
                try:
                    with open(node, "w") as f:
                        f.write(str(target))
                    self.log_event("HALT_POLL_TUNING", f"Set halt_poll_ns to {target}", str(curr_val), str(target))
                except Exception as e:
                    logger.error(f"Failed to write halt_poll_ns: {e}")

    def tune_ksm(self, cpu_psi, mem_psi, dry_run=False):
        ksm_run = "/sys/kernel/mm/ksm/run"
        ksm_scan = "/sys/kernel/mm/ksm/pages_to_scan"
        ksm_sleep = "/sys/kernel/mm/ksm/sleep_millisecs"

        if not os.path.exists(ksm_run):
            return

        # Core logic rules
        # NORMAL: pages=200, sleep=500
        # MEMORY_PRESSURE + CPU IDLE: pages=500, sleep=250
        # BUSY: pages=100, sleep=1000
        # SATURATED: pages=25, sleep=2000 or pause

        curr_stats = get_ksm_stats()
        
        target_run = 1
        if self.state == "NORMAL":
            if mem_psi > 20.0 and cpu_psi < 20.0:
                # Memory pressure + idle CPU
                target_pages = 500
                target_sleep = 250
            else:
                target_pages = 200
                target_sleep = 500
        elif self.state == "BUSY":
            target_pages = 100
            target_sleep = 1000
        elif self.state == "SATURATED":
            target_pages = 25
            target_sleep = 2000
            # If extremely saturated, pause KSM
            if cpu_psi > 75.0:
                target_run = 2 # volatile stop / sleep
        elif self.state == "RECOVERY":
            target_pages = 100
            target_sleep = 800
        else:
            target_pages = 200
            target_sleep = 500

        # Apply settings
        for path, val, name in [(ksm_run, target_run, "run"), (ksm_scan, target_pages, "pages_to_scan"), (ksm_sleep, target_sleep, "sleep_millisecs")]:
            if os.path.exists(path):
                try:
                    with open(path, "r") as f:
                        curr = int(f.read().strip())
                    if curr != val:
                        logger.info(f"Tuning KSM {name}: {curr} -> {val}")
                        if not dry_run:
                            with open(path, "w") as f:
                                f.write(str(val))
                            self.log_event("KSM_TUNING", f"Set KSM {name} to {val}", str(curr), str(val))
                except Exception as e:
                    logger.error(f"Failed to update KSM {name}: {e}")

    def monitor_loop(self, dry_run=False):
        logger.info(f"Entering adaptive telemetry controller loop (Interval: {self.config['TICK_INTERVAL_SECS']}s)")
        
        while True:
            try:
                # 1. Telemetry gathering
                cpu_psi = get_cpu_psi()
                mem_psi = get_mem_psi()
                io_psi = get_io_psi()
                zram = get_zram_stats()
                ksm = get_ksm_stats()

                # Calculate ZRAM thrashing state
                zram_state = self.classify_zram(zram, mem_psi)
                if zram_state == "ZRAM_THRASHING":
                    logger.warning("ALERT: ZRAM THRASHING detected. Working set size exceeds memory limits. Recommend workload reduction.")
                    self.log_event("THRASHING_ALERT", "ZRAM THRASHING alert triggered", "STABLE", "THRASHING")

                # Evaluate KSM cost efficiency
                now = time.time()
                ksmd_jiffies = get_ksmd_cpu_jiffies()
                dt = now - self.prev_ksmd_time
                if dt > 0 and self.prev_ksmd_jiffies > 0:
                    jiffies_diff = ksmd_jiffies - self.prev_ksmd_jiffies
                    # Approximate ksmd CPU cost percentage
                    cpu_cost_pct = (jiffies_diff / (dt * os.sysconf(os.sysconf_names['SC_CLK_TCK']))) * 100
                    saved_mb = ksm["sharing"] * 4096 / (1024*1024)
                    logger.info(f"KSM Efficiency Check: Saved Memory={saved_mb:.2f} MB, ksmd CPU Usage={cpu_cost_pct:.2f}%")
                
                self.prev_ksmd_jiffies = ksmd_jiffies
                self.prev_ksmd_time = now

                # 2. State transition evaluation
                state_changed = self.update_state(cpu_psi)

                # 3. Dynamic adjustment execution
                self.tune_halt_polling(dry_run=dry_run)
                self.tune_ksm(cpu_psi, mem_psi, dry_run=dry_run)

                # Log stats to telemetry JSON for observer
                telemetry = {
                    "timestamp": datetime.now(timezone.utc).isoformat(),
                    "state": self.state,
                    "telemetry": {
                        "cpu_psi_avg10": cpu_psi,
                        "mem_psi_avg10": mem_psi,
                        "io_psi_avg10": io_psi,
                        "zram_allocated_mb": zram["allocated_mb"],
                        "zram_compression_ratio": zram["ratio"],
                        "zram_classification": zram_state,
                        "ksm_saved_mb": ksm["sharing"] * 4096 / (1024*1024)
                    }
                }
                
                try:
                    os.makedirs(os.path.dirname(self.config["TELEMETRY_LOG"]), exist_ok=True)
                    with open(self.config["TELEMETRY_LOG"], "a") as f:
                        f.write(json.dumps(telemetry) + "\n")
                except Exception:
                    pass

            except KeyboardInterrupt:
                logger.info("Daemon interrupted. Exiting safely.")
                break
            except Exception as e:
                logger.error(f"Error in telemetry loop: {e}", exc_info=True)

            if dry_run:
                logger.info("Dry-run single iteration completed successfully.")
                break

            time.sleep(self.config["TICK_INTERVAL_SECS"])


# --- CLI Main Method ---
def main():
    parser = argparse.ArgumentParser(description="Phantomic Rev4.1 Adaptive Dynamic Tuner")
    parser.add_argument("--detect-only", action="store_true", help="Print detected CPU details and exit")
    parser.add_argument("--dry-run", action="store_true", help="Perform single tuning telemetry iteration without system changes")
    parser.add_argument("--status", action="store_true", help="Report tuner status and active profiles")
    parser.add_argument("--health-check", action="store_true", help="Perform telemetry check and print diagnosis")
    parser.add_argument("--apply-safe", action="store_true", help="Apply active profile sysctl safety parameters")
    parser.add_argument("--daemon", action="store_true", help="Start background tuner dynamic state controller")
    args = parser.parse_args()

    # Clear LD_PRELOAD on environment detection
    cpu = detect_cpu_info()
    env = detect_environment()
    audit = audit_presentation_layer()

    if args.detect_only:
        print("=== Hardware & Environment Detection ===")
        print(f"[*] Vendor:             {cpu['vendor']}")
        print(f"[*] Model:              {cpu['model_name']}")
        print(f"[*] Zen Generation:     {cpu['zen_gen']}")
        print(f"[*] AVX2 Supported:     {cpu['has_avx2']}")
        print(f"[*] Environment:        {env['env_type']} (Hypervisor: {env['virt']})")
        print("\n=== Presentation Layer Audit ===")
        print(f"[*] Detected wrappers:  {audit['detected']}")
        if audit['details']:
            for d in audit['details']:
                print(f"    - {d}")
        sys.exit(0)

    controller = PhantomicController(TUNER_CONF)

    if args.status:
        pname = controller.get_active_profile_name()
        print(f"Active Profile:         {pname}")
        print(f"Tuner Engine State:     {controller.state}")
        print(f"CPU PSI (avg10):        {get_cpu_psi():.2f}%")
        print(f"Memory PSI (avg10):     {get_mem_psi():.2f}%")
        print(f"IO PSI (avg10):         {get_io_psi():.2f}%")
        ksm = get_ksm_stats()
        print(f"KSM Sharing pages:      {ksm['sharing']}")
        zram = get_zram_stats()
        print(f"ZRAM Allocated:         {zram['allocated_mb']} MB (Ratio: {zram['ratio']}x)")
        sys.exit(0)

    if args.health_check:
        cpu_p = get_cpu_psi()
        mem_p = get_mem_psi()
        io_p = get_io_psi()
        zram = get_zram_stats()
        zram_state = controller.classify_zram(zram, mem_p)
        print("=== System Health Telemetry Check ===")
        print(f"CPU Pressure:           {cpu_p:.2f}% (Limit: {controller.config['CPU_PSI_BUSY_THRESHOLD']:.1f}%)")
        print(f"Memory Pressure:        {mem_p:.2f}%")
        print(f"IO Pressure:            {io_p:.2f}%")
        print(f"ZRAM State:             {zram_state}")
        
        warnings = []
        if cpu_p > controller.config["CPU_PSI_BUSY_THRESHOLD"]:
            warnings.append(f"High CPU Pressure stalled ({cpu_p:.2f}%)")
        if zram_state == "ZRAM_THRASHING":
            warnings.append("ZRAM Thrashing is happening due to severe memory exhaustion")
        
        if warnings:
            print("\nWarnings:")
            for w in warnings:
                print(f" ⚠️  {w}")
            sys.exit(1)
        else:
            print("\nStatus: HEALTHY")
            sys.exit(0)

    if args.apply_safe:
        pdata = controller.get_profile_data()
        if not pdata:
            logger.error(f"Cannot load profile data for {controller.get_active_profile_name()}")
            sys.exit(1)

        swappiness = pdata.get("PROFILE_SWAPPINESS", "60")
        dirty_ratio = pdata.get("PROFILE_DIRTY_RATIO", "20")
        dirty_bg = pdata.get("PROFILE_DIRTY_BG_RATIO", "10")
        autogroup = pdata.get("PROFILE_AUTOGROUP", "1")

        sysctl_data = f"""# Phantomic Dynamic Tuner Safe Parameters
vm.swappiness = {swappiness}
vm.dirty_ratio = {dirty_ratio}
vm.dirty_background_ratio = {dirty_bg}
kernel.sched_autogroup_enabled = {autogroup}
vm.page-cluster = 0
"""
        logger.info(f"Applying Profile Safe Sysctl parameters once...")
        try:
            with open(SYSCTL_CONF, "w") as f:
                f.write(sysctl_data)
            run_cmd("sysctl --system")
            logger.info("Sysctl rules applied successfully.")
        except Exception as e:
            logger.error(f"Failed to apply sysctl safe parameters: {e}")
            sys.exit(1)
        sys.exit(0)

    if args.dry_run:
        controller.monitor_loop(dry_run=True)
        sys.exit(0)

    if args.daemon:
        # Run in daemon mode
        controller.monitor_loop(dry_run=False)
        sys.exit(0)

    parser.print_help()

if __name__ == "__main__":
    main()
