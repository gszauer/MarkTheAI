#!/usr/bin/env python3
"""Receive Mark reports and write the client pairing beside the receiver identity."""
import argparse
from datetime import datetime, timezone
import hashlib
import hmac
import ipaddress
import json
import os
from pathlib import Path
import re
import secrets
import shutil
import ssl
import subprocess
import tempfile
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from uuid import UUID

NOTE = re.compile(r"[a-z0-9]+(?:-[a-z0-9]+)*\.md")


def lan_ip():
    route = subprocess.check_output(["/sbin/route", "-n", "get", "default"], text=True)
    iface = re.search(r"interface:\s*(\S+)", route)
    ports = subprocess.check_output(["/usr/sbin/networksetup", "-listallhardwareports"], text=True)
    candidates = ([iface[1]] if iface else []) + re.findall(r"Device: (en\d+)", ports)
    for name in dict.fromkeys(candidates):
        result = subprocess.run(["/usr/sbin/ipconfig", "getifaddr", name], capture_output=True, text=True)
        if result.returncode == 0 and result.stdout.strip():
            return str(ipaddress.IPv4Address(result.stdout.strip()))
    raise SystemExit("No LAN IPv4 address found. Connect to Wi-Fi or supply --host.")


def identity(folder):
    folder.mkdir(mode=0o700, parents=True, exist_ok=True)
    cert, key, token = [folder / name for name in ("receiver.pem", "key.pem", "token")]
    if not cert.exists() or not key.exists():
        with tempfile.TemporaryDirectory(dir=folder) as tmp:
            tmp = Path(tmp)
            subprocess.run(["/usr/bin/openssl", "req", "-x509", "-newkey", "rsa:2048", "-nodes",
                            "-sha256", "-days", "3650", "-subj", "/CN=Mark local bug receiver",
                            "-keyout", str(tmp / "key"), "-out", str(tmp / "cert")],
                           check=True, stderr=subprocess.DEVNULL)
            (tmp / "key").replace(key)
            (tmp / "cert").replace(cert)
    if not token.exists():
        token.write_text(secrets.token_urlsafe(32))
    digest = hashlib.sha256(ssl.PEM_cert_to_DER_cert(cert.read_text())).hexdigest()
    return cert, key, token.read_text().strip(), digest


def validate(payload):
    if not isinstance(payload, dict) or payload.get("format") != 1:
        raise ValueError("Unsupported report format")
    rid = str(UUID(payload["id"]))
    date = datetime.fromisoformat(payload["capturedAt"].replace("Z", "+00:00"))
    if date.tzinfo is None or not isinstance(payload["notes"], str):
        raise ValueError("Invalid report header")
    for group in ("files", "before"):
        files = payload.get(group, {}) if group == "before" else payload[group]
        if not isinstance(files, dict) or not all(
            NOTE.fullmatch(k) and len(k) <= 255 and isinstance(v, str) for k, v in files.items()
        ):
            raise ValueError("Invalid notebook files")
    if not isinstance(payload["diagnostics"], dict) or not all(isinstance(v, str) for v in payload["diagnostics"].values()):
        raise ValueError("Invalid diagnostics")
    if not isinstance(payload.get("prompt", ""), str):
        raise ValueError("Invalid prompt")
    rows = [json.loads(line) for line in payload["journal"].rstrip("\n").split("\n")]
    if not rows or not all(isinstance(row, dict) for row in rows):
        raise ValueError("Invalid journal")
    return rid, date.astimezone(timezone.utc).strftime("%Y-%m-%d_%H%M%SZ"), rows


def save_report(root, payload, digest):
    rid, stamp, rows = validate(payload)
    destination = root / (stamp + "_" + rid)
    stage = Path(tempfile.mkdtemp(prefix=".receiving-", dir=root))
    try:
        # One attachment for analysis, alongside the original notebook files.
        combined = dict(payload)
        del combined["journal"]
        combined["conversation"] = rows
        with (stage / "report.json").open("w", encoding="utf-8") as stream:
            json.dump(combined, stream, indent=2, ensure_ascii=False)
            stream.write("\n")
        (stage / "notes.txt").write_text(payload["notes"], encoding="utf-8")
        (stage / "diagnostics.json").write_text(json.dumps(payload["diagnostics"], ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
        for group, dirname in (("files", "notebook"), ("before", "before-last-turn")):
            if group in payload:
                folder = stage / dirname
                folder.mkdir()
                for name, contents in payload[group].items():
                    (folder / name).write_text(contents, encoding="utf-8")
        (stage / "notebook" / "conversation.jsonl").write_text(payload["journal"], encoding="utf-8")
        if "prompt" in payload:
            (stage / "last-prompt.txt").write_text(payload["prompt"], encoding="utf-8")
        receipt = {"id": rid, "capturedAt": payload["capturedAt"], "sha256": digest}
        (stage / "receipt.json").write_text(json.dumps(receipt, indent=2) + "\n", encoding="utf-8")
        try:
            stage.rename(destination)
        except OSError:
            if not destination.is_dir():
                raise
            if json.loads((destination / "receipt.json").read_text()) != receipt:
                raise FileExistsError("Different report already exists")
        return rid
    finally:
        shutil.rmtree(stage, ignore_errors=True)


class Receiver(BaseHTTPRequestHandler):
    def do_POST(self):
        if self.path != "/reports":
            return self.send_error(404)
        auth = self.headers.get("Authorization", "")
        if not hmac.compare_digest(auth.encode(), ("Bearer " + self.server.token).encode()):
            return self.send_error(403)
        if self.headers.get_content_type() != "application/json":
            return self.send_error(415)
        try:
            length = int(self.headers.get("Content-Length", ""))
        except ValueError:
            return self.send_error(411)
        if not 0 < length <= self.server.max_bytes:
            return self.send_error(413)
        self.connection.settimeout(30)
        try:
            body = self.rfile.read(length)
            if len(body) != length:
                raise ValueError("Incomplete upload")
            rid = save_report(self.server.root, json.loads(body), hashlib.sha256(body).hexdigest())
        except (ValueError, KeyError, TypeError, AttributeError, RecursionError):
            return self.send_error(400, "Invalid report")
        except FileExistsError:
            return self.send_error(409)
        except OSError:
            return self.send_error(500, "Could not save report")
        result = json.dumps({"id": rid}).encode()
        self.send_response(200)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(result)))
        self.end_headers()
        self.wfile.write(result)


class LocalServer(ThreadingHTTPServer):
    # A slow TLS handshake must not stall every other report.
    def process_request_thread(self, request, client_address):
        try:
            request.settimeout(30)
            with self.tls.wrap_socket(request, server_side=True) as tls_socket:
                self.finish_request(tls_socket, client_address)
        except OSError:
            pass
        finally:
            self.shutdown_request(request)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--host", help="Mac LAN IPv4 address (default: detect)")
    parser.add_argument("--port", type=int, default=8765, help="default 8765; 0 selects a free port")
    parser.add_argument("--output", type=Path, default=Path.home() / "BuggedChats")
    parser.add_argument("--max-mib", type=int, default=128, help="largest accepted report in MiB")
    parser.add_argument("--config", type=Path, help="Client pairing JSON (default: receiver.json in --identity)")
    parser.add_argument("--identity", type=Path, default=Path.home() / "Library/Application Support/Mark Bug Receiver")
    args = parser.parse_args()
    if args.config is None:
        args.config = args.identity / "receiver.json"
    if args.max_mib < 1:
        parser.error("--max-mib must be positive.")
    os.umask(0o077)
    host = str(ipaddress.IPv4Address(args.host or lan_ip()))
    if host == "0.0.0.0":
        parser.error("Choose the LAN interface address for this Mac.")
    try:
        server = LocalServer((host, args.port), Receiver)
    except OSError as error:
        parser.exit(1, f"Cannot listen on {host}:{args.port}: {error}\n")
    with server:
        cert, key, token, digest = identity(args.identity)
        server.tls = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
        server.tls.minimum_version = ssl.TLSVersion.TLSv1_2
        server.tls.load_cert_chain(cert, key)
        server.token = token
        server.max_bytes = args.max_mib * 1024 * 1024
        server.root = args.output.resolve()
        server.root.mkdir(parents=True, exist_ok=True)
        endpoint = f"https://{host}:{server.server_port}/reports"
        config = json.dumps({"url": endpoint, "certificateSHA256": digest, "token": token}, indent=2) + "\n"
        args.config.parent.mkdir(parents=True, exist_ok=True)
        if not args.config.exists() or args.config.read_text() != config:
            with tempfile.NamedTemporaryFile(mode="w", dir=args.config.parent, delete=False) as tmp:
                tmp.write(config)
            Path(tmp.name).replace(args.config)
            print("Receiver configuration updated. For an address or port change, triple-tap Notes on the phone. "
                  "Build and install Mark to pair a new certificate or token.", flush=True)
        print(f"Listening at {endpoint}\nReports go to {server.root}", flush=True)
        try:
            server.serve_forever()
        except KeyboardInterrupt:
            pass


if __name__ == "__main__":
    main()
