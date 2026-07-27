#!/bin/bash
# =============================================================================
# Phantomic Rev4 Remote Controller (Runs on VM Builder)
# Orchestrates read-only hardware diagnostics on Bare-metal Target via SSH
# =============================================================================

set -euo pipefail

TARGET="${TARGET:-phantomic-target}"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
LOCAL_AUDIT_DIR="/root/rev4-audit"

log() {
    echo -e "[$(date +'%Y-%m-%d %H:%M:%S')] [CONTROLLER] $1"
}

error() {
    echo -e "[$(date +'%Y-%m-%d %H:%M:%S')] ❌ ERROR: $1"
    exit 1
}

check_connection() {
    log "Checking SSH connection to target '${TARGET}'..."
    ssh -o BatchMode=yes "${TARGET}" "uname -r" >/dev/null 2>&1 || error "Cannot connect to ${TARGET}. Check SSH key configuration."
    log "✅ SSH Connection to ${TARGET} verified."
}

sync_agent_script() {
    log "Uploading phantomic-diagnose.sh agent to ${TARGET}:/usr/local/sbin/phantomic-diagnose..."
    scp "${SCRIPT_DIR}/phantomic-diagnose.sh" "${TARGET}:/usr/local/sbin/phantomic-diagnose" >/dev/null
    ssh "${TARGET}" "chmod +x /usr/local/sbin/phantomic-diagnose"
}

cmd_snapshot() {
    check_connection
    sync_agent_script

    log "Triggering remote hardware snapshot on ${TARGET}..."
    ssh "${TARGET}" "/usr/local/sbin/phantomic-diagnose snapshot"

    log "Fetching snapshot log back to local VM..."
    mkdir -p "${LOCAL_AUDIT_DIR}"
    scp -r "${TARGET}:/root/rev4-audit/*" "${LOCAL_AUDIT_DIR}/" 2>/dev/null || true
    log "✅ Snapshot complete! Local copy saved to ${LOCAL_AUDIT_DIR}"
}

cmd_record() {
    local duration="${2:-60}"
    check_connection
    sync_agent_script

    log "Triggering remote hardware recording (${duration}s) on ${TARGET}..."
    ssh "${TARGET}" "/usr/local/sbin/phantomic-diagnose record ${duration}"

    log "Fetching telemetry logs back to local VM..."
    mkdir -p "${LOCAL_AUDIT_DIR}"
    scp -r "${TARGET}:/root/rev4-audit/*" "${LOCAL_AUDIT_DIR}/" 2>/dev/null || true
    log "✅ Recording complete! Telemetry logs saved to ${LOCAL_AUDIT_DIR}"
}

case "${1:-}" in
    snapshot)
        cmd_snapshot
        ;;
    record)
        cmd_record "$@"
        ;;
    check)
        check_connection
        ;;
    *)
        echo "Usage: $0 {check|snapshot|record [duration_seconds]}"
        echo "Example: TARGET=phantomic-target $0 snapshot"
        exit 1
        ;;
esac
