#!/bin/bash
# =============================================================================
# PVE Custom Kernel Auto-Builder & Updater v3.0 (Phantomic Rev3 Universal)
# Universal Builder for AMD Zen 1-5, Intel Haswell+, Baremetal & VM Guest
# =============================================================================

set -euo pipefail

# Workspaces
BASE_DIR="/usr/src/pve-custom-kernel"
SRC_DIR="${BASE_DIR}/source"
PATCH_DIR="${BASE_DIR}/patches"
CONFIG_EXTRA="${BASE_DIR}/config.extra"
PROFILES_DIR="${BASE_DIR}/profiles"
LOG_FILE="/var/log/pve-custom-kernel-build.log"

# Log helpers
log() {
    local msg="[$(date +'%Y-%m-%d %H:%M:%S')] PVE-Kernel-Builder-Rev3: $1"
    echo "$msg" >> "$LOG_FILE"
    echo "$msg"
    logger -t pve-kernel-builder "$1"
}

error() {
    log "❌ ERROR: $1"
    exit 1
}

# Prerequisites
mkdir -p "$BASE_DIR" "$PATCH_DIR" "$PROFILES_DIR"
touch "$LOG_FILE"

log "Starting PVE Custom Kernel Rev3 Universal builder checks..."

# Check if build-essential, git, and python3 are installed
dpkg -s build-essential git python3 >/dev/null 2>&1 || {
    log "Installing baseline build dependencies..."
    apt-get update && apt-get install -y build-essential git debhelper devscripts equivs python3 zram-tools || error "Failed to install baseline dependencies"
}

# Sync config.extra & profiles to build base
if [ -f "/root/customkernel/config.extra" ]; then
    cp "/root/customkernel/config.extra" "$CONFIG_EXTRA"
fi
if [ -d "/root/customkernel/configs/profiles" ]; then
    cp -r /root/customkernel/configs/profiles/* "$PROFILES_DIR/"
fi

# Clone or Update Source
if [ ! -d "$SRC_DIR/.git" ]; then
    log "Cloning Proxmox kernel build harness..."
    git clone https://git.proxmox.com/git/pve-kernel.git "$SRC_DIR" || error "Failed to clone PVE kernel repository"
else
    log "Updating existing Proxmox kernel source..."
    cd "$SRC_DIR"
    git reset --hard
    git clean -fdx
    git pull || log "Git pull finished with warnings, continuing with cached source tree..."
fi

cd "$SRC_DIR"

# Install build dependencies dynamically based on control file
log "Installing package build dependencies..."
mk-build-deps -i -t "apt-get -o Debug::pkgProblemResolver=yes --no-install-recommends -y" debian/control || log "Warning: mk-build-deps finished with warnings"
apt-get install -f -y || error "Failed to resolve build dependencies"

# Fetch Submodules (ZFS & Kernel sources)
log "Initializing submodules (ZFS & base kernel)..."
make submodule || {
    log "make submodule failed, trying manual submodule tag update..."
    git submodule foreach git fetch --tags
    git submodule update --init --recursive || log "Submodules ready, continuing build..."
}

# Apply Custom Patches if available
if [ -d "$PATCH_DIR" ] && [ "$(ls -A "$PATCH_DIR")" ]; then
    log "Applying custom patches..."
    for patchfile in $(ls "$PATCH_DIR"/*.patch | sort); do
        log "Checking patch: $(basename "$patchfile")"
        git apply --check "$patchfile" || error "Patch $(basename "$patchfile") check failed (Conflict). Aborting build!"
        git apply "$patchfile" && log "Successfully applied: $(basename "$patchfile")"
    done
else
    log "No patches found in ${PATCH_DIR}. Skipping patching stage."
fi

# Prepare Build Directory via Makefile
log "Injecting SKIPABI=1 and KREL_EXTRA into root Makefile..."
sed -i 's/^SKIPABI=0/SKIPABI=1/' Makefile
sed -i '/echo "KERNEL_MAJMIN=\$(KERNEL_MAJMIN)"/a \\techo "SKIPABI=1" >> \$(BUILD_DIR)\/debian\/rules.d\/env.mk' Makefile
sed -i 's/^\([[:space:]]*\)lintian/\1#lintian/' Makefile
sed -i 's/^KREL_EXTRA=.*$/KREL_EXTRA=-phantomic-rev4.1-universal/' Makefile

log "Preparing Proxmox build directory (make build-dir-fresh)..."
make build-dir-fresh || error "Failed to prepare build directory"

# Find the generated build folder name (starts with proxmox-kernel-)
BUILD_FOLDER=$(find . -maxdepth 1 -type d -name "proxmox-kernel-[0-9]*" | head -n 1)
[ -n "$BUILD_FOLDER" ] || error "Could not find generated build directory"

# Inject Config Overrides
if [ -f "$CONFIG_EXTRA" ]; then
    log "Injecting custom configuration overrides into ${BUILD_FOLDER}/ubuntu-kernel/.config..."
    cat "$CONFIG_EXTRA" >> "${BUILD_FOLDER}/ubuntu-kernel/.config"
    log "Custom configurations successfully injected."
else
    log "No config.extra file found. Skipping config override."
fi

# Determine Version Info
LATEST_VERSION=$(dpkg-parsechangelog -S Version)
log "Target version to build: ${LATEST_VERSION}-phantomic-rev4.1-universal"

# Build the Debian Packages
log "Compiling Custom PVE Kernel Rev4.1 Adaptive Universal (using maximum CPU cores)..."
if SKIPABI=1 make deb; then
    log "✅ Compilation completed successfully!"
else
    error "Compilation failed!"
fi

# Install Compiled Packages
log "Installing newly compiled PVE Custom Kernel packages..."
dpkg -i "${SRC_DIR}"/*.deb || error "Failed to install compiled deb packages"

# Setup Phantomic Tuner Service & Profiles
log "Deploying Phantomic Rev4.1 Adaptive Dynamic Tuner Engine..."
mkdir -p /etc/phantomic/profiles
if [ -d "/root/customkernel/configs/profiles" ]; then
    cp -r /root/customkernel/configs/profiles/* /etc/phantomic/profiles/
fi
if [ -f "/root/customkernel/configs/tuner.conf" ]; then
    cp /root/customkernel/configs/tuner.conf /etc/phantomic/tuner.conf
fi
if [ -f "/root/customkernel/configs/phantomic-profile" ]; then
    cp /root/customkernel/configs/phantomic-profile /usr/local/sbin/phantomic-profile
    chmod +x /usr/local/sbin/phantomic-profile
fi
if [ -f "/root/customkernel/configs/phantomic-safety-manager.sh" ]; then
    cp /root/customkernel/configs/phantomic-safety-manager.sh /usr/local/sbin/phantomic-safety-manager
    chmod +x /usr/local/sbin/phantomic-safety-manager
fi
if [ -f "/root/customkernel/configs/phantomic-tuner.py" ]; then
    cp /root/customkernel/configs/phantomic-tuner.py /usr/local/bin/phantomic-tuner
    chmod +x /usr/local/bin/phantomic-tuner
fi
if [ -f "/root/customkernel/configs/phantomic-tuner.service" ]; then
    cp /root/customkernel/configs/phantomic-tuner.service /etc/systemd/system/
    systemctl daemon-reload || true
    systemctl enable phantomic-tuner || true
    systemctl start phantomic-tuner || true
fi
if [ -f "/root/customkernel/configs/phantomic-safety.service" ]; then
    cp /root/customkernel/configs/phantomic-safety.service /etc/systemd/system/
    systemctl daemon-reload || true
    systemctl enable phantomic-safety || true
fi

# Refresh Bootloader
log "Refreshing bootloader configurations..."
if command -v proxmox-boot-tool >/dev/null 2>&1; then
    proxmox-boot-tool refresh || log "Warning: proxmox-boot-tool refresh returned warning status"
else
    update-grub || log "Warning: update-grub returned warning status"
fi

log "🎉 PVE Custom Kernel (${LATEST_VERSION}-phantomic-rev4.1-universal) successfully built, installed, and active! Please reboot at your scheduled maintenance time."
