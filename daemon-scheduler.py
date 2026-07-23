import time
import subprocess
from datetime import datetime, timezone, timedelta

# Target Time: 15:00 WIB which is 08:00 UTC
TARGET_HOUR = 8
TARGET_MINUTE = 0
SCRIPT_PATH = "/root/customkernel/run-scheduled-deploy.sh"
LOG_FILE = "/var/log/phantomic-scheduled-deploy.log"

def log(msg):
    log_msg = f"[{datetime.now(timezone.utc).strftime('%Y-%m-%d %H:%M:%S')} UTC] {msg}\n"
    print(log_msg.strip())
    with open(LOG_FILE, "a") as f:
        f.write(log_msg)

def main():
    log("=== Daemon Scheduler Started ===")
    
    # Calculate time difference
    now = datetime.now(timezone.utc)
    target = now.replace(hour=TARGET_HOUR, minute=TARGET_MINUTE, second=0, microsecond=0)
    
    # If the target time has already passed today, set it for tomorrow (safety margin)
    if now > target:
        target += timedelta(days=1)
        
    seconds_to_wait = (target - now).total_seconds()
    
    log(f"Target execution time: {target.strftime('%Y-%m-%d %H:%M:%S')} UTC (15:00 WIB)")
    log(f"Waiting for {seconds_to_wait:.1f} seconds (~{seconds_to_wait/60:.1f} minutes)...")
    
    # Sleep until target time
    time.sleep(seconds_to_wait)
    
    # Execute the deployment script
    log("Time reached! Executing deployment script...")
    try:
        res = subprocess.run(["/bin/bash", SCRIPT_PATH], capture_output=True, text=True, check=True)
        log("Execution successful!")
        log(f"Output: {res.stdout}")
    except subprocess.CalledProcessError as e:
        log(f"Execution FAILED with error: {e}")
        log(f"Stderr: {e.stderr}")
        log(f"Stdout: {e.stdout}")

if __name__ == "__main__":
    main()
