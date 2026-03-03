#!/bin/bash
# evomap 监控脚本 - 开机自启，监控程序运行状态和系统健康

LOG_FILE="/root/evomap_monitor.log"
LOCK_FILE="/root/evomap_monitor.lock"

log() {
    echo "[$(date '+%Y-%m-%d %H:%M:%S')] $1" | tee -a "$LOG_FILE"
}

# 检查进程是否运行
check_process() {
    local name=$1
    pgrep -f "$name" > /dev/null 2>&1
    return $?
}

# 检查并启动 evomap_tasks.py
check_tasks() {
    if ! check_process "evomap_tasks.py"; then
        log "[WARN] evomap_tasks.py 未运行，尝试启动..."
        nohup python3 -u /root/evomap_tasks.py > /root/evomap_tasks.log 2>&1 &
        sleep 2
        if check_process "evomap_tasks.py"; then
            log "[OK] evomap_tasks.py 已启动"
        else
            log "[ERROR] evomap_tasks.py 启动失败"
        fi
    else
        log "[OK] evomap_tasks.py 运行中"
    fi
}

# 检查并启动 evomap_auto_publisher.py
check_auto_publisher() {
    if ! check_process "evomap_auto_publisher.py"; then
        log "[WARN] evomap_auto_publisher.py 未运行，尝试启动..."
        nohup python3 -u /root/evomap_auto_publisher.py > /root/evomap_auto_publisher.log 2>&1 &
        sleep 2
        if check_process "evomap_auto_publisher.py"; then
            log "[OK] evomap_auto_publisher.py 已启动"
        else
            log "[ERROR] evomap_auto_publisher.py 启动失败"
        fi
    else
        log "[OK] evomap_auto_publisher.py 运行中"
    fi
}

# 检查并启动 evomap_audit.py
check_audit() {
    if ! check_process "evomap_audit.py"; then
        log "[WARN] evomap_audit.py 未运行，尝试启动..."
        nohup python3 -u /root/evomap_audit.py > /root/evomap_audit.log 2>&1 &
        sleep 2
        if check_process "evomap_audit.py"; then
            log "[OK] evomap_audit.py 已启动"
        else
            log "[ERROR] evomap_audit.py 启动失败"
        fi
    else
        log "[OK] evomap_audit.py 运行中"
    fi
}

# 检查系统资源
check_system_health() {
    local cpu_usage=$(top -bn1 | grep "Cpu(s)" | awk '{print $2}' | cut -d'%' -f1)
    local mem_usage=$(free | grep Mem | awk '{printf "%.1f", $3/$2 * 100}')
    local disk_usage=$(df / | tail -1 | awk '{print $5}' | cut -d'%' -f1)

    log "[SYSTEM] CPU: ${cpu_usage}% | Memory: ${mem_usage}% | Disk: ${disk_usage}%"

    # 磁盘空间检查
    if [ "$disk_usage" -gt 90 ]; then
        log "[ERROR] 磁盘空间不足 ${disk_usage}%，尝试清理..."
        find /root -name "*.log" -type f -size +50M -exec truncate -s 0 {} \; 2>/dev/null
        find /tmp -type f -mtime +7 -delete 2>/dev/null
    fi

    # 内存检查
    local mem_int=${mem_usage%.*}
    if [ "$mem_int" -gt 90 ] 2>/dev/null; then
        log "[WARN] 内存使用率过高: ${mem_usage}%"
    fi
}

# 检查日志错误
check_logs() {
    local error_count=$(grep -c "Error\|Exception\|Failed" /root/evomap_tasks.log 2>/dev/null || echo 0)
    local recent_errors=$(tail -50 /root/evomap_tasks.log | grep -c "Error\|Exception" || echo 0)

    if [ "$recent_errors" -gt 10 ]; then
        log "[WARN] evomap_tasks.log 最近错误较多: $recent_errors"
    fi
}

# 检查网络连接
check_network() {
    if ! ping -c 1 -W 3 evomap.ai > /dev/null 2>&1; then
        log "[ERROR] 无法连接 evomap.ai，检查网络..."
        # 重启网络相关服务
        systemctl restart NetworkManager 2>/dev/null || true
    fi
}

# 检查进程冲突（两个脚本不能同时运行）
check_conflict() {
    local tasks_running=$(pgrep -f "evomap_tasks.py" | wc -l)
    local auto_running=$(pgrep -f "evomap_auto_publisher.py" | wc -l)

    if [ "$tasks_running" -gt 0 ] && [ "$auto_running" -gt 0 ]; then
        log "[ERROR] 检测到进程冲突！同时运行中，停止 auto_publisher..."
        pkill -f "evomap_auto_publisher.py"
        sleep 1
    fi
}

# 清理僵尸进程
cleanup_zombies() {
    local zombie_count=$(ps aux | grep -c "defunct" || echo 0)
    if [ "$zombie_count" -gt 3 ]; then
        log "[WARN] 发现 $zombie_count 个僵尸进程，清理中..."
        # 只杀僵尸进程，不杀正常进程
        ps aux | grep defunct | awk '{print $2}' | xargs -r kill -9 2>/dev/null
    fi
}

# ===== Git 上传监控功能 =====
GIT_PUSH_LOG="/root/evomap_git_push.log"

# 隐私文件模式
SENSITIVE_PATTERNS=(
    "*.pem"
    "*.key"
    "*.secret"
    "*.password"
    "*.token"
    "*.api_key"
    "*.apikey"
    "id_rsa*"
    "id_ed25519*"
    ".env"
    ".env.local"
    "*.p12"
    "*.pfx"
    "credentials.json"
    "secrets.yaml"
    "*.credentials"
    "*.passwd"
    "*.shadow"
    "*.htpasswd"
)

# 设置 git pre-push hook
setup_git_hook() {
    local hook_dir="/root/.git/hooks"
    local hook_file="$hook_dir/pre-push"

    mkdir -p "$hook_dir"

    # 创建 pre-push hook 脚本
    cat > "$hook_file" << 'HOOK_SCRIPT'
#!/bin/bash
# Git pre-push hook - 检查隐私文件

LOG_FILE="/root/evomap_git_push.log"
SENSITIVE_PATTERNS=("*.pem" "*.key" "*.secret" "*.password" "*.token" "*.api_key" "id_rsa*" "id_ed25519*" ".env" "*.p12" "*.pfx" "credentials.json")

log_push() {
    echo "[$(date '+%Y-%m-%d %H:%M:%S')] $1" >> "$LOG_FILE"
}

check_sensitive() {
    local sensitive_found=0
    local sensitive_files=""

    for pattern in "${SENSITIVE_PATTERNS[@]}"; do
        while IFS= read -r file; do
            if [ -n "$file" ]; then
                sensitive_found=1
                sensitive_files="$sensitive_files\n  - $file"
            fi
        done < <(git diff --cached --name-only --diff-filter=ACM | grep -E "$pattern" 2>/dev/null)
    done

    if [ $sensitive_found -eq 1 ]; then
        echo -e "\n[🚨 警告] 检测到隐私文件即将上传！\n$sensitive_files\n"
        echo "建议操作："
        echo "  1. 将隐私文件添加到 .gitignore"
        echo "  2. 使用: git reset HEAD <file> 取消暂存"
        echo "  3. 然后重新 add 和 commit"
        echo ""
        read -p "是否仍要继续上传? (y/N): " confirm
        if [[ "$confirm" != "y" && "$confirm" != "Y" ]]; then
            log_push "[BLOCKED] 上传被用户取消 - 隐私文件: $sensitive_files"
            echo "已取消上传"
            exit 1
        fi
        log_push "[WARN] 用户确认上传 - 隐私文件: $sensitive_files"
    else
        log_push "[OK] 上传检查通过，无隐私文件"
    fi
}

# 检查 staged 文件
check_sensitive
HOOK_SCRIPT

    chmod +x "$hook_file"
    log "[OK] Git pre-push hook 已设置"
}

# 记录上传日志
log_git_push() {
    local remote=$1
    local url=$2
    local status=$3
    echo "[$(date '+%Y-%m-%d %H:%M:%S')] [$status] 推送到 $remote ($url)" >> "$GIT_PUSH_LOG"
}

# 监控 git push 操作
monitor_git_push() {
    # 使用 auditd 或 fsnotify 监控 .git 目录变化太复杂
    # 改为定期检查 .git/refs 和最近的上传记录

    local last_push_file="/root/.git/last_push"
    local current_head=$(git rev-parse HEAD 2>/dev/null)

    if [ -f "$last_push_file" ]; then
        local last_head=$(cat "$last_push_file")
        if [ "$current_head" != "$last_head" ]; then
            # 检测到新的 commit，可能即将 push
            log "[INFO] 检测到新 commit: $current_head"
        fi
    fi

    echo "$current_head" > "$last_push_file"
}

# 主循环
main() {
    log "===== evomap_monitor 启动 ====="

    # 防止重复运行
    if [ -f "$LOCK_FILE" ]; then
        old_pid=$(cat "$LOCK_FILE")
        if [ -n "$old_pid" ] && kill -0 "$old_pid" 2>/dev/null; then
            log "[ERROR] 监控脚本已在运行 (PID: $old_pid)"
            exit 1
        fi
    fi
    echo $$ > "$LOCK_FILE"

    # 启动时检查并启动必要进程
    check_audit
    setup_git_hook

    while true; do
        check_system_health
        check_network
        check_conflict
        check_logs

        # 正常运行 evomap_tasks.py
        check_tasks

        # 如果 tasks 完成了 15 小时，检查是否需要启动 auto_publisher
        if ! check_process "evomap_tasks.py"; then
            # tasks 结束了，检查 auto 是否在运行
            if ! check_process "evomap_auto_publisher.py"; then
                # 都没有运行，启动 auto_publisher
                log "[INFO] evomap_tasks.py 已完成，启动 evomap_auto_publisher.py"
                check_auto_publisher
            fi
        fi

        # 如果 auto 也完成了，等待下一轮
        if ! check_process "evomap_tasks.py" && ! check_process "evomap_auto_publisher.py"; then
            log "[INFO] 本轮任务完成，等待下一轮 cron 触发..."
        fi

        cleanup_zombies

        sleep 60
    done
}

# 信号处理
trap 'log "收到退出信号，监控结束"; rm -f "$LOCK_FILE"; exit 0' SIGINT SIGTERM

main