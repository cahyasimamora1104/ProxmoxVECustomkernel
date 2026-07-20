#!/bin/bash
# =============================================================================
# Phantomic Custom Kernel - Baremetal Deployment Script
# Target: AMD Ryzen 9 9950X Proxmox VE Host
# =============================================================================

set -euo pipefail

# --- Configuration ---
KERNEL_VERSION="7.0.14-5"
KERNEL_FLAVOR="phantomic-rev2"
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
    log "Running pre-flight checks..."

    # Must be root
    [[ $EUID -eq 0 ]] || error "This script must be run as root"

    # Check if Proxmox is installed
    command -v pveversion &>/dev/null || warn "pveversion not found - is this a Proxmox host?"

    # Check architecture
    [[ "$(dpkg --print-architecture)" == "amd64" ]] || error "Only amd64 architecture is supported"

    # Check disk space (need ~1GB free for kernel install)
    local avail_mb
    avail_mb=$(df -m /boot | tail -1 | awk '{print $4}')
    [[ $avail_mb -gt 500 ]] || error "Not enough space on /boot (need 500MB+, have ${avail_mb}MB)"

    # Check required .deb files
    local kernel_deb="${PKG_DIR}/proxmox-kernel-${KERNEL_FULL}_${KERNEL_VERSION}_amd64.deb"
    local headers_deb="${PKG_DIR}/proxmox-headers-${KERNEL_FULL}_${KERNEL_VERSION}_amd64.deb"

    [[ -f "$kernel_deb" ]] || error "Kernel package not found: $kernel_deb"
    [[ -f "$headers_deb" ]] || error "Headers package not found: $headers_deb"

    success "Pre-flight checks passed"
}

# --- Install Kernel Packages ---
install_kernel() {
    log "Installing Phantomic custom kernel packages..."

    local kernel_deb="${PKG_DIR}/proxmox-kernel-${KERNEL_FULL}_${KERNEL_VERSION}_amd64.deb"
    local headers_deb="${PKG_DIR}/proxmox-headers-${KERNEL_FULL}_${KERNEL_VERSION}_amd64.deb"

    # Check if already installed
    if dpkg -l "proxmox-kernel-${KERNEL_FULL}" &>/dev/null 2>&1; then
        warn "Kernel ${KERNEL_FULL} is already installed"
        read -p "Reinstall? (y/N): " -r reply
        [[ "$reply" =~ ^[Yy]$ ]] || { log "Skipping kernel install"; return 0; }
        dpkg -i --force-overwrite "$kernel_deb" || error "Failed to install kernel package"
    else
        dpkg -i "$kernel_deb" || error "Failed to install kernel package"
    fi

    dpkg -i "$headers_deb" || error "Failed to install headers package"

    success "Kernel packages installed successfully"
}

# --- Apply System Configurations ---
apply_configs() {
    log "Applying system configurations..."

    # Sysctl configuration
    if [[ -f "${SCRIPT_DIR}/configs/sysctl-phantomic.conf" ]]; then
        cp "${SCRIPT_DIR}/configs/sysctl-phantomic.conf" /etc/sysctl.d/99-phantomic.conf
        sysctl --system &>/dev/null
        success "Sysctl configuration applied"
    else
        warn "sysctl-phantomic.conf not found, skipping"
    fi

    # KVM modprobe configuration
    if [[ -f "${SCRIPT_DIR}/configs/kvm-phantomic.conf" ]]; then
        cp "${SCRIPT_DIR}/configs/kvm-phantomic.conf" /etc/modprobe.d/kvm-phantomic.conf
        success "KVM modprobe configuration applied"
    else
        warn "kvm-phantomic.conf not found, skipping"
    fi
}

# --- Configure GRUB ---
configure_grub() {
    log "Configuring GRUB bootloader..."

    # Detect boot disk UUID
    local root_uuid
    root_uuid=$(findmnt -no UUID /)

    # Detect the GRUB menu entry ID for phantomic kernel
    local grub_entry="gnulinux-advanced-${root_uuid}>gnulinux-${KERNEL_FULL}-advanced-${root_uuid}"

    # Backup existing GRUB config
    cp /etc/default/grub /etc/default/grub.bak.$(date +%Y%m%d%H%M%S)
    log "Backed up /etc/default/grub"

    # Write new GRUB config - Baremetal optimized
    cat > /etc/default/grub << GRUBEOF
# Proxmox VE - Phantomic Custom Kernel GRUB Config
# Baremetal Deployment - AMD Ryzen 9 9950X
# Generated: $(date)

GRUB_DEFAULT="${grub_entry}"
GRUB_TIMEOUT=5
GRUB_DISTRIBUTOR=\$(. /etc/os-release && echo \${NAME})
GRUB_CMDLINE_LINUX_DEFAULT="net.ifnames=0 biosdevname=0 console=ttyS0,115200n8 console=tty0 mitigations=off tsc=reliable clocksource=tsc processor.max_cstate=0 pcie_aspm=off transparent_hugepage=madvise amd_iommu=on iommu=pt panic=10 hugepagesz=1G"
GRUB_CMDLINE_LINUX=""

# Disable os-prober to protect guest OS filesystems
GRUB_DISABLE_OS_PROBER=true
GRUBEOF

    # Update GRUB
    if command -v proxmox-boot-tool &>/dev/null && [[ -f /etc/kernel/proxmox-boot-uuids ]]; then
        log "Using proxmox-boot-tool to refresh boot config..."
        proxmox-boot-tool refresh || warn "proxmox-boot-tool refresh had warnings"
    else
        log "Using update-grub..."
        update-grub || warn "update-grub had warnings"
    fi

    success "GRUB configured with Phantomic kernel as default"
}

# --- Pin Kernel (Prevent Auto-Removal) ---
pin_kernel() {
    log "Pinning Phantomic kernel to prevent auto-removal..."

    # Create apt pin to hold the custom kernel
    cat > /etc/apt/preferences.d/phantomic-kernel << PINEOF
Package: proxmox-kernel-${KERNEL_FULL}
Pin: version ${KERNEL_VERSION}
Pin-Priority: 1001

Package: proxmox-headers-${KERNEL_FULL}
Pin: version ${KERNEL_VERSION}
Pin-Priority: 1001
PINEOF

    # Mark packages as held
    apt-mark hold "proxmox-kernel-${KERNEL_FULL}" "proxmox-headers-${KERNEL_FULL}" 2>/dev/null || true

    success "Kernel packages pinned and held"
}

# --- Verification ---
verify_install() {
    log "Verifying installation..."
    local errors=0

    # Check kernel files exist
    if [[ -f "/boot/vmlinuz-${KERNEL_FULL}" ]]; then
        success "Kernel image found: /boot/vmlinuz-${KERNEL_FULL}"
    else
        warn "Kernel image NOT found!"
        ((errors++))
    fi

    if [[ -f "/boot/initrd.img-${KERNEL_FULL}" ]]; then
        success "Initrd image found: /boot/initrd.img-${KERNEL_FULL}"
    else
        warn "Initrd image NOT found!"
        ((errors++))
    fi

    # Check GRUB entry
    if grep -q "${KERNEL_FULL}" /boot/grub/grub.cfg 2>/dev/null; then
        success "GRUB entry found for ${KERNEL_FULL}"
    else
        warn "GRUB entry for ${KERNEL_FULL} NOT found!"
        ((errors++))
    fi

    # Check packages
    if dpkg -l "proxmox-kernel-${KERNEL_FULL}" 2>/dev/null | grep -q -E "^(ii|hi)"; then
        success "Kernel package installed correctly"
    else
        warn "Kernel package NOT installed!"
        ((errors++))
    fi

    # Check sysctl
    if [[ -f /etc/sysctl.d/99-phantomic.conf ]]; then
        success "Sysctl configuration in place"
    fi

    # Check KVM config
    if [[ -f /etc/modprobe.d/kvm-phantomic.conf ]]; then
        success "KVM modprobe configuration in place"
    fi

    echo ""
    if [[ $errors -eq 0 ]]; then
        success "All verification checks passed!"
        echo ""
        echo -e "${GREEN}╔═══════════════════════════════════════════════════════════╗${NC}"
        echo -e "${GREEN}║  Phantomic Custom Kernel ${KERNEL_FULL} Ready!  ║${NC}"
        echo -e "${GREEN}║  Reboot to activate the new kernel.                     ║${NC}"
        echo -e "${GREEN}║                                                         ║${NC}"
        echo -e "${GREEN}║  Run: reboot                                            ║${NC}"
        echo -e "${GREEN}║  After reboot verify: uname -r                          ║${NC}"
        echo -e "${GREEN}╚═══════════════════════════════════════════════════════════╝${NC}"
    else
        warn "$errors verification check(s) failed - review warnings above"
    fi
}

# --- Remote Deploy Mode ---
remote_deploy() {
    local target_host="$1"
    local target_user="${2:-root}"

    log "Deploying to remote host: ${target_user}@${target_host}"

    # Files to transfer
    local files=(
        "${PKG_DIR}/proxmox-kernel-${KERNEL_FULL}_${KERNEL_VERSION}_amd64.deb"
        "${PKG_DIR}/proxmox-headers-${KERNEL_FULL}_${KERNEL_VERSION}_amd64.deb"
        "${SCRIPT_DIR}/configs/sysctl-phantomic.conf"
        "${SCRIPT_DIR}/configs/kvm-phantomic.conf"
        "${SCRIPT_DIR}/deploy-baremetal.sh"
    )

    # Create temp dir on target
    ssh "${target_user}@${target_host}" "mkdir -p /tmp/phantomic-deploy/configs"

    # Transfer files
    for f in "${files[@]}"; do
        if [[ -f "$f" ]]; then
            local dest="/tmp/phantomic-deploy/"
            [[ "$f" == *configs/* ]] && dest="/tmp/phantomic-deploy/configs/"
            scp "$f" "${target_user}@${target_host}:${dest}"
            log "Transferred: $(basename "$f")"
        fi
    done

    # Execute deploy script on target
    ssh "${target_user}@${target_host}" "chmod +x /tmp/phantomic-deploy/deploy-baremetal.sh && /tmp/phantomic-deploy/deploy-baremetal.sh --local"

    success "Remote deployment completed!"
}

# --- Uninstall ---
uninstall() {
    log "Uninstalling Phantomic kernel..."

    # Check we're not running the kernel we're trying to remove
    if [[ "$(uname -r)" == "${KERNEL_FULL}" ]]; then
        error "Cannot uninstall running kernel! Boot into stock kernel first."
    fi

    apt-mark unhold "proxmox-kernel-${KERNEL_FULL}" "proxmox-headers-${KERNEL_FULL}" 2>/dev/null || true
    dpkg -r "proxmox-headers-${KERNEL_FULL}" "proxmox-kernel-${KERNEL_FULL}" 2>/dev/null || true
    rm -f /etc/apt/preferences.d/phantomic-kernel
    rm -f /etc/sysctl.d/99-phantomic.conf
    rm -f /etc/modprobe.d/kvm-phantomic.conf

    # Restore GRUB
    local latest_backup
    latest_backup=$(ls -t /etc/default/grub.bak.* 2>/dev/null | head -1)
    if [[ -n "$latest_backup" ]]; then
        cp "$latest_backup" /etc/default/grub
        log "Restored GRUB config from backup"
    fi

    update-grub
    success "Phantomic kernel uninstalled"
}

# --- Usage ---
usage() {
    echo -e "${BLUE}Phantomic Custom Kernel - Baremetal Deployment Tool${NC}"
    echo ""
    echo "Usage: $0 [OPTION]"
    echo ""
    echo "Options:"
    echo "  --local            Full local install (kernel + configs + GRUB)"
    echo "  --kernel-only      Install kernel packages only"
    echo "  --configs-only     Apply system configs only (sysctl, kvm)"
    echo "  --grub-only        Configure GRUB only"
    echo "  --remote HOST      Deploy to remote host via SSH"
    echo "  --verify           Run verification checks only"
    echo "  --uninstall        Remove Phantomic kernel and configs"
    echo "  --help             Show this help message"
    echo ""
}

# --- Main ---
main() {
    mkdir -p "$(dirname "$LOG_FILE")"
    touch "$LOG_FILE"

    echo -e "${CYAN}"
    echo "╔══════════════════════════════════════════════════════╗"
    echo "║     🔮 Phantomic Custom Kernel Deployer v1.0       ║"
    echo "║     Target: AMD Ryzen 9 9950X Bare Metal           ║"
    echo "╚══════════════════════════════════════════════════════╝"
    echo -e "${NC}"

    case "${1:-}" in
        --local)
            preflight
            install_kernel
            apply_configs
            configure_grub
            pin_kernel
            verify_install
            ;;
        --kernel-only)
            preflight
            install_kernel
            pin_kernel
            verify_install
            ;;
        --configs-only)
            apply_configs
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
        --uninstall)
            uninstall
            ;;
        --help|"")
            usage
            ;;
        *)
            error "Unknown option: $1. Use --help for usage."
            ;;
    esac
}

main "$@"
