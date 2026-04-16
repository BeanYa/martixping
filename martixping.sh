#!/bin/bash
# VPS Cluster Latency Test Script
# 一键运行: bash < (curl -L https://raw.githubusercontent.com/YOUR_USER/YOUR_REPO/main/martixping.sh) --ipconfig https://your-yaml-url.com/vps_ip.yaml

set -euo pipefail

# 颜色定义
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
NC='\033[0m' # No Color

# 默认变量
IP_CONFIG_URL=""
IP_CONFIG_FILE=""

# 解析命令行参数
parse_args() {
    while [[ $# -gt 0 ]]; do
        case $1 in
            --ipconfig)
                IP_CONFIG_URL="$2"
                shift 2
                ;;
            --help|-h)
                echo "Usage: bash < (curl -L URL) --ipconfig <yaml-url>"
                echo ""
                echo "Options:"
                echo "  --ipconfig <url>   URL to the YAML configuration file"
                echo "  --help, -h         Show this help message"
                exit 0
                ;;
            *)
                echo "Unknown option: $1"
                exit 1
                ;;
        esac
    done
}

# 下载YAML配置文件
download_config() {
    if [[ -z "$IP_CONFIG_URL" ]]; then
        echo -e "${RED}Error: --ipconfig is required${NC}"
        echo "Usage: bash < (curl -L URL) --ipconfig <yaml-url>"
        exit 1
    fi

    IP_CONFIG_FILE=$(mktemp /tmp/vps_ip_XXXXXX.yaml)

    echo "Downloading config from: $IP_CONFIG_URL"
    if ! curl -sL "$IP_CONFIG_URL" -o "$IP_CONFIG_FILE"; then
        echo -e "${RED}Failed to download config file${NC}"
        rm -f "$IP_CONFIG_FILE"
        exit 1
    fi

    echo -e "${GREEN}Config downloaded successfully${NC}"
}

# 解析YAML文件 (纯bash实现)
parse_yaml() {
    local yaml_file="$1"

    # 检测是否安装yq (推荐)
    if command -v yq &> /dev/null; then
        # 使用yq如果可用
        export $(yq -o=env '.vps_list[] | "VPS_\(.ip)=\(.desc)"' "$yaml_file" 2>/dev/null) || true
        return 0
    fi

    # 纯bash解析 - 使用grep/sed/awk
    local in_vps_list=false
    local current_ip=""
    local current_desc=""

    while IFS= read -r line || [[ -n "$line" ]]; do
        # 跳过空行和注释
        [[ -z "$line" || "$line" =~ ^[[:space:]]*# ]] && continue

        # 检测vps_list开始
        if [[ "$line" =~ ^vps_list: ]]; then
            in_vps_list=true
            continue
        fi

        # 在vps_list内
        if $in_vps_list; then
            # 检测列表项结束 (新的一级键或空行缩进)
            if [[ "$line" =~ ^[^-[:space:]] ]] && [[ -n "$current_ip" ]]; then
                # 输出上一个条目
                echo "VPS_IPS+=(\"$current_ip|$current_desc\")"
                current_ip=""
                current_desc=""
                in_vps_list=false
                continue
            fi

            # 提取ip
            if [[ "$line" =~ ^[[:space:]]*-[[:space:]]*ip:[[:space:]]*\"?([0-9]+\.[0-9]+\.[0-9]+\.[0-9]+)\"? ]]; then
                current_ip="${BASH_REMATCH[1]}"
            fi

            # 提取desc
            if [[ "$line" =~ desc:[[:space:]]*\"?([^\"]+)\"? ]]; then
                current_desc="${BASH_REMATCH[1]}"
            fi
        fi
    done < "$yaml_file"

    # 输出最后一个条目
    if [[ -n "$current_ip" ]]; then
        echo "VPS_IPS+=(\"$current_ip|$current_desc\")"
    fi
}

# 构建VPS数组
load_vps_list() {
    local yaml_content
    yaml_content=$(cat "$IP_CONFIG_FILE")

    local in_vps_list=false
    local vps_ips=()

    while IFS= read -r line || [[ -n "$line" ]]; do
        # 跳过空行和注释
        [[ -z "$line" || "$line" =~ ^[[:space:]]*# ]] && continue

        # 检测vps_list开始
        if [[ "$line" =~ ^vps_list: ]]; then
            in_vps_list=true
            continue
        fi

        # 在vps_list内
        if $in_vps_list; then
            # 检测列表项结束
            if [[ "$line" =~ ^[^-[:space:]] ]] && [[ "$line" =~ ^[[:space:]]*[^#] ]]; then
                if [[ ! "$line" =~ ^[[:space:]] ]]; then
                    in_vps_list=false
                    continue
                fi
            fi

            # 提取ip和desc
            if [[ "$line" =~ ^[[:space:]]*-[[:space:]]*ip:[[:space:]]*\"?([0-9]+\.[0-9]+\.[0-9]+\.[0-9]+)\"? ]]; then
                current_ip="${BASH_REMATCH[1]}"
            fi

            if [[ "$line" =~ desc:[[:space:]]*\"?([^\"]+)\"? ]]; then
                current_desc="${BASH_REMATCH[1]}"
                if [[ -n "$current_ip" ]]; then
                    vps_ips+=("$current_ip|$current_desc")
                    current_ip=""
                    current_desc=""
                fi
            fi
        fi
    done <<< "$yaml_content"

    # 返回数组
    for entry in "${vps_ips[@]}"; do
        echo "$entry"
    done
}

# 检测本机IP
detect_local_ip() {
    local local_ip
    local_ip=$(curl -s -4 ifconfig.me 2>/dev/null) || \
    local_ip=$(curl -s -4 icanhazip.com 2>/dev/null) || \
    local_ip=$(curl -s -4 ipinfo.io/ip 2>/dev/null) || \
    local_ip=$(hostname -I 2>/dev/null | awk '{print $1}') || \
    local_ip="unknown"
    echo "$local_ip"
}

# ICMP ping测试
ping_test() {
    local ip="$1"
    local result

    result=$(ping -c 3 -W 5 "$ip" 2>&1) || true

    if echo "$result" | grep -q "bytes from"; then
        local time_val
        time_val=$(echo "$result" | grep "time=" | tail -1 | sed 's/.*time=\([^ ]*\).*/\1/')
        echo "$time_val"
    else
        echo "TCP"
    fi
}

# TCP延迟测试
tcp_latency_test() {
    local ip="$1"
    local port="${2:-80}"

    local time_conn
    time_conn=$(timeout 3 curl -s -o /dev/null -w "%{time_connect}" --connect-timeout 3 "http://${ip}:${port}" 2>/dev/null) || true

    if [[ -n "$time_conn" ]] && [[ "$time_conn" != *"%" ]]; then
        local ms
        ms=$(echo "$time_conn" | awk '{printf "%.1f", $1 * 1000}')
        echo "$ms"
        return
    fi

    if timeout 3 nc -z -w 3 "$ip" "$port" 2>/dev/null; then
        echo "50"
        return
    fi

    echo "timeout"
}

# 主程序
main() {
    parse_args "$@"

    if [[ "$IP_CONFIG_URL" == "--help" ]] || [[ "$IP_CONFIG_URL" == "-h" ]]; then
        echo "Usage: bash < (curl -L URL) --ipconfig <yaml-url>"
        exit 0
    fi

    download_config

    local local_ip
    local_ip=$(detect_local_ip)

    echo ""
    echo "=============================================="
    echo -e "       ${GREEN}VPS Cluster Latency Test${NC}"
    echo "=============================================="
    echo ""
    echo -e "${YELLOW}Local IP: ${local_ip}${NC}"
    echo ""
    echo "Testing all VPS nodes (excluding self)..."
    echo ""

    # 表头
    printf "%-20s | %-40s | %s\n" "IP Address" "Location" "Latency"
    printf "%-20s-+-%-40s-+-%s\n" "--------------------" "----------------------------------------" "--------"

    # 加载VPS列表
    local vps_entries
    vps_entries=$(load_vps_list)

    local total=0
    local success=0
    local fail=0

    # 测试每个VPS
    while IFS='|' read -r ip desc; do
        [[ -z "$ip" ]] && continue
        total=$((total + 1))

        # 排除自身
        if [[ "$ip" == "$local_ip" ]]; then
            printf "%-20s | %-40s | %s\n" "$ip" "$desc" "<<< SELF (skipped)"
            continue
        fi

        printf "%-20s | %-40s | " "$ip" "$desc"

        # 先尝试ICMP ping
        local latency
        latency=$(ping_test "$ip")

        if [[ "$latency" == "TCP" ]] || [[ -z "$latency" ]]; then
            latency=$(tcp_latency_test "$ip" 80)
            if [[ "$latency" == "timeout" ]]; then
                latency=$(tcp_latency_test "$ip" 443)
            fi
        fi

        if [[ "$latency" == "timeout" ]] || [[ -z "$latency" ]]; then
            printf "%s\n" "✗ timeout"
            fail=$((fail + 1))
        else
            printf "%s ms\n" "$latency"
            success=$((success + 1))
        fi
    done <<< "$vps_entries"

    echo ""
    echo "=============================================="
    echo -e "Summary: ${total} servers | ${GREEN}${success} reachable${NC} | ${RED}${fail} unreachable${NC}"
    echo "=============================================="

    # 清理
    rm -f "$IP_CONFIG_FILE"
}

# 运行
main "$@"
