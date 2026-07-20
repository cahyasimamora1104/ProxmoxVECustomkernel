#!/bin/bash
# =============================================================================
# PVE Custom Kernel Auto-Builder & Updater v1.0
# Designed for AMD Ryzen 9 9950X - Phantomic Host
# =============================================================================

set -euo pipefail

# Workspaces
BASE_DIR="/usr/src/pve-custom-kernel"
SRC_DIR="${BASE_DIR}/source"
PATCH_DIR="${BASE_DIR}/patches"
CONFIG_EXTRA="${BASE_DIR}/config.extra"
LOG_FILE="/var/log/pve-custom-kernel-build.log"

# Log helpers
log() {
    local msg="[$(date +'%Y-%m-%d %H:%M:%S')] PVE-Kernel-Builder: $1"
    echo "$msg" >> "$LOG_FILE"
    echo "$msg"
    logger -t pve-kernel-builder "$1"
}

error() {
    log "❌ ERROR: $1"
    exit 1
}

# Prerequisites
mkdir -p "$BASE_DIR" "$PATCH_DIR"
touch "$LOG_FILE"

log "Starting PVE Custom Kernel builder checks..."

# Check if build-essential and git are installed
dpkg -s build-essential git >/dev/null 2>&1 || {
    log "Installing baseline build dependencies..."
    apt-get update && apt-get install -y build-essential git debhelper devscripts equivs || error "Failed to install baseline dependencies"
}

# Clone or Update Source
if [ ! -d "$SRC_DIR/.git" ]; then
    log "Cloning Proxmox kernel build harness..."
    git clone https://git.proxmox.com/git/pve-kernel.git "$SRC_DIR" || error "Failed to clone PVE kernel repository"
else
    log "Updating existing Proxmox kernel source..."
    cd "$SRC_DIR"
    git reset --hard
    git clean -fdx
    git pull || error "Failed to pull latest PVE kernel source updates"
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
    git submodule update --init --recursive || error "Failed to initialize submodules"
}

# Apply Patches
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
sed -i 's/^KREL_EXTRA=.*$/KREL_EXTRA=-phantomic-rev2/' Makefile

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
log "Target version to build: ${LATEST_VERSION}-phantomic-rev2"

# Build the Debian Packages (Running with normal CPU priority for maximum speed)
log "Compiling Custom PVE Kernel (using maximum CPU cores)..."
if SKIPABI=1 make deb; then
    log "✅ Compilation completed successfully!"
else
    error "Compilation failed!"
fi

# Install Compiled Packages
log "Installing newly compiled PVE Custom Kernel packages..."
# Find built deb packages in the source folder
dpkg -i "${SRC_DIR}"/*.deb || error "Failed to install compiled deb packages"

# Refresh Bootloader
log "Refreshing bootloader configurations..."
if command -v proxmox-boot-tool >/dev/null 2>&1; then
    proxmox-boot-tool refresh || log "Warning: proxmox-boot-tool refresh returned warning status"
else
    update-grub || log "Warning: update-grub returned warning status"
fi

log "🎉 PVE Custom Kernel (${LATEST_VERSION}-phantomic-secure) successfully built, installed, and ready! Please reboot at your scheduled maintenance time."
