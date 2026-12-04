#!/bin/bash
# =========================================================================
# JOIF Lab VPS v1.0 — Target Controlado de Benchmark HTTP/TCP/UDP
# =========================================================================

set -u

SCRIPT_PATH="$(readlink -f "${BASH_SOURCE[0]}" 2>/dev/null || echo "${BASH_SOURCE[0]}")"
SCRIPT_DIR="$(cd "$(dirname "$SCRIPT_PATH")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/../.." && pwd)"
# shellcheck source=../../core/utils.sh
source "${REPO_ROOT}/core/utils.sh"

BENCH_UNIT="/etc/systemd/system/joif-lab-bench.service"
BENCH_SCRIPT="${REPO_ROOT}/modules/network/bench_server.py"
BENCH_HTTP_PORT="${BENCH_HTTP_PORT:-18080}"
BENCH_UDP_PORT="${BENCH_UDP_PORT:-18081}"

install_and_start_bench() {
    local bind_addr="${1:-127.0.0.1}"
    require_root || return 1
    if ! command -v python3 >/dev/null 2>&1; then
        echo -e "  ${red}✖ python3 es requerido para joif-lab-bench.${plain}" >&2
        return 1
    fi
    if [[ "$bind_addr" != "127.0.0.1" && "$bind_addr" != "0.0.0.0" ]]; then
        echo -e "  ${red}✖ Dirección bind inválida: ${bind_addr}${plain}" >&2
        return 1
    fi

    local run_user="nobody"
    id -u "$SINGBOX_USER" >/dev/null 2>&1 && run_user="$SINGBOX_USER"

    chmod 0755 "$BENCH_SCRIPT" 2>/dev/null || true
    cat << EOF > "$BENCH_UNIT"
[Unit]
Description=JOIF Lab Controlled HTTP/TCP/UDP Benchmark Endpoint
After=network.target

[Service]
Type=simple
User=${run_user}
NoNewPrivileges=true
PrivateTmp=true
ProtectSystem=strict
ProtectHome=true
ExecStart=/usr/bin/python3 ${BENCH_SCRIPT} --bind ${bind_addr} --http-port ${BENCH_HTTP_PORT} --udp-port ${BENCH_UDP_PORT}
Restart=on-failure
RestartSec=2

[Install]
WantedBy=multi-user.target
EOF
    chmod 0644 "$BENCH_UNIT"
    systemctl daemon-reload
    systemctl enable joif-lab-bench >/dev/null 2>&1 || true
    systemctl restart joif-lab-bench

    if [ "$bind_addr" = "0.0.0.0" ]; then
        ensure_firewall_port "$BENCH_HTTP_PORT" "tcp"
        ensure_firewall_port "$BENCH_UDP_PORT" "udp"
        persist_firewall
    fi

    sleep 1
    if systemctl is-active --quiet joif-lab-bench 2>/dev/null; then
        echo -e "  ${green}✔${plain} Target activo en ${white}${bind_addr}:${BENCH_HTTP_PORT}${plain} (HTTP) y ${white}:${BENCH_UDP_PORT}${plain} (UDP)."
        echo -e "  ${gray}Endpoints: /generate_204 | /ping | /bytes/10485760 | POST /upload${plain}"
    else
        echo -e "  ${red}✖ Error al iniciar joif-lab-bench.${plain}"
        return 1
    fi
}

stop_bench() {
    require_root || return 1
    if command -v systemctl >/dev/null 2>&1; then
        systemctl stop joif-lab-bench 2>/dev/null || true
        systemctl disable joif-lab-bench 2>/dev/null || true
    fi
    echo -e "  ${green}✔${plain} Target de benchmark detenido."
}

run_local_self_probe() {
    ui_title "AUTO-PRUEBA RÁPIDA DE BENCHMARK LOCAL"
    if ! systemctl is-active --quiet joif-lab-bench 2>/dev/null; then
        echo -e "  ${yellow}ℹ joif-lab-bench no está activo; iniciando temporalmente en 127.0.0.1...${plain}"
        install_and_start_bench "127.0.0.1" || return 1
    fi

    echo -e "  ${white}1) Latencia HTTP /generate_204 (5 muestras):${plain}"
    local i t_ms
    for i in 1 2 3 4 5; do
        t_ms=$(curl -sS -o /dev/null -w '%{http_code} %{time_total}s' "http://127.0.0.1:${BENCH_HTTP_PORT}/generate_204" 2>/dev/null || echo "ERR")
        echo -e "     #${i}: ${cyan}${t_ms}${plain}"
    done

    echo -e "\n  ${white}2) Throughput HTTP loopback (/bytes/10485760 - 10 MiB):${plain}"
    curl -sS -o /dev/null -w '     HTTP %{http_code} │ %{speed_download} B/s │ %{time_total}s\n' \
        "http://127.0.0.1:${BENCH_HTTP_PORT}/bytes/10485760" 2>/dev/null || true

    echo -e "\n  ${white}3) UDP Echo loopback (:${BENCH_UDP_PORT}):${plain}"
    if command -v python3 >/dev/null 2>&1; then
        python3 - "$BENCH_UDP_PORT" << 'PYEOF'
import socket, sys, time
port = int(sys.argv[1])
s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
s.settimeout(1.0)
rtts = []
for seq in range(5):
    msg = f"joif-udp-{seq}".encode()
    t0 = time.perf_counter()
    s.sendto(msg, ("127.0.0.1", port))
    data, _ = s.recvfrom(1024)
    if data == msg:
        rtts.append((time.perf_counter() - t0) * 1000.0)
s.close()
if rtts:
    print(f"     {len(rtts)}/5 paquetes OK │ min={min(rtts):.3f} ms │ max={max(rtts):.3f} ms")
else:
    print("     Sin respuesta UDP")
PYEOF
    fi
    ui_line
}

menu_benchmark_target() {
    while true; do
        draw_header
        local st_b="${red}INACTIVO${plain}"
        local bind_now="127.0.0.1"
        if systemctl is-active --quiet joif-lab-bench 2>/dev/null; then
            st_b="${green}ACTIVO${plain}"
            grep -q -- '--bind 0.0.0.0' "$BENCH_UNIT" 2>/dev/null && bind_now="0.0.0.0 (expuesto)"
        fi
        echo -e "  ${yellow}ENDPOINT CONTROLADO DE BENCHMARK (HTTP + UDP)${plain}"
        ui_subline
        echo -e "  ${white}Estado :${plain} ${st_b}   ${gray}│${plain}   ${white}Bind:${plain} ${cyan}${bind_now}${plain}"
        echo -e "  ${white}Puertos:${plain} HTTP TCP :${BENCH_HTTP_PORT}   ${gray}│${plain}   UDP Echo :${BENCH_UDP_PORT}"
        ui_subline
        echo -e "  ${green}[1]${plain} Iniciar en Loopback seguro (127.0.0.1)"
        echo -e "  ${yellow}[2]${plain} Iniciar expuesto en 0.0.0.0 (pruebas directas desde Android)"
        echo -e "  ${red}[3]${plain} Detener target de benchmark"
        echo -e "  ${cyan}[4]${plain} Ejecutar auto-prueba local (204 + 10MiB + UDP Echo)"
        echo -e "  ${white}[0]${plain} Volver"
        ui_line
        read -r -p "$(echo -e "${white}Opción: ${plain}")" opt_b
        case "$opt_b" in
            1) install_and_start_bench "127.0.0.1"; pause ;;
            2) install_and_start_bench "0.0.0.0"; pause ;;
            3) stop_bench; pause ;;
            4) run_local_self_probe; pause ;;
            0|00) break ;;
            *) echo -e "  ${red}Opción inválida.${plain}"; sleep 1 ;;
        esac
    done
}

if [[ "${BASH_SOURCE[0]}" == "${0}" ]]; then
    case "${1:-}" in
        --start-local) install_and_start_bench "127.0.0.1" ;;
        --start-public) install_and_start_bench "0.0.0.0" ;;
        --stop) stop_bench ;;
        --probe) run_local_self_probe ;;
        *) menu_benchmark_target ;;
    esac
fi
