#!/bin/bash
# =========================================================================
# JOIF Lab VPS v1.0 — Actualizador Rápido (Git Pull Oficial)
# =========================================================================

set -u

JOIF_LAB_DIR="${JOIF_LAB_DIR:-/root/joif-lab-vps}"
SINGBOX_BIN="${SINGBOX_BIN:-/usr/local/bin/sing-box}"
SINGBOX_CONFIG="${SINGBOX_CONFIG:-/etc/joif-singbox/config.json}"

[ -t 1 ] && clear 2>/dev/null || true
echo -e "\033[1;36m━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━\033[0m"
echo -e "  \033[1;32mJOIF LAB VPS v1.0\033[0m \033[0;90m│\033[0m \033[1;33mActualizando desde GitHub...\033[0m"
echo -e "\033[1;36m━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━\033[0m"

if [ "$(id -u)" -ne 0 ]; then
    echo -e " \033[1;31m✖ Este actualizador debe ejecutarse como root.\033[0m" >&2
    exit 1
fi

if [ ! -d "${JOIF_LAB_DIR}/.git" ]; then
    echo -e " \033[1;31m✖ No se encontró repositorio git en ${JOIF_LAB_DIR}.\033[0m" >&2
    exit 1
fi

cd "$JOIF_LAB_DIR" || exit 1
if ! git fetch origin main >/dev/null 2>&1 || ! git reset --hard origin/main >/dev/null 2>&1; then
    echo -e " \033[1;31m✖ Error al actualizar el repositorio desde origin/main.\033[0m" >&2
    exit 1
fi

chmod +x "${JOIF_LAB_DIR}/setup" "${JOIF_LAB_DIR}/menu.sh" "${JOIF_LAB_DIR}/update.sh" 2>/dev/null || true
find "${JOIF_LAB_DIR}/core" "${JOIF_LAB_DIR}/modules" -type f \( -name '*.sh' -o -name '*.py' \) -exec chmod +x {} + 2>/dev/null || true

ln -sf "${JOIF_LAB_DIR}/menu.sh" /usr/bin/joif-lab
ln -sf "${JOIF_LAB_DIR}/menu.sh" /usr/local/bin/joif-lab
ln -sf "${JOIF_LAB_DIR}/update.sh" /usr/bin/joif-lab-update
ln -sf "${JOIF_LAB_DIR}/update.sh" /usr/local/bin/joif-lab-update
ln -sf "${JOIF_LAB_DIR}/modules/system/network_tuning.sh" /usr/bin/joif-lab-bbr
hash -r 2>/dev/null || true

if [ -x "$SINGBOX_BIN" ] && [ -f "$SINGBOX_CONFIG" ]; then
    if "$SINGBOX_BIN" check -c "$SINGBOX_CONFIG" >/dev/null 2>&1; then
        if command -v systemctl >/dev/null 2>&1 && systemctl is-active --quiet joif-singbox 2>/dev/null; then
            systemctl restart joif-singbox 2>/dev/null || true
        fi
    else
        echo -e " \033[1;33m⚠ La configuración actual de sing-box requiere revisión (sing-box check falló).\033[0m"
    fi
fi

echo -e "\033[1;36m━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━\033[0m"
echo -e " \033[1;32m✔ JOIF Lab VPS actualizado correctamente.\033[0m"
echo -e "\033[1;36m━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━\033[0m"
