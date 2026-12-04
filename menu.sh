#!/bin/bash
# =========================================================================
# JOIF Lab VPS v1.0 — Menú Principal Modular (JOIF TUI v2)
# =========================================================================

set -u

SCRIPT_PATH="$(readlink -f "${BASH_SOURCE[0]}" 2>/dev/null || echo "${BASH_SOURCE[0]}")"
SCRIPT_DIR="$(cd "$(dirname "$SCRIPT_PATH")" && pwd)"
[ ! -d "${SCRIPT_DIR}/modules" ] && [ -d "/root/joif-lab-vps/modules" ] && SCRIPT_DIR="/root/joif-lab-vps"
# shellcheck source=core/utils.sh
source "${SCRIPT_DIR}/core/utils.sh"

run_module() {
    local target="${SCRIPT_DIR}/$1"
    shift || true
    if [ -f "$target" ]; then
        bash "$target" "$@"
    else
        echo -e "\n  ${red}✖ Módulo no encontrado: ${target}${plain}"
        pause
    fi
}

# Flags CLI autónomos
case "${1:-}" in
    --uninstall)
        run_module "modules/system/uninstall.sh" "${2:-}"
        exit $?
        ;;
    --mode)
        run_module "modules/singbox/config_manager.sh" "--mode" "${2:-}" "${3:-0}"
        exit $?
        ;;
    --monitor)
        run_module "modules/network/live_monitor.sh" "${2:-}"
        exit $?
        ;;
    --bbr)
        run_module "modules/system/network_tuning.sh" "${2:-}"
        exit $?
        ;;
    --export)
        run_module "modules/singbox/config_manager.sh" "--export-all"
        exit $?
        ;;
esac

menu_gestion() {
    while true; do
        ui_title "GESTIÓN Y MANTENIMIENTO — JOIF LAB VPS"
        echo -e "  ${green}[1]${plain} Actualizar repositorio (Git Pull oficial)"
        echo -e "  ${green}[2]${plain} Reinstalar / Verificar binario sing-box v${SINGBOX_VERSION}"
        echo -e "  ${red}[3]${plain} Desinstalar JOIF Lab VPS (deja joif / proxy.js / sshd intactos)"
        echo -e "  ${white}[0]${plain} Volver"
        ui_line
        read -r -p "$(echo -e "${white}Selecciona una opción: ${plain}")" opt_g
        case "$opt_g" in
            1) run_module "update.sh"; pause ;;
            2) run_module "modules/singbox/installer.sh" --force; pause ;;
            3) run_module "modules/system/uninstall.sh"; exit 0 ;;
            0|00) break ;;
            *) echo -e "  ${red}Opción inválida.${plain}"; sleep 1 ;;
        esac
    done
}

while true; do
    draw_header
    bbr_badge="${yellow}[BASELINE]${plain}"
    [ -f /etc/sysctl.d/99-joif-lab-bbr.conf ] && bbr_badge="${green}[BBR+FQ]${plain}"

    bench_badge="${red}[OFF]${plain}"
    systemctl is-active --quiet joif-lab-bench 2>/dev/null && bench_badge="${green}[ON]${plain}"

    echo -e "  ${yellow}MENÚ PRINCIPAL — JOIF LAB VPS${plain}"
    ui_subline
    echo -e "  ${green}[1]${plain} Configurar sing-box (Modo Directo / Convivencia proxy.js)"
    echo -e "  ${green}[2]${plain} Exportar JSON de Cliente (JOIF-lab Android)"
    echo -e "  ${green}[3]${plain} Monitor en Vivo (ss -tin, RSS/CPU, Clash API 127.0.0.1)"
    echo -e "  ${green}[4]${plain} Optimización BBR/sysctl (A/B Benchmark)  ${bbr_badge}"
    echo -e "  ${green}[5]${plain} Target de Benchmark Controlado (HTTP+UDP)  ${bench_badge}"
    echo -e "  ${green}[6]${plain} Gestión del Laboratorio (Actualizar / Desinstalar)"
    echo -e "  ${red}[0]${plain} Salir a consola"
    ui_line
    read -r -p "$(echo -e "${white}Selecciona una opción: ${plain}")" opt_main

    case "$opt_main" in
        1|01) run_module "modules/singbox/config_manager.sh" ;;
        2|02) run_module "modules/singbox/config_manager.sh" --export-menu ;;
        3|03) run_module "modules/network/live_monitor.sh" ;;
        4|04) run_module "modules/system/network_tuning.sh" ;;
        5|05) run_module "modules/network/benchmark_target.sh" ;;
        6|06) menu_gestion ;;
        0|00) [ -t 1 ] && clear 2>/dev/null || true; exit 0 ;;
        *) echo -e "  ${red}Opción inválida.${plain}"; sleep 1 ;;
    esac
done
