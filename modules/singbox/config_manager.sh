#!/bin/bash
# =========================================================================
# JOIF Lab VPS v1.0 — Gestor de Configuración sing-box v1.14.7 + Exportador
# Soporta Modo Directo (:80/:443/:8443) y Convivencia (proxy.js :10001)
# =========================================================================

set -u

SCRIPT_PATH="$(readlink -f "${BASH_SOURCE[0]}" 2>/dev/null || echo "${BASH_SOURCE[0]}")"
SCRIPT_DIR="$(cd "$(dirname "$SCRIPT_PATH")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/../.." && pwd)"
# shellcheck source=../../core/utils.sh
source "${REPO_ROOT}/core/utils.sh"

CERT_CRT="${SINGBOX_CERTS_DIR}/server.crt"
CERT_KEY="${SINGBOX_CERTS_DIR}/server.key"

detect_default_mode() {
    if [ "${1:-}" = "direct" ] || [ "${1:-}" = "coexist" ]; then
        echo "$1"
        return 0
    fi
    if command -v systemctl >/dev/null 2>&1 && systemctl is-active --quiet joif-proxy 2>/dev/null; then
        echo "coexist"
        return 0
    fi
    if [ -f "${JOIF_CORE_DIR}/proxy.js" ]; then
        echo "coexist"
        return 0
    fi
    echo "direct"
}

ensure_secrets_and_defaults() {
    local forced_mode="${1:-}"
    umask 077
    mkdir -p "$SINGBOX_ETC_DIR" "$SINGBOX_CERTS_DIR" "$SINGBOX_BACKUP_DIR" "$SINGBOX_EXPORT_DIR"

    local mode_cur
    mode_cur=$(get_lab_env_val "LAB_MODE" "")
    if [ -n "$forced_mode" ]; then
        set_lab_env_val "LAB_MODE" "$forced_mode"
    elif [ -z "$mode_cur" ]; then
        set_lab_env_val "LAB_MODE" "$(detect_default_mode)"
    fi

    [ -z "$(get_lab_env_val "LAB_PRIMARY_PROTO" "")" ] && set_lab_env_val "LAB_PRIMARY_PROTO" "vmess"
    [ -z "$(get_lab_env_val "LAB_TRANSPORT" "")" ] && set_lab_env_val "LAB_TRANSPORT" "httpupgrade"
    [ -z "$(get_lab_env_val "LAB_PATH" "")" ] && set_lab_env_val "LAB_PATH" "/usa"
    [ -z "$(get_lab_env_val "LAB_HTTP_PORT" "")" ] && set_lab_env_val "LAB_HTTP_PORT" "80"
    [ -z "$(get_lab_env_val "LAB_COEXIST_PORT" "")" ] && set_lab_env_val "LAB_COEXIST_PORT" "10001"
    [ -z "$(get_lab_env_val "LAB_MULTIPLEX" "")" ] && set_lab_env_val "LAB_MULTIPLEX" "1"
    [ -z "$(get_lab_env_val "LAB_LISTEN_ADDR" "")" ] && set_lab_env_val "LAB_LISTEN_ADDR" "0.0.0.0"

    if [ -z "$(get_lab_env_val "LAB_TLS_ENABLED" "")" ]; then
        local m_now
        m_now=$(get_lab_env_val "LAB_MODE" "direct")
        if [ "$m_now" = "direct" ] && ! is_port_in_use_by_other 443 tcp; then
            set_lab_env_val "LAB_TLS_ENABLED" "1"
        else
            set_lab_env_val "LAB_TLS_ENABLED" "0"
        fi
    fi

    [ -z "$(get_lab_env_val "LAB_TLS_PROTO" "")" ] && set_lab_env_val "LAB_TLS_PROTO" "trojan"
    [ -z "$(get_lab_env_val "LAB_TLS_PORT" "")" ] && set_lab_env_val "LAB_TLS_PORT" "443"
    [ -z "$(get_lab_env_val "LAB_HY2_ENABLED" "")" ] && set_lab_env_val "LAB_HY2_ENABLED" "0"
    [ -z "$(get_lab_env_val "LAB_HY2_PORT" "")" ] && set_lab_env_val "LAB_HY2_PORT" "8443"
    [ -z "$(get_lab_env_val "LAB_SS_ENABLED" "")" ] && set_lab_env_val "LAB_SS_ENABLED" "0"
    [ -z "$(get_lab_env_val "LAB_SS_PORT" "")" ] && set_lab_env_val "LAB_SS_PORT" "8388"
    [ -z "$(get_lab_env_val "LAB_CLASH_PORT" "")" ] && set_lab_env_val "LAB_CLASH_PORT" "9090"

    if [ -z "$(get_lab_env_val "LAB_TLS_SNI" "")" ]; then
        local sni=""
        if [ -f /root/.JOIF_domain ]; then
            sni=$(tr -d '\r\n ' < /root/.JOIF_domain 2>/dev/null || true)
        fi
        if [ -z "$sni" ]; then
            sni=$(get_cached_public_ip)
        fi
        set_lab_env_val "LAB_TLS_SNI" "${sni:-lab.joif.local}"
    fi

    [ -z "$(get_lab_env_val "LAB_UUID" "")" ] && set_lab_env_val "LAB_UUID" "$(gen_uuid_v4)"
    [ -z "$(get_lab_env_val "LAB_TROJAN_PASS" "")" ] && set_lab_env_val "LAB_TROJAN_PASS" "$(gen_secret_hex 24)"
    [ -z "$(get_lab_env_val "LAB_HY2_PASS" "")" ] && set_lab_env_val "LAB_HY2_PASS" "$(gen_secret_hex 24)"
    [ -z "$(get_lab_env_val "LAB_SS_KEY" "")" ] && set_lab_env_val "LAB_SS_KEY" "$(gen_base64_256)"
    [ -z "$(get_lab_env_val "LAB_CLASH_SECRET" "")" ] && set_lab_env_val "LAB_CLASH_SECRET" "$(gen_secret_hex 24)"
}

ensure_tls_certificates() {
    local sni ip
    sni=$(get_lab_env_val "LAB_TLS_SNI" "lab.joif.local")
    ip=$(get_cached_public_ip)

    mkdir -p "$SINGBOX_CERTS_DIR"
    if [ ! -s "$CERT_CRT" ] || [ ! -s "$CERT_KEY" ]; then
        echo -e "  ${yellow}[*] Generando certificado TLS ECDSA P-256 autofirmado...${plain}"
        umask 077
        if ! openssl ecparam -name prime256v1 -genkey -noout -out "$CERT_KEY" >/dev/null 2>&1; then
            openssl genrsa -out "$CERT_KEY" 2048 >/dev/null 2>&1 || return 1
        fi
        local san_ext="DNS:${sni}"
        if [[ "$ip" =~ ^([0-9]{1,3}\.){3}[0-9]{1,3}$ ]]; then
            san_ext="DNS:${sni},IP:${ip}"
        fi
        if ! openssl req -new -x509 -key "$CERT_KEY" -out "$CERT_CRT" -days 3650 \
            -subj "/CN=${sni}/O=JOIF-Lab/C=AR" \
            -addext "subjectAltName=${san_ext}" >/dev/null 2>&1; then
            openssl req -new -x509 -key "$CERT_KEY" -out "$CERT_CRT" -days 3650 \
                -subj "/CN=${sni}/O=JOIF-Lab/C=AR" >/dev/null 2>&1 || return 1
        fi
    fi

    if id -u "$SINGBOX_USER" >/dev/null 2>&1; then
        chown root:"$SINGBOX_USER" "$SINGBOX_CERTS_DIR" "$CERT_KEY" "$CERT_CRT" 2>/dev/null || true
    fi
    chmod 0750 "$SINGBOX_CERTS_DIR" 2>/dev/null || true
    chmod 0640 "$CERT_KEY" 2>/dev/null || true
    chmod 0644 "$CERT_CRT" 2>/dev/null || true
}

rotate_all_secrets() {
    set_lab_env_val "LAB_UUID" "$(gen_uuid_v4)"
    set_lab_env_val "LAB_TROJAN_PASS" "$(gen_secret_hex 24)"
    set_lab_env_val "LAB_HY2_PASS" "$(gen_secret_hex 24)"
    set_lab_env_val "LAB_SS_KEY" "$(gen_base64_256)"
    set_lab_env_val "LAB_CLASH_SECRET" "$(gen_secret_hex 24)"
}

validate_lab_settings() {
    local mode proto transport ws_path http_port coexist_port tls_port hy2_port ss_port clash_port uuid sni tls_proto
    mode=$(get_lab_env_val "LAB_MODE" "direct")
    proto=$(get_lab_env_val "LAB_PRIMARY_PROTO" "vmess")
    transport=$(get_lab_env_val "LAB_TRANSPORT" "httpupgrade")
    ws_path=$(get_lab_env_val "LAB_PATH" "/usa")
    http_port=$(get_lab_env_val "LAB_HTTP_PORT" "80")
    coexist_port=$(get_lab_env_val "LAB_COEXIST_PORT" "10001")
    tls_port=$(get_lab_env_val "LAB_TLS_PORT" "443")
    hy2_port=$(get_lab_env_val "LAB_HY2_PORT" "8443")
    ss_port=$(get_lab_env_val "LAB_SS_PORT" "8388")
    clash_port=$(get_lab_env_val "LAB_CLASH_PORT" "9090")
    uuid=$(get_lab_env_val "LAB_UUID" "")
    sni=$(get_lab_env_val "LAB_TLS_SNI" "lab.joif.local")
    tls_proto=$(get_lab_env_val "LAB_TLS_PROTO" "trojan")

    [[ "$mode" == "direct" || "$mode" == "coexist" ]] || { echo "Modo inválido: $mode" >&2; return 1; }
    [[ "$proto" == "vmess" || "$proto" == "vless" ]] || { echo "Protocolo primario inválido: $proto" >&2; return 1; }
    [[ "$transport" == "httpupgrade" || "$transport" == "ws" ]] || { echo "Transporte inválido: $transport" >&2; return 1; }
    [[ "$tls_proto" == "trojan" || "$tls_proto" == "vless" ]] || { echo "Protocolo TLS inválido: $tls_proto" >&2; return 1; }
    is_valid_ws_path "$ws_path" || { echo "Ruta WebSocket/HTTPUpgrade inválida: $ws_path" >&2; return 1; }
    is_valid_port "$http_port" || { echo "Puerto HTTP inválido: $http_port" >&2; return 1; }
    is_valid_port "$coexist_port" || { echo "Puerto coexistencia inválido: $coexist_port" >&2; return 1; }
    is_valid_port "$tls_port" || { echo "Puerto TLS inválido: $tls_port" >&2; return 1; }
    is_valid_port "$hy2_port" || { echo "Puerto Hysteria2 inválido: $hy2_port" >&2; return 1; }
    is_valid_port "$ss_port" || { echo "Puerto Shadowsocks inválido: $ss_port" >&2; return 1; }
    is_valid_port "$clash_port" || { echo "Puerto Clash API inválido: $clash_port" >&2; return 1; }
    is_valid_uuid "$uuid" || { echo "UUID inválido" >&2; return 1; }
    is_valid_host_or_ip "$sni" || { echo "SNI/Host inválido: $sni" >&2; return 1; }
    return 0
}

build_transport_block() {
    local transport="$1"
    local ws_path="$2"
    local esc_path
    esc_path=$(json_escape "$ws_path")
    if [ "$transport" = "ws" ]; then
        cat << EOF
      "transport": {
        "type": "ws",
        "path": "${esc_path}",
        "max_early_data": 2048,
        "early_data_header_name": "Sec-WebSocket-Protocol"
      }
EOF
    else
        cat << EOF
      "transport": {
        "type": "httpupgrade",
        "path": "${esc_path}"
      }
EOF
    fi
}

render_server_config_json() {
    local out_file="$1"
    validate_lab_settings || return 1

    local mode proto transport ws_path http_port coexist_port multiplex_flag listen_addr
    local tls_enabled tls_proto tls_port hy2_enabled hy2_port ss_enabled ss_port clash_port
    local uuid trojan_pass hy2_pass ss_key clash_secret cert_path key_path

    mode=$(get_lab_env_val "LAB_MODE" "direct")
    proto=$(get_lab_env_val "LAB_PRIMARY_PROTO" "vmess")
    transport=$(get_lab_env_val "LAB_TRANSPORT" "httpupgrade")
    ws_path=$(get_lab_env_val "LAB_PATH" "/usa")
    http_port=$(get_lab_env_val "LAB_HTTP_PORT" "80")
    coexist_port=$(get_lab_env_val "LAB_COEXIST_PORT" "10001")
    multiplex_flag=$(get_lab_env_val "LAB_MULTIPLEX" "1")
    listen_addr=$(get_lab_env_val "LAB_LISTEN_ADDR" "0.0.0.0")

    tls_enabled=$(get_lab_env_val "LAB_TLS_ENABLED" "0")
    tls_proto=$(get_lab_env_val "LAB_TLS_PROTO" "trojan")
    tls_port=$(get_lab_env_val "LAB_TLS_PORT" "443")
    hy2_enabled=$(get_lab_env_val "LAB_HY2_ENABLED" "0")
    hy2_port=$(get_lab_env_val "LAB_HY2_PORT" "8443")
    ss_enabled=$(get_lab_env_val "LAB_SS_ENABLED" "0")
    ss_port=$(get_lab_env_val "LAB_SS_PORT" "8388")
    clash_port=$(get_lab_env_val "LAB_CLASH_PORT" "9090")

    uuid=$(get_lab_env_val "LAB_UUID" "")
    trojan_pass=$(get_lab_env_val "LAB_TROJAN_PASS" "")
    hy2_pass=$(get_lab_env_val "LAB_HY2_PASS" "")
    ss_key=$(get_lab_env_val "LAB_SS_KEY" "")
    clash_secret=$(get_lab_env_val "LAB_CLASH_SECRET" "")

    cert_path=$(get_lab_env_val "LAB_CUSTOM_CERT" "$CERT_CRT")
    key_path=$(get_lab_env_val "LAB_CUSTOM_KEY" "$CERT_KEY")

    local mux_bool="true"
    [ "$multiplex_flag" = "0" ] && mux_bool="false"

    local primary_listen="$listen_addr"
    local primary_port="$http_port"
    if [ "$mode" = "coexist" ]; then
        primary_listen="127.0.0.1"
        primary_port="$coexist_port"
    fi

    local esc_uuid esc_trojan esc_hy2 esc_ss esc_clash esc_listen esc_p_listen esc_cert esc_key
    esc_uuid=$(json_escape "$uuid")
    esc_trojan=$(json_escape "$trojan_pass")
    esc_hy2=$(json_escape "$hy2_pass")
    esc_ss=$(json_escape "$ss_key")
    esc_clash=$(json_escape "$clash_secret")
    esc_listen=$(json_escape "$listen_addr")
    esc_p_listen=$(json_escape "$primary_listen")
    esc_cert=$(json_escape "$cert_path")
    esc_key=$(json_escape "$key_path")

    local -a inbounds=()

    # 1. Inbound primario (:80 Direct o 127.0.0.1:10001 Coexistencia)
    local primary_user_json
    if [ "$proto" = "vmess" ]; then
        primary_user_json="{ \"name\": \"lab-user\", \"uuid\": \"${esc_uuid}\", \"alterId\": 0 }"
    else
        primary_user_json="{ \"name\": \"lab-user\", \"uuid\": \"${esc_uuid}\" }"
    fi

    local transport_block
    transport_block=$(build_transport_block "$transport" "$ws_path")

    inbounds+=("$(cat << EOF
    {
      "type": "${proto}",
      "tag": "${proto}-${transport}-${primary_port}",
      "listen": "${esc_p_listen}",
      "listen_port": ${primary_port},
      "users": [
        ${primary_user_json}
      ],
${transport_block},
      "multiplex": {
        "enabled": ${mux_bool},
        "padding": false
      }
    }
EOF
)")

    # 2. Inbound opcional TLS (:443 Trojan o VLESS+TLS)
    if [ "$tls_enabled" = "1" ]; then
        local tls_user_json
        if [ "$tls_proto" = "trojan" ]; then
            tls_user_json="{ \"name\": \"lab-user\", \"password\": \"${esc_trojan}\" }"
        else
            tls_user_json="{ \"name\": \"lab-user\", \"uuid\": \"${esc_uuid}\" }"
        fi
        inbounds+=("$(cat << EOF
    {
      "type": "${tls_proto}",
      "tag": "${tls_proto}-tls-${tls_port}",
      "listen": "${esc_listen}",
      "listen_port": ${tls_port},
      "users": [
        ${tls_user_json}
      ],
      "tls": {
        "enabled": true,
        "certificate_path": "${esc_cert}",
        "key_path": "${esc_key}"
      },
      "multiplex": {
        "enabled": ${mux_bool},
        "padding": false
      }
    }
EOF
)")
    fi

    # 3. Inbound opcional Hysteria2 (:8443/udp - multiplexación QUIC nativa, sin sing-mux)
    if [ "$hy2_enabled" = "1" ]; then
        inbounds+=("$(cat << EOF
    {
      "type": "hysteria2",
      "tag": "hysteria2-${hy2_port}",
      "listen": "${esc_listen}",
      "listen_port": ${hy2_port},
      "users": [
        { "name": "lab-user", "password": "${esc_hy2}" }
      ],
      "tls": {
        "enabled": true,
        "certificate_path": "${esc_cert}",
        "key_path": "${esc_key}"
      }
    }
EOF
)")
    fi

    # 4. Inbound opcional Shadowsocks-2022 (:8388 - sin udp_over_tcp cuando multiplex activo)
    if [ "$ss_enabled" = "1" ]; then
        inbounds+=("$(cat << EOF
    {
      "type": "shadowsocks",
      "tag": "ss2022-${ss_port}",
      "listen": "${esc_listen}",
      "listen_port": ${ss_port},
      "method": "2022-blake3-aes-256-gcm",
      "password": "${esc_ss}",
      "multiplex": {
        "enabled": ${mux_bool},
        "padding": false
      }
    }
EOF
)")
    fi

    local inbounds_joined=""
    local idx
    for ((idx=0; idx<${#inbounds[@]}; idx++)); do
        if [ "$idx" -gt 0 ]; then
            inbounds_joined+=$',\n'
        fi
        inbounds_joined+="${inbounds[$idx]}"
    done

    local raw_json
    raw_json=$(cat << EOF
{
  "log": {
    "level": "info",
    "timestamp": true
  },
  "experimental": {
    "clash_api": {
      "external_controller": "127.0.0.1:${clash_port}",
      "secret": "${esc_clash}"
    }
  },
  "inbounds": [
${inbounds_joined}
  ],
  "outbounds": [
    {
      "type": "direct",
      "tag": "direct"
    }
  ],
  "route": {
    "final": "direct",
    "rules": [
      {
        "action": "sniff"
      },
      {
        "ip_is_private": true,
        "action": "reject"
      },
      {
        "ip_cidr": [
          "169.254.169.254/32",
          "100.64.0.0/10",
          "198.18.0.0/15",
          "fd00:ec2::254/128"
        ],
        "action": "reject"
      },
      {
        "port": [
          25,
          465,
          587
        ],
        "action": "reject"
      },
      {
        "port": [
          2525,
          135,
          137,
          138,
          139,
          445
        ],
        "action": "reject"
      },
      {
        "protocol": "bittorrent",
        "action": "reject"
      }
    ]
  }
}
EOF
)

    if command -v jq >/dev/null 2>&1; then
        printf '%s\n' "$raw_json" | jq '.' > "$out_file" || return 1
    else
        printf '%s\n' "$raw_json" > "$out_file" || return 1
    fi
}

render_client_config_json() {
    local profile_kind="${1:-primary}"
    local server_host="${2:-}"
    local out_file="${3:--}"

    validate_lab_settings || return 1
    if [ -z "$server_host" ]; then
        server_host=$(get_lab_env_val "LAB_TLS_SNI" "")
        [ -z "$server_host" ] && server_host=$(get_cached_public_ip)
    fi
    is_valid_host_or_ip "$server_host" || { echo "Host de servidor inválido: $server_host" >&2; return 1; }

    local mode proto transport ws_path http_port multiplex_flag
    local tls_proto tls_port hy2_port ss_port sni
    local uuid trojan_pass hy2_pass ss_key

    mode=$(get_lab_env_val "LAB_MODE" "direct")
    proto=$(get_lab_env_val "LAB_PRIMARY_PROTO" "vmess")
    transport=$(get_lab_env_val "LAB_TRANSPORT" "httpupgrade")
    ws_path=$(get_lab_env_val "LAB_PATH" "/usa")
    http_port=$(get_lab_env_val "LAB_HTTP_PORT" "80")
    multiplex_flag=$(get_lab_env_val "LAB_MULTIPLEX" "1")
    tls_proto=$(get_lab_env_val "LAB_TLS_PROTO" "trojan")
    tls_port=$(get_lab_env_val "LAB_TLS_PORT" "443")
    hy2_port=$(get_lab_env_val "LAB_HY2_PORT" "8443")
    ss_port=$(get_lab_env_val "LAB_SS_PORT" "8388")
    sni=$(get_lab_env_val "LAB_TLS_SNI" "$server_host")

    uuid=$(get_lab_env_val "LAB_UUID" "")
    trojan_pass=$(get_lab_env_val "LAB_TROJAN_PASS" "")
    hy2_pass=$(get_lab_env_val "LAB_HY2_PASS" "")
    ss_key=$(get_lab_env_val "LAB_SS_KEY" "")

    # En modo coexistencia, el cliente conecta al puerto 80 de proxy.js que enruta /usa -> 127.0.0.1:10001
    local client_http_port="$http_port"
    [ "$mode" = "coexist" ] && client_http_port="80"

    local mux_block=""
    if [ "$multiplex_flag" = "1" ]; then
        mux_block=$(cat << 'EOF'
      "multiplex": {
        "enabled": true,
        "protocol": "smux",
        "max_connections": 4,
        "min_streams": 4
      }
EOF
)
    else
        mux_block='      "multiplex": { "enabled": false }'
    fi

    local esc_host esc_sni esc_path esc_uuid esc_trojan esc_hy2 esc_ss
    esc_host=$(json_escape "$server_host")
    esc_sni=$(json_escape "$sni")
    esc_path=$(json_escape "$ws_path")
    esc_uuid=$(json_escape "$uuid")
    esc_trojan=$(json_escape "$trojan_pass")
    esc_hy2=$(json_escape "$hy2_pass")
    esc_ss=$(json_escape "$ss_key")

    local outbound_json=""
    case "$profile_kind" in
        primary)
            local t_block
            if [ "$transport" = "ws" ]; then
                t_block=$(cat << EOF
      "transport": {
        "type": "ws",
        "path": "${esc_path}",
        "max_early_data": 2048,
        "early_data_header_name": "Sec-WebSocket-Protocol"
      }
EOF
)
            else
                t_block=$(cat << EOF
      "transport": {
        "type": "httpupgrade",
        "host": "${esc_host}",
        "path": "${esc_path}"
      }
EOF
)
            fi
            if [ "$proto" = "vmess" ]; then
                outbound_json=$(cat << EOF
    {
      "type": "vmess",
      "tag": "proxy",
      "server": "${esc_host}",
      "server_port": ${client_http_port},
      "uuid": "${esc_uuid}",
      "security": "auto",
      "alter_id": 0,
${t_block},
${mux_block}
    }
EOF
)
            else
                outbound_json=$(cat << EOF
    {
      "type": "vless",
      "tag": "proxy",
      "server": "${esc_host}",
      "server_port": ${client_http_port},
      "uuid": "${esc_uuid}",
${t_block},
${mux_block}
    }
EOF
)
            fi
            ;;
        tls)
            local insecure_bool="true"
            [ -n "$(get_lab_env_val "LAB_CUSTOM_CERT" "")" ] && insecure_bool="false"
            if [ "$tls_proto" = "trojan" ]; then
                outbound_json=$(cat << EOF
    {
      "type": "trojan",
      "tag": "proxy",
      "server": "${esc_host}",
      "server_port": ${tls_port},
      "password": "${esc_trojan}",
      "tls": {
        "enabled": true,
        "server_name": "${esc_sni}",
        "insecure": ${insecure_bool}
      },
${mux_block}
    }
EOF
)
            else
                outbound_json=$(cat << EOF
    {
      "type": "vless",
      "tag": "proxy",
      "server": "${esc_host}",
      "server_port": ${tls_port},
      "uuid": "${esc_uuid}",
      "tls": {
        "enabled": true,
        "server_name": "${esc_sni}",
        "insecure": ${insecure_bool}
      },
${mux_block}
    }
EOF
)
            fi
            ;;
        hy2|hysteria2)
            local insecure_bool="true"
            [ -n "$(get_lab_env_val "LAB_CUSTOM_CERT" "")" ] && insecure_bool="false"
            outbound_json=$(cat << EOF
    {
      "type": "hysteria2",
      "tag": "proxy",
      "server": "${esc_host}",
      "server_port": ${hy2_port},
      "password": "${esc_hy2}",
      "tls": {
        "enabled": true,
        "server_name": "${esc_sni}",
        "insecure": ${insecure_bool}
      }
    }
EOF
)
            ;;
        ss|shadowsocks)
            # DEC-05: Nunca combinar udp_over_tcp con multiplex en Shadowsocks
            outbound_json=$(cat << EOF
    {
      "type": "shadowsocks",
      "tag": "proxy",
      "server": "${esc_host}",
      "server_port": ${ss_port},
      "method": "2022-blake3-aes-256-gcm",
      "password": "${esc_ss}",
${mux_block}
    }
EOF
)
            ;;
        *)
            echo "Perfil de cliente desconocido: ${profile_kind}" >&2
            return 1
            ;;
    esac

    local client_json
    client_json=$(cat << EOF
{
  "log": {
    "level": "info",
    "timestamp": true
  },
  "inbounds": [
    {
      "type": "socks",
      "tag": "socks-in",
      "listen": "127.0.0.1",
      "listen_port": 2080
    }
  ],
  "outbounds": [
${outbound_json}
  ],
  "route": {
    "final": "proxy"
  }
}
EOF
)

    if [ "$out_file" = "-" ]; then
        if command -v jq >/dev/null 2>&1; then
            printf '%s\n' "$client_json" | jq '.'
        else
            printf '%s\n' "$client_json"
        fi
    else
        mkdir -p "$(dirname "$out_file")"
        if command -v jq >/dev/null 2>&1; then
            printf '%s\n' "$client_json" | jq '.' > "$out_file"
        else
            printf '%s\n' "$client_json" > "$out_file"
        fi
        chmod 0600 "$out_file" 2>/dev/null || true
    fi
}

apply_singbox_config() {
    local takeover_port80="${1:-0}"
    require_root || return 1
    ensure_secrets_and_defaults
    ensure_tls_certificates || return 1

    local mode http_port tls_enabled tls_port hy2_enabled hy2_port ss_enabled ss_port
    mode=$(get_lab_env_val "LAB_MODE" "direct")
    http_port=$(get_lab_env_val "LAB_HTTP_PORT" "80")
    tls_enabled=$(get_lab_env_val "LAB_TLS_ENABLED" "0")
    tls_port=$(get_lab_env_val "LAB_TLS_PORT" "443")
    hy2_enabled=$(get_lab_env_val "LAB_HY2_ENABLED" "0")
    hy2_port=$(get_lab_env_val "LAB_HY2_PORT" "8443")
    ss_enabled=$(get_lab_env_val "LAB_SS_ENABLED" "0")
    ss_port=$(get_lab_env_val "LAB_SS_PORT" "8388")

    # Control no destructivo de puerto 80 en modo directo
    if [ "$mode" = "direct" ] && is_port_in_use_by_other "$http_port" tcp; then
        if [ "$takeover_port80" = "1" ]; then
            if systemctl is-active --quiet joif-proxy 2>/dev/null; then
                echo -e "  ${yellow}[*] Deteniendo joif-proxy temporalmente para Modo Directo (:${http_port})...${plain}"
                systemctl stop joif-proxy 2>/dev/null || true
            fi
        else
            echo -e "  ${red}✖ El puerto :${http_port} ya está ocupado por otro servicio (probablemente joif-proxy).${plain}" >&2
            echo -e "  ${yellow}ℹ Usa Modo Convivencia (127.0.0.1:10001) o confirma cesión temporal de puerto :${http_port}.${plain}" >&2
            return 2
        fi
    fi

    local tmp_cfg="${SINGBOX_CONFIG}.tmp"
    umask 027
    render_server_config_json "$tmp_cfg" || {
        rm -f "$tmp_cfg"
        echo -e "  ${red}✖ Error generando ${tmp_cfg}.${plain}" >&2
        return 1
    }
    if id -u "$SINGBOX_USER" >/dev/null 2>&1; then
        chown root:"$SINGBOX_USER" "$tmp_cfg" 2>/dev/null || true
    fi
    chmod 0640 "$tmp_cfg"

    echo -e "  ${yellow}[*] Validando configuración con sing-box check...${plain}"
    local check_out
    if ! check_out=$("$SINGBOX_BIN" check -c "$tmp_cfg" 2>&1); then
        echo -e "  ${red}✖ sing-box check rechazó la configuración. Se conserva el config.json anterior.${plain}" >&2
        echo -e "${gray}${check_out}${plain}" >&2
        rm -f "$tmp_cfg"
        return 1
    fi
    echo -e "  ${green}✔${plain} Validación sing-box check superada."

    if [ -f "$SINGBOX_CONFIG" ]; then
        local bak_file="${SINGBOX_BACKUP_DIR}/config-$(date +%Y%m%d-%H%M%S).json"
        cp -a "$SINGBOX_CONFIG" "$bak_file" 2>/dev/null || true
        chmod 0600 "$bak_file" 2>/dev/null || true
        # Retener últimos 10 respaldos
        ls -1t "${SINGBOX_BACKUP_DIR}"/config-*.json 2>/dev/null | tail -n +11 | xargs -r rm -f 2>/dev/null || true
    fi

    mv -f "$tmp_cfg" "$SINGBOX_CONFIG"
    if id -u "$SINGBOX_USER" >/dev/null 2>&1; then
        chown root:"$SINGBOX_USER" "$SINGBOX_CONFIG" 2>/dev/null || true
    fi
    chmod 0640 "$SINGBOX_CONFIG"

    if [ "$mode" = "direct" ]; then
        ensure_firewall_port "$http_port" "tcp"
    fi
    [ "$tls_enabled" = "1" ] && ensure_firewall_port "$tls_port" "tcp"
    [ "$hy2_enabled" = "1" ] && ensure_firewall_port "$hy2_port" "udp"
    if [ "$ss_enabled" = "1" ]; then
        ensure_firewall_port "$ss_port" "tcp"
        ensure_firewall_port "$ss_port" "udp"
    fi
    persist_firewall

    if command -v systemctl >/dev/null 2>&1; then
        systemctl restart joif-singbox
        sleep 1
        if systemctl is-active --quiet joif-singbox 2>/dev/null; then
            echo -e "  ${green}✔${plain} Servicio joif-singbox activo y validado."
        else
            echo -e "  ${red}✖ joif-singbox falló al iniciar. Últimos logs:${plain}" >&2
            journalctl -u joif-singbox -n 15 --no-pager 2>/dev/null || true
            return 1
        fi
    fi
    return 0
}

JOIF_PROXY_SERVICE="${JOIF_PROXY_SERVICE:-/etc/systemd/system/joif-proxy.service}"

rewrite_joif_proxy_execstart() {
    local unit_file="$1"
    local c_port="$2"
    local c_path="$3"
    local env_file="$4"

    is_valid_port "$c_port" || return 1
    is_valid_ws_path "$c_path" || return 1
    [ -f "$unit_file" ] || return 1

    local existing_exec=""
    existing_exec=$(grep -m1 '^ExecStart=' "$unit_file" 2>/dev/null | sed 's/^ExecStart=//' | tr -d '\r')

    local -a tokens=()
    local -a kept=()
    if [ -n "$existing_exec" ]; then
        read -ra tokens <<< "$existing_exec"
        local i=0
        while [ "$i" -lt "${#tokens[@]}" ]; do
            local tok="${tokens[$i]}"
            case "$tok" in
                --v2ray-port|--v2ray-path)
                    i=$((i + 2))
                    continue
                    ;;
                --v2ray-port=*|--v2ray-path=*)
                    i=$((i + 1))
                    continue
                    ;;
                *)
                    kept+=("$tok")
                    i=$((i + 1))
                    ;;
            esac
        done
    fi

    local new_exec=""
    if [ "${#kept[@]}" -gt 0 ]; then
        new_exec="${kept[*]} --v2ray-port ${c_port} --v2ray-path ${c_path}"
    else
        local node_bin cur_ports
        node_bin=$(command -v node 2>/dev/null || echo "/usr/bin/node")
        cur_ports=$(get_lab_env_val "PROXY_PORTS" "80" "$env_file")
        new_exec="${node_bin} ${JOIF_CORE_DIR}/proxy.js --ports ${cur_ports} --target 22 --v2ray-port ${c_port} --v2ray-path ${c_path}"
    fi

    local tmp_unit
    tmp_unit=$(mktemp "${unit_file}.XXXXXX") || return 1
    awk -v new_line="ExecStart=${new_exec}" '
        BEGIN { replaced = 0 }
        /^ExecStart=/ && !replaced { print new_line; replaced = 1; next }
        { print }
        END { if (!replaced) print new_line }
    ' "$unit_file" > "$tmp_unit" || { rm -f "$tmp_unit"; return 1; }
    chmod 0644 "$tmp_unit" 2>/dev/null || true
    mv -f "$tmp_unit" "$unit_file"
}

sync_joif_proxy_coexistence() {
    local auto_yes="${1:-0}"
    local c_port c_path
    c_port=$(get_lab_env_val "LAB_COEXIST_PORT" "10001")
    c_path=$(get_lab_env_val "LAB_PATH" "/usa")
    local env_file="${JOIF_CORE_DIR}/.env"
    if [ ! -f "${JOIF_CORE_DIR}/proxy.js" ]; then
        echo -e "  ${yellow}⚠ No se detectó ${JOIF_CORE_DIR}/proxy.js en este VPS.${plain}"
        return 1
    fi

    echo -e "  ${white}Integración recomendada para joif-script:${plain}"
    echo -e "  ${cyan}node ${JOIF_CORE_DIR}/proxy.js --ports 80 --target 22 --v2ray-port ${c_port} --v2ray-path ${c_path}${plain}"
    echo ""
    if [ -f "$env_file" ]; then
        local ans="n"
        if [ "$auto_yes" = "1" ] || [ "${JOIF_LAB_NONINTERACTIVE:-0}" = "1" ]; then
            ans="s"
        else
            read -r -p "$(echo -e "  ${yellow}¿Actualizar V2RAY_PORT=${c_port} y V2RAY_PATH=${c_path} en ${env_file} y reiniciar joif-proxy? [s/N]: ${plain}")" ans
        fi
        if [[ "$ans" =~ ^[SsYy]$ ]]; then
            set_lab_env_val "V2RAY_PORT" "$c_port" "$env_file" || return 1
            set_lab_env_val "V2RAY_PATH" "$c_path" "$env_file" || return 1
            if [ -f "$JOIF_PROXY_SERVICE" ]; then
                rewrite_joif_proxy_execstart "$JOIF_PROXY_SERVICE" "$c_port" "$c_path" "$env_file" || return 1
                if command -v systemctl >/dev/null 2>&1; then
                    systemctl daemon-reload 2>/dev/null || true
                fi
            fi
            if command -v systemctl >/dev/null 2>&1; then
                systemctl restart joif-proxy 2>/dev/null || true
            fi
            echo -e "  ${green}✔ joif-proxy actualizado y reiniciado en modo convivencia.${plain}"
        fi
    fi
}

export_all_client_profiles() {
    ensure_secrets_and_defaults
    local host
    host=$(get_cached_public_ip)
    mkdir -p "$SINGBOX_EXPORT_DIR"
    chmod 0700 "$SINGBOX_EXPORT_DIR"

    render_client_config_json "primary" "$host" "${SINGBOX_EXPORT_DIR}/client-primary.json" || return 1
    echo -e "  ${green}✔${plain} Exportado: ${white}${SINGBOX_EXPORT_DIR}/client-primary.json${plain}"

    if [ "$(get_lab_env_val "LAB_TLS_ENABLED" "0")" = "1" ]; then
        render_client_config_json "tls" "$host" "${SINGBOX_EXPORT_DIR}/client-tls.json" || return 1
        echo -e "  ${green}✔${plain} Exportado: ${white}${SINGBOX_EXPORT_DIR}/client-tls.json${plain}"
    fi
    if [ "$(get_lab_env_val "LAB_HY2_ENABLED" "0")" = "1" ]; then
        render_client_config_json "hy2" "$host" "${SINGBOX_EXPORT_DIR}/client-hysteria2.json" || return 1
        echo -e "  ${green}✔${plain} Exportado: ${white}${SINGBOX_EXPORT_DIR}/client-hysteria2.json${plain}"
    fi
    if [ "$(get_lab_env_val "LAB_SS_ENABLED" "0")" = "1" ]; then
        render_client_config_json "ss" "$host" "${SINGBOX_EXPORT_DIR}/client-shadowsocks.json" || return 1
        echo -e "  ${green}✔${plain} Exportado: ${white}${SINGBOX_EXPORT_DIR}/client-shadowsocks.json${plain}"
    fi
}

menu_export_client() {
    ensure_secrets_and_defaults
    while true; do
        ui_title "EXPORTADOR DE JSON PARA CLIENTE (JOIF-LAB)"
        local host
        host=$(get_cached_public_ip)
        echo -e "  ${white}Host detectado:${plain} ${cyan}${host}${plain}"
        ui_subline
        echo -e "  ${green}[1]${plain} Mostrar JSON cliente Primario (:80 / ${host})"
        echo -e "  ${green}[2]${plain} Mostrar JSON cliente TLS (:443)"
        echo -e "  ${green}[3]${plain} Mostrar JSON cliente Hysteria2 (:8443/udp)"
        echo -e "  ${green}[4]${plain} Mostrar JSON cliente Shadowsocks 2022 (:8388)"
        echo -e "  ${green}[5]${plain} Guardar todos los perfiles en ${SINGBOX_EXPORT_DIR}"
        echo -e "  ${white}[0]${plain} Volver"
        ui_line
        read -r -p "$(echo -e "${white}Opción: ${plain}")" opt_exp
        case "$opt_exp" in
            1) ui_subline; render_client_config_json "primary" "$host" "-"; ui_subline; pause ;;
            2) ui_subline; render_client_config_json "tls" "$host" "-"; ui_subline; pause ;;
            3) ui_subline; render_client_config_json "hy2" "$host" "-"; ui_subline; pause ;;
            4) ui_subline; render_client_config_json "ss" "$host" "-"; ui_subline; pause ;;
            5) export_all_client_profiles; pause ;;
            0|"") break ;;
            *) echo -e "  ${red}Opción inválida.${plain}"; sleep 1 ;;
        esac
    done
}

menu_config_singbox() {
    ensure_secrets_and_defaults
    while true; do
        draw_header
        local mode proto transport ws_path mux tls_on tls_proto hy2_on ss_on
        mode=$(get_lab_env_val "LAB_MODE" "direct")
        proto=$(get_lab_env_val "LAB_PRIMARY_PROTO" "vmess")
        transport=$(get_lab_env_val "LAB_TRANSPORT" "httpupgrade")
        ws_path=$(get_lab_env_val "LAB_PATH" "/usa")
        mux=$(get_lab_env_val "LAB_MULTIPLEX" "1")
        tls_on=$(get_lab_env_val "LAB_TLS_ENABLED" "0")
        tls_proto=$(get_lab_env_val "LAB_TLS_PROTO" "trojan")
        hy2_on=$(get_lab_env_val "LAB_HY2_ENABLED" "0")
        ss_on=$(get_lab_env_val "LAB_SS_ENABLED" "0")

        local mux_b="${green}[ON]${plain}" tls_b="${red}[OFF]${plain}" hy2_b="${red}[OFF]${plain}" ss_b="${red}[OFF]${plain}"
        [ "$mux" = "0" ] && mux_b="${red}[OFF]${plain}"
        [ "$tls_on" = "1" ] && tls_b="${green}[ON:${tls_proto}]${plain}"
        [ "$hy2_on" = "1" ] && hy2_b="${green}[ON:8443]${plain}"
        [ "$ss_on" = "1" ] && ss_b="${green}[ON:8388]${plain}"

        echo -e "  ${yellow}CONFIGURACIÓN Y MODOS DE SING-BOX v${SINGBOX_VERSION}${plain}"
        ui_subline
        echo -e "  ${white}Modo activo  :${plain} ${cyan}${mode}${plain}  ${gray}(direct=:80 | coexist=127.0.0.1:10001)${plain}"
        echo -e "  ${white}Primario     :${plain} ${white}${proto}${plain} + ${cyan}${transport}${plain} (${ws_path})  Mux: ${mux_b}"
        echo -e "  ${white}Opcionales   :${plain} TLS :443 ${tls_b}  Hysteria2 ${hy2_b}  SS2022 ${ss_b}"
        ui_subline
        echo -e "  ${green}[1]${plain} Cambiar a Modo Directo (:80 / :443 / :8443)"
        echo -e "  ${green}[2]${plain} Cambiar a Modo Convivencia (127.0.0.1:10001 tras proxy.js)"
        echo -e "  ${green}[3]${plain} Cambiar Protocolo primario (vmess / vless)"
        echo -e "  ${green}[4]${plain} Cambiar Transporte (httpupgrade / ws) y Ruta (${ws_path})"
        echo -e "  ${green}[5]${plain} Alternar Multiplex (smux/yamux/h2mux)     ${mux_b}"
        echo -e "  ${green}[6]${plain} Alternar TLS :443 (trojan / vless)        ${tls_b}"
        echo -e "  ${green}[7]${plain} Alternar Hysteria2 :8443/udp              ${hy2_b}"
        echo -e "  ${green}[8]${plain} Alternar Shadowsocks-2022 :8388           ${ss_b}"
        echo -e "  ${green}[9]${plain} Rotar UUID y claves criptográficas (openssl rand)"
        echo -e "  ${cyan}[10]${plain} Exportar JSON para cliente Android"
        echo -e "  ${white}[0]${plain} Volver"
        ui_line
        read -r -p "$(echo -e "${white}Selecciona una opción: ${plain}")" opt_cfg

        case "$opt_cfg" in
            1)
                set_lab_env_val "LAB_MODE" "direct"
                if is_port_in_use_by_other "$(get_lab_env_val "LAB_HTTP_PORT" "80")" tcp; then
                    read -r -p "$(echo -e "  ${yellow}El puerto 80 está en uso. ¿Detener temporalmente joif-proxy para usar Modo Directo? [s/N]: ${plain}")" tk
                    if [[ "$tk" =~ ^[SsYy]$ ]]; then
                        apply_singbox_config 1
                    else
                        set_lab_env_val "LAB_MODE" "coexist"
                        echo -e "  ${yellow}Se mantiene Modo Convivencia.${plain}"
                    fi
                else
                    apply_singbox_config 0
                fi
                pause
                ;;
            2)
                set_lab_env_val "LAB_MODE" "coexist"
                apply_singbox_config 0 && sync_joif_proxy_coexistence || true
                pause
                ;;
            3)
                echo -e "\n  ${green}[1]${plain} VMess AEAD (alterId=0)"
                echo -e "  ${green}[2]${plain} VLESS"
                read -r -p "$(echo -e "  ${white}Elige protocolo: ${plain}")" p_opt
                case "$p_opt" in
                    1) set_lab_env_val "LAB_PRIMARY_PROTO" "vmess"; apply_singbox_config 0 ;;
                    2) set_lab_env_val "LAB_PRIMARY_PROTO" "vless"; apply_singbox_config 0 ;;
                esac
                pause
                ;;
            4)
                echo -e "\n  ${green}[1]${plain} HTTPUpgrade (recomendado para payload sin framing WS)"
                echo -e "  ${green}[2]${plain} WebSocket RFC 6455 (ws + max_early_data=2048)"
                read -r -p "$(echo -e "  ${white}Elige transporte: ${plain}")" t_opt
                case "$t_opt" in
                    1) set_lab_env_val "LAB_TRANSPORT" "httpupgrade" ;;
                    2) set_lab_env_val "LAB_TRANSPORT" "ws" ;;
                esac
                read -r -p "$(echo -e "  ${white}Ruta HTTP/WS [${ws_path}]: ${plain}")" np
                np="${np:-$ws_path}"
                [[ "$np" != /* ]] && np="/${np}"
                if is_valid_ws_path "$np"; then
                    set_lab_env_val "LAB_PATH" "$np"
                    apply_singbox_config 0
                else
                    echo -e "  ${red}✖ Ruta inválida.${plain}"
                fi
                pause
                ;;
            5)
                if [ "$mux" = "1" ]; then set_lab_env_val "LAB_MULTIPLEX" "0"; else set_lab_env_val "LAB_MULTIPLEX" "1"; fi
                apply_singbox_config 0
                pause
                ;;
            6)
                if [ "$tls_on" = "1" ]; then
                    set_lab_env_val "LAB_TLS_ENABLED" "0"
                else
                    echo -e "\n  ${green}[1]${plain} Trojan + TLS (:443)"
                    echo -e "  ${green}[2]${plain} VLESS + TLS (:443)"
                    read -r -p "$(echo -e "  ${white}Protocolo TLS [1]: ${plain}")" tp_opt
                    [ "$tp_opt" = "2" ] && set_lab_env_val "LAB_TLS_PROTO" "vless" || set_lab_env_val "LAB_TLS_PROTO" "trojan"
                    set_lab_env_val "LAB_TLS_ENABLED" "1"
                fi
                apply_singbox_config 0
                pause
                ;;
            7)
                if [ "$hy2_on" = "1" ]; then set_lab_env_val "LAB_HY2_ENABLED" "0"; else set_lab_env_val "LAB_HY2_ENABLED" "1"; fi
                apply_singbox_config 0
                pause
                ;;
            8)
                if [ "$ss_on" = "1" ]; then set_lab_env_val "LAB_SS_ENABLED" "0"; else set_lab_env_val "LAB_SS_ENABLED" "1"; fi
                apply_singbox_config 0
                pause
                ;;
            9)
                rotate_all_secrets
                apply_singbox_config 0
                echo -e "  ${green}✔ Credenciales rotadas criptográficamente.${plain}"
                pause
                ;;
            10) menu_export_client ;;
            0|00) break ;;
            *) echo -e "  ${red}Opción inválida.${plain}"; sleep 1 ;;
        esac
    done
}

if [[ "${BASH_SOURCE[0]}" == "${0}" ]]; then
    case "${1:-}" in
        --apply)
            apply_singbox_config "${2:-0}"
            ;;
        --mode)
            if [ "${2:-}" != "direct" ] && [ "${2:-}" != "coexist" ]; then
                echo "Uso: $0 --mode <direct|coexist>" >&2
                exit 1
            fi
            ensure_secrets_and_defaults "${2}"
            apply_singbox_config "${3:-0}"
            ;;
        --render-server)
            ensure_secrets_and_defaults
            render_server_config_json "${2:?Ruta destino requerida}"
            ;;
        --render-client)
            ensure_secrets_and_defaults
            render_client_config_json "${2:-primary}" "${3:-}" "${4:--}"
            ;;
        --export-all)
            export_all_client_profiles
            ;;
        --export-menu)
            menu_export_client
            ;;
        --sync-proxy)
            ensure_secrets_and_defaults
            sync_joif_proxy_coexistence "$([ "${2:-}" = "--yes" ] && echo 1 || echo 0)"
            ;;
        --rotate-keys)
            ensure_secrets_and_defaults
            rotate_all_secrets
            apply_singbox_config 0
            ;;
        *)
            menu_config_singbox
            ;;
    esac
fi
