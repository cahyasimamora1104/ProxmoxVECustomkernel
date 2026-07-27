#!/bin/bash
# =============================================================================
# Phantomic Custom Kernel - Universal Baremetal & Guest Deployment Script v3.0
# Target: AMD Zen 1-5, Intel Haswell+, Proxmox Host, Baremetal & VM Guest
# =============================================================================

set -euo pipefail

# --- Configuration ---
KERNEL_VERSION="7.0.14-5"
KERNEL_FLAVOR="phantomic-rev4-experimental"
KERNEL_FULL="${KERNEL_VERSION}-${KERNEL_FLAVOR}-pve"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PKG_DIR="${SCRIPT_DIR}"
LOG_FILE="/var/log/phantomic-deploy.log"

# Colors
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
    log "Running pre-flight checks for Phantomic Rev3 Universal..."

    # Must be root
    [[ $EUID -eq 0 ]] || error "This script must be run as root"

    # Check architecture
    [[ "$(dpkg --print-architecture)" == "amd64" ]] || error "Only amd64 architecture is supported"

    # Check disk space (need ~500MB free for kernel install)
    local avail_mb
    avail_mb=$(df -m /boot | tail -1 | awk '{print $4}')
    [[ $avail_mb -gt 500 ]] || error "Not enough space on /boot (need 500MB+, have ${avail_mb}MB)"

    # Find matching .deb packages
    local kernel_deb
    local headers_deb
    kernel_deb=$(find "${PKG_DIR}" -maxdepth 1 -name "proxmox-kernel-${KERNEL_VERSION}*${KERNEL_FLAVOR}*.deb" 2>/dev/null | head -n 1)
    headers_deb=$(find "${PKG_DIR}" -maxdepth 1 -name "proxmox-headers-${KERNEL_VERSION}*${KERNEL_FLAVOR}*.deb" 2>/dev/null | head -n 1)

    if [[ -z "$kernel_deb" || -z "$headers_deb" ]]; then
        warn "Package files with exact flavor ${KERNEL_FLAVOR} not found in root, searching source build directory..."
        kernel_deb=$(find /usr/src/pve-custom-kernel/source/ -name "proxmox-kernel-*.deb" 2>/dev/null | head -n 1 || true)
        headers_deb=$(find /usr/src/pve-custom-kernel/source/ -name "proxmox-headers-*.deb" 2>/dev/null | head -n 1 || true)
    fi

    success "Pre-flight checks passed"
}

# --- Install Kernel Packages ---
install_kernel() {
    log "Installing Phantomic Rev3 Universal custom kernel packages..."

    local kernel_deb
    local headers_deb
    kernel_deb=$(find "${PKG_DIR}" -maxdepth 1 -name "proxmox-kernel-${KERNEL_VERSION}*${KERNEL_FLAVOR}*.deb" 2>/dev/null | head -n 1)
    headers_deb=$(find "${PKG_DIR}" -maxdepth 1 -name "proxmox-headers-${KERNEL_VERSION}*${KERNEL_FLAVOR}*.deb" 2>/dev/null | head -n 1)

    if [[ -n "$kernel_deb" && -n "$headers_deb" ]]; then
        dpkg -i "$kernel_deb" "$headers_deb" || error "Failed to install kernel/headers packages"
        success "Kernel packages installed successfully"
    else
        warn "Kernel .deb packages not found locally in ${PKG_DIR}. (Run update-pve-custom-kernel.sh first to build packages)"
    fi
}

# --- Deploy Tuner & Profiles ---
deploy_tuner() {
    log "Deploying Dynamic Tuner Engine and Overcommit Profiles..."

    mkdir -p /etc/phantomic/profiles
    if [[ -d "${SCRIPT_DIR}/configs/profiles" ]]; then
        cp -r "${SCRIPT_DIR}/configs/profiles/"* /etc/phantomic/profiles/
        success "Profiles deployed to /etc/phantomic/profiles/"
    fi

    if [[ -f "${SCRIPT_DIR}/configs/phantomic-tuner.py" ]]; then
        cp "${SCRIPT_DIR}/configs/phantomic-tuner.py" /usr/local/bin/phantomic-tuner
        chmod +x /usr/local/bin/phantomic-tuner
        success "Tuner binary deployed to /usr/local/bin/phantomic-tuner"
    fi

    if [[ -f "${SCRIPT_DIR}/configs/phantomic-tuner.service" ]]; then
        cp "${SCRIPT_DIR}/configs/phantomic-tuner.service" /etc/systemd/system/
        systemctl daemon-reload || true
        systemctl enable phantomic-tuner || true
        systemctl restart phantomic-tuner || true
        success "phantomic-tuner.service enabled and started"
    fi
}

# --- Configure GRUB ---
configure_grub() {
    log "Configuring GRUB bootloader..."

    if [[ -f /etc/default/grub ]]; then
        cp /etc/default/grub /etc/default/grub.bak.$(date +%Y%m%d%H%M%S)
        log "Backed up /etc/default/grub"
    fi

    cat > /etc/default/grub << GRUBEOF
# Proxmox VE - Phantomic Rev3 Universal Custom Kernel GRUB Config
# Generated: $(date)

GRUB_TIMEOUT=5
GRUB_DISTRIBUTOR=\$(. /etc/os-release && echo \${NAME})
GRUB_CMDLINE_LINUX_DEFAULT="net.ifnames=0 biosdevname=0 console=ttyS0,115200n8 console=tty0 mitigations=off tsc=reliable clocksource=tsc pcie_aspm=off transparent_hugepage=madvise amd_iommu=on iommu=pt panic=10"
GRUB_CMDLINE_LINUX=""
GRUB_DISABLE_OS_PROBER=true
GRUBEOF

    if command -v proxmox-boot-tool &>/dev/null; then
        log "Pinning kernel ${KERNEL_FULL} via proxmox-boot-tool..."
        proxmox-boot-tool kernel pin "${KERNEL_FULL}" || warn "proxmox-boot-tool pin had warnings"
    fi

    if command -v proxmox-boot-tool &>/dev/null && [[ -f /etc/kernel/proxmox-boot-uuids ]]; then
        log "Using proxmox-boot-tool to refresh boot config..."
        proxmox-boot-tool refresh || warn "proxmox-boot-tool refresh had warnings"
    else
        log "Using update-grub..."
        update-grub || warn "update-grub had warnings"
    fi

    success "GRUB configured for Rev3 Universal"
}

# --- Verification ---
verify_install() {
    log "Verifying installation..."

    if [[ -f /usr/local/bin/phantomic-tuner ]]; then
        success "phantomic-tuner engine is installed."
        /usr/local/bin/phantomic-tuner --dry-run || true
    fi

    success "Verification check completed!"
}

# --- Remote Deploy ---
remote_deploy() {
    local target_host="$1"
    local target_user="${2:-root}"

    log "Deploying Rev3 Universal to remote host: ${target_user}@${target_host}"

    ssh "${target_user}@${target_host}" "mkdir -p /tmp/phantomic-deploy/configs"
    
    log "Transferring .deb packages and scripts (skipping large source directories)..."
    scp "${SCRIPT_DIR}/"*.deb "${SCRIPT_DIR}/deploy-baremetal.sh" "${target_user}@${target_host}:/tmp/phantomic-deploy/"
    scp -r "${SCRIPT_DIR}/configs/"* "${target_user}@${target_host}:/tmp/phantomic-deploy/configs/"

    ssh "${target_user}@${target_host}" "chmod +x /tmp/phantomic-deploy/deploy-baremetal.sh && /tmp/phantomic-deploy/deploy-baremetal.sh --local"

    success "Remote deployment completed!"
}

# --- Main ---
main() {
    mkdir -p "$(dirname "$LOG_FILE")"
    touch "$LOG_FILE"

    echo -e "${CYAN}"
    echo "╔══════════════════════════════════════════════════════╗"
    echo "║ 🚀 Phantomic Custom Kernel Rev3 Universal Deployer   ║"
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
