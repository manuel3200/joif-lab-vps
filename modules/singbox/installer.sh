#!/bin/bash
# =========================================================================
# JOIF Lab VPS v1.0 — Instalador Seguro de sing-box v1.14.7 (SHA-256 + Non-Root)
# =========================================================================

set -u

SCRIPT_PATH="$(readlink -f "${BASH_SOURCE[0]}" 2>/dev/null || echo "${BASH_SOURCE[0]}")"
SCRIPT_DIR="$(cd "$(dirname "$SCRIPT_PATH")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/../.." && pwd)"
# shellcheck source=../../core/utils.sh
source "${REPO_ROOT}/core/utils.sh"

# Checksums SHA-256 oficiales verificados desde SagerNet/sing-box v1.14.7
SINGBOX_SHA256_AMD64="f75e976ec0159c7d4734708d66247303a3f5c923614aa37c5764bfd82e57b97a"
SINGBOX_SHA256_ARM64="281d1ac13395622b14c79db146403fdae6d16b1eb7ac421dfbc29e55a6e0d54a"

detect_singbox_arch() {
    local machine
    machine=$(uname -m)
    case "$machine" in
        x86_64|amd64)
            echo "amd64"
            ;;
        aarch64|arm64)
            echo "arm64"
            ;;
        *)
            echo -e "${red}✖ Arquitectura no soportada para sing-box v${SINGBOX_VERSION}: ${machine}${plain}" >&2
            return 1
            ;;
    esac
}

get_expected_sha256() {
    local arch="$1"
    case "$arch" in
        amd64) echo "$SINGBOX_SHA256_AMD64" ;;
        arm64) echo "$SINGBOX_SHA256_ARM64" ;;
        *) return 1 ;;
    esac
}

compute_sha256() {
    local file_path="$1"
    if command -v sha256sum >/dev/null 2>&1; then
        sha256sum "$file_path" | awk '{print tolower($1)}'
    elif command -v openssl >/dev/null 2>&1; then
        openssl dgst -sha256 "$file_path" | awk '{print tolower($NF)}'
    else
        return 1
    fi
}

ensure_singbox_user_and_dirs() {
    local nologin_bin="/usr/sbin/nologin"
    if [ ! -x "$nologin_bin" ]; then
        nologin_bin=$(command -v nologin 2>/dev/null || echo "/bin/false")
    fi
    [ ! -x "$nologin_bin" ] && nologin_bin="/bin/false"

    if ! id -u "$SINGBOX_USER" >/dev/null 2>&1; then
        useradd --system --no-create-home --home-dir /nonexistent --shell "$nologin_bin" "$SINGBOX_USER" 2>/dev/null \
            || adduser --system --no-create-home --disabled-login --shell "$nologin_bin" "$SINGBOX_USER" 2>/dev/null \
            || return 1
        echo -e "  ${green}✔${plain} Usuario de sistema sin privilegios creado: ${white}${SINGBOX_USER}${plain}"
    else
        echo -e "  ${green}✔${plain} Usuario de sistema verificado: ${white}${SINGBOX_USER}${plain}"
    fi

    mkdir -p "$SINGBOX_ETC_DIR" "$SINGBOX_CERTS_DIR" "$SINGBOX_BACKUP_DIR" "$SINGBOX_EXPORT_DIR" "$SINGBOX_STATE_DIR" "$SINGBOX_LOG_DIR"
    chown root:"$SINGBOX_USER" "$SINGBOX_ETC_DIR" "$SINGBOX_CERTS_DIR"
    chmod 0750 "$SINGBOX_ETC_DIR" "$SINGBOX_CERTS_DIR"
    chown root:root "$SINGBOX_BACKUP_DIR" "$SINGBOX_EXPORT_DIR"
    chmod 0700 "$SINGBOX_BACKUP_DIR" "$SINGBOX_EXPORT_DIR"
    chown "$SINGBOX_USER":"$SINGBOX_USER" "$SINGBOX_STATE_DIR" "$SINGBOX_LOG_DIR"
    chmod 0750 "$SINGBOX_STATE_DIR" "$SINGBOX_LOG_DIR"
}

install_singbox_binary() {
    local force="${1:-0}"
    if [ "$force" != "1" ] && [ -x "$SINGBOX_BIN" ]; then
        if "$SINGBOX_BIN" version 2>/dev/null | grep -q "sing-box version ${SINGBOX_VERSION}"; then
            echo -e "  ${green}✔${plain} sing-box v${SINGBOX_VERSION} ya está instalado en ${SINGBOX_BIN}."
            return 0
        fi
    fi

    local arch expected_sha actual_sha url tmp_dir tarball
    arch=$(detect_singbox_arch) || return 1
    expected_sha=$(get_expected_sha256 "$arch") || return 1
    url="https://github.com/SagerNet/sing-box/releases/download/v${SINGBOX_VERSION}/sing-box-${SINGBOX_VERSION}-linux-${arch}.tar.gz"

    tmp_dir=$(mktemp -d /tmp/joif-singbox-XXXXXX) || return 1
    trap 'rm -rf "$tmp_dir"' RETURN

    tarball="${tmp_dir}/sing-box.tar.gz"
    echo -e "  ${yellow}[*] Descargando sing-box v${SINGBOX_VERSION} (linux-${arch})...${plain}"
    if ! curl -fsSL --retry 3 --connect-timeout 15 --max-time 120 "$url" -o "$tarball"; then
        echo -e "  ${red}✖ Error descargando ${url}${plain}" >&2
        return 1
    fi

    actual_sha=$(compute_sha256 "$tarball") || {
        echo -e "  ${red}✖ No se encontró sha256sum ni openssl para verificar integridad.${plain}" >&2
        return 1
    }

    if [ "$actual_sha" != "$expected_sha" ]; then
        echo -e "  ${red}✖ ERROR CRÍTICO DE INTEGRIDAD (SHA-256 mismatch)!${plain}" >&2
        echo -e "    Esperado: ${expected_sha}" >&2
        echo -e "    Obtenido: ${actual_sha}" >&2
        return 1
    fi
    echo -e "  ${green}✔${plain} SHA-256 verificado: ${gray}${actual_sha}${plain}"

    tar -xzf "$tarball" -C "$tmp_dir" || return 1
    local extracted_bin="${tmp_dir}/sing-box-${SINGBOX_VERSION}-linux-${arch}/sing-box"
    local extracted_lic="${tmp_dir}/sing-box-${SINGBOX_VERSION}-linux-${arch}/LICENSE"
    if [ ! -f "$extracted_bin" ]; then
        extracted_bin=$(find "$tmp_dir" -maxdepth 3 -type f -name 'sing-box' | head -n1 || true)
    fi
    if [ ! -f "$extracted_bin" ]; then
        echo -e "  ${red}✖ Binario sing-box no encontrado dentro del archivo tar.gz.${plain}" >&2
        return 1
    fi

    install -m 0755 -o root -g root "$extracted_bin" "$SINGBOX_BIN" || return 1
    if [ -f "$extracted_lic" ]; then
        install -m 0644 -o root -g root "$extracted_lic" "${SINGBOX_ETC_DIR}/LICENSE.sing-box"
    fi
    printf 'version=%s\narch=%s\nsha256=%s\n' "$SINGBOX_VERSION" "$arch" "$actual_sha" > "${SINGBOX_ETC_DIR}/.installed-by-joif-lab"
    chmod 0644 "${SINGBOX_ETC_DIR}/.installed-by-joif-lab"

    if "$SINGBOX_BIN" version 2>/dev/null | grep -q "sing-box version ${SINGBOX_VERSION}"; then
        echo -e "  ${green}✔${plain} sing-box v${SINGBOX_VERSION} instalado correctamente."
        return 0
    fi
    echo -e "  ${red}✖ Error al ejecutar ${SINGBOX_BIN} version tras la instalación.${plain}" >&2
    return 1
}

write_singbox_systemd_unit() {
    local unit_path="/etc/systemd/system/joif-singbox.service"
    cat << EOF > "$unit_path"
[Unit]
Description=JOIF Lab sing-box Service (v${SINGBOX_VERSION})
Documentation=https://sing-box.sagernet.org/
After=network-online.target
Wants=network-online.target

[Service]
Type=simple
User=${SINGBOX_USER}
Group=${SINGBOX_USER}
AmbientCapabilities=CAP_NET_BIND_SERVICE
CapabilityBoundingSet=CAP_NET_BIND_SERVICE
NoNewPrivileges=true
PrivateTmp=true
ProtectSystem=strict
ProtectHome=true
ProtectKernelTunables=true
ProtectKernelModules=true
ProtectControlGroups=true
RestrictSUIDSGID=true
LockPersonality=true
ReadOnlyPaths=${SINGBOX_ETC_DIR}
ReadWritePaths=${SINGBOX_STATE_DIR} ${SINGBOX_LOG_DIR}
LimitNOFILE=1048576
ExecStartPre=${SINGBOX_BIN} check -c ${SINGBOX_CONFIG}
ExecStart=${SINGBOX_BIN} run -c ${SINGBOX_CONFIG}
Restart=on-failure
RestartSec=3

[Install]
WantedBy=multi-user.target
EOF
    chmod 0644 "$unit_path"
    if command -v systemctl >/dev/null 2>&1; then
        systemctl daemon-reload
        systemctl enable joif-singbox >/dev/null 2>&1 || true
    fi
    echo -e "  ${green}✔${plain} Unidad systemd endurecida creada: ${white}${unit_path}${plain}"
}

install_singbox_all() {
    local force="${1:-0}"
    require_root || return 1
    ensure_singbox_user_and_dirs || return 1
    install_singbox_binary "$force" || return 1
    write_singbox_systemd_unit || return 1
}

if [[ "${BASH_SOURCE[0]}" == "${0}" ]]; then
    case "${1:-}" in
        --force)
            install_singbox_all 1
            ;;
        --unit-only)
            require_root && ensure_singbox_user_and_dirs && write_singbox_systemd_unit
            ;;
        *)
            install_singbox_all 0
            ;;
    esac
fi
