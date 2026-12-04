#!/bin/bash
# =========================================================================
# JOIF Lab VPS v1.0 — Desinstalador Limpio (No toca joif / joif-proxy / sshd)
# =========================================================================

set -u

SCRIPT_PATH="$(readlink -f "${BASH_SOURCE[0]}" 2>/dev/null || echo "${BASH_SOURCE[0]}")"
SCRIPT_DIR="$(cd "$(dirname "$SCRIPT_PATH")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/../.." && pwd)"
# shellcheck source=../../core/utils.sh
source "${REPO_ROOT}/core/utils.sh"

AUTO_YES=0
[ "${1:-}" = "--yes" ] || [ "${1:-}" = "-y" ] && AUTO_YES=1

require_root || exit 1

if [ "$AUTO_YES" != "1" ]; then
    ui_title "DESINSTALADOR LIMPIO DE JOIF LAB VPS"
    echo -e "  ${white}Se eliminarán únicamente los componentes de JOIF-lab:${plain}"
    echo -e "   • Servicios: joif-singbox, joif-lab-bench"
    echo -e "   • Config y estado: ${SINGBOX_ETC_DIR}, ${SINGBOX_STATE_DIR}, ${SINGBOX_LOG_DIR}"
    echo -e "   • Drop-in BBR lab (restaurando baseline si existía)"
    echo -e "   • Comandos: joif-lab, joif-lab-update, joif-lab-bbr"
    echo ""
    echo -e "  ${green}✔ Servicios previos (joif, joif-proxy, sshd, joif-script) quedan INTACTOS.${plain}"
    ui_line
    read -r -p "$(echo -e "${yellow}¿Confirmas desinstalar JOIF Lab VPS? [s/N]: ${plain}")" confirm_un
    [[ ! "$confirm_un" =~ ^[SsYy]$ ]] && { echo -e "  ${green}Cancelado.${plain}"; exit 0; }
fi

echo -e "\n${blue}[1/4] Deteniendo y eliminando únicamente servicios JOIF-lab...${plain}"
for svc in joif-singbox joif-lab-bench; do
    if command -v systemctl >/dev/null 2>&1; then
        systemctl stop "$svc" 2>/dev/null || true
        systemctl disable "$svc" 2>/dev/null || true
    fi
    rm -f "/etc/systemd/system/${svc}.service"
done
if command -v systemctl >/dev/null 2>&1; then
    systemctl daemon-reload >/dev/null 2>&1 || true
fi

echo -e "${blue}[2/4] Restaurando sysctl baseline (sin tocar 99-vpn-tuning.conf de joif-script)...${plain}"
if [ -f "${REPO_ROOT}/modules/system/network_tuning.sh" ]; then
    bash "${REPO_ROOT}/modules/system/network_tuning.sh" --restore >/dev/null 2>&1 || true
else
    rm -f /etc/sysctl.d/99-joif-lab-bbr.conf
fi

echo -e "${blue}[3/4] Eliminando binario sing-box de lab, usuario y symlinks propios...${plain}"
if [ -f "${SINGBOX_ETC_DIR}/.installed-by-joif-lab" ]; then
    rm -f "$SINGBOX_BIN"
fi

rm -f /usr/bin/joif-lab /usr/local/bin/joif-lab \
      /usr/bin/joif-lab-update /usr/local/bin/joif-lab-update \
      /usr/bin/joif-lab-bbr /usr/local/bin/joif-lab-bbr

# Eliminar únicamente nuestra entrada si existiera en .bashrc (nunca /usr/bin/menu)
if [ -f /root/.bashrc ]; then
    sed -i '\|/usr/bin/joif-lab|d' /root/.bashrc 2>/dev/null || true
fi

if id -u "$SINGBOX_USER" >/dev/null 2>&1; then
    pkill -KILL -u "$SINGBOX_USER" 2>/dev/null || true
    userdel "$SINGBOX_USER" 2>/dev/null || true
fi

echo -e "${blue}[4/4] Limpiando directorios propios de JOIF-lab...${plain}"
rm -rf "$SINGBOX_ETC_DIR" "$SINGBOX_STATE_DIR" "$SINGBOX_LOG_DIR" "$JOIF_LAB_IP_CACHE"
if [ -d "$JOIF_LAB_DIR" ] && [ "$JOIF_LAB_DIR" != "/" ] && [ "$JOIF_LAB_DIR" != "/root" ]; then
    rm -rf "$JOIF_LAB_DIR"
fi

echo -e "\n${green}✅ JOIF Lab VPS desinstalado limpiamente. joif, joif-proxy y sshd siguen intactos.${plain}\n"
exit 0
