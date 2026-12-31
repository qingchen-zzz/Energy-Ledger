#!/usr/bin/env python3
"""Local HTTP bridge for driving the iOS Simulator on a remote Mac."""
import json
import os
import subprocess
import threading
import time
import urllib.parse
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

BUNDLE = "com.energyledger.app"
SHOT = "/tmp/el_live_shot.png"
LOCK = threading.Lock()

PAGE = b"""<!doctype html><html><head><meta charset="utf-8"><title>Energy Ledger Live</title>
<style>html,body{margin:0;background:#0b0b0f;height:100%}
img{display:block;height:100vh;max-width:100vw;margin:auto;object-fit:contain}</style></head>
<body><img id="s" src="/shot.png"><script>
function refresh(){document.getElementById('s').src='/shot.png?t='+Date.now();}
setInterval(refresh,1500);
</script></body></html>"""


def run(cmd, timeout=300):
    try:
        p = subprocess.run(cmd, shell=True, capture_output=True, text=True, timeout=timeout)
        return {"rc": p.returncode, "out": (p.stdout or "")[-12000:], "err": (p.stderr or "")[-6000:]}
    except subprocess.TimeoutExpired:
        return {"rc": 124, "out": "", "err": "TIMEOUT"}


def send(handler, code, data, ctype="application/json; charset=utf-8"):
    if isinstance(data, str):
        data = data.encode("utf-8")
    handler.send_response(code)
    handler.send_header("Content-Type", ctype)
    handler.send_header("Cache-Control", "no-store")
    handler.send_header("Access-Control-Allow-Origin", "*")
    handler.send_header("Access-Control-Allow-Headers", "Content-Type")
    handler.send_header("Access-Control-Allow-Methods", "GET,POST,OPTIONS")
    handler.end_headers()
    handler.wfile.write(data)


class Handler(BaseHTTPRequestHandler):
    def log_message(self, fmt, *args):
        pass

    def do_OPTIONS(self):
        send(self, 204, b"")

    def do_GET(self):
        path = urllib.parse.urlparse(self.path).path
        if path == "/":
            send(self, 200, PAGE, "text/html; charset=utf-8")
            return
        if path == "/health":
            send(self, 200, {"ok": True, "time": time.time()})
            return
        if path == "/shot.png":
            with LOCK:
                r = run("xcrun simctl io booted screenshot " + SHOT, timeout=90)
                if r["rc"] != 0 or not os.path.exists(SHOT):
                    send(self, 500, r)
                    return
                try:
                    with open(SHOT, "rb") as f:
                        send(self, 200, f.read(), "image/png")
                except Exception as e:
                    send(self, 500, {"error": str(e)})
            return
        if path == "/status":
            send(self, 200, {
                "xcode": run("xcodebuild -version", 30),
                "devices": run("xcrun simctl list devices available", 60),
                "booted": run("xcrun simctl list devices booted", 60),
            })
            return
        send(self, 404, {"error": "not found"})

    def do_POST(self):
        try:
            n = int(self.headers.get("Content-Length", 0))
            d = json.loads(self.rfile.read(n) or b"{}")
        except Exception as e:
            send(self, 400, {"error": str(e)})
            return
        action = str(d.get("action", ""))
        arg = d.get("arg", "")
        env = d.get("env", [])

        allowed_prefix = (
            "xcrun ", "xcodebuild ", "git ", "python3 ", "ls ", "cat ",
            "cp ", "mkdir ", "defaults ", "open ", "curl ", "unzip ", "tar ",
        )
        with LOCK:
            if action == "cmd":
                cmd = str(arg)
                if not any(cmd.startswith(p) for p in allowed_prefix):
                    send(self, 403, {"error": "command not allowed"})
                    return
                send(self, 200, run(cmd, int(d.get("timeout", 600))))
                return
            if action == "boot":
                udid = str(arg or "booted")
                if udid == "booted":
                    send(self, 200, run("xcrun simctl list devices booted", 30))
                else:
                    send(self, 200, run("xcrun simctl bootstatus " + udid + " -b", 300))
                return
            if action == "shutdown":
                send(self, 200, run("xcrun simctl shutdown all", 90))
                return
            if action == "install":
                send(self, 200, run("xcrun simctl install booted " + str(arg), 180))
                return
            if action == "terminate":
                send(self, 200, run("xcrun simctl terminate booted " + BUNDLE, 90))
                return
            if action == "launch":
                envs = " ".join(str(x) for x in env)
                send(self, 200, run("xcrun simctl launch booted " + BUNDLE + (" " + envs if envs else ""), 90))
                return
            if action == "appearance":
                if arg not in ("light", "dark"):
                    send(self, 400, {"error": "appearance must be light or dark"})
                    return
                send(self, 200, run("xcrun simctl ui booted appearance " + arg, 60))
                return
        send(self, 400, {"error": "unknown action"})


if __name__ == "__main__":
    srv = ThreadingHTTPServer(("127.0.0.1", 8765), Handler)
    print("bridge listening on 127.0.0.1:8765", flush=True)
    srv.serve_forever()
