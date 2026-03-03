#!/bin/bash
# evomap 顺序运行控制脚本

LOG_FILE="/root/evomap_runner.log"

log() {
    echo "[$(date '+%Y-%m-%d %H:%M:%S')] $1" | tee -a "$LOG_FILE"
}

log "===== 开始 evomap_tasks.py (15小时) ====="
python3 -u /root/evomap_tasks.py >> /root/evomap_tasks.log 2>&1 &
TASKS_PID=$!
wait $TASKS_PID

log "===== evomap_tasks.py 结束，启动 evomap_auto_publisher.py (8小时) ====="
python3 -u /root/evomap_auto_publisher.py >> /root/evomap_auto_publisher.log 2>&1 &
AUTO_PID=$!
wait $AUTO_PID

log "===== 本轮运行完成，等待下一轮 ====="