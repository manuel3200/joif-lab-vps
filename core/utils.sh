#!/bin/bash
# =========================================================================
# JOIF Lab VPS v1.0 — Core UI, Telemetría Rápida y Utilidades Seguras
# Convenciones visuales y estructurales compatibles con joif-script (v2)
# =========================================================================

# Paleta visual unificada (JOIF TUI v2 — 60 columnas)
export red="\e[1;31m"
export green="\e[1;32m"
export yellow="\e[1;33m"
export blue="\e[1;34m"
export magenta="\e[1;35m"
export cyan="\e[1;36m"
export white="\e[1;37m"
export gray="\e[0;90m"
export plain="\e[0m"

export JOIF_LAB_DIR="${JOIF_LAB_DIR:-/root/joif-lab-vps}"
export JOIF_CORE_DIR="${JOIF_CORE_DIR:-/root/joif-core}"
export SINGBOX_VERSION="${SINGBOX_VERSION:-1.14.7}"
export SINGBOX_BIN="${SINGBOX_BIN:-/usr/local/bin/sing-box}"
export SINGBOX_USER="${SINGBOX_USER:-joif-singbox}"
export SINGBOX_ETC_DIR="${SINGBOX_ETC_DIR:-/etc/joif-singbox}"
export SINGBOX_CONFIG="${SINGBOX_CONFIG:-${SINGBOX_ETC_DIR}/config.json}"
export SINGBOX_LAB_ENV="${SINGBOX_LAB_ENV:-${SINGBOX_ETC_DIR}/lab.env}"
export SINGBOX_CERTS_DIR="${SINGBOX_CERTS_DIR:-${SINGBOX_ETC_DIR}/certs}"
export SINGBOX_BACKUP_DIR="${SINGBOX_BACKUP_DIR:-${SINGBOX_ETC_DIR}/backups}"
export SINGBOX_EXPORT_DIR="${SINGBOX_EXPORT_DIR:-${SINGBOX_ETC_DIR}/exports}"
export SINGBOX_STATE_DIR="${SINGBOX_STATE_DIR:-/var/lib/joif-singbox}"
export SINGBOX_LOG_DIR="${SINGBOX_LOG_DIR:-/var/log/joif-singbox}"
export JOIF_LAB_IP_CACHE="${JOIF_LAB_IP_CACHE:-/run/joif_lab_public_ip}"
export JOIF_LAB_NONINTERACTIVE="${JOIF_LAB_NONINTERACTIVE:-0}"

# =========================================================================
# Helpers de UI (60 columnas consistentes)
# =========================================================================
ui_line() {
    echo -e "${cyan}━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━${plain}"
}

ui_subline() {
    echo -e "${gray}────────────────────────────────────────────────────────────${plain}"
}

print_separator() {
    ui_line
}

ui_title() {
    local title="$1"
    [ -t 1 ] && clear 2>/dev/null || true
    ui_line
    echo -e "  ${cyan}JOIF LAB VPS${plain} ${gray}│${plain} ${yellow}${title}${plain}"
    ui_line
}

pause() {
    if [ "${JOIF_LAB_NONINTERACTIVE:-0}" = "1" ] || [ ! -t 0 ]; then
        return 0
    fi
    echo ""
    read -r -p "$(echo -e "${gray}Presiona [Enter] para continuar...${plain}")"
}

ui_bar() {
    local pct="${1:-0}"
    pct="${pct%%.*}"
    [[ ! "$pct" =~ ^[0-9]+$ ]] && pct=0
    (( pct > 100 )) && pct=100
    local filled=$(( pct / 10 ))
    local empty=$(( 10 - filled ))
    local color="$green"
    (( pct >= 70 )) && color="$yellow"
    (( pct >= 90 )) && color="$red"
    local bar=""
    local i
    for ((i=0; i<filled; i++)); do bar+="█"; done
    for ((i=0; i<empty; i++)); do bar+="░"; done
    echo -e "${color}[${bar}]${plain} ${white}${pct}%${plain}"
}

# =========================================================================
# Validación estricta y generadores criptográficos (openssl rand)
# =========================================================================
require_root() {
    if [ "$(id -u)" -ne 0 ]; then
        echo -e "${red}✖ Este comando debe ejecutarse como root.${plain}" >&2
        return 1
    fi
}

is_valid_port() {
    local p="${1:-}"
    [[ "$p" =~ ^[0-9]{1,5}$ ]] || return 1
    local n=$((10#$p))
    (( n >= 1 && n <= 65535 ))
}

is_valid_ws_path() {
    local path="${1:-}"
    local path_re='^/[A-Za-z0-9._/-]{1,64}$'
    [[ "$path" =~ $path_re ]] || return 1
    [[ "$path" != *".."* ]] || return 1
    return 0
}

is_valid_host_or_ip() {
    local host="${1:-}"
    local host_re='^[A-Za-z0-9._:-]{1,253}$'
    [[ "$host" =~ $host_re ]]
}

is_valid_uuid() {
    local u="${1:-}"
    local uuid_re='^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$'
    [[ "$u" =~ $uuid_re ]]
}

json_escape() {
    local s="$1"
    s="${s//\\/\\\\}"
    s="${s//\"/\\\"}"
    s="${s//$'\n'/\\n}"
    s="${s//$'\r'/\\r}"
    s="${s//$'\t'/\\t}"
    printf '%s' "$s"
}

gen_uuid_v4() {
    local hex
    if command -v openssl >/dev/null 2>&1; then
        hex=$(openssl rand -hex 16 2>/dev/null || true)
    fi
    if [ "${#hex}" -ne 32 ]; then
        hex=$(od -An -tx1 -N16 /dev/urandom 2>/dev/null | tr -d ' \n')
    fi
    if [ "${#hex}" -ne 32 ]; then
        return 1
    fi
    local p1="${hex:0:8}"
    local p2="${hex:8:4}"
    local p3="4${hex:13:3}"
    local v=$(( (16#${hex:16:2} & 0x3f) | 0x80 ))
    local p4
    p4=$(printf '%02x%s' "$v" "${hex:18:2}")
    local p5="${hex:20:12}"
    printf '%s-%s-%s-%s-%s\n' "$p1" "$p2" "$p3" "$p4" "$p5"
}

gen_base64_256() {
    if command -v openssl >/dev/null 2>&1; then
        openssl rand -base64 32 | tr -d '\r\n'
        printf '\n'
    else
        head -c 32 /dev/urandom | base64 | tr -d '\r\n'
        printf '\n'
    fi
}

gen_secret_hex() {
    local bytes="${1:-24}"
    if command -v openssl >/dev/null 2>&1; then
        openssl rand -hex "$bytes" | tr -d '\r\n'
        printf '\n'
    else
        od -An -tx1 -N "$bytes" /dev/urandom | tr -d ' \n'
        printf '\n'
    fi
}

# =========================================================================
# Lectura / escritura segura de lab.env (sin eval ni sourcing inseguro)
# =========================================================================
get_lab_env_val() {
    local key="$1"
    local def="${2:-}"
    local env_file="${3:-$SINGBOX_LAB_ENV}"
    if [ ! -f "$env_file" ]; then
        printf '%s\n' "$def"
        return 0
    fi
    local val
    val=$(grep -m1 "^${key}=" "$env_file" 2>/dev/null | cut -d'=' -f2- | tr -d '\r\n')
    if [[ ${#val} -ge 2 && "${val:0:1}" == '"' && "${val: -1}" == '"' ]]; then
        val="${val:1:${#val}-2}"
    elif [[ ${#val} -ge 2 && "${val:0:1}" == "'" && "${val: -1}" == "'" ]]; then
        val="${val:1:${#val}-2}"
    fi
    printf '%s\n' "${val:-$def}"
}

set_lab_env_val() {
    local key="$1"
    local val="$2"
    local env_file="${3:-$SINGBOX_LAB_ENV}"
    if [[ "$val" == *$'\n'* || "$val" == *$'\r'* || "$val" == *'"'* ]]; then
        echo -e "${red}✖ Valor inválido para ${key}.${plain}" >&2
        return 1
    fi
    local parent_dir
    parent_dir=$(dirname "$env_file")
    mkdir -p "$parent_dir"
    if [ ! -f "$env_file" ]; then
        umask 077
        : > "$env_file"
    fi
    chmod 600 "$env_file" 2>/dev/null || true

    local tmp_file
    tmp_file=$(mktemp "${env_file}.XXXXXX") || return 1
    if [ -f "$env_file" ]; then
        grep -v "^${key}=" "$env_file" > "$tmp_file" 2>/dev/null || true
    fi
    printf '%s="%s"\n' "$key" "$val" >> "$tmp_file"
    chmod 600 "$tmp_file" 2>/dev/null || true
    mv -f "$tmp_file" "$env_file"
}

# =========================================================================
# Telemetría rápida (< 15 ms, sin llamadas bloqueantes por cada pantalla)
# =========================================================================
get_cached_public_ip() {
    local now_ts
    now_ts=$(date +%s)
    if [ -f "$JOIF_LAB_IP_CACHE" ]; then
        local mtime=0
        mtime=$(stat -c %Y "$JOIF_LAB_IP_CACHE" 2>/dev/null || echo 0)
        if (( now_ts - mtime < 3600 )); then
            local cached
            cached=$(tr -d '[:space:]' < "$JOIF_LAB_IP_CACHE" 2>/dev/null || true)
            if [ -n "$cached" ]; then
                echo "$cached"
                return 0
            fi
        fi
    fi
    local ip=""
    ip=$(curl -fsS --connect-timeout 2 --max-time 2 https://api.ipify.org 2>/dev/null \
        || curl -fsS --connect-timeout 2 --max-time 2 https://ifconfig.me 2>/dev/null \
        || hostname -I 2>/dev/null | awk '{print $1}' || true)
    ip="${ip:-127.0.0.1}"
    printf '%s\n' "$ip" > "$JOIF_LAB_IP_CACHE" 2>/dev/null || true
    echo "$ip"
}

get_sys_info() {
    if [ -f /etc/os-release ]; then
        OS=$(grep -m1 '^PRETTY_NAME=' /etc/os-release | cut -d'"' -f2 | awk '{print $1, $2}')
    else
        OS="$(uname -s)"
    fi

    IP=$(get_cached_public_ip)
    DOMAIN=$(get_lab_env_val "LAB_TLS_SNI" "")
    if [ -z "$DOMAIN" ] && [ -f /root/.JOIF_domain ]; then
        DOMAIN=$(tr -d '\r\n ' < /root/.JOIF_domain 2>/dev/null || true)
    fi
    [ -z "$DOMAIN" ] && DOMAIN="$IP"

    if [ -r /proc/meminfo ]; then
        read -r RAM_TOTAL RAM_FREE RAM_USED RAM_PERCENT < <(awk '
            /^MemTotal:/     { t = $2 }
            /^MemAvailable:/ { a = $2 }
            /^MemFree:/      { f = $2 }
            END {
                if (a == 0) a = f
                tm = int(t / 1024); fm = int(a / 1024); um = tm - fm; if (um < 0) um = 0
                pct = (tm > 0) ? int((um * 100) / tm) : 0
                printf "%d %d %d %d\n", tm, fm, um, pct
            }
        ' /proc/meminfo)
    else
        RAM_TOTAL=0; RAM_FREE=0; RAM_USED=0; RAM_PERCENT=0
    fi

    CPUS=$(nproc 2>/dev/null || echo 1)
    if [ -r /proc/loadavg ]; then
        local load1
        load1=$(awk '{print $1}' /proc/loadavg)
        CPU_USAGE=$(awk -v l="$load1" -v c="$CPUS" 'BEGIN { p = int((l / (c > 0 ? c : 1)) * 100); if (p > 100) p = 100; print p }')
    else
        CPU_USAGE=0
    fi

    BASE_ARCH=$(uname -m)
    DATE_STR=$(date +"%d/%m/%Y %H:%M")
}

# =========================================================================
# Helpers de Firewall Idempotentes y Convivencia
# =========================================================================
ensure_firewall_port() {
    local port="$1"
    local proto="${2:-tcp}"
    is_valid_port "$port" || return 1
    if command -v iptables >/dev/null 2>&1; then
        iptables -C INPUT -p "$proto" --dport "$port" -j ACCEPT >/dev/null 2>&1 \
            || iptables -I INPUT 1 -p "$proto" --dport "$port" -j ACCEPT >/dev/null 2>&1 \
            || true
    fi
    if command -v ufw >/dev/null 2>&1; then
        if ufw status 2>/dev/null | grep -qi "Status: active"; then
            ufw allow "${port}/${proto}" >/dev/null 2>&1 || true
        fi
    fi
}

persist_firewall() {
    if command -v netfilter-persistent >/dev/null 2>&1; then
        netfilter-persistent save >/dev/null 2>&1 || true
    elif command -v iptables-save >/dev/null 2>&1; then
        mkdir -p /etc/iptables 2>/dev/null || true
        iptables-save > /etc/iptables/rules.v4 2>/dev/null || true
    fi
}

is_port_in_use_by_other() {
    local port="$1"
    local proto="${2:-tcp}"
    if ! command -v ss >/dev/null 2>&1; then
        return 1
    fi
    if [ "$proto" = "udp" ]; then
        ss -ulpn "sport = :${port}" 2>/dev/null | grep -qE "[:.]${port}[[:space:]]" && ! ss -ulpn "sport = :${port}" 2>/dev/null | grep -q 'sing-box'
    else
        ss -tlpn "sport = :${port}" 2>/dev/null | grep -qE "[:.]${port}[[:space:]]" && ! ss -tlpn "sport = :${port}" 2>/dev/null | grep -q 'sing-box'
    fi
}

draw_active_ports() {
    local -a items=()
    local raw=""
    if command -v ss >/dev/null 2>&1; then
        raw=$(ss -tulpn 2>/dev/null | grep -E 'LISTEN|UNCONN' || true)
    fi

    if systemctl is-active --quiet joif-singbox 2>/dev/null; then
        local mode
        mode=$(get_lab_env_val "LAB_MODE" "direct")
        if [ "$mode" = "coexist" ]; then
            local cp
            cp=$(get_lab_env_val "LAB_COEXIST_PORT" "10001")
            items+=("${green}●${plain} sing-box :${cp} (coexist)")
        else
            local hp
            hp=$(get_lab_env_val "LAB_HTTP_PORT" "80")
            items+=("${green}●${plain} sing-box :${hp} (direct)")
        fi
    else
        items+=("${red}○${plain} sing-box (inactivo)")
    fi

    if systemctl is-active --quiet joif-proxy 2>/dev/null; then
        items+=("${green}●${plain} joif-proxy :80")
    fi
    if echo "$raw" | grep -qE '(:443[[:space:]]|:443$)'; then
        items+=("${green}●${plain} TLS :443")
    fi
    if echo "$raw" | grep -qE '(:8443[[:space:]]|:8443$)'; then
        items+=("${green}●${plain} Hysteria2 :8443/udp")
    fi
    if systemctl is-active --quiet joif-lab-bench 2>/dev/null; then
        items+=("${cyan}●${plain} Bench :18080/18081")
    fi

    local cc="unknown"
    if [ -r /proc/sys/net/ipv4/tcp_congestion_control ]; then
        cc=$(tr -d '[:space:]' < /proc/sys/net/ipv4/tcp_congestion_control 2>/dev/null || echo "unknown")
    elif command -v sysctl >/dev/null 2>&1; then
        cc=$(sysctl -n net.ipv4.tcp_congestion_control 2>/dev/null || echo "unknown")
    fi
    if [ "$cc" = "bbr" ]; then
        items+=("${cyan}●${plain} TCP BBR")
    else
        items+=("${yellow}●${plain} TCP ${cc}")
    fi

    local total=${#items[@]}
    local i
    for ((i=0; i<total; i+=2)); do
        local c1="${items[i]}"
        if (( i + 1 < total )); then
            local c2="${items[i+1]}"
            printf "  %-36b  %b\n" "$c1" "$c2"
        else
            printf "  %b\n" "$c1"
        fi
    done
}

draw_header() {
    [ -t 1 ] && clear 2>/dev/null || true
    get_sys_info
    local ram_bar sb_ver sb_mode sb_proto
    ram_bar=$(ui_bar "$RAM_PERCENT")
    if [ -x "$SINGBOX_BIN" ]; then
        sb_ver=$("$SINGBOX_BIN" version 2>/dev/null | awk '/sing-box version/ {print $3; exit}')
        sb_ver="${sb_ver:-?}"
    else
        sb_ver="no instalado"
    fi
    sb_mode=$(get_lab_env_val "LAB_MODE" "direct")
    sb_proto=$(get_lab_env_val "LAB_PRIMARY_PROTO" "vmess")

    ui_line
    echo -e "  ${cyan}JOIF LAB VPS${plain} ${white}v1.0${plain}  ${gray}│${plain}  ${white}${DOMAIN}${plain} ${gray}(${IP})${plain}"
    ui_subline
    echo -e "  ${gray}SO:${plain} ${white}${OS}${plain} ${gray}(${BASE_ARCH})${plain}   ${gray}CPU:${plain} ${white}${CPUS}c (${CPU_USAGE}%)${plain}   ${gray}${DATE_STR}${plain}"
    echo -e "  ${gray}RAM:${plain} ${ram_bar} ${gray}(${RAM_USED}M/${RAM_TOTAL}M)${plain}"
    echo -e "  ${gray}sing-box:${plain} ${cyan}v${sb_ver}${plain}  ${gray}│  Modo:${plain} ${yellow}${sb_mode}${plain}  ${gray}│  Proto:${plain} ${white}${sb_proto}${plain}"
    ui_subline
    draw_active_ports
    ui_line
}
