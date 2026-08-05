#!/bin/bash
# =============================================================================
# Phantomic Rev4.1 Safety Manager Watchdog (Level 3 Boot Safety)
# Monitors staged boots and rolls back automatically if unconfirmed or unstable
# =============================================================================

STAGED_FILE="/var/run/phantomic-staged-profile"
CONFIRMED_FILE="/var/run/phantomic-boot-confirmed"
WATCHDOG_TIMEOUT=${WATCHDOG_TIMEOUT:-180} # 3 minutes to confirm boot
LOG_FILE="/var/log/phantomic/safety-watchdog.log"

log() {
    local msg="[$(date +'%Y-%m-%d %H:%M:%S')] [SAFETY-WATCHDOG] $1"
    echo "$msg"
    echo "$msg" >> "$LOG_FILE"
}

mkdir -p /var/log/phantomic

if [[ ! -f "$STAGED_FILE" ]]; then
    log "No staged profile pending. System is committed and stable. Exiting."
    exit 0
fi

staged_profile=$(cat "$STAGED_FILE")
log "PENDING STAGED PROFILE DETECTED: '${staged_profile}'"
log "Watchdog active. Waiting ${WATCHDOG_TIMEOUT} seconds for operator to run 'phantomic-profile commit'..."

# Start watchdog countdown
elapsed=0
while [[ $elapsed -lt $WATCHDOG_TIMEOUT ]]; do
    # 1. Check if boot has been confirmed
    if [[ -f "$CONFIRMED_FILE" ]]; then
        log "✅ Boot successfully confirmed by operator! Committing changes."
        exit 0
    fi

    # 2. Check physical health indicators (Basic sanity checks during testing)
    # Check if CPU PSI avg10 is excessively high (sustained physical stall > 85%)
    if [[ -f /proc/pressure/cpu ]]; then
        cpu_psi=$(awk '/some/ {split($2,a,"="); print a[2]}' /proc/pressure/cpu)
        # Check if CPU PSI is float and greater than 85
        if (( $(echo "$cpu_psi > 85.0" | bc -l 2>/dev/null || echo 0) )); then
            log "⚠️ CRITICAL STALL DETECTED: CPU PSI is ${cpu_psi}%! Initiating safety rollback."
            break
        fi
    fi

    sleep 5
    elapsed=$((elapsed + 5))
    
    if (( elapsed % 30 == 0 )); then
        log "Watchdog status: $((WATCHDOG_TIMEOUT - elapsed)) seconds remaining..."
    fi
done

# If we get here, either timeout happened or a critical stall was detected
log "❌ WATCHDOG TIMED OUT OR INSTABILITY DETECTED!"
log "Triggering automatic rollback to restore stable configuration..."

# Execute rollback using profile CLI
if command -v phantomic-profile &>/dev/null; then
    phantomic-profile rollback >> "$LOG_FILE" 2>&1
else
    # Fallback to local script if CLI not globally symlinked
    /usr/local/sbin/phantomic-profile rollback >> "$LOG_FILE" 2>&1 || python3 /root/customkernel/configs/phantomic-profile rollback >> "$LOG_FILE" 2>&1
fi

log "Rebooting the server back into stable configuration in 5 seconds..."
sleep 5
reboot
