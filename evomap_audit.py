#!/usr/bin/env python3
"""
Evomap 审计系统
功能：监控 evomap 运行状态，自主解决各种问题，保持正常运行
"""

import os
import sys
import time
import json
import signal
import subprocess
import re
from datetime import datetime
from pathlib import Path

# 配置
AUDIT_INTERVAL = 60  # 审计间隔（秒）
LOG_FILE = "/root/evomap_audit.log"
AUTO_PUBLISHER_MID = "/root/evomap_auto_publisher-MID.py"
TASKS_FILE = "/root/evomap_tasks.py"
MAX_RESTART_PER_HOUR = 5  # 每小时最大重启次数
ERROR_THRESHOLD = 10  # 连续错误阈值

class EvomapAuditor:
    def __init__(self):
        self.start_time = time.time()
        self.restart_count = 0
        self.last_restart_time = 0
        self.error_count = 0
        self.last_error_time = 0
        self.processes = {
            "auto_publisher": {"pid": None, "name": "evomap_auto_publisher-MID.py", "running": False},
            "tasks": {"pid": None, "name": "evomap_tasks.py", "running": False}
        }
        self.log(LOG_FILE, "=" * 50)
        self.log(LOG_FILE, "Evomap 审计系统启动")
        self.log(LOG_FILE, "=" * 50)
    
    def log(self, filepath, message):
        """记录日志"""
        timestamp = datetime.now().strftime('%Y-%m-%d %H:%M:%S')
        log_line = f"[{timestamp}] {message}\n"
        try:
            with open(filepath, 'a', encoding='utf-8') as f:
                f.write(log_line)
        except:
            pass
        print(log_line.strip())
    
    def get_processes(self):
        """获取所有 evomap 相关进程"""
        try:
            result = subprocess.run(
                ["ps", "aux"],
                capture_output=True,
                text=True,
                timeout=10
            )
            processes = []
            for line in result.stdout.split('\n'):
                if 'evomap' in line.lower() and 'grep' not in line:
                    processes.append(line)
            return processes
        except Exception as e:
            self.log(LOG_FILE, f"获取进程失败: {e}")
            return []
    
    def parse_pid(self, process_line):
        """从进程行解析 PID"""
        parts = process_line.split()
        if len(parts) > 1:
            try:
                return int(parts[1])
            except:
                return None
        return None
    
    def is_process_running(self, process_name):
        """检查进程是否运行"""
        processes = self.get_processes()
        for p in processes:
            if process_name in p:
                return True, self.parse_pid(p)
        return False, None
    
    def check_process_status(self):
        """检查所有进程状态"""
        status = {}
        
        # 检查 auto_publisher (MID版本)
        running, pid = self.is_process_running("evomap_auto_publisher-MID.py")
        self.processes["auto_publisher"]["running"] = running
        self.processes["auto_publisher"]["pid"] = pid
        status["auto_publisher"] = running
        
        # 检查 tasks
        running, pid = self.is_process_running("evomap_tasks.py")
        self.processes["tasks"]["running"] = running
        self.processes["tasks"]["pid"] = pid
        status["tasks"] = running
        
        return status
    
    def start_process(self, script_path, log_file):
        """启动进程"""
        try:
            # 检查脚本是否存在
            if not os.path.exists(script_path):
                self.log(LOG_FILE, f"脚本不存在: {script_path}")
                return False
            
            # 使用 shell=True 让 shell 处理后台进程，避免产生僵尸进程
            cmd = f"nohup python3 -u {script_path} > {log_file} 2>&1 &"
            subprocess.Popen(cmd, shell=True, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
            
            time.sleep(2)
            self.log(LOG_FILE, f"启动进程: {script_path}")
            return True
        except Exception as e:
            self.log(LOG_FILE, f"启动失败: {e}")
            return False
    
    def stop_process(self, pid):
        """停止进程"""
        try:
            os.kill(pid, signal.SIGTERM)
            time.sleep(1)
            self.log(LOG_FILE, f"停止进程 PID: {pid}")
            return True
        except Exception as e:
            self.log(LOG_FILE, f"停止进程失败: {e}")
            return False
    
    def analyze_log_errors(self, log_file, max_lines=100):
        """分析日志错误"""
        errors = {
            "409": 0,       # 冲突
            "502": 0,       # 网关错误
            "503": 0,      # 服务不可用
            "timeout": 0,   # 超时
            "network": 0,   # 网络错误
            "other": 0     # 其他错误
        }
        
        try:
            if not os.path.exists(log_file):
                return errors
            
            # 读取最后几行
            with open(log_file, 'r', encoding='utf-8') as f:
                lines = f.readlines()
            
            recent_lines = lines[-max_lines:] if len(lines) > max_lines else lines
            
            for line in recent_lines:
                line_lower = line.lower()
                if "409" in line_lower:
                    errors["409"] += 1
                elif "502" in line_lower:
                    errors["502"] += 1
                elif "503" in line_lower:
                    errors["503"] += 1
                elif "timeout" in line_lower:
                    errors["timeout"] += 1
                elif "network" in line_lower or "connection" in line_lower:
                    errors["network"] += 1
                elif "✗" in line or "error" in line_lower or "failed" in line_lower:
                    errors["other"] += 1
                    
        except Exception as e:
            self.log(LOG_FILE, f"分析日志失败: {e}")
        
        return errors
    
    def get_publish_stats(self, log_file):
        """获取发布统计"""
        stats = {"success": 0, "failed": 0, "total": 0}
        
        try:
            if not os.path.exists(log_file):
                return stats
            
            with open(log_file, 'r', encoding='utf-8') as f:
                lines = f.readlines()
            
            for line in lines:
                if "✓" in line and "发布成功" in line:
                    stats["success"] += 1
                elif "✗" in line and "发布失败" in line:
                    stats["failed"] += 1
                    
            stats["total"] = stats["success"] + stats["failed"]
                    
        except Exception as e:
            self.log(LOG_FILE, f"获取统计失败: {e}")
        
        return stats
    
    def should_restart(self):
        """检查是否应该重启"""
        current_time = time.time()
        
        # 检查重启频率
        hour_since_start = (current_time - self.last_restart_time) / 3600
        if hour_since_start < 1 and self.restart_count >= MAX_RESTART_PER_HOUR:
            self.log(LOG_FILE, f"已达到每小时最大重启次数 ({MAX_RESTART_PER_HOUR})")
            return False
        
        # 检查连续错误
        if current_time - self.last_error_time < 300:  # 5分钟内
            if self.error_count >= ERROR_THRESHOLD:
                self.log(LOG_FILE, f"连续错误过多 ({self.error_count})，准备重启")
                return True
        
        return True
    
    def restart_process(self, process_name, script_path, log_file):
        """重启进程"""
        current_time = time.time()
        
        if not self.should_restart():
            return False
        
        # 停止旧进程
        status = self.check_process_status()
        proc_key = "auto_publisher" if "auto_publisher" in process_name else "tasks"
        
        if status.get(proc_key, False):
            pid = self.processes[proc_key]["pid"]
            if pid:
                self.stop_process(pid)
                time.sleep(2)
        
        # 启动新进程
        if self.start_process(script_path, log_file):
            self.restart_count += 1
            self.last_restart_time = current_time
            self.error_count = 0  # 重置错误计数
            self.log(LOG_FILE, f"进程已重启: {process_name}")
            return True
        
        return False
    
    def fix_409_issue(self):
        """修复 409 冲突问题"""
        self.log(LOG_FILE, "检测到频繁 409 冲突，执行修复...")
        
        # 清理日志文件（可选，保留最近1000行）
        try:
            log_file = "/root/evomap_auto_publisher-MID.log"
            if os.path.exists(log_file):
                with open(log_file, 'r', encoding='utf-8') as f:
                    lines = f.readlines()
                if len(lines) > 1000:
                    with open(log_file, 'w', encoding='utf-8') as f:
                        f.writelines(lines[-500:])
                    self.log(LOG_FILE, "已清理旧日志")
        except Exception as e:
            self.log(LOG_FILE, f"清理日志失败: {e}")
        
        return True
    
    def fix_network_issue(self):
        """修复网络问题"""
        self.log(LOG_FILE, "检测到网络错误，执行修复...")
        
        # 测试网络连接
        try:
            result = subprocess.run(
                ["curl", "-s", "-m", "5", "https://evomap.ai"],
                capture_output=True,
                timeout=10
            )
            if result.returncode == 0:
                self.log(LOG_FILE, "网络连接正常")
                return True
        except:
            pass
        
        self.log(LOG_FILE, "网络可能存在问题，等待恢复...")
        time.sleep(30)  # 等待网络恢复
        return True
    
    def audit(self):
        """执行审计"""
        # 检查 monitor.sh 状态
        monitor_running, monitor_pid = self.is_process_running("evomap_monitor.sh")
        
        status = self.check_process_status()
        errors = self.analyze_log_errors("/root/evomap_auto_publisher-MID.log")
        stats = self.get_publish_stats("/root/evomap_auto_publisher-MID.log")
        
        self.log(LOG_FILE, "-" * 40)
        self.log(LOG_FILE, f"审计时间: {datetime.now().strftime('%Y-%m-%d %H:%M:%S')}")
        self.log(LOG_FILE, f"进程状态: MID={'运行' if status['auto_publisher'] else '停止'}, tasks={'运行' if status['tasks'] else '停止'}, monitor={'运行' if monitor_running else '停止'}")
        self.log(LOG_FILE, f"发布统计: 成功={stats['success']}, 失败={stats['failed']}, 总计={stats['total']}")
        
        total_errors = sum(errors.values())
        if total_errors > 0:
            self.log(LOG_FILE, f"错误统计: {errors}")
            self.error_count += 1
            self.last_error_time = time.time()
        
        # 问题检测与修复
        fix_applied = False
        
        # 0. MID 优先规则（审计权限 > monitor 权限）
        # 如果 MID 在运行但 tasks 也在运行，停止 tasks
        if status["auto_publisher"] and status["tasks"]:
            self.log(LOG_FILE, "[AUDIT] 检测到 MID 和 tasks 同时运行，违反 MID 优先规则")
            self.log(LOG_FILE, "[AUDIT] 停止 tasks，保留 MID（审计权限强制执行）")
            # 停止 tasks 进程
            try:
                result = subprocess.run(["pkill", "-f", "evomap_tasks.py"], 
                                      capture_output=True, text=True)
                self.log(LOG_FILE, "[AUDIT] tasks 进程已停止")
                status["tasks"] = False
                fix_applied = True
            except Exception as e:
                self.log(LOG_FILE, f"[AUDIT] 停止 tasks 失败: {e}")
        
        # 1. 进程未运行 - MID 优先，只启动 MID，不自动启动 tasks
        if not status["auto_publisher"]:
            self.log(LOG_FILE, "检测到 MID 未运行，正在启动...")
            self.start_process(AUTO_PUBLISHER_MID, "/root/evomap_auto_publisher-MID.log")
            fix_applied = True
        
        # MID 优先：MID 在运行时不启动 tasks
        if not status["tasks"] and status["auto_publisher"]:
            self.log(LOG_FILE, "[AUDIT] MID 运行中，不启动 tasks（MID 优先）")
        elif not status["tasks"] and not status["auto_publisher"]:
            # MID 也没运行，才启动 tasks
            self.log(LOG_FILE, "检测到 MID 和 tasks 都未运行，启动 tasks...")
            self.start_process(TASKS_FILE, "/root/evomap_tasks.log")
            fix_applied = True
        
        # 2. 频繁 409 冲突
        if errors["409"] >= 5:
            self.fix_409_issue()
            fix_applied = True
        
        # 3. 网络错误
        if errors["network"] >= 3 or errors["timeout"] >= 3:
            self.fix_network_issue()
            fix_applied = True
        
        # 4. 服务器错误
        if errors["502"] >= 3 or errors["503"] >= 3:
            self.log(LOG_FILE, "检测到服务器错误，等待恢复...")
            time.sleep(60)
        
        # 5. 连续失败过多，重启进程
        if stats["failed"] > 0 and stats["success"] == 0 and total_errors >= ERROR_THRESHOLD:
            self.log(LOG_FILE, "连续失败过多，重启进程...")
            self.restart_process("auto_publisher", AUTO_PUBLISHER_MID, "/root/evomap_auto_publisher-MID.log")
            fix_applied = True
        
        if fix_applied:
            self.log(LOG_FILE, "审计完成，已执行修复")
        else:
            self.log(LOG_FILE, "审计完成，系统运行正常")
        
        return status
    
    def run(self):
        """运行审计系统"""
        self.log(LOG_FILE, f"审计系统开始运行，间隔: {AUDIT_INTERVAL}秒")
        
        try:
            while True:
                try:
                    self.audit()
                except Exception as e:
                    self.log(LOG_FILE, f"审计异常: {e}")
                
                time.sleep(AUDIT_INTERVAL)
                
        except KeyboardInterrupt:
            self.log(LOG_FILE, "审计系统已停止")
            sys.exit(0)

def main():
    auditor = EvomapAuditor()
    auditor.run()

if __name__ == "__main__":
    main()