# 🧪 JOIF Lab VPS (`joif-lab-vps`)

Entorno de servidor de laboratorio basado en **`sing-box v1.14.7`**, diseñado siguiendo las convenciones de [`manuel3200/joif-script`](https://github.com/manuel3200/joif-script) para evaluar transportes (`HTTPUpgrade`, `WebSocket RFC 6455`, `TLS`, `Hysteria2`, `Shadowsocks-2022`), multiplexación (`sing-mux`), convivencia con `proxy.js` y benchmarks A/B con `BBR + fq + tcp_notsent_lowat`.

---

## ⚡ Instalación en 1 Línea

En tu servidor VPS limpio o con `joif-script` ya instalado (Ubuntu 22.04/24.04/26.04 LTS o Debian 11/12):

```bash
curl -fsSL https://raw.githubusercontent.com/manuel3200/joif-lab-vps/main/setup -o setup && chmod +x setup && ./setup
```

> **Nota:** Si el repositorio aún no está publicado en esa URL, clónalo localmente y ejecuta `./setup` (soporta `--yes` y `--mode direct|coexist`).

Una vez instalado, ejecuta:
```bash
joif-lab
```

---

## 🔀 Modos de Operación (Conmutables desde `joif-lab`)

### 1. Modo Directo (`:80` / `:443` / opcional `:8443`)
`sing-box` escucha directamente los puertos de entrada para medir el rendimiento sin intermediarios:
* **Puerto `:80` TCP:** `VMess AEAD` (`alterId: 0`) o `VLESS` sobre `HTTPUpgrade` o `WebSocket RFC 6455` (`multiplex.enabled = true`).
* **Puerto `:443` TCP (opcional):** `Trojan` o `VLESS` con TLS (certificado ECDSA P-256 autofirmado automático o personalizado).
* **Puerto `:8443` UDP (opcional):** `Hysteria2` (QUIC nativo, sin `sing-mux`).
* **Puerto `:8388` TCP/UDP (opcional):** `Shadowsocks 2022` (`2022-blake3-aes-256-gcm`).

### 2. Modo Convivencia (`joif-script` / `edge-node-manager`)
Diseñado para convivir en el mismo VPS junto a **`joif-script`** (`joif.service` + `joif-proxy.service`) sin cortar sesiones SSH-WS:
* `sing-box` escucha **exclusivamente en `127.0.0.1:10001`** (`HTTPUpgrade` o `WS` en ruta `/usa` o `/lab`).
* `proxy.js` conserva el puerto `:80` y reenvía la ruta configurada hacia `sing-box`:
  ```bash
  node /root/joif-core/proxy.js --ports 80 --target 22 --v2ray-port 10001 --v2ray-path /usa
  ```
* Desde `joif-lab` → `[1] Configurar sing-box` → `[2] Cambiar a Modo Convivencia`, el asistente actualiza opcionalmente `V2RAY_PORT` y `V2RAY_PATH` en `/root/joif-core/.env`.

---

## 🛡️ Seguridad y Hardening (`joif-security-gate`)

* **Integridad verificada:** Descarga `sing-box v1.14.7` oficial (`linux-amd64` / `linux-arm64` autodetectado con `uname -m`) verificando **SHA-256** antes de instalar.
* **Mínimo privilegio:** Corre bajo usuario de sistema sin privilegios `joif-singbox` (`AmbientCapabilities=CAP_NET_BIND_SERVICE`, `NoNewPrivileges=true`, `ProtectSystem=strict`, `PrivateTmp=true`).
* **Cero secretos fijos:** Todos los UUIDv4, contraseñas Trojan/Hysteria2, claves Shadowsocks-2022 (256-bit Base64) y secreto de Clash API se generan en la VPS mediante `openssl rand`.
* **Validación atómica:** Toda modificación genera `/etc/joif-singbox/config.json.tmp` y ejecuta `sing-box check -c` **antes** de reemplazar `/etc/joif-singbox/config.json` y reiniciar `joif-singbox.service`.
* **Protección Anti-SSRF y Anti-Abuso en `route.rules`:** Bloquea `ip_is_private: true`, `169.254.169.254/32`, `100.64.0.0/10`, `198.18.0.0/15`, `fd00:ec2::254/128`, puertos SMTP (`25, 465, 587`), SMB/SPAM (`2525, 135-139, 445`) y `bittorrent`.
* **Stats / Clash API cerrada:** Enlazada únicamente a `127.0.0.1:9090` con `Bearer` token aleatorio.
* **Desinstalación limpia:** `./setup --uninstall` o `joif-lab --uninstall` elimina únicamente `joif-singbox` y `joif-lab-bench`, restaurando `sysctl` baseline y dejando intactos `joif`, `joif-proxy` y `sshd`.

---

## 📊 Benchmark A/B (`sysctl` Reversible, Monitor y Target Local)

* **BBR/sysctl A/B (`joif-lab-bbr`):** La instalación **no** altera parámetros globales `sysctl`. Al activar el perfil A/B (`BBR + fq + tcp_notsent_lowat=16384`), respalda primero la línea base en `/etc/joif-singbox/backups/sysctl-baseline.conf` y permite revertir en 1 clic.
* **Monitor en Vivo (`joif-lab --monitor`):** Muestra `ss -tin` por puerto, RSS/CPU/FDs de servicios activos y contadores desde Clash API `127.0.0.1`.
* **Endpoint de Benchmark Controlado (`joif-lab-bench`):** Servidor ligero Python 3 (`HTTP :18080` `/generate_204`, `/bytes/<n>`, `/upload` + `UDP Echo :18081`) en `127.0.0.1` por defecto (con opción explícita de exponer en `0.0.0.0` para pruebas desde Android).

---

## 🧪 Pruebas Automatizadas

```bash
npm test
```

Valida saltos de línea LF puro (`\n`), sintaxis `bash -n`, generación de JSON en modos Directo y Convivencia, reglas anti-SSRF/SMTP, restricciones `multiplex`/`udp_over_tcp`, validación anti-inyección y ausencia de secretos codificados.

---
Licencia de integración de laboratorio compatible con `sing-box` (**GPL-3.0-or-later**). Aislado 100% de producción JOIF VPN.
