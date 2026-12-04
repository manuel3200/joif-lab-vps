#!/bin/bash
# =========================================================================
# JOIF Lab VPS v1.0 — Monitor en Vivo (ss -tin, RSS/CPU, Clash API Local)
# =========================================================================

set -u

SCRIPT_PATH="$(readlink -f "${BASH_SOURCE[0]}" 2>/dev/null || echo "${BASH_SOURCE[0]}")"
SCRIPT_DIR="$(cd "$(dirname "$SCRIPT_PATH")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/../.." && pwd)"
# shellcheck source=../../core/utils.sh
source "${REPO_ROOT}/core/utils.sh"

render_service_metrics() {
    local svc="$1"
    if systemctl is-active --quiet "$svc" 2>/dev/null; then
        local pid rss_kb rss_mb cpu fds
        pid=$(systemctl show -p MainPID --value "$svc" 2>/dev/null || echo "0")
        if [[ "$pid" =~ ^[0-9]+$ ]] && [ "$pid" -gt 0 ]; then
            rss_kb=$(ps -p "$pid" -o rss= 2>/dev/null | tr -d '[:space:]' || echo "0")
            cpu=$(ps -p "$pid" -o %cpu= 2>/dev/null | tr -d '[:space:]' || echo "0.0")
            rss_mb=$(awk -v r="${rss_kb:-0}" 'BEGIN { printf "%.1f", r/1024 }')
            fds=$(ls "/proc/${pid}/fd" 2>/dev/null | wc -l | tr -d '[:space:]' || echo "0")
            printf "  ${green}●${plain} %-18s PID=%-6s RSS=%-7s CPU=%-5s FDs=%s\n" \
                "$svc" "$pid" "${rss_mb}M" "${cpu}%" "$fds"
        else
            printf "  ${green}●${plain} %-18s ACTIVO\n" "$svc"
        fi
    else
        printf "  ${gray}○${plain} %-18s ${gray}inactivo${plain}\n" "$svc"
    fi
}

render_clash_stats() {
    local clash_port secret resp
    clash_port=$(get_lab_env_val "LAB_CLASH_PORT" "9090")
    secret=$(get_lab_env_val "LAB_CLASH_SECRET" "")
    if ! systemctl is-active --quiet joif-singbox 2>/dev/null; then
        return 0
    fi
    if [ -n "$secret" ]; then
        resp=$(curl -fsS --max-time 2 -H "Authorization: Bearer ${secret}" \
            "http://127.0.0.1:${clash_port}/connections" 2>/dev/null || true)
    else
        resp=$(curl -fsS --max-time 2 "http://127.0.0.1:${clash_port}/connections" 2>/dev/null || true)
    fi
    if [ -n "$resp" ] && command -v jq >/dev/null 2>&1; then
        local conns up down
        conns=$(printf '%s' "$resp" | jq -r '.connections | length' 2>/dev/null || echo "0")
        up=$(printf '%s' "$resp" | jq -r '.uploadTotal // 0' 2>/dev/null || echo "0")
        down=$(printf '%s' "$resp" | jq -r '.downloadTotal // 0' 2>/dev/null || echo "0")
        echo -e "  ${white}Clash API (127.0.0.1:${clash_port}):${plain} Conexiones=${cyan}${conns}${plain} │ TX=${up}B │ RX=${down}B"
    elif [ -n "$resp" ]; then
        echo -e "  ${white}Clash API (127.0.0.1:${clash_port}):${plain} ${green}Activa (solo loopback)${plain}"
    fi
}

show_snapshot() {
    ui_title "MONITOR EN VIVO — TELEMETRÍA TCP/UDP & RSS/CPU"
    echo -e "  ${yellow}Servicios (RSS / CPU / File Descriptors):${plain}"
    render_service_metrics "joif-singbox"
    render_service_metrics "joif-proxy"
    render_service_metrics "joif"
    render_service_metrics "joif-lab-bench"
    ui_subline
    render_clash_stats

    local cc qdisc
    cc=$(sysctl -n net.ipv4.tcp_congestion_control 2>/dev/null || echo "N/A")
    qdisc=$(sysctl -n net.core.default_qdisc 2>/dev/null || echo "N/A")
    echo -e "  ${white}Kernel TCP:${plain} ${cyan}${cc}${plain} (${qdisc})  ${gray}│${plain}  ${white}notsent_lowat:${plain} $(sysctl -n net.ipv4.tcp_notsent_lowat 2>/dev/null || echo N/A)"
    ui_subline

    echo -e "  ${yellow}Sockets TCP activos (ss -tin en :80 / :443 / :10001 / :8388):${plain}"
    if command -v ss >/dev/null 2>&1; then
        local ss_out
        ss_out=$(ss -tin '( sport = :80 or sport = :443 or sport = :10001 or sport = :8388 )' 2>/dev/null | head -n 22 || true)
        if [ -n "$ss_out" ]; then
            printf '%s\n' "$ss_out" | sed 's/^/  /'
        else
            echo -e "  ${gray}(Sin conexiones TCP establecidas en este instante)${plain}"
        fi
    else
        echo -e "  ${red}✖ ss no disponible (instalar iproute2).${plain}"
    fi
    ui_line
}

menu_live_monitor() {
    while true; do
        show_snapshot
        echo -e "  ${green}[1]${plain} Refrescar ahora   ${green}[2]${plain} Auto-refresco (10x2s)   ${green}[3]${plain} Logs journalctl   ${white}[0]${plain} Volver"
        read -r -p "$(echo -e "${white}Opción: ${plain}")" opt_m
        case "$opt_m" in
            1) continue ;;
            2)
                local i
                for ((i=1; i<=10; i++)); do
                    show_snapshot
                    echo -e "  ${gray}Muestra ${i}/10 (Ctrl+C para detener)...${plain}"
                    sleep 2
                done
                ;;
            3)
                ui_title "ÚLTIMAS 30 LÍNEAS — joif-singbox"
                journalctl -u joif-singbox -n 30 --no-pager 2>/dev/null || echo -e "  ${gray}Sin registros.${plain}"
                pause
                ;;
            0|00|"") break ;;
            *) sleep 1 ;;
        esac
    done
}

if [[ "${BASH_SOURCE[0]}" == "${0}" ]]; then
    if [ "${1:-}" = "--once" ]; then
        show_snapshot
    else
        menu_live_monitor
    fi
fi
