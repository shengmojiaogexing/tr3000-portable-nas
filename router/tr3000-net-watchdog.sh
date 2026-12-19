#!/bin/sh
# TR3000 全场景自愈看门狗 v2
# 目标：WAN、WiFi、服务、温度、内存、桥接、夜间维护等异常时自动恢复；
# 优先“重启网络/WiFi/服务”，持续异常或严重故障才重启整机；所有动作有启动宽限、冷却、每小时次数上限，防止重启风暴。
# 日志：/root/tr3000-netwatch.log；状态：/root/.tr3000-netwatch.state；开机快照：/root/tr3000-boot-*.log
# 查看状态：/usr/bin/tr3000-net-watchdog.sh --status
# 注意：不操作 /dev/watchdog（系统已有 mtk-wdt 硬件看门狗 + procd 喂狗）。

PATH=/usr/sbin:/usr/bin:/sbin:/bin
WAN_IF="${NETWATCH_WAN_IF:-eth0}"
LAN_IF="${NETWATCH_LAN_IF:-br-lan}"
LAN_IP="${NETWATCH_LAN_IP:-}"          # 留空时自动读取 br-lan 的 IPv4 地址
LOG="${NETWATCH_LOG:-/root/tr3000-netwatch.log}"
STATE="${NETWATCH_STATE:-/root/.tr3000-netwatch.state}"
BOOT_LOG_DIR="${NETWATCH_BOOTLOG_DIR:-/root}"
PIDFILE="${NETWATCH_PIDFILE:-/var/run/tr3000-netwatch.pid}"
DRY="${NETWATCH_DRYRUN:-0}"

INTERVAL="${NETWATCH_INTERVAL:-30}"
BOOT_GRACE="${NETWATCH_BOOT_GRACE:-180}"
DOWN_ACTION="${NETWATCH_DOWN_ACTION:-90}"
NET_RESTART_AFTER="${NETWATCH_NET_RESTART_AFTER:-240}"
REBOOT_AFTER="${NETWATCH_REBOOT_AFTER:-600}"
ISP_ALERT_FIRST="${NETWATCH_ISP_ALERT_FIRST:-300}"
ISP_ALERT_AFTER="${NETWATCH_ISP_ALERT_AFTER:-900}"
ACTION_COOLDOWN="${NETWATCH_COOLDOWN:-120}"
REBOOT_COOLDOWN="${NETWATCH_REBOOT_COOLDOWN:-900}"
REBOOT_LIMIT="${NETWATCH_REBOOT_LIMIT:-2}"
REBOOT_WINDOW="${NETWATCH_REBOOT_WINDOW:-3600}"
STABLE_RESET="${NETWATCH_STABLE_RESET:-1800}"
PING_WAIT="${NETWATCH_PING_WAIT:-1}"
TARGETS="${NETWATCH_TARGETS:-223.5.5.5 119.29.29.29 1.1.1.1}"

# WiFi 看门狗
WIFI_TX_SAMPLE="${NETWATCH_WIFI_TX_SAMPLE:-60}"       # TX 计数器采样间隔(s)
WIFI_TX_STALL_RESET="${NETWATCH_WIFI_TX_STALL_RESET:-120}"  # 停滞多久先 wifi down/up
WIFI_TX_STALL_REBOOT="${NETWATCH_WIFI_TX_STALL_REBOOT:-240}" # 复位后仍停滞多久重启
WIFI_BAD_RESET="${NETWATCH_WIFI_BAD_RESET:-45}"
WIFI_BAD_REBOOT="${NETWATCH_WIFI_BAD_REBOOT:-180}"
WIFI_AP_LIST="${NETWATCH_WIFI_AP_LIST:-phy0-ap0 phy1-ap0}"

# 温度/内存/服务/抖动/夜间
TEMP_WARN="${NETWATCH_TEMP_WARN:-68000}"
TEMP_REBOOT="${NETWATCH_TEMP_REBOOT:-72000}"
TEMP_REBOOT_HOLD="${NETWATCH_TEMP_REBOOT_HOLD:-120}"
TEMP_CRIT="${NETWATCH_TEMP_CRIT:-76000}"
TEMP_CRIT_HOLD="${NETWATCH_TEMP_CRIT_HOLD:-30}"
MEM_MIN_KB="${NETWATCH_MEM_MIN_KB:-20000}"
MEM_HOLD="${NETWATCH_MEM_HOLD:-90}"
LOAD_WARN="${NETWATCH_LOAD_WARN:-20}"
LOAD_REBOOT="${NETWATCH_LOAD_REBOOT:-80}"
LOAD_HOLD="${NETWATCH_LOAD_HOLD:-600}"
SVC_REBOOT_HOLD="${NETWATCH_SVC_REBOOT_HOLD:-180}"
FLAP_REBOOT_COUNT="${NETWATCH_FLAP_REBOOT_COUNT:-20}"
EASYTIER_IP="${NETWATCH_EASYTIER_IP:-10.126.126.253}"
ET_RESTART_AFTER="${NETWATCH_ET_RESTART_AFTER:-90}"
ET_REBOOT_AFTER="${NETWATCH_ET_REBOOT_AFTER:-300}"
NIGHTLY_START="${NETWATCH_NIGHTLY_START:-430}"   # 04:30
NIGHTLY_END="${NETWATCH_NIGHTLY_END:-459}"       # 04:59
NIGHTLY_MIN_UPTIME="${NETWATCH_NIGHTLY_MIN_UPTIME:-1800}"
NIGHTLY_MARKER="${NETWATCH_NIGHTLY_MARKER:-/root/.tr3000-nightly-reboot}"
NIGHTLY_REBOOT="${NETWATCH_NIGHTLY_REBOOT:-1}"

# 测试/模拟开关
FORCE_DOWN="${NETWATCH_FORCE_DOWN:-0}"
FORCE_LINK_DOWN="${NETWATCH_FORCE_LINK_DOWN:-0}"
FORCE_INET_DOWN="${NETWATCH_FORCE_INET_DOWN:-0}"
FORCE_SERVICE="${NETWATCH_FORCE_SERVICE:-}"
FORCE_WIFI_BAD="${NETWATCH_FORCE_WIFI_BAD:-0}"
FORCE_TX_STALL="${NETWATCH_FORCE_TX_STALL:-0}"
FORCE_TEMP="${NETWATCH_FORCE_TEMP:-}"
FORCE_MEM="${NETWATCH_FORCE_MEM:-}"
FORCE_ET_DOWN="${NETWATCH_FORCE_ET_DOWN:-0}"
FAKE_HHMM="${NETWATCH_FAKE_HHMM:-}"
FAKE_DATE="${NETWATCH_FAKE_DATE:-}"
ONCE="${NETWATCH_ONCE:-0}"

LINK_FAIL_SINCE=0
STAGE=0
FLAP_COUNT=0
FLAP_SINCE=0
LAST_CC=""
LAST_ACTION=0
LAST_REBOOT=0
REBOOT_COUNT=0
REBOOT_WINDOW_START=0
LAST_REBOOT_SKIP_LOG=0
STABLE_SINCE=0
LAST_SERVICE_CHECK=0
LAST_SERVICE_ACTION=0
LAST_DOWN_LOG=0
LAST_SPEED_LOG=0
LAST_TEMP_LOG=0
LAST_FLAP_ACTION_LOG=0
LAST_WIFI_RESET_LOG=0
LAST_LOAD_LOG=0

WIFI_BAD_SINCE=0
WIFI_RESET_COUNT=0
WIFI_ACTION_TS=0
WIFI_STALL_SINCE=0
WIFI_TX_RESET_COUNT=0
TX_LAST_TIME=0
TX_LAST0=""
TX_LAST1=""

TEMP_HIGH_SINCE=0
TEMP_CRIT_SINCE=0
MEM_LOW_SINCE=0
LOAD_HIGH_SINCE=0
SVC_BAD_SINCE=0
SVC_BAD_NOW=""
ET_FAIL_SINCE=0
ET_RESTART_COUNT=0
ET_LAST_ACTION=0

log() {
    ts=$(date '+%Y-%m-%d %H:%M:%S' 2>/dev/null || date)
    msg="$ts $*"
    echo "$msg" >> "$LOG" 2>/dev/null || true
    logger -t tr3000-netwatch "$*" 2>/dev/null || true
}

trim_log() {
    [ -f "$LOG" ] || return 0
    size=$(wc -c "$LOG" 2>/dev/null | awk '{print $1}')
    [ -n "$size" ] || size=0
    if [ "$size" -gt 524288 ]; then
        tail -n 600 "$LOG" > "$LOG.tmp" 2>/dev/null && mv -f "$LOG.tmp" "$LOG" 2>/dev/null || true
    fi
}

uptime_s() { awk '{print int($1)}' /proc/uptime 2>/dev/null || echo 0; }
now() { date +%s 2>/dev/null || echo 0; }
carrier_val() { cat "/sys/class/net/$WAN_IF/carrier" 2>/dev/null || echo 0; }
speed_val() { cat "/sys/class/net/$WAN_IF/speed" 2>/dev/null || echo 0; }
changes_val() { cat "/sys/class/net/$WAN_IF/carrier_changes" 2>/dev/null || echo 0; }
get_gw() { ip route 2>/dev/null | awk '/^default/ {print $3; exit}'; }
get_lan_ip() {
    if [ -n "$LAN_IP" ]; then echo "$LAN_IP"; return 0; fi
    ip addr show "$LAN_IF" 2>/dev/null | awk '/inet / {print $2; exit}' | cut -d/ -f1
}

read_state() {
    [ -f "$STATE" ] || return 0
    LAST_REBOOT=$(awk -F= '$1=="last_reboot"{print $2}' "$STATE" 2>/dev/null | tail -1)
    REBOOT_COUNT=$(awk -F= '$1=="reboot_count"{print $2}' "$STATE" 2>/dev/null | tail -1)
    REBOOT_WINDOW_START=$(awk -F= '$1=="reboot_window_start"{print $2}' "$STATE" 2>/dev/null | tail -1)
    LAST_ACTION=$(awk -F= '$1=="last_action"{print $2}' "$STATE" 2>/dev/null | tail -1)
    [ -n "$LAST_REBOOT" ] || LAST_REBOOT=0
    [ -n "$REBOOT_COUNT" ] || REBOOT_COUNT=0
    [ -n "$REBOOT_WINDOW_START" ] || REBOOT_WINDOW_START=0
    [ -n "$LAST_ACTION" ] || LAST_ACTION=0
}
write_state() {
    [ "$DRY" = "1" ] && return 0
    {
        echo "last_reboot=$LAST_REBOOT"
        echo "reboot_count=$REBOOT_COUNT"
        echo "reboot_window_start=$REBOOT_WINDOW_START"
        echo "last_action=$LAST_ACTION"
    } > "$STATE.tmp" 2>/dev/null && mv -f "$STATE.tmp" "$STATE" 2>/dev/null || true
}

ping_ok() {
    if [ "$FORCE_LINK_DOWN" = "1" ] || [ "$FORCE_DOWN" = "1" ]; then return 1; fi
    ping -c 1 -W "$PING_WAIT" "$1" >/dev/null 2>&1
}
net_ok() {
    if [ "$FORCE_LINK_DOWN" = "1" ] || [ "$FORCE_INET_DOWN" = "1" ] || [ "$FORCE_DOWN" = "1" ]; then return 1; fi
    for t in $TARGETS; do
        ping -c 1 -W "$PING_WAIT" "$t" >/dev/null 2>&1 && return 0
    done
    return 1
}
proc_running() {
    [ "$FORCE_SERVICE" = "$1" ] && return 1
    ps 2>/dev/null | grep -v grep | grep -q "$1"
}

reboot_allowed() {
    n=$(now)
    if [ $((n - LAST_REBOOT)) -lt "$REBOOT_COOLDOWN" ]; then return 1; fi
    if [ $((n - REBOOT_WINDOW_START)) -gt "$REBOOT_WINDOW" ]; then
        REBOOT_COUNT=0
        REBOOT_WINDOW_START=$n
    fi
    [ "$REBOOT_COUNT" -lt "$REBOOT_LIMIT" ]
}

do_reboot() {
    reason="$1"; force="${2:-0}"; n=$(now)
    if [ "$force" != "1" ]; then
        if ! reboot_allowed; then
            if [ $((n - LAST_REBOOT_SKIP_LOG)) -ge 300 ]; then
                log "WARN reboot skipped ($reason): cooldown/limit count=$REBOOT_COUNT window=$REBOOT_WINDOW_START last=$LAST_REBOOT"
                LAST_REBOOT_SKIP_LOG=$n
            fi
            return 1
        fi
        if [ "$REBOOT_WINDOW_START" = "0" ]; then REBOOT_WINDOW_START=$n; fi
        REBOOT_COUNT=$((REBOOT_COUNT + 1))
    fi
    LAST_REBOOT=$n
    write_state
    log "ACTION reboot: $reason (count=$REBOOT_COUNT)"
    if [ "$DRY" = "1" ]; then
        log "DRY: would sync + reboot"
        return 0
    fi
    sync
    sleep 2
    reboot
    sleep 10
    return 0
}

do_link_reset() {
    log "ACTION link-reset: eth0 复位 (carrier=$(carrier_val) gw=$(get_gw))"
    if [ "$DRY" = "1" ]; then
        log "DRY: would run ip link set $WAN_IF down/up"
        return 0
    fi
    ip link set "$WAN_IF" down 2>/dev/null || true
    sleep 3
    ip link set "$WAN_IF" up 2>/dev/null || true
    sleep 2
    ifup wan >/dev/null 2>&1 || true
    LAST_ACTION=$(now)
    write_state
    log "link-reset done: carrier=$(carrier_val) speed=$(speed_val)"
}
do_net_restart() {
    log "ACTION network-restart: /etc/init.d/network restart"
    if [ "$DRY" = "1" ]; then
        log "DRY: would run /etc/init.d/network restart"
        return 0
    fi
    /etc/init.d/network restart >/dev/null 2>&1 || true
    sleep 18
    LAST_ACTION=$(now)
    write_state
    log "network-restart done: carrier=$(carrier_val) speed=$(speed_val) gw=$(get_gw)"
}
do_wifi_reset() {
    reason="$1"
    log "ACTION wifi-reset: $reason"
    if [ "$DRY" = "1" ]; then
        log "DRY: would run wifi down/up"
    else
        wifi down >/dev/null 2>&1 || true
        sleep 2
        wifi up >/dev/null 2>&1 || true
        sleep 3
        LAST_ACTION=$(now)
        write_state
    fi
    TX_LAST_TIME=0
    TX_LAST0=""
    TX_LAST1=""
    WIFI_STALL_SINCE=0
}

restart_service() {
    svc="$1"
    if [ "$DRY" = "1" ]; then
        log "DRY: would restart $svc"
        return 0
    fi
    case "$svc" in
        hostapd|wpa_supplicant) wifi down >/dev/null 2>&1 || true; sleep 2; wifi up >/dev/null 2>&1 || true ;;
        dnsmasq) /etc/init.d/dnsmasq restart >/dev/null 2>&1 || true ;;
        dropbear) /etc/init.d/dropbear restart >/dev/null 2>&1 || true ;;
        easytier-core) /etc/init.d/easytier restart >/dev/null 2>&1 || true ;;
        ksmbd.mountd) /etc/init.d/ksmbd restart >/dev/null 2>&1 || true ;;
        netifd) /etc/init.d/network restart >/dev/null 2>&1 || true ;;
        *) return 0 ;;
    esac
    TX_LAST_TIME=0
    TX_LAST0=""
    TX_LAST1=""
}

save_boot_snapshot() {
    [ "$DRY" = "1" ] && return 0
    boot_id=$(cat /proc/sys/kernel/random/boot_id 2>/dev/null | tr -d '-' | cut -c1-12)
    snap="/tmp/.netwatch_snapshot_${boot_id}"
    [ -f "$snap" ] && return 0
    ts=$(date '+%Y%m%d-%H%M%S' 2>/dev/null || echo boot)
    f="$BOOT_LOG_DIR/tr3000-boot-$ts.log"
    {
        echo "=== boot_id=$boot_id uptime=$(uptime_s) time=$(date) ==="
        echo "--- dmesg ---"
        dmesg 2>/dev/null | tail -n 400
        echo "--- logread ---"
        logread 2>/dev/null | tail -n 400
    } > "$f" 2>/dev/null || true
    ls -1t "$BOOT_LOG_DIR"/tr3000-boot-*.log 2>/dev/null | tail -n +7 | while read -r old; do rm -f "$old" 2>/dev/null || true; done
    touch "$snap" 2>/dev/null || true
    log "boot snapshot saved: $f"
}

tx_count() {
    if [ "$FORCE_TX_STALL" = "1" ]; then
        echo "0"
        return 0
    fi
    f="/sys/kernel/debug/ieee80211/$1/mt76/tx_stats"
    [ -f "$f" ] || { echo ""; return 0; }
    awk '/Tx single-user successful MPDU counts/ {print $NF; exit}' "$f" 2>/dev/null
}

wifi_bad_reason() {
    if [ "$FORCE_WIFI_BAD" = "1" ]; then
        echo "forced-wifi-bad"
        return 0
    fi
    proc_running hostapd || { echo "hostapd-missing"; return 0; }
    proc_running wpa_supplicant || { echo "wpa_supplicant-missing"; return 0; }
    for ap in $WIFI_AP_LIST; do
        ip link show "$ap" >/dev/null 2>&1 || { echo "$ap-missing"; return 0; }
        brctl show "$LAN_IF" 2>/dev/null | grep -q "$ap" || { echo "$ap-not-in-$LAN_IF"; return 0; }
    done
    lan_ip=$(get_lan_ip)
    [ -n "$lan_ip" ] || { echo "$LAN_IF-no-ipv4"; return 0; }
    ip addr show "$LAN_IF" 2>/dev/null | grep -q "inet $lan_ip/" || { echo "$LAN_IF-ipv4-missing"; return 0; }
    echo ""
}

et_ping_ok() {
    [ -z "$EASYTIER_IP" ] && return 0
    [ "$FORCE_ET_DOWN" = "1" ] && return 1
    ping -c 1 -W 2 "$EASYTIER_IP" >/dev/null 2>&1
}

check_critical_service() {
    for svc in hostapd wpa_supplicant dnsmasq netifd dropbear easytier-core ksmbd.mountd; do
        if ! proc_running "$svc"; then
            echo "$svc"
            return 0
        fi
    done
    echo ""
}

read_temp() {
    if [ -n "$FORCE_TEMP" ]; then
        echo "$FORCE_TEMP"
        return 0
    fi
    cat /sys/class/thermal/thermal_zone*/temp 2>/dev/null | sort -n | tail -1
}
read_memavail() {
    if [ -n "$FORCE_MEM" ]; then
        echo "$FORCE_MEM"
        return 0
    fi
    awk '/MemAvailable/ {print $2; exit}' /proc/meminfo 2>/dev/null
}
read_load1() {
    awk '{print $1; exit}' /proc/loadavg 2>/dev/null
}

check_nightly() {
    [ "$NIGHTLY_REBOOT" = "1" ] || return 0
    if [ -n "$FAKE_HHMM" ]; then hhmm="$FAKE_HHMM"; else hhmm=$(date +%H%M 2>/dev/null | sed 's/^0*//'); fi
    [ -n "$hhmm" ] || return 0
    [ "$hhmm" -ge "$NIGHTLY_START" ] && [ "$hhmm" -le "$NIGHTLY_END" ] || return 0
    if [ -n "$FAKE_DATE" ]; then today="$FAKE_DATE"; else today=$(date +%Y-%m-%d 2>/dev/null); fi
    year=${today%%-*}
    case "$year" in ''|*[!0-9]*) return 0 ;; esac
    [ "$year" -ge 2025 ] || return 0
    up=$(uptime_s)
    [ "$up" -ge "$NIGHTLY_MIN_UPTIME" ] || return 0
    [ "$(cat "$NIGHTLY_MARKER" 2>/dev/null)" = "$today" ] && return 0
    n=$(now)
    [ $((n - LAST_REBOOT)) -ge 1800 ] || return 0
    echo "$today" > "$NIGHTLY_MARKER" 2>/dev/null || true
    log "NIGHTLY: 04:30 定时重启，清理 WiFi/PHY/长期运行状态 (uptime=${up}s)"
    do_reboot "nightly 04:30 scheduled reboot" 1
}

print_status() {
    n=$(now)
    gw=$(get_gw)
    gw_status=down
    if [ -n "$gw" ] && ping -c 1 -W 1 "$gw" >/dev/null 2>&1; then gw_status=ok; fi
    net_status=down
    if net_ok; then net_status=ok; fi
    wifi_reason=$(wifi_bad_reason)
    svc_bad=$(check_critical_service)
    echo "time: $(date)"
    echo "uptime: $(uptime_s)s  load: $(cat /proc/loadavg 2>/dev/null)"
    echo "wan: if=$WAN_IF carrier=$(carrier_val) speed=$(speed_val)M duplex=$(cat /sys/class/net/$WAN_IF/duplex 2>/dev/null) carrier_changes=$(changes_val)"
    echo "gateway: ${gw:-none} ping=$gw_status | internet=$net_status"
    echo "lan: if=$LAN_IF ip=$(get_lan_ip)"
    echo "wifi: ${wifi_reason:-ok} | tx phy0=$(tx_count phy0) phy1=$(tx_count phy1)"
    echo "services: ${svc_bad:-all-ok}"
    if [ -z "$EASYTIER_IP" ]; then et_status=disabled; elif et_ping_ok; then et_status=ok; else et_status=down; fi
    echo "easytier: ping ${EASYTIER_IP:-<disabled>} = $et_status"
    echo "temp: $(read_temp) mC | MemAvailable: $(read_memavail) kB"
    echo "load1: $(read_load1)"
    echo "nightly: at 04:30 (marker=$(cat "$NIGHTLY_MARKER" 2>/dev/null || echo none))"
    echo "reboot-state: count=$REBOOT_COUNT last=$LAST_REBOOT last_action=$LAST_ACTION"
    echo "watchdog log tail:"
    tail -n 15 "$LOG" 2>/dev/null || echo "(no log yet)"
}

if [ "$1" = "--status" ]; then
    print_status
    exit 0
fi

if [ -f "$PIDFILE" ]; then
    oldpid=$(cat "$PIDFILE" 2>/dev/null)
    if [ -n "$oldpid" ] && [ -d "/proc/$oldpid" ] && [ "$oldpid" != "$$" ]; then
        echo "tr3000-netwatch already running pid=$oldpid" >&2
        exit 1
    fi
fi
echo "$$" > "$PIDFILE" 2>/dev/null || true
cleanup() { rm -f "$PIDFILE" 2>/dev/null || true; }
trap cleanup EXIT
trap 'cleanup; exit 0' INT TERM

read_state
log "watchdog start pid=$$ dry=$DRY interval=${INTERVAL}s boot_grace=${BOOT_GRACE}s"
touch "$LOG" 2>/dev/null || true
save_boot_snapshot
trim_log

while :; do
    up=$(uptime_s)
    [ "$up" -ge "$BOOT_GRACE" ] && break
    [ "$ONCE" = "1" ] && break
    sleep "$INTERVAL"
done

while :; do
    n=$(now)

    # 1) 夜间定时重启（独立于故障重启计数，只在 04:30-04:59 且已稳定运行 >=30 分钟触发）
    check_nightly

    # 2) 采集当前状态
    carrier=$(carrier_val)
    speed=$(speed_val)
    cc=$(changes_val)
    gw=$(get_gw)
    gw_ok=0
    [ -n "$gw" ] && ping_ok "$gw" && gw_ok=1
    net_up=0
    net_ok && net_up=1
    carrier_ok=0
    [ "$carrier" = "1" ] && carrier_ok=1
    wan_ok=0
    [ "$carrier_ok" = "1" ] && [ "$net_up" = "1" ] && wan_ok=1
    link_level_down=0
    [ "$carrier_ok" = "0" ] || [ "$gw_ok" = "0" ] && link_level_down=1

    # 3) WiFi AP/桥接健康
    wifi_bad=$(wifi_bad_reason)
    if [ -n "$wifi_bad" ]; then
        if [ "$WIFI_BAD_SINCE" = "0" ]; then
            WIFI_BAD_SINCE=$n
            WIFI_RESET_COUNT=0
            log "WARN wifi abnormal: $wifi_bad"
        fi
        dur=$((n - WIFI_BAD_SINCE))
        if [ "$dur" -ge "$WIFI_BAD_RESET" ] && [ "$WIFI_RESET_COUNT" = "0" ]; then
            do_wifi_reset "WiFi状态异常($wifi_bad) 持续 ${dur}s"
            WIFI_RESET_COUNT=1
            WIFI_ACTION_TS=$n
            WIFI_BAD_SINCE=$n
        elif [ "$dur" -ge "$WIFI_BAD_REBOOT" ] && [ "$WIFI_RESET_COUNT" -ge "1" ]; then
            do_reboot "WiFi异常持续 ${dur}s ($wifi_bad)"
            WIFI_BAD_SINCE=0
            WIFI_RESET_COUNT=0
        fi
    else
        if [ "$WIFI_BAD_SINCE" != "0" ]; then
            log "RECOVERED wifi abnormal cleared (after $((n - WIFI_BAD_SINCE))s)"
        fi
        WIFI_BAD_SINCE=0
        WIFI_RESET_COUNT=0
    fi

    # 4) WiFi 发射/beacon 计数器停滞检测（两路 radio 的 TX 计数都不再增长 = 射频/固件卡死）
    c0=$(tx_count phy0)
    c1=$(tx_count phy1)
    if [ -n "$c0" ] && [ -n "$c1" ]; then
        if [ "$TX_LAST_TIME" = "0" ]; then
            TX_LAST_TIME=$n; TX_LAST0=$c0; TX_LAST1=$c1
        elif [ $((n - TX_LAST_TIME)) -ge "$WIFI_TX_SAMPLE" ]; then
            if [ "$c0" = "$TX_LAST0" ] && [ "$c1" = "$TX_LAST1" ]; then
                if [ "$WIFI_STALL_SINCE" = "0" ]; then
                    WIFI_STALL_SINCE=$TX_LAST_TIME
                    log "WARN WiFi TX counters stagnant: phy0=$c0 phy1=$c1 (no growth for $((n - TX_LAST_TIME))s)"
                fi
            else
                if [ "$WIFI_STALL_SINCE" != "0" ]; then
                    log "RECOVERED WiFi TX counters growing again (phy0=$c0 phy1=$c1)"
                fi
                WIFI_STALL_SINCE=0
                WIFI_TX_RESET_COUNT=0
            fi
            TX_LAST_TIME=$n; TX_LAST0=$c0; TX_LAST1=$c1
        fi
        if [ "$WIFI_STALL_SINCE" != "0" ] && [ "$WIFI_BAD_SINCE" = "0" ]; then
            stall=$((n - WIFI_STALL_SINCE))
            if [ "$stall" -ge "$WIFI_TX_STALL_RESET" ] && [ "$WIFI_TX_RESET_COUNT" = "0" ]; then
                do_wifi_reset "WiFi TX计数器停滞 ${stall}s (射频卡死，先复位 WiFi)"
                WIFI_TX_RESET_COUNT=1
                WIFI_STALL_SINCE=$n
            elif [ "$stall" -ge "$WIFI_TX_STALL_REBOOT" ] && [ "$WIFI_TX_RESET_COUNT" -ge "1" ]; then
                do_reboot "WiFi TX计数器持续停滞 ${stall}s（射频/固件异常）"
                WIFI_STALL_SINCE=0
                WIFI_TX_RESET_COUNT=0
            fi
        fi
    fi

    # 5) 关键服务自愈 + 持续缺失重启
    svc_bad=$(check_critical_service)
    if [ -n "$svc_bad" ]; then
        if [ "$SVC_BAD_SINCE" = "0" ]; then
            SVC_BAD_SINCE=$n
            log "WARN service missing: $svc_bad"
        fi
        if [ $((n - LAST_SERVICE_ACTION)) -ge 60 ]; then
            log "SERVICE $svc_bad 未运行，尝试重启"
            restart_service "$svc_bad"
            LAST_SERVICE_ACTION=$n
        fi
        if [ $((n - SVC_BAD_SINCE)) -ge "$SVC_REBOOT_HOLD" ]; then
            do_reboot "关键服务持续缺失: $svc_bad ($((n - SVC_BAD_SINCE))s)"
            SVC_BAD_SINCE=0
        fi
    else
        if [ "$SVC_BAD_SINCE" != "0" ]; then
            log "RECOVERED services all running"
        fi
        SVC_BAD_SINCE=0
    fi

    # 6) 温度 / 内存
    temp=$(read_temp)
    if [ -n "$temp" ]; then
        if [ "$temp" -ge "$TEMP_CRIT" ]; then
            [ "$TEMP_CRIT_SINCE" = "0" ] && TEMP_CRIT_SINCE=$n
            if [ $((n - TEMP_CRIT_SINCE)) -ge "$TEMP_CRIT_HOLD" ]; then
                do_reboot "温度危急 ${temp}mC (>=$TEMP_CRIT for $((n - TEMP_CRIT_SINCE))s)"
                TEMP_CRIT_SINCE=0
            fi
        else
            TEMP_CRIT_SINCE=0
        fi
        if [ "$temp" -ge "$TEMP_REBOOT" ]; then
            [ "$TEMP_HIGH_SINCE" = "0" ] && TEMP_HIGH_SINCE=$n
            if [ $((n - TEMP_HIGH_SINCE)) -ge "$TEMP_REBOOT_HOLD" ]; then
                do_reboot "温度过高 ${temp}mC (>=${TEMP_REBOOT} for $((n - TEMP_HIGH_SINCE))s)"
                TEMP_HIGH_SINCE=0
            fi
        else
            TEMP_HIGH_SINCE=0
        fi
        if [ "$temp" -ge "$TEMP_WARN" ] && [ $((n - LAST_TEMP_LOG)) -ge 1800 ]; then
            log "WARN thermal=${temp}mC (trip 70000mC); 请加强散热/检查供电"
            LAST_TEMP_LOG=$n
        fi
    fi
    memavail=$(read_memavail)
    if [ -n "$memavail" ] && [ "$memavail" -lt "$MEM_MIN_KB" ]; then
        [ "$MEM_LOW_SINCE" = "0" ] && MEM_LOW_SINCE=$n
        if [ $((n - MEM_LOW_SINCE)) -ge "$MEM_HOLD" ]; then
            do_reboot "可用内存持续过低 ${memavail}kB (<${MEM_MIN_KB})"
            MEM_LOW_SINCE=0
        fi
    else
        MEM_LOW_SINCE=0
    fi

    # 6b) 高负载（SMB/USB I/O 卡死时 load 会飙升；只有极端持续高负载才重启，避免打断正常写盘）
    load1=$(read_load1)
    if [ -n "$load1" ]; then
        if awk -v l="$load1" -v th="$LOAD_WARN" 'BEGIN{exit !(l>=th)}'; then
            if [ $((n - LAST_LOAD_LOG)) -ge 1800 ]; then
                log "WARN high load: load1=$load1 (warn>=$LOAD_WARN); 可能有 SMB/USB/磁盘 I/O 阻塞，请检查 NAS 写入与 USB 盘健康"
                LAST_LOAD_LOG=$n
            fi
        fi
        if awk -v l="$load1" -v th="$LOAD_REBOOT" 'BEGIN{exit !(l>=th)}'; then
            [ "$LOAD_HIGH_SINCE" = "0" ] && LOAD_HIGH_SINCE=$n
            if [ $((n - LOAD_HIGH_SINCE)) -ge "$LOAD_HOLD" ]; then
                do_reboot "系统负载极端过高 load1=$load1 (>=${LOAD_REBOOT} for $((n - LOAD_HIGH_SINCE))s)"
                LOAD_HIGH_SINCE=0
            fi
        else
            LOAD_HIGH_SINCE=0
        fi
    fi

    # 7) WAN 链路抖动记录；剧烈/持续抖动才重启（避免旧版“抖动就复位”加重协商抖动）
    if [ -n "$LAST_CC" ]; then
        delta=$((cc - LAST_CC))
        if [ "$delta" -ge 2 ]; then
            if [ "$FLAP_SINCE" = "0" ] || [ $((n - FLAP_SINCE)) -gt 900 ]; then
                FLAP_SINCE=$n
                FLAP_COUNT=0
            fi
            FLAP_COUNT=$((FLAP_COUNT + delta))
            log "WARN link-flap: carrier_changes +$delta (total=$cc) speed=${speed}M within $((n - FLAP_SINCE))s count=$FLAP_COUNT"
        fi
        if [ "$FLAP_SINCE" != "0" ] && [ $((n - FLAP_SINCE)) -gt 900 ]; then
            FLAP_COUNT=0
            FLAP_SINCE=0
        fi
        if [ "$FLAP_COUNT" -ge "$FLAP_REBOOT_COUNT" ]; then
            log "WARN link 抖动频繁 ($FLAP_COUNT 次/窗口)；尝试自动重启恢复 PHY 链路"
            do_reboot "WAN 链路高频抖动 ${FLAP_COUNT} 次/窗口"
            FLAP_COUNT=0
            FLAP_SINCE=0
        fi
    fi
    LAST_CC=$cc

    if [ "$speed" != "1000" ] && [ "$speed" != "2500" ] && [ "$speed" != "0" ]; then
        if [ $((n - LAST_SPEED_LOG)) -ge 1800 ]; then
            log "WARN link speed=${speed}M (expected 1000/2500M); 请检查 WAN 网线/上游网口"
            LAST_SPEED_LOG=$n
        fi
    fi

    # 8) WAN 连通性：链路级故障 -> 复位/重启网络/重启；仅 ISP 不通 -> 只告警
    if [ "$wan_ok" = "1" ]; then
        if [ "$LINK_FAIL_SINCE" != "0" ]; then
            log "RECOVERED: WAN 恢复，持续 $((n - LINK_FAIL_SINCE))s；carrier=$carrier speed=${speed}M stage=$STAGE"
            LINK_FAIL_SINCE=0
            STAGE=0
        fi
        if [ "$STABLE_SINCE" = "0" ]; then STABLE_SINCE=$n; fi
        if [ $((n - STABLE_SINCE)) -ge "$STABLE_RESET" ]; then
            if [ "$REBOOT_COUNT" != "0" ] || [ "$REBOOT_WINDOW_START" != "0" ]; then
                REBOOT_COUNT=0
                REBOOT_WINDOW_START=0
                write_state
                log "stable for $((n - STABLE_SINCE))s: reset reboot counter"
            fi
            STABLE_SINCE=$n
        fi
    else
        STABLE_SINCE=0
        if [ "$LINK_FAIL_SINCE" = "0" ]; then
            LINK_FAIL_SINCE=$n
            LAST_DOWN_LOG=0
            log "WAN DOWN: carrier=$carrier speed=${speed}M gw=${gw:-none} gw_ok=$gw_ok inet=$net_up link_level=$link_level_down"
        fi
        dur=$((n - LINK_FAIL_SINCE))
        if [ $((n - LAST_DOWN_LOG)) -ge 300 ]; then
            log "WAN still down: ${dur}s carrier=$carrier speed=${speed}M gw_ok=$gw_ok inet=$net_up stage=$STAGE"
            LAST_DOWN_LOG=$n
        fi
        if [ "$link_level_down" = "1" ]; then
            if [ "$dur" -ge "$DOWN_ACTION" ] && [ "$STAGE" -lt 1 ]; then
                STAGE=1
                do_link_reset
            elif [ "$dur" -ge "$NET_RESTART_AFTER" ] && [ "$STAGE" -lt 2 ]; then
                STAGE=2
                do_net_restart
            elif [ "$dur" -ge "$REBOOT_AFTER" ] && [ "$STAGE" -lt 3 ]; then
                STAGE=3
                if ! do_reboot "WAN 链路持续不通 ${dur}s"; then
                    STAGE=2
                fi
            fi
        else
            if [ "$dur" -ge "$ISP_ALERT_FIRST" ] && [ "$STAGE" -lt 1 ]; then
                STAGE=1
                log "UPSTREAM suspect: 网关正常但外网持续 ${dur}s 不通，疑似上游/ISP 故障；不自动重启设备"
            elif [ "$dur" -ge "$ISP_ALERT_AFTER" ] && [ "$STAGE" -lt 2 ]; then
                STAGE=2
                log "ALERT: 外网持续 ${dur}s 不通（网关正常），保留现场等待上游恢复"
            fi
        fi
    fi

    # 9) EasyTier 组网/NAS 隧道健康：WAN 正常但 10.126.126.253 不通时，先重启 EasyTier，持续不通再重启整机
    if [ "$wan_ok" = "1" ]; then
        et_ok=0
        et_ping_ok && et_ok=1
        if [ "$et_ok" = "0" ]; then
            if [ "$ET_FAIL_SINCE" = "0" ]; then
                ET_FAIL_SINCE=$n
                ET_RESTART_COUNT=0
                log "WARN EasyTier 隧道不可达: ping $EASYTIER_IP 失败（WAN 正常）"
            fi
            et_dur=$((n - ET_FAIL_SINCE))
            if [ "$et_dur" -ge "$ET_REBOOT_AFTER" ] && [ "$ET_RESTART_COUNT" -ge "1" ]; then
                do_reboot "EasyTier 组网隧道持续不可达 ${et_dur}s"
                ET_FAIL_SINCE=0
                ET_RESTART_COUNT=0
            elif [ "$et_dur" -ge "$ET_RESTART_AFTER" ] && [ $((n - ET_LAST_ACTION)) -ge 60 ]; then
                log "ACTION easytier-restart: 隧道不可达 ${et_dur}s，尝试重启 EasyTier"
                if [ "$DRY" = "1" ]; then
                    log "DRY: would restart easytier"
                else
                    /etc/init.d/easytier restart >/dev/null 2>&1 || true
                fi
                ET_LAST_ACTION=$n
                ET_RESTART_COUNT=$((ET_RESTART_COUNT + 1))
            fi
        else
            if [ "$ET_FAIL_SINCE" != "0" ]; then
                log "RECOVERED EasyTier 隧道恢复（断开 $((n - ET_FAIL_SINCE))s）"
            fi
            ET_FAIL_SINCE=0
            ET_RESTART_COUNT=0
        fi
    else
        ET_FAIL_SINCE=0
        ET_RESTART_COUNT=0
    fi

    trim_log
    [ "$ONCE" = "1" ] && break
    sleep "$INTERVAL"
done
