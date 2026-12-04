#!/bin/bash
# =========================================================================
# JOIF Lab VPS v1.0 — Optimización BBR/sysctl Reversible (A/B Benchmark)
# Nunca sobrescribe sysctl global en la instalación; guarda baseline real
# =========================================================================

set -u

SCRIPT_PATH="$(readlink -f "${BASH_SOURCE[0]}" 2>/dev/null || echo "${BASH_SOURCE[0]}")"
SCRIPT_DIR="$(cd "$(dirname "$SCRIPT_PATH")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/../.." && pwd)"
# shellcheck source=../../core/utils.sh
source "${REPO_ROOT}/core/utils.sh"

SYSCTL_DROPIN="${SYSCTL_DROPIN:-/etc/sysctl.d/99-joif-lab-bbr.conf}"
SYSCTL_BASELINE_BAK="${SYSCTL_BASELINE_BAK:-${SINGBOX_BACKUP_DIR}/sysctl-baseline.conf}"

SYSCTL_KEYS=(
    "net.core.default_qdisc"
    "net.ipv4.tcp_congestion_control"
    "net.ipv4.tcp_notsent_lowat"
    "net.ipv4.tcp_slow_start_after_idle"
    "net.ipv4.tcp_fastopen"
    "net.ipv4.tcp_mtu_probing"
    "net.ipv4.tcp_tw_reuse"
    "net.ipv4.tcp_fin_timeout"
    "net.core.rmem_max"
    "net.core.wmem_max"
    "net.ipv4.tcp_rmem"
    "net.ipv4.tcp_wmem"
    "net.ipv4.udp_rmem_min"
    "net.ipv4.udp_wmem_min"
    "net.core.netdev_max_backlog"
    "net.ipv4.tcp_max_syn_backlog"
)

snapshot_sysctl_baseline() {
    mkdir -p "$(dirname "$SYSCTL_BASELINE_BAK")"
    if [ -f "$SYSCTL_BASELINE_BAK" ]; then
        return 0
    fi

    umask 077
    local tmp_bak
    tmp_bak=$(mktemp "${SYSCTL_BASELINE_BAK}.XXXXXX") || return 1
    {
        echo "# JOIF Lab VPS — Snapshot Baseline sysctl ($(date -u +%Y-%m-%dT%H:%M:%SZ))"
        local k val
        for k in "${SYSCTL_KEYS[@]}"; do
            val=$(sysctl -n "$k" 2>/dev/null | tr '\t' ' ' | tr -s ' ' || true)
            if [ -n "$val" ]; then
                printf '%s = %s\n' "$k" "$val"
            fi
        done
    } > "$tmp_bak"
    chmod 0600 "$tmp_bak"
    mv -f "$tmp_bak" "$SYSCTL_BASELINE_BAK"
    echo -e "  ${green}✔${plain} Baseline sysctl respaldado en ${white}${SYSCTL_BASELINE_BAK}${plain}"
}

is_lab_bbr_enabled() {
    [ -f "$SYSCTL_DROPIN" ]
}

enable_lab_bbr() {
    require_root || return 1
    snapshot_sysctl_baseline || return 1

    echo -e "  ${yellow}[*] Cargando módulo tcp_bbr...${plain}"
    modprobe tcp_bbr 2>/dev/null || true

    cat << 'EOF' > "$SYSCTL_DROPIN"
# JOIF Lab VPS — Perfil A/B: BBR + FQ + tcp_notsent_lowat (Reversible)
net.core.default_qdisc = fq
net.ipv4.tcp_congestion_control = bbr
net.ipv4.tcp_notsent_lowat = 16384
net.ipv4.tcp_slow_start_after_idle = 0
net.ipv4.tcp_fastopen = 3
net.ipv4.tcp_mtu_probing = 1
net.ipv4.tcp_tw_reuse = 1
net.ipv4.tcp_fin_timeout = 15
net.core.rmem_max = 16777216
net.core.wmem_max = 16777216
net.ipv4.tcp_rmem = 4096 87380 16777216
net.ipv4.tcp_wmem = 4096 65536 16777216
net.ipv4.udp_rmem_min = 16384
net.ipv4.udp_wmem_min = 16384
net.core.netdev_max_backlog = 10000
net.ipv4.tcp_max_syn_backlog = 8192
EOF
    chmod 0644 "$SYSCTL_DROPIN"

    if sysctl -p "$SYSCTL_DROPIN" >/dev/null 2>&1; then
        echo -e "  ${green}✔${plain} Perfil BBR + FQ + tcp_notsent_lowat=16384 activado."
    else
        echo -e "  ${yellow}⚠ Perfil aplicado parcialmente (verifica soporte tcp_bbr en el kernel).${plain}"
    fi
}

restore_sysctl_baseline() {
    require_root || return 1
    rm -f "$SYSCTL_DROPIN"
    if command -v sysctl >/dev/null 2>&1; then
        sysctl --system >/dev/null 2>&1 || true
        if [ -f "$SYSCTL_BASELINE_BAK" ]; then
            sysctl -p "$SYSCTL_BASELINE_BAK" >/dev/null 2>&1 || true
            echo -e "  ${green}✔${plain} Baseline sysctl restaurado desde ${white}${SYSCTL_BASELINE_BAK}${plain}."
        else
            echo -e "  ${green}✔${plain} Drop-in de laboratorio eliminado y sysctl recargado."
        fi
    fi
}

show_sysctl_comparison() {
    ui_title "COMPARATIVA KERNEL TCP (A/B BENCHMARK)"
    printf "  ${cyan}%-36s %-20s${plain}\n" "PARÁMETRO" "VALOR ACTUAL"
    ui_subline
    local k val
    for k in "${SYSCTL_KEYS[@]}"; do
        val=$(sysctl -n "$k" 2>/dev/null | tr '\t' ' ' | tr -s ' ' || echo "N/A")
        printf "  %-36s ${white}%s${plain}\n" "$k" "$val"
    done
    ui_subline
    if [ -f "$SYSCTL_BASELINE_BAK" ]; then
        echo -e "  ${gray}Backup baseline:${plain} ${green}${SYSCTL_BASELINE_BAK}${plain}"
    else
        echo -e "  ${gray}Backup baseline:${plain} ${yellow}Aún no creado (se creará al activar BBR)${plain}"
    fi
    ui_line
}

menu_network_tuning() {
    while true; do
        draw_header
        local cc qdisc lowat mode_badge
        cc=$(sysctl -n net.ipv4.tcp_congestion_control 2>/dev/null || echo "N/A")
        qdisc=$(sysctl -n net.core.default_qdisc 2>/dev/null || echo "N/A")
        lowat=$(sysctl -n net.ipv4.tcp_notsent_lowat 2>/dev/null || echo "N/A")
        if is_lab_bbr_enabled; then
            mode_badge="${green}[BBR+FQ+LOWAT]${plain}"
        else
            mode_badge="${yellow}[BASELINE]${plain}"
        fi

        echo -e "  ${yellow}OPTIMIZACIÓN BBR / SYSCTL (A/B BENCHMARK)${plain}"
        ui_subline
        echo -e "  ${white}Perfil Lab    :${plain} ${mode_badge}"
        echo -e "  ${white}Congestión    :${plain} ${cyan}${cc}${plain}   ${gray}│${plain}   ${white}Qdisc:${plain} ${cyan}${qdisc}${plain}"
        echo -e "  ${white}notsent_lowat :${plain} ${cyan}${lowat}${plain}"
        ui_subline
        echo -e "  ${green}[1]${plain} Activar perfil BBR + fq + tcp_notsent_lowat=16384"
        echo -e "  ${yellow}[2]${plain} Restaurar Baseline original (reversibilidad A/B)"
        echo -e "  ${cyan}[3]${plain} Ver todos los parámetros actuales y backup"
        echo -e "  ${white}[0]${plain} Volver"
        ui_line
        read -r -p "$(echo -e "${white}Selecciona una opción: ${plain}")" opt_bbr
        case "$opt_bbr" in
            1) enable_lab_bbr; pause ;;
            2) restore_sysctl_baseline; pause ;;
            3) show_sysctl_comparison; pause ;;
            0|00) break ;;
            *) echo -e "  ${red}Opción inválida.${plain}"; sleep 1 ;;
        esac
    done
}

if [[ "${BASH_SOURCE[0]}" == "${0}" ]]; then
    case "${1:-}" in
        --enable)
            enable_lab_bbr
            ;;
        --restore)
            restore_sysctl_baseline
            ;;
        --status)
            if is_lab_bbr_enabled; then echo "BBR_LAB"; else echo "BASELINE"; fi
            ;;
        *)
            menu_network_tuning
            ;;
    esac
fi
