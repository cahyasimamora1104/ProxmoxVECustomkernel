#!/bin/bash
# =============================================================================
# Phantomic Custom Kernel - Scheduled Target Deployer & Rebooter
# Target 1: 185.128.227.149 (root / JUsR77BfEBkuuFIe)
# Target 2: 160.187.211.114 (root / ppPCO5v4w3HRZSEC)
# =============================================================================

LOG_FILE="/var/log/phantomic-scheduled-deploy.log"

log() {
    local msg="[$(date +'%Y-%m-%d %H:%M:%S')] $1"
    echo "$msg"
    echo "$msg" >> "$LOG_FILE"
}

# Array of targets: "IP:PASSWORD"
TARGETS=(
    "185.128.227.149:JUsR77BfEBkuuFIe"
    "160.187.211.114:ppPCO5v4w3HRZSEC"
)

log "=== STARTING SCHEDULED DEPLOYMENT TO TARGET VDS ==="

for target in "${TARGETS[@]}"; do
    IP=$(echo "$target" | cut -d':' -f1)
    PASS=$(echo "$target" | cut -d':' -f2)
    
    log "--------------------------------------------------"
    log "Processing target VDS: $IP"
    
    # 1. Test SSH Connection
    log "Testing SSH connection to $IP..."
    sshpass -p "$PASS" ssh -o ConnectTimeout=10 -o StrictHostKeyChecking=no root@$IP "echo 'Connection OK'" >> "$LOG_FILE" 2>&1
    if [ $? -ne 0 ]; then
        log "ERROR: Cannot connect to $IP via SSH. Skipping this target!"
        continue
    fi
    
    # 2. Create remote deploy directory
    log "Creating deploy folder on target $IP..."
    sshpass -p "$PASS" ssh -o StrictHostKeyChecking=no root@$IP "mkdir -p /tmp/phantomic-deploy/configs" >> "$LOG_FILE" 2>&1
    
    # 3. Transfer packages & configuration files
    log "Transferring files to target $IP..."
    sshpass -p "$PASS" scp -o StrictHostKeyChecking=no /root/customkernel/proxmox-kernel-7.0.14-5-phantomic-rev2-pve_7.0.14-5_amd64.deb root@$IP:/tmp/phantomic-deploy/ >> "$LOG_FILE" 2>&1
    sshpass -p "$PASS" scp -o StrictHostKeyChecking=no /root/customkernel/proxmox-headers-7.0.14-5-phantomic-rev2-pve_7.0.14-5_amd64.deb root@$IP:/tmp/phantomic-deploy/ >> "$LOG_FILE" 2>&1
    sshpass -p "$PASS" scp -o StrictHostKeyChecking=no /root/customkernel/configs/sysctl-phantomic.conf root@$IP:/tmp/phantomic-deploy/configs/ >> "$LOG_FILE" 2>&1
    sshpass -p "$PASS" scp -o StrictHostKeyChecking=no /root/customkernel/configs/kvm-phantomic.conf root@$IP:/tmp/phantomic-deploy/configs/ >> "$LOG_FILE" 2>&1
    sshpass -p "$PASS" scp -o StrictHostKeyChecking=no /root/customkernel/deploy-baremetal.sh root@$IP:/tmp/phantomic-deploy/ >> "$LOG_FILE" 2>&1
    
    # 4. Run local deployment script on target
    log "Executing deployment script on target $IP..."
    # Note: We send 'y' to the reinstall prompt if the kernel is already there
    sshpass -p "$PASS" ssh -o StrictHostKeyChecking=no root@$IP "echo 'y' | bash /tmp/phantomic-deploy/deploy-baremetal.sh --local" >> "$LOG_FILE" 2>&1
    if [ $? -eq 0 ]; then
        log "SUCCESS: Kernel installed successfully on $IP"
        
        # 5. Remote Reboot target
        log "Triggering remote reboot on $IP..."
        sshpass -p "$PASS" ssh -o StrictHostKeyChecking=no root@$IP "nohup reboot >/dev/null 2>&1 &" >> "$LOG_FILE" 2>&1
        log "Reboot command sent to $IP!"
    else
        log "ERROR: Kernel installation FAILED on $IP. Check log file /var/log/phantomic-scheduled-deploy.log on host."
    fi
done

log "=== SCHEDULED DEPLOYMENT PROCESS FINISHED ==="
