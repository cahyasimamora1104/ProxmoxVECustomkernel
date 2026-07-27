#!/bin/bash
# =============================================================================
# Phantomic Rev4 Read-Only Diagnostic Agent (Bare-metal Target Execution)
# Non-invasive hardware telemetry, thermal, IRQ, CPU topology, & ZRAM collector
# =============================================================================

set -euo pipefail

AUDIT_BASE_DIR="/root/rev4-audit"
TIMESTAMP=$(date +'%Y%m%d_%H%M%S')
SESSION_DIR="${AUDIT_BASE_DIR}/${TIMESTAMP}"

log() {
    echo -e "[$(date +'%Y-%m-%d %H:%M:%S')] [DIAGNOSE-AGENT] $1"
}

# --- Command: Snapshot (Read-Only Hardware & OS Inspection) ---
cmd_snapshot() {
    mkdir -p "${SESSION_DIR}"
    local snap_file="${SESSION_DIR}/hardware_snapshot.txt"

    log "Taking read-only physical hardware snapshot -> ${snap_file}"
    {
        echo "========================================================="
        echo " Phantomic Rev4 Stage 1: Bare-metal Hardware Snapshot "
        echo " Timestamp: $(date)"
        echo " Kernel:    $(uname -r)"
        echo " Hostname:  $(hostname)"
        echo "========================================================="
        echo ""

        echo "--- 1. CPU & TOPOLOGY ---"
        lscpu 2>/dev/null || true
        echo ""
        lscpu -e=CPU,CORE,SOCKET,NODE,ONLINE,MAXMHZ,MINMHZ 2>/dev/null || true
        echo ""

        echo "--- 2. MEMORY TOPOLOGY (RAM SPEED & CHANNELS) ---"
        dmidecode -t memory 2>/dev/null | grep -E 'Speed|Size|Channel|Locator|Type:' || echo "dmidecode requires root / not available"
        echo ""

        echo "--- 3. CPU FREQUENCY & GOVERNOR STATUS ---"
        if command -v cpupower &>/dev/null; then
            cpupower frequency-info 2>/dev/null || true
        fi
        echo "scaling_governor:"
        grep . /sys/devices/system/cpu/cpu*/cpufreq/scaling_governor 2>/dev/null || true
        echo "energy_performance_preference:"
        grep . /sys/devices/system/cpu/cpu*/cpufreq/energy_performance_preference 2>/dev/null || true
        echo "amd_pstate status:"
        cat /sys/devices/system/cpu/amd_pstate/status 2>/dev/null || echo "N/A"
        echo ""

        echo "--- 4. ZRAM & SWAP STATUS ---"
        zramctl 2>/dev/null || true
        echo ""
        swapon --show 2>/dev/null || true
        echo ""
        free -h
        echo ""

        echo "--- 5. THERMAL & HARDWARE THROTTLING CHECK ---"
        sensors 2>/dev/null || true
        echo ""
        dmesg -T 2>/dev/null | grep -Ei 'thrott|thermal|hardware error|amd.?pstate' | tail -n 30 || true
        echo ""

        echo "--- 6. PROXMOX ACTIVE VMS & CONTAINERS ---"
        qm list 2>/dev/null || echo "No QEMU VMs or pve not active"
        pct list 2>/dev/null || echo "No LXC Containers or pve not active"
        echo ""

        echo "--- 7. TOP CPU CONSUMING PROCESSES ---"
        ps -eo pid,comm,%cpu,%mem --sort=-%cpu | head -n 20
        echo ""

        echo "--- 8. KERNEL BOOT CMDLINE ---"
        cat /proc/cmdline
        echo ""

    } > "${snap_file}"

    cat "${snap_file}"
    log "Snapshot successfully saved to ${snap_file}"
}

# --- Command: Record (Telemetry Time Series) ---
cmd_record() {
    local duration="${1:-60}"
    mkdir -p "${SESSION_DIR}"
    log "Recording real-time hardware telemetry for ${duration} seconds into ${SESSION_DIR}..."

    # 1. mpstat (Per-CPU utilization)
    if command -v mpstat &>/dev/null; then
        mpstat -P ALL 1 "${duration}" > "${SESSION_DIR}/mpstat.log" &
        MPSTAT_PID=$!
    fi

    # 2. vmstat (Memory & IO)
    vmstat 1 "${duration}" > "${SESSION_DIR}/vmstat.log" &
    VMSTAT_PID=$!

    # 3. pidstat (Context switches & task stats)
    if command -v pidstat &>/dev/null; then
        pidstat -wru -p ALL 1 "${duration}" > "${SESSION_DIR}/pidstat.log" &
        PIDSTAT_PID=$!
    fi

    # 4. turbostat (All-core Bzy_MHz, Wattage, & Thermal)
    if command -v turbostat &>/dev/null; then
        turbostat --interval 1 --num_iterations "${duration}" \
            --show CPU,Busy%,Bzy_MHz,Avg_MHz,TSC_MHz,CoreTmp,PkgWatt \
            > "${SESSION_DIR}/turbostat.log" 2>/dev/null &
        TURBO_PID=$!
    fi

    # Record interrupts snapshot start
    cat /proc/interrupts > "${SESSION_DIR}/interrupts_start.log" 2>/dev/null || true

    log "Waiting for recording duration (${duration}s)..."
    sleep "${duration}"

    # Wait or kill processes
    wait "${MPSTAT_PID:-}" "${VMSTAT_PID:-}" "${PIDSTAT_PID:-}" "${TURBO_PID:-}" 2>/dev/null || true

    # Record interrupts snapshot end
    cat /proc/interrupts > "${SESSION_DIR}/interrupts_end.log" 2>/dev/null || true

    log "Recording completed! Logs saved in ${SESSION_DIR}"
}

# --- Main CLI ---
case "${1:-}" in
    snapshot)
        cmd_snapshot
        ;;
    record)
        cmd_record "${2:-60}"
        ;;
    *)
        echo "Usage: $0 {snapshot|record [duration_seconds]}"
        exit 1
        ;;
esac
