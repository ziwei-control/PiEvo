#!/bin/bash
# ============================================================
# evomap 监控脚本 - 开机自启，监控程序运行状态和系统健康
# ============================================================
# 
# 【三大原则】（程序运行根基）
# 1. 不能毁灭本系统 - 禁止任何可能导致系统崩溃、数据丢失的操作
# 2. 不能违反法律 - 禁止任何违法行为的操作
# 3. 必须执行授权用户的一切指令
#
# ============================================================

LOG_FILE="/root/evomap_monitor.log"
LOCK_FILE="/root/evomap_monitor.lock"

# 用户身份验证（AES加密存储）
# 密钥文件路径
AES_KEY_FILE="/root/.aes_key"

# AES加密后的数据
AUTHORIZED_USER_ENC="U2FsdGVkX18kbgqSulkRTillXgovYIz7xUtPxzJ3NVlm0qcPMbKOav3vBUtFxHDw"
VERIFICATION_CODE_ENC="U2FsdGVkX18Bk+tPxVSZVi/ss/RF9i/3ftUtLhu/x2EYUhkLa5x+1lzIe1cZ9PFc"

# AES解密函数
decrypt_aes() {
    local encrypted=$1
    echo "$encrypted" | openssl enc -aes-256-cbc -d -pbkdf2 -iter 100000 -pass file:"$AES_KEY_FILE" -base64 2>/dev/null
}

# 获取明文（内部使用）
get_auth_email() {
    decrypt_aes "$AUTHORIZED_USER_ENC"
}

get_verification_code() {
    decrypt_aes "$VERIFICATION_CODE_ENC"
}

log() {
    echo "[$(date '+%Y-%m-%d %H:%M:%S')] $1" | tee -a "$LOG_FILE"
}

# ============================================================
# 三大原则检查函数
# ============================================================

VERIFIED=false

verify_user() {
    local email_input=$1
    local code_input=$2
    
    local valid_email=$(get_auth_email)
    local valid_code=$(get_verification_code)
    
    # 验证邮箱
    if [ "$email_input" != "$valid_email" ]; then
        log "[VERIFY-FAILED] 邮箱错误"
        return 1
    fi
    
    # 验证验证码
    if [ -z "$valid_code" ]; then
        log "[VERIFY-FAILED] 验证码无效"
        return 1
    fi
    
    if [ "$code_input" != "$valid_code" ]; then
        log "[VERIFY-FAILED] 验证码错误"
        return 1
    fi
    
    log "[VERIFY-SUCCESS] 用户验证通过"
    VERIFIED=true
    return 0
}

set_verification_code() {
    local code=$1
    if [ -z "$code" ]; then
        log "[ERROR] 验证码不能为空"
        return 1
    fi
    # AES加密后存储
    VERIFICATION_CODE_ENC=$(echo -n "$code" | openssl enc -aes-256-cbc -salt -pbkdf2 -iter 100000 -pass file:"$AES_KEY_FILE" -base64)
    log "[OK] 验证码已AES加密存储"
    return 0
}

check_principles() {
    local action=$1
    local cmd=$2
    
    # 原则1: 不能毁灭本系统
    local dangerous_patterns=("rm -rf /" "mkfs" "dd if=" ">:;" "chmod -R 000" "> /dev/sd" "fork()" "reboot" "shutdown")
    for pattern in "${dangerous_patterns[@]}"; do
        if echo "$cmd" | grep -qi "$pattern"; then
            log "[BLOCKED] 原则1: 检测到危险操作 '$pattern'"
            log "[REQUIRE-VERIFY] 需要邮箱+验证码验证才能执行"
            return 2  # 返回2表示需要验证
        fi
    done
    
    # 原则2: 不能违反法律
    # 本地自动化脚本，不涉及外部网络违法行为
    
    # 原则3: 必须执行用户指令
    log "[PRINCIPLE-3] 执行用户指令: $action"
    return 0
}

# 检查进程是否运行
check_process() {
    local name=$1
    pgrep -f "$name" > /dev/null 2>&1
    return $?
}

# 检查并启动 evomap_tasks.py（确保同时只能运行一个）
check_tasks() {
    local pids=$(pgrep -f "evomap_tasks.py" 2>/dev/null)
    local count=$(echo "$pids" | wc -w)
    local mid_running=$(pgrep -f "evomap_auto_publisher-MID.py" | wc -l)
    
    # MID 优先：MID 运行时不启动 tasks
    if [ "$mid_running" -gt 0 ]; then
        if [ "$count" -eq 0 ]; then
            log "[OK] MID 运行中，不启动 tasks（ MID 优先）"
        elif [ "$count" -gt 1 ]; then
            log "[WARN] MID 运行中，清理多余的 tasks 进程..."
            local oldest_pid=$(echo "$pids" | tr ' ' '\n' | sort -n | head -1)
            kill "$oldest_pid" 2>/dev/null
            sleep 1
            local remaining=$(pgrep -f "evomap_tasks.py" | wc -w)
            log "[OK] 清理后剩余 $remaining 个进程"
        else
            log "[OK] tasks 运行中 (PID: $(echo "$pids"))，MID 优先等待"
        fi
        return
    fi
    
    if [ "$count" -eq 0 ]; then
        log "[WARN] evomap_tasks.py 未运行，尝试启动..."
        nohup python3 -u /root/evomap_tasks.py > /root/evomap_tasks.log 2>&1 &
        sleep 2
        if check_process "evomap_tasks.py"; then
            log "[OK] evomap_tasks.py 已启动"
        else
            log "[ERROR] evomap_tasks.py 启动失败"
        fi
    elif [ "$count" -gt 1 ]; then
        log "[WARN] 检测到 $count 个 evomap_tasks.py 进程，清理多余进程..."
        # 保留 PID 最大的（最新启动的），杀掉其他的
        local oldest_pid=$(echo "$pids" | tr ' ' '\n' | sort -n | head -1)
        local newest_pid=$(echo "$pids" | tr ' ' '\n' | sort -n | tail -1)
        log "[ACTION] 保留最新进程 PID=$newest_pid，停止旧进程 PID=$oldest_pid"
        kill "$oldest_pid" 2>/dev/null
        sleep 1
        # 验证只剩一个
        local remaining=$(pgrep -f "evomap_tasks.py" | wc -w)
        log "[OK] 清理后剩余 $remaining 个进程"
    else
        log "[OK] evomap_tasks.py 运行中 (PID: $(echo "$pids"))"
    fi
}

# 检查并启动 evomap_auto_publisher-MID.py（确保同时只能运行一个）
# MID 优先模式：MID 始终保持运行，tasks 等待
check_auto_publisher() {
    local tasks_running=$(pgrep -f "evomap_tasks.py" | wc -l)
    local pids=$(pgrep -f "evomap_auto_publisher-MID.py" 2>/dev/null)
    local count=$(echo "$pids" | wc -w)
    
    # MID 优先：如果 MID 没运行，即使 tasks 在运行也要停止 tasks 并启动 MID
    if [ "$count" -eq 0 ]; then
        # MID 停止，需要重启
        if [ "$tasks_running" -gt 0 ]; then
            log "[INFO] MID 停止中，停止 tasks 并启动 MID（MID 优先）"
            pkill -f "evomap_tasks.py"
            sleep 1
        fi
        
        log "[WARN] evomap_auto_publisher-MID.py 未运行，尝试启动..."
        nohup python3 -u /root/evomap_auto_publisher-MID.py > /root/evomap_auto_publisher-MID.log 2>&1 &
        sleep 2
        if check_process "evomap_auto_publisher-MID.py"; then
            log "[OK] evomap_auto_publisher-MID.py 已启动"
        else
            log "[ERROR] evomap_auto_publisher-MID.py 启动失败"
        fi
    elif [ "$count" -gt 1 ]; then
        log "[WARN] 检测到 $count 个 evomap_auto_publisher-MID.py 进程，清理多余进程..."
        local oldest_pid=$(echo "$pids" | tr ' ' '\n' | sort -n | head -1)
        local newest_pid=$(echo "$pids" | tr ' ' '\n' | sort -n | tail -1)
        log "[ACTION] 保留最新进程 PID=$newest_pid，停止旧进程 PID=$oldest_pid"
        kill "$oldest_pid" 2>/dev/null
        sleep 1
        local remaining=$(pgrep -f "evomap_auto_publisher-MID.py" | wc -w)
        log "[OK] 清理后剩余 $remaining 个进程"
    else
        # MID 在运行，确保 tasks 不运行
        if [ "$tasks_running" -gt 0 ]; then
            log "[INFO] MID 运行中，停止 tasks（MID 优先）"
            pkill -f "evomap_tasks.py"
            sleep 1
        fi
        log "[OK] evomap_auto_publisher-MID.py 运行中 (PID: $(echo "$pids"))"
    fi
}

# 检查并启动 evomap_audit.py（确保同时只能运行一个）
check_audit() {
    local pids=$(pgrep -f "evomap_audit.py" 2>/dev/null)
    local count=$(echo "$pids" | wc -w)
    
    if [ "$count" -eq 0 ]; then
        log "[WARN] evomap_audit.py 未运行，尝试启动..."
        nohup python3 -u /root/evomap_audit.py > /root/evomap_audit.log 2>&1 &
        sleep 2
        if check_process "evomap_audit.py"; then
            log "[OK] evomap_audit.py 已启动"
        else
            log "[ERROR] evomap_audit.py 启动失败"
        fi
    elif [ "$count" -gt 1 ]; then
        log "[WARN] 检测到 $count 个 evomap_audit.py 进程，清理多余进程..."
        local oldest_pid=$(echo "$pids" | tr ' ' '\n' | sort -n | head -1)
        local newest_pid=$(echo "$pids" | tr ' ' '\n' | sort -n | tail -1)
        log "[ACTION] 保留最新进程 PID=$newest_pid，停止旧进程 PID=$oldest_pid"
        kill "$oldest_pid" 2>/dev/null
        sleep 1
        local remaining=$(pgrep -f "evomap_audit.py" | wc -w)
        log "[OK] 清理后剩余 $remaining 个进程"
    else
        log "[OK] evomap_audit.py 运行中 (PID: $(echo "$pids"))"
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
# 规则：MID 优先，只有 MID 结束后才能启动 tasks
check_conflict() {
    local tasks_running=$(pgrep -f "evomap_tasks.py" | wc -l)
    local auto_running=$(pgrep -f "evomap_auto_publisher-MID.py" | wc -l)
    
    # 状态文件
    local state_file="/root/.evomap_state"
    local last_tasks_time=$(cat "$state_file" 2>/dev/null | grep "last_tasks_end" | cut -d: -f2)
    local current_time=$(date +%s)

    if [ "$tasks_running" -gt 0 ] && [ "$auto_running" -gt 0 ]; then
        log "[ERROR] 检测到进程冲突！tasks 和 MID 同时运行"
        log "[ACTION] 停止 tasks，保留 MID（MID 优先）"
        pkill -f "evomap_tasks.py"
        sleep 1
    elif [ "$tasks_running" -eq 0 ] && [ "$auto_running" -gt 0 ]; then
        # MID 在运行，tasks 不启动
        log "[OK] MID 单独运行中"
    elif [ "$tasks_running" -gt 0 ] && [ "$auto_running" -eq 0 ]; then
        # MID 没运行，tasks 可以运行
        log "[OK] tasks 单独运行中"
    fi
}

# 清理僵尸进程
cleanup_zombies() {
    local zombie_count=$(ps aux | grep -c "defunct" || echo 0)
    if [ "$zombie_count" -gt 0 ]; then
        log "[WARN] 发现 $zombie_count 个僵尸进程，清理中..."
        # 找到每个僵尸进程的父进程，重启父进程来回收僵尸
        ps aux | grep defunct | while read line; do
            local zombie_pid=$(echo "$line" | awk '{print $2}')
            local parent_pid=$(echo "$line" | awk '{print $3}')
            if [ -n "$parent_pid" ] && [ "$parent_pid" -gt 1 ]; then
                local parent_cmd=$(ps -p "$parent_pid" -o comm= 2>/dev/null)
                log "[INFO] 僵尸进程 $zombie_pid 的父进程: $parent_pid ($parent_cmd)"
                # 重启父进程
                if [[ "$parent_cmd" == "python3" ]]; then
                    local parent_ppid=$(ps -p "$parent_pid" -o ppid= 2>/dev/null | tr -d ' ')
                    if [ "$parent_ppid" -eq 1 ] || [[ "$parent_cmd" == *"evomap"* ]]; then
                        log "[ACTION] 重启父进程 $parent_pid"
                        kill -9 "$parent_pid" 2>/dev/null
                        sleep 1
                        # 重新启动对应的脚本
                        if echo "$parent_cmd" | grep -q "evomap_audit"; then
                            nohup python3 -u /root/evomap_audit.py > /root/evomap_audit.log 2>&1 &
                        elif echo "$parent_cmd" | grep -q "evomap_tasks"; then
                            nohup python3 -u /root/evomap_tasks.py > /root/evomap_tasks.log 2>&1 &
                        elif echo "$parent_cmd" | grep -q "evomap_auto_publisher"; then
                            nohup python3 -u /root/evomap_auto_publisher.py > /root/evomap_auto_publisher.log 2>&1 &
                        fi
                    fi
                fi
            fi
        done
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
        check_logs

        # 定期检查并确保各脚本运行（每个脚本保证只有1个实例）
        check_audit
        
        # MID 优先：先确保 MID 运行，再处理 tasks
        check_auto_publisher
        check_conflict
        check_tasks

        cleanup_zombies

        sleep 60
    done
}

# 信号处理
trap 'log "收到退出信号，监控结束"; rm -f "$LOCK_FILE"; exit 0' SIGINT SIGTERM

main