#!/bin/bash
# =============================================================================
# Phantomic Custom Kernel - Universal Baremetal & Guest Deployment Script v4.0
# Target: AMD Zen 1-5, Intel Haswell+, Proxmox Host, Baremetal & VM Guest
# =============================================================================

set -euo pipefail

# --- Configuration ---
KERNEL_FLAVOR="rev4.1-universal"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PKG_DIR="${SCRIPT_DIR}"
LOG_FILE="/var/log/phantomic-deploy.log"

RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
CYAN='\033[0;36m'
NC='\033[0m'

# --- Logging ---
log() {
    local msg="[$(date +'%Y-%m-%d %H:%M:%S')] $1"
    echo -e "${CYAN}${msg}${NC}"
    echo "$msg" >> "$LOG_FILE"
}

success() {
    local msg="[$(date +'%Y-%m-%d %H:%M:%S')] ✅ $1"
    echo -e "${GREEN}${msg}${NC}"
    echo "$msg" >> "$LOG_FILE"
}

warn() {
    local msg="[$(date +'%Y-%m-%d %H:%M:%S')] ⚠️  $1"
    echo -e "${YELLOW}${msg}${NC}"
    echo "$msg" >> "$LOG_FILE"
}

error() {
    local msg="[$(date +'%Y-%m-%d %H:%M:%S')] ❌ $1"
    echo -e "${RED}${msg}${NC}"
    echo "$msg" >> "$LOG_FILE"
    exit 1
}

# --- Pre-flight Checks ---
preflight() {
    log "Running pre-flight checks..."

    [[ $EUID -eq 0 ]] || error "This script must be run as root"
    [[ "$(dpkg --print-architecture)" == "amd64" ]] || error "Only amd64 architecture is supported"

    local avail_mb
    avail_mb=$(df -m /boot | tail -1 | awk '{print $4}')
    [[ $avail_mb -gt 500 ]] || error "Not enough space on /boot (need 500MB+, have ${avail_mb}MB)"

    success "Pre-flight checks passed"
}

# --- Install Kernel Packages ---
install_kernel() {
    log "Installing Phantomic custom kernel packages..."

    local pkgs
    pkgs=$(find "${PKG_DIR}" -maxdepth 1 -name "proxmox-kernel-*${KERNEL_FLAVOR}*.deb" -o -name "proxmox-headers-*${KERNEL_FLAVOR}*.deb" 2>/dev/null | grep -v 'dbgsym' || true)

    if [[ -z "$pkgs" ]]; then
        pkgs=$(find "${PKG_DIR}" -maxdepth 1 -name "proxmox-kernel-*.deb" -o -name "proxmox-headers-*.deb" 2>/dev/null | grep -v 'dbgsym' | grep -E 'rev4.1-universal|rev4-global|rev4-experimental|rev3-universal' || true)
    fi

    if [[ -n "$pkgs" ]]; then
        log "Found packages to install:"
        echo "$pkgs"
        dpkg -i $pkgs || error "Failed to install kernel/headers packages"
        success "Kernel packages installed successfully"
    else
        error "Kernel .deb packages for flavor ${KERNEL_FLAVOR} not found in ${PKG_DIR}!"
    fi
}

# --- Deploy Tuner & Profiles ---
deploy_tuner() {
    log "Deploying Phantomic Rev4.1 Adaptive Dynamic Tuner Engine..."

    mkdir -p /etc/phantomic/profiles
    if [[ -d "${SCRIPT_DIR}/configs/profiles" ]]; then
        cp -r "${SCRIPT_DIR}/configs/profiles/"* /etc/phantomic/profiles/
        success "Profiles deployed to /etc/phantomic/profiles/"
    fi

    if [[ -f "${SCRIPT_DIR}/configs/tuner.conf" ]]; then
        cp "${SCRIPT_DIR}/configs/tuner.conf" /etc/phantomic/tuner.conf
        success "Tuner configuration deployed to /etc/phantomic/tuner.conf"
    fi

    if [[ -f "${SCRIPT_DIR}/configs/phantomic-ctl" ]]; then
        cp "${SCRIPT_DIR}/configs/phantomic-ctl" /usr/local/sbin/phantomic-ctl
        chmod +x /usr/local/sbin/phantomic-ctl
        success "phantomic-ctl legacy controller deployed to /usr/local/sbin/phantomic-ctl"
    fi

    if [[ -f "${SCRIPT_DIR}/configs/phantomic-profile" ]]; then
        cp "${SCRIPT_DIR}/configs/phantomic-profile" /usr/local/sbin/phantomic-profile
        chmod +x /usr/local/sbin/phantomic-profile
        success "phantomic-profile CLI deployed to /usr/local/sbin/phantomic-profile"
    fi

    if [[ -f "${SCRIPT_DIR}/configs/phantomic-safety-manager.sh" ]]; then
        cp "${SCRIPT_DIR}/configs/phantomic-safety-manager.sh" /usr/local/sbin/phantomic-safety-manager
        chmod +x /usr/local/sbin/phantomic-safety-manager
        success "phantomic-safety-manager script deployed to /usr/local/sbin/phantomic-safety-manager"
    fi

    if [[ -f "${SCRIPT_DIR}/configs/phantomic-tuner.py" ]]; then
        cp "${SCRIPT_DIR}/configs/phantomic-tuner.py" /usr/local/bin/phantomic-tuner
        chmod +x /usr/local/bin/phantomic-tuner
        success "Tuner daemon executable deployed to /usr/local/bin/phantomic-tuner"
    fi

    if [[ -f "${SCRIPT_DIR}/configs/phantomic-tuner.service" ]]; then
        cp "${SCRIPT_DIR}/configs/phantomic-tuner.service" /etc/systemd/system/
        systemctl daemon-reload || true
        systemctl enable phantomic-tuner || true
        systemctl restart phantomic-tuner || true
        success "phantomic-tuner.service enabled and restarted"
    fi

    if [[ -f "${SCRIPT_DIR}/configs/phantomic-safety.service" ]]; then
        cp "${SCRIPT_DIR}/configs/phantomic-safety.service" /etc/systemd/system/
        systemctl daemon-reload || true
        systemctl enable phantomic-safety || true
        success "phantomic-safety.service watchdog enabled"
    fi
}

# --- Configure GRUB & Pin Kernel ---
configure_grub() {
    log "Configuring GRUB bootloader..."

    if [[ -f /etc/default/grub ]]; then
        cp /etc/default/grub /etc/default/grub.bak.$(date +%Y%m%d%H%M%S)
        log "Backed up /etc/default/grub"
    fi

    cat > /etc/default/grub << GRUBEOF
# Proxmox VE - Phantomic Custom Kernel GRUB Config
# Generated: $(date)

GRUB_TIMEOUT=5
GRUB_DISTRIBUTOR=\$(. /etc/os-release && echo \${NAME})
GRUB_CMDLINE_LINUX_DEFAULT="net.ifnames=0 biosdevname=0 console=ttyS0,115200n8 console=tty0 mitigations=off tsc=reliable clocksource=tsc pcie_aspm=off transparent_hugepage=madvise amd_iommu=on iommu=pt panic=10"
GRUB_CMDLINE_LINUX=""
GRUB_DISABLE_OS_PROBER=true
GRUBEOF

    # Detect installed phantomic kernel image in /boot for pinning
    local target_kver
    target_kver=$(ls -1 /boot/vmlinuz-*${KERNEL_FLAVOR}* 2>/dev/null | head -n 1 | sed 's|/boot/vmlinuz-||' || true)

    if [[ -z "$target_kver" ]]; then
        target_kver=$(ls -1 /boot/vmlinuz-*phantomic* 2>/dev/null | head -n 1 | sed 's|/boot/vmlinuz-||' || true)
    fi

    if [[ -n "$target_kver" ]] && command -v proxmox-boot-tool &>/dev/null; then
        log "Pinning kernel ${target_kver} via proxmox-boot-tool..."
        proxmox-boot-tool kernel pin "${target_kver}" || warn "proxmox-boot-tool pin had warnings"
    fi

    if command -v proxmox-boot-tool &>/dev/null && [[ -f /etc/kernel/proxmox-boot-uuids ]]; then
        log "Using proxmox-boot-tool to refresh boot config..."
        proxmox-boot-tool refresh || warn "proxmox-boot-tool refresh had warnings"
    else
        log "Using update-grub..."
        update-grub || warn "update-grub had warnings"
    fi

    success "GRUB configured for kernel ${target_kver:-default}"
}

# --- Verification ---
verify_install() {
    log "Verifying installation..."

    if [[ -f /usr/local/sbin/phantomic-profile ]]; then
        success "phantomic-profile CLI is installed."
        /usr/local/sbin/phantomic-profile status || true
    fi

    success "Verification check completed!"
}

# --- Remote Deploy ---
remote_deploy() {
    local target_host="$1"
    local target_user="${2:-root}"
    local ssh_opts="-i /root/.ssh/phantomic_controller -o StrictHostKeyChecking=no"

    log "Deploying ${KERNEL_FLAVOR} to remote host: ${target_user}@${target_host}"

    ssh $ssh_opts "${target_user}@${target_host}" "mkdir -p /tmp/phantomic-deploy/configs"
    
    log "Transferring .deb packages and scripts (skipping large source directories)..."
    scp $ssh_opts "${SCRIPT_DIR}/"*.deb "${SCRIPT_DIR}/deploy-baremetal.sh" "${target_user}@${target_host}:/tmp/phantomic-deploy/"
    scp $ssh_opts -r "${SCRIPT_DIR}/configs/"* "${target_user}@${target_host}:/tmp/phantomic-deploy/configs/"

    ssh $ssh_opts "${target_user}@${target_host}" "chmod +x /tmp/phantomic-deploy/deploy-baremetal.sh && /tmp/phantomic-deploy/deploy-baremetal.sh --local"

    success "Remote deployment completed!"
}

# --- Main ---
main() {
    mkdir -p "$(dirname "$LOG_FILE")"
    touch "$LOG_FILE"

    echo -e "${CYAN}"
    echo "╔══════════════════════════════════════════════════════╗"
    echo "║ 🚀 Phantomic Custom Kernel Deployer                  ║"
    echo "║ Target: AMD Zen 1-5, Intel, Baremetal & VM Guests   ║"
    echo "╚══════════════════════════════════════════════════════╝"
    echo -e "${NC}"

    case "${1:-}" in
        --local)
            preflight
            install_kernel
            deploy_tuner
            configure_grub
            verify_install
            ;;
        --tuner-only)
            deploy_tuner
            ;;
        --grub-only)
            configure_grub
            ;;
        --remote)
            [[ -n "${2:-}" ]] || error "Please specify target host: $0 --remote <host>"
            remote_deploy "$2" "${3:-root}"
            ;;
        --verify)
            verify_install
            ;;
        --help|"")
            echo "Usage: $0 [--local|--tuner-only|--grub-only|--remote HOST|--verify]"
            ;;
    esac
}

main "$@"
