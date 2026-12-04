#!/usr/bin/env python3
"""JOIF Lab VPS — Controlled HTTP + TCP/UDP Benchmark Target (loopback/opt-in)."""

import argparse
import http.server
import json
import signal
import socket
import socketserver
import sys
import threading
import time

MAX_BENCH_BYTES = 100 * 1024 * 1024  # 100 MiB safety cap
CHUNK = b"J" * 65536


class BenchHTTPHandler(http.server.BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def log_message(self, fmt, *args):
        return

    def _send_json(self, code, payload):
        body = json.dumps(payload).encode("utf-8")
        self.send_response(code)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(body)))
        self.send_header("Cache-Control", "no-store")
        self.end_headers()
        self.wfile.write(body)

    def do_GET(self):
        if self.path == "/generate_204":
            self.send_response(204)
            self.send_header("Content-Length", "0")
            self.send_header("Cache-Control", "no-store")
            self.end_headers()
            return

        if self.path == "/ping" or self.path == "/health":
            self._send_json(200, {
                "status": "ok",
                "service": "joif-lab-bench",
                "ts_ns": time.time_ns(),
            })
            return

        if self.path.startswith("/bytes/"):
            raw_size = self.path[len("/bytes/"):].split("?")[0]
            try:
                total = int(raw_size)
            except ValueError:
                self._send_json(400, {"error": "invalid size"})
                return
            if total < 0 or total > MAX_BENCH_BYTES:
                self._send_json(400, {"error": "size out of range (0..104857600)"})
                return

            self.send_response(200)
            self.send_header("Content-Type", "application/octet-stream")
            self.send_header("Content-Length", str(total))
            self.send_header("Cache-Control", "no-store")
            self.end_headers()
            remaining = total
            try:
                while remaining > 0:
                    n = min(remaining, len(CHUNK))
                    self.wfile.write(CHUNK[:n])
                    remaining -= n
            except BrokenPipeError:
                return
            return

        self._send_json(404, {"error": "not found"})

    def do_POST(self):
        if self.path != "/upload":
            self._send_json(404, {"error": "not found"})
            return

        try:
            content_length = int(self.headers.get("Content-Length", "0"))
        except ValueError:
            self._send_json(400, {"error": "invalid Content-Length"})
            return
        if content_length < 0 or content_length > MAX_BENCH_BYTES:
            self._send_json(413, {"error": "payload too large"})
            return

        t0 = time.monotonic()
        received = 0
        while received < content_length:
            to_read = min(65536, content_length - received)
            data = self.rfile.read(to_read)
            if not data:
                break
            received += len(data)
        elapsed_s = max(time.monotonic() - t0, 1e-6)
        mbps = round((received * 8.0) / (elapsed_s * 1_000_000.0), 3)
        self._send_json(200, {
            "received_bytes": received,
            "elapsed_ms": round(elapsed_s * 1000.0, 2),
            "mbps": mbps,
        })


class ThreadedHTTPServer(socketserver.ThreadingMixIn, http.server.HTTPServer):
    daemon_threads = True
    allow_reuse_address = True


def udp_echo_loop(host: str, port: int, stop_event: threading.Event):
    sock = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    sock.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
    sock.bind((host, port))
    sock.settimeout(0.5)
    try:
        while not stop_event.is_set():
            try:
                data, addr = sock.recvfrom(65507)
                if data:
                    sock.sendto(data, addr)
            except socket.timeout:
                continue
            except OSError:
                break
    finally:
        sock.close()


def main():
    parser = argparse.ArgumentParser(description="JOIF-lab HTTP/UDP benchmark server")
    parser.add_argument("--bind", default="127.0.0.1")
    parser.add_argument("--http-port", type=int, default=18080)
    parser.add_argument("--udp-port", type=int, default=18081)
    args = parser.parse_args()

    stop_event = threading.Event()
    udp_thread = threading.Thread(
        target=udp_echo_loop,
        args=(args.bind, args.udp_port, stop_event),
        daemon=True,
    )
    udp_thread.start()

    httpd = ThreadedHTTPServer((args.bind, args.http_port), BenchHTTPHandler)

    def _shutdown(signum, frame):
        stop_event.set()
        threading.Thread(target=httpd.shutdown, daemon=True).start()

    signal.signal(signal.SIGTERM, _shutdown)
    signal.signal(signal.SIGINT, _shutdown)

    try:
        httpd.serve_forever()
    finally:
        stop_event.set()
        httpd.server_close()


if __name__ == "__main__":
    sys.exit(main())
