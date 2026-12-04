'use strict';

const { test } = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const { execFileSync, spawnSync } = require('node:child_process');

const REPO_ROOT = path.resolve(__dirname, '..');

function findBashBinary() {
  const candidates = [
    'C:\\Program Files\\Git\\bin\\bash.exe',
    'C:\\Program Files\\Git\\usr\\bin\\bash.exe',
    '/bin/bash',
    '/usr/bin/bash',
  ];
  for (const cand of candidates) {
    if (fs.existsSync(cand)) return cand;
  }
  const which = spawnSync(process.platform === 'win32' ? 'where.exe' : 'which', ['bash'], { encoding: 'utf8' });
  if (which.status === 0 && which.stdout.trim()) {
    const first = which.stdout.trim().split(/\r?\n/)[0];
    if (!first.includes('WindowsApps')) return first;
  }
  return null;
}

function findSingBoxTestBinary() {
  if (process.env.SINGBOX_TEST_BIN && fs.existsSync(process.env.SINGBOX_TEST_BIN)) {
    return process.env.SINGBOX_TEST_BIN;
  }
  return null;
}

function collectFiles(dir, result = []) {
  for (const entry of fs.readdirSync(dir, { withFileTypes: true })) {
    if (entry.name === 'node_modules' || entry.name === '.git') continue;
    const full = path.join(dir, entry.name);
    if (entry.isDirectory()) {
      collectFiles(full, result);
    } else {
      result.push(full);
    }
  }
  return result;
}

function toBashPath(p) {
  if (process.platform !== 'win32') return p;
  return p.replace(/^([A-Za-z]):/, (_, d) => `/${d.toLowerCase()}`).replace(/\\/g, '/');
}

const BASH_BIN = findBashBinary();

test('todos los archivos del repositorio usan terminación LF pura (cero CRLF)', () => {
  const files = collectFiles(REPO_ROOT);
  assert.ok(files.length >= 10);
  for (const file of files) {
    const content = fs.readFileSync(file, 'utf8');
    assert.equal(content.includes('\r\n'), false, `Se detectó CRLF en ${path.relative(REPO_ROOT, file)}`);
  }
});

test('todos los scripts bash pasan validación de sintaxis (bash -n)', { skip: !BASH_BIN }, () => {
  const files = collectFiles(REPO_ROOT).filter((f) => f.endsWith('.sh') || path.basename(f) === 'setup');
  assert.ok(files.length >= 7);
  for (const file of files) {
    const res = spawnSync(BASH_BIN, ['-n', toBashPath(file)], { encoding: 'utf8' });
    assert.equal(res.status, 0, `bash -n falló en ${path.relative(REPO_ROOT, file)}: ${res.stderr}`);
  }
});

test('ausencia total de secretos fijos, tokens o IPs personales filtradas', () => {
  const files = collectFiles(REPO_ROOT).filter((f) => !f.endsWith('.test.js'));
  const forbiddenPatterns = [
    /joif2026/i,
    /Admin12345!/i,
    /default_secret_key/i,
    /11111111-2222-4333-8444-555555555555/,
    /BEGIN (?:RSA|EC|OPENSSH) PRIVATE KEY/,
  ];
  for (const file of files) {
    const content = fs.readFileSync(file, 'utf8');
    for (const pattern of forbiddenPatterns) {
      assert.equal(pattern.test(content), false, `Patrón prohibido ${pattern} encontrado en ${path.relative(REPO_ROOT, file)}`);
    }
  }
});

test('controles de seguridad y no-destrucción presentes en installer, setup, tuning y uninstall', () => {
  const installer = fs.readFileSync(path.join(REPO_ROOT, 'modules', 'singbox', 'installer.sh'), 'utf8');
  const setup = fs.readFileSync(path.join(REPO_ROOT, 'setup'), 'utf8');
  const configMgr = fs.readFileSync(path.join(REPO_ROOT, 'modules', 'singbox', 'config_manager.sh'), 'utf8');
  const tuning = fs.readFileSync(path.join(REPO_ROOT, 'modules', 'system', 'network_tuning.sh'), 'utf8');
  const uninstall = fs.readFileSync(path.join(REPO_ROOT, 'modules', 'system', 'uninstall.sh'), 'utf8');

  // sing-box v1.14.7 + SHA-256 + unprivileged user + systemd hardening
  assert.match(installer, /f75e976ec0159c7d4734708d66247303a3f5c923614aa37c5764bfd82e57b97a/);
  assert.match(installer, /281d1ac13395622b14c79db146403fdae6d16b1eb7ac421dfbc29e55a6e0d54a/);
  assert.match(installer, /uname -m/);
  assert.match(installer, /AmbientCapabilities=CAP_NET_BIND_SERVICE/);
  assert.match(installer, /NoNewPrivileges=true/);
  assert.match(installer, /User=\$\{SINGBOX_USER\}/);

  // setup nunca sobrescribe sysctl global ni toca /usr/bin/menu, y preserva modo existente en re-instalación
  assert.equal(/sysctl\s+--system|\/etc\/sysctl\.d/.test(setup), false);
  assert.equal(/\/usr\/bin\/menu/.test(setup), false);
  assert.equal(/systemctl\s+(stop|disable)\s+(joif|joif-proxy|sshd|ssh)\b/.test(setup), false);
  assert.match(setup, /EXISTING_MODE=\$\(get_lab_env_val "LAB_MODE" ""\)/);

  // config_manager valida config.json.tmp antes de reemplazar config.json y reiniciar
  const checkIdx = configMgr.indexOf('"$SINGBOX_BIN" check -c "$tmp_cfg"');
  const mvIdx = configMgr.indexOf('mv -f "$tmp_cfg" "$SINGBOX_CONFIG"');
  const restartIdx = configMgr.indexOf('systemctl restart joif-singbox');
  assert.ok(checkIdx > 0 && mvIdx > checkIdx && restartIdx > mvIdx);

  // network_tuning es reversible con backup baseline y drop-in aislado
  assert.match(tuning, /99-joif-lab-bbr\.conf/);
  assert.match(tuning, /sysctl-baseline\.conf/);
  assert.match(tuning, /tcp_notsent_lowat = 16384/);
  assert.equal(/99-vpn-tuning\.conf/.test(tuning), false);

  // uninstall no toca joif, joif-proxy, sshd ni /usr/bin/menu
  assert.equal(/systemctl\s+stop\s+.*joif-proxy|systemctl\s+stop\s+.*\bjoif\b(?!-)|rm\s+-f\s+.*\/usr\/bin\/menu/.test(uninstall), false);
  assert.match(uninstall, /\.installed-by-joif-lab/);
});

test('config_manager genera JSON válido y endurecido en Modo Directo (:80 + :443 + :8443 + :8388)', { skip: !BASH_BIN }, (t) => {
  const tmpDir = fs.mkdtempSync(path.join(os.tmpdir(), 'joif-lab-direct-'));
  t.after(() => fs.rmSync(tmpDir, { recursive: true, force: true }));

  const envFile = path.join(tmpDir, 'lab.env');
  const ipCache = path.join(tmpDir, 'public_ip');
  const serverOut = path.join(tmpDir, 'server-direct.json');
  const clientPrimary = path.join(tmpDir, 'client-primary.json');
  const clientHy2 = path.join(tmpDir, 'client-hy2.json');
  const clientSs = path.join(tmpDir, 'client-ss.json');

  fs.writeFileSync(ipCache, '203.0.113.10\n');
  fs.writeFileSync(envFile, [
    'LAB_MODE="direct"',
    'LAB_PRIMARY_PROTO="vmess"',
    'LAB_TRANSPORT="httpupgrade"',
    'LAB_PATH="/usa"',
    'LAB_HTTP_PORT="80"',
    'LAB_MULTIPLEX="1"',
    'LAB_TLS_ENABLED="1"',
    'LAB_TLS_PROTO="trojan"',
    'LAB_TLS_PORT="443"',
    'LAB_HY2_ENABLED="1"',
    'LAB_HY2_PORT="8443"',
    'LAB_SS_ENABLED="1"',
    'LAB_SS_PORT="8388"',
    'LAB_TLS_SNI="lab.joif.invalid"',
  ].join('\n') + '\n');

  const baseEnv = {
    ...process.env,
    SINGBOX_ETC_DIR: toBashPath(tmpDir),
    SINGBOX_LAB_ENV: toBashPath(envFile),
    SINGBOX_CERTS_DIR: toBashPath(path.join(tmpDir, 'certs')),
    SINGBOX_BACKUP_DIR: toBashPath(path.join(tmpDir, 'backups')),
    SINGBOX_EXPORT_DIR: toBashPath(path.join(tmpDir, 'exports')),
    JOIF_LAB_IP_CACHE: toBashPath(ipCache),
  };

  const scriptPath = toBashPath(path.join(REPO_ROOT, 'modules', 'singbox', 'config_manager.sh'));
  execFileSync(BASH_BIN, [scriptPath, '--render-server', toBashPath(serverOut)], { env: baseEnv });
  execFileSync(BASH_BIN, [scriptPath, '--render-client', 'primary', '203.0.113.10', toBashPath(clientPrimary)], { env: baseEnv });
  execFileSync(BASH_BIN, [scriptPath, '--render-client', 'hy2', '203.0.113.10', toBashPath(clientHy2)], { env: baseEnv });
  execFileSync(BASH_BIN, [scriptPath, '--render-client', 'ss', '203.0.113.10', toBashPath(clientSs)], { env: baseEnv });

  const cfg = JSON.parse(fs.readFileSync(serverOut, 'utf8'));

  // Clash API exclusivamente en 127.0.0.1 con secreto criptográfico aleatorio
  assert.equal(cfg.experimental.clash_api.external_controller, '127.0.0.1:9090');
  assert.ok(cfg.experimental.clash_api.secret.length >= 32);

  // Inbounds Direct Mode
  assert.equal(cfg.inbounds.length, 4);
  const httpIn = cfg.inbounds[0];
  assert.equal(httpIn.type, 'vmess');
  assert.equal(httpIn.listen, '0.0.0.0');
  assert.equal(httpIn.listen_port, 80);
  assert.equal(httpIn.users[0].alterId, 0);
  assert.match(httpIn.users[0].uuid, /^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/i);
  assert.deepEqual(httpIn.transport, { type: 'httpupgrade', path: '/usa' });
  assert.equal(httpIn.multiplex.enabled, true);

  const tlsIn = cfg.inbounds[1];
  assert.equal(tlsIn.type, 'trojan');
  assert.equal(tlsIn.listen_port, 443);
  assert.equal(tlsIn.tls.enabled, true);

  const hy2In = cfg.inbounds[2];
  assert.equal(hy2In.type, 'hysteria2');
  assert.equal(hy2In.listen_port, 8443);
  assert.equal(hy2In.multiplex, undefined);

  const ssIn = cfg.inbounds[3];
  assert.equal(ssIn.type, 'shadowsocks');
  assert.equal(ssIn.method, '2022-blake3-aes-256-gcm');
  assert.equal(Buffer.from(ssIn.password, 'base64').length, 32);
  assert.equal(ssIn.udp_over_tcp, undefined);

  // Reglas SSRF y egress bloqueadas
  const rules = cfg.route.rules;
  assert.ok(rules.some((r) => r.ip_is_private === true && r.action === 'reject'));
  const cidrRule = rules.find((r) => Array.isArray(r.ip_cidr) && r.action === 'reject');
  assert.ok(cidrRule);
  for (const cidr of ['169.254.169.254/32', '100.64.0.0/10', '198.18.0.0/15', 'fd00:ec2::254/128']) {
    assert.ok(cidrRule.ip_cidr.includes(cidr), `Falta bloqueo SSRF CIDR ${cidr}`);
  }
  assert.ok(rules.some((r) => Array.isArray(r.port) && [25, 465, 587].every((p) => r.port.includes(p)) && r.action === 'reject'));

  // Clientes exportados válidos y sin conflicto DEC-05
  const cPrim = JSON.parse(fs.readFileSync(clientPrimary, 'utf8'));
  assert.equal(cPrim.outbounds[0].server, '203.0.113.10');
  assert.equal(cPrim.outbounds[0].server_port, 80);
  assert.equal(cPrim.outbounds[0].transport.type, 'httpupgrade');
  assert.equal(cPrim.outbounds[0].multiplex.enabled, true);

  const cHy2 = JSON.parse(fs.readFileSync(clientHy2, 'utf8'));
  assert.equal(cHy2.outbounds[0].type, 'hysteria2');
  assert.equal(cHy2.outbounds[0].multiplex, undefined);

  const cSs = JSON.parse(fs.readFileSync(clientSs, 'utf8'));
  assert.equal(cSs.outbounds[0].type, 'shadowsocks');
  assert.equal(cSs.outbounds[0].multiplex.enabled, true);
  assert.equal(cSs.outbounds[0].udp_over_tcp, undefined);

  // Validación opcional contra binario sing-box real si SINGBOX_TEST_BIN está definido
  const sbBin = findSingBoxTestBinary();
  if (sbBin) {
    const keypairOut = execFileSync(sbBin, ['generate', 'tls-keypair', 'lab.joif.invalid'], { encoding: 'utf8' });
    const privMatch = keypairOut.match(/-----BEGIN PRIVATE KEY-----[\s\S]+?-----END PRIVATE KEY-----/);
    const pubMatch = keypairOut.match(/-----BEGIN CERTIFICATE-----[\s\S]+?-----END CERTIFICATE-----/);
    assert.ok(privMatch && pubMatch);
    const winCert = path.join(tmpDir, 'win-cert.pem');
    const winKey = path.join(tmpDir, 'win-key.pem');
    fs.writeFileSync(winCert, `${pubMatch[0]}\n`);
    fs.writeFileSync(winKey, `${privMatch[0]}\n`);
    const winServerCfg = JSON.parse(fs.readFileSync(serverOut, 'utf8'));
    for (const ib of winServerCfg.inbounds) {
      if (ib.tls) {
        ib.tls.certificate_path = winCert;
        ib.tls.key_path = winKey;
      }
    }
    const winServerOut = path.join(tmpDir, 'server-direct-win.json');
    fs.writeFileSync(winServerOut, JSON.stringify(winServerCfg, null, 2));
    execFileSync(sbBin, ['check', '-c', winServerOut]);
    execFileSync(sbBin, ['check', '-c', clientPrimary]);
    execFileSync(sbBin, ['check', '-c', clientHy2]);
    execFileSync(sbBin, ['check', '-c', clientSs]);
  }
});

test('config_manager en Modo Convivencia enlaza 127.0.0.1:10001 compatible con proxy.js y rechaza entradas inseguras', { skip: !BASH_BIN }, (t) => {
  const tmpDir = fs.mkdtempSync(path.join(os.tmpdir(), 'joif-lab-coexist-'));
  t.after(() => fs.rmSync(tmpDir, { recursive: true, force: true }));

  const envFile = path.join(tmpDir, 'lab.env');
  const ipCache = path.join(tmpDir, 'public_ip');
  const serverOut = path.join(tmpDir, 'server-coexist.json');
  const clientOut = path.join(tmpDir, 'client-coexist.json');

  fs.writeFileSync(ipCache, '203.0.113.10\n');
  fs.writeFileSync(envFile, [
    'LAB_MODE="coexist"',
    'LAB_PRIMARY_PROTO="vless"',
    'LAB_TRANSPORT="ws"',
    'LAB_PATH="/lab"',
    'LAB_COEXIST_PORT="10001"',
    'LAB_MULTIPLEX="1"',
    'LAB_TLS_ENABLED="0"',
    'LAB_HY2_ENABLED="0"',
    'LAB_SS_ENABLED="0"',
    'LAB_TLS_SNI="lab.joif.invalid"',
  ].join('\n') + '\n');

  const baseEnv = {
    ...process.env,
    SINGBOX_ETC_DIR: toBashPath(tmpDir),
    SINGBOX_LAB_ENV: toBashPath(envFile),
    SINGBOX_CERTS_DIR: toBashPath(path.join(tmpDir, 'certs')),
    SINGBOX_BACKUP_DIR: toBashPath(path.join(tmpDir, 'backups')),
    SINGBOX_EXPORT_DIR: toBashPath(path.join(tmpDir, 'exports')),
    JOIF_LAB_IP_CACHE: toBashPath(ipCache),
  };

  const scriptPath = toBashPath(path.join(REPO_ROOT, 'modules', 'singbox', 'config_manager.sh'));
  execFileSync(BASH_BIN, [scriptPath, '--render-server', toBashPath(serverOut)], { env: baseEnv });
  execFileSync(BASH_BIN, [scriptPath, '--render-client', 'primary', '203.0.113.10', toBashPath(clientOut)], { env: baseEnv });

  const cfg = JSON.parse(fs.readFileSync(serverOut, 'utf8'));
  assert.equal(cfg.inbounds.length, 1);
  assert.equal(cfg.inbounds[0].type, 'vless');
  assert.equal(cfg.inbounds[0].listen, '127.0.0.1');
  assert.equal(cfg.inbounds[0].listen_port, 10001);
  assert.equal(cfg.inbounds[0].transport.type, 'ws');
  assert.equal(cfg.inbounds[0].transport.path, '/lab');

  // El cliente en convivencia apunta a puerto 80 (proxy.js -> 127.0.0.1:10001)
  const cli = JSON.parse(fs.readFileSync(clientOut, 'utf8'));
  assert.equal(cli.outbounds[0].server_port, 80);
  assert.equal(cli.outbounds[0].transport.type, 'ws');
  assert.equal(cli.outbounds[0].transport.path, '/lab');

  // Validación contra sing-box binario real si está disponible
  const sbBin = findSingBoxTestBinary();
  if (sbBin) {
    execFileSync(sbBin, ['check', '-c', serverOut]);
    execFileSync(sbBin, ['check', '-c', clientOut]);
  }

  // Rechazo de path traversal / inyección
  fs.writeFileSync(envFile, fs.readFileSync(envFile, 'utf8').replace('LAB_PATH="/lab"', 'LAB_PATH="/../etc/passwd"'));
  const badRes = spawnSync(BASH_BIN, [scriptPath, '--render-server', toBashPath(serverOut)], { env: baseEnv, encoding: 'utf8' });
  assert.notEqual(badRes.status, 0);
});

test('sync_joif_proxy_coexistence actualiza ExecStart aunque joif-proxy.service ya tuviera --v2ray-port y preserva --target', { skip: !BASH_BIN }, (t) => {
  const tmpDir = fs.mkdtempSync(path.join(os.tmpdir(), 'joif-lab-sync-'));
  t.after(() => fs.rmSync(tmpDir, { recursive: true, force: true }));

  const coreDir = path.join(tmpDir, 'joif-core');
  const etcDir = path.join(tmpDir, 'etc-singbox');
  fs.mkdirSync(coreDir, { recursive: true });
  fs.mkdirSync(etcDir, { recursive: true });

  fs.writeFileSync(path.join(coreDir, 'proxy.js'), '// stub\n');
  const coreEnv = path.join(coreDir, '.env');
  fs.writeFileSync(coreEnv, 'PORT=3000\nPROXY_PORTS=80,8080\nV2RAY_PORT=9999\nV2RAY_PATH=/old\n');

  const labEnv = path.join(etcDir, 'lab.env');
  const ipCache = path.join(etcDir, 'public_ip');
  fs.writeFileSync(ipCache, '203.0.113.10\n');
  fs.writeFileSync(labEnv, [
    'LAB_MODE="coexist"',
    'LAB_COEXIST_PORT="10001"',
    'LAB_PATH="/lab"',
    'LAB_TLS_SNI="lab.joif.invalid"',
  ].join('\n') + '\n');

  const unitFile = path.join(tmpDir, 'joif-proxy.service');
  fs.writeFileSync(unitFile, [
    '[Unit]',
    'Description=JOIF Proxy',
    '[Service]',
    'ExecStart=/usr/bin/node /root/joif-core/proxy.js --ports 80,8080 --target 143 --v2ray-port 9999 --v2ray-path /old',
    'Restart=always',
  ].join('\n') + '\n');

  const env = {
    ...process.env,
    JOIF_CORE_DIR: toBashPath(coreDir),
    JOIF_PROXY_SERVICE: toBashPath(unitFile),
    SINGBOX_ETC_DIR: toBashPath(etcDir),
    SINGBOX_LAB_ENV: toBashPath(labEnv),
    SINGBOX_CERTS_DIR: toBashPath(path.join(etcDir, 'certs')),
    SINGBOX_BACKUP_DIR: toBashPath(path.join(etcDir, 'backups')),
    SINGBOX_EXPORT_DIR: toBashPath(path.join(etcDir, 'exports')),
    JOIF_LAB_IP_CACHE: toBashPath(ipCache),
  };

  const scriptPath = toBashPath(path.join(REPO_ROOT, 'modules', 'singbox', 'config_manager.sh'));
  execFileSync(BASH_BIN, [scriptPath, '--sync-proxy', '--yes'], { env });

  const updatedUnit = fs.readFileSync(unitFile, 'utf8');
  assert.match(
    updatedUnit,
    /^ExecStart=\/usr\/bin\/node \/root\/joif-core\/proxy\.js --ports 80,8080 --target 143 --v2ray-port 10001 --v2ray-path \/lab$/m,
  );
  assert.equal(updatedUnit.includes('/old'), false);
  assert.equal(updatedUnit.includes('9999'), false);

  const updatedCoreEnv = fs.readFileSync(coreEnv, 'utf8');
  assert.match(updatedCoreEnv, /^V2RAY_PORT="10001"$/m);
  assert.match(updatedCoreEnv, /^V2RAY_PATH="\/lab"$/m);
});
