#!/bin/bash

# ==============================
# 模块零：单进程锁
# ==============================

LOCK_FILE="/var/run/watch2tr.lock"

ensure_single_instance() {
    exec 200>"$LOCK_FILE"

    if ! flock -n 200; then
        echo "watch2tr 已在运行，退出。" >> "$LOG_FILE"
        exit 1
    fi
}

# ==============================
# 模块一：配置
# ==============================

WATCH_DIRS=(
  "/media/save/torrent/up_1k"
  "/media/save/torrent/up_10k"
  "/media/save/torrent/no"
)

TRANSMISSION_HOST="127.0.0.1"
TRANSMISSION_PORT="9091"
TRANSMISSION_USER="your_name"
TRANSMISSION_PASS="your_password"

LOG_FILE="/opt/watch2tr/log_watch2tr.log"

# ==============================
# 模块二：日志
# ==============================

log() {
    echo "[$(date '+%F %T')] $1" >> "$LOG_FILE"
}


# ==============================
# 模块五：获取 torrent hash（日志）
# ==============================

get_torrent_hash() {
    local FILE="$1"

    local HASH
    HASH=$(transmission-show -i "$FILE" 2>/dev/null | awk '/^  Hash v1:/ {print $3}')

    if [[ -n "$HASH" ]]; then
        log "种子 Hash: $HASH"
    else
        log "获取种子 Hash 失败: $FILE"
    fi
}

# ==============================
# 模块六：添加种子（添加并停止）
# ==============================

add_torrent() {
    local FILE="$1"

    transmission-remote \
        "$TRANSMISSION_HOST:$TRANSMISSION_PORT" \
        --auth "$TRANSMISSION_USER:$TRANSMISSION_PASS" \
        --add "$FILE" \
        --stop >> "$LOG_FILE" 2>&1

    log "已添加并停止种子: $FILE"
}

# ==============================
# 模块七：通过 hash 匹配种子
# ==============================

match_torrent_by_hash() {
    local HASH="$1"

    local ID
    ID=$(transmission-remote \
        "$TRANSMISSION_HOST:$TRANSMISSION_PORT" \
        --auth "$TRANSMISSION_USER:$TRANSMISSION_PASS" \
        --torrent "$HASH" \
        --info 2>/dev/null \
        | awk '/^  Id:/{print $2}')

    if [[ -n "$ID" ]]; then
        log "种子 Hash: $HASH 对应 ID: $ID"
    else
        log "未找到 Hash 对应的种子 ID: $HASH"
    fi
}

# ==============================
# 模块八：单条 transmission-remote 命令
# ==============================

set_upload_limit_by_dir() {
    local HASH="$1"
    local DIR="$2"

    local UPLIMIT_ARG=()

    case "$DIR" in
        /media/save/torrent/up_1k)
            UPLIMIT_ARG=(--uplimit 1)
            ;;
        /media/save/torrent/up_10k)
            UPLIMIT_ARG=(--uplimit 10)
            ;;
        /media/save/torrent/no)
            UPLIMIT_ARG=()
            ;;
        *)
            return
            ;;
    esac

    transmission-remote "$TRANSMISSION_HOST:$TRANSMISSION_PORT" \
        --auth "$TRANSMISSION_USER:$TRANSMISSION_PASS" \
        --torrent "$HASH" \
        "${UPLIMIT_ARG[@]}" \
        --start >> "$LOG_FILE" 2>&1

    if [[ ${#UPLIMIT_ARG[@]} -eq 0 ]]; then
        log "已启动种子（无上传限制）: $HASH"
    else
        log "已设置上传限制 ${UPLIMIT_ARG[1]} KB/s 并已启动种子: $HASH"
    fi
}

# ==============================
# 模块九：删除已添加的种子文件
# ==============================

remove_torrent_file() {
    local FILE="$1"

    rm -f "$FILE"
    log "已删除种子文件: $FILE"
}

# ==============================
# 模块十：防重复检查（仅查询当前会话列表）
# 说明：
# - 只判断 transmission 当前是否持有该 hash
# - 已被 transmission 删除的种子，视为不存在
# ==============================

torrent_already_exists() {
    local HASH="$1"

    local ID
    ID=$(transmission-remote \
        "$TRANSMISSION_HOST:$TRANSMISSION_PORT" \
        --auth "$TRANSMISSION_USER:$TRANSMISSION_PASS" \
        --torrent "$HASH" \
        --info 2>/dev/null \
        | awk '/^  Id:/{print $2}')

    if [[ -n "$ID" ]]; then
        log "种子在当前会话中存在，ID: $ID，Hash: $HASH"
        return 0
    else
        log "种子不在当前会话中，Hash: $HASH"
        return 1
    fi
}

# ==============================
# 模块三：inotify 监控（单进程版）
# ==============================

watch_dirs() {
    log "启动 inotify 监控..."

    while read -r FILE; do
        if [[ "$FILE" == *.torrent ]]; then
            log "检测到 torrent 文件: $FILE"

            local HASH
            HASH=$(transmission-show -i "$FILE" 2>/dev/null | awk '/^  Hash v1:/ {print $3}')

            if [[ -n "$HASH" ]]; then
                log "种子 Hash: $HASH"

                if torrent_already_exists "$HASH"; then
                    log "种子已在当前会话中，跳过添加，仅删除文件: $FILE"
                    remove_torrent_file "$FILE"
                    continue
                fi

                add_torrent "$FILE"
                match_torrent_by_hash "$HASH"

                local DIR
                DIR=$(dirname "$FILE")

                set_upload_limit_by_dir "$HASH" "$DIR"
                remove_torrent_file "$FILE"
            else
                log "获取种子 Hash 失败: $FILE"
            fi
        fi
    done \
    < <(inotifywait -m \
         -e close_write \
         --format "%w%f" \
         "${WATCH_DIRS[@]}")
}

# ==============================
# 脚本入口
# ==============================

log "watch2tr 脚本已启动，配置加载完成"

ensure_single_instance

watch_dirs
