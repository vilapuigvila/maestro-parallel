"""Live grid for parallel.sh: serves grid.html, /status, /shot?udid=… and /log?sim=…&kind=… on localhost; --summary prints the result."""
import argparse
import json
import os
import re
import subprocess
import threading
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import parse_qs, urlparse

HERE = os.path.dirname(os.path.abspath(__file__))
SHOT_TTL = 1.0
LOG_TAIL = 200_000
LOG_FILES = {"maestro": "maestro.log", "sim": "sim.log"}
ANSI = re.compile(r"\x1b\[[0-9;?]*[A-Za-z]")
FINAL_LINE = re.compile(r"^\[(Passed|Failed)\] (.+?) \(([^)]*)\)(?: \((.*)\))?\s*$")


def read(path, default=""):
    try:
        with open(path, errors="replace") as f:
            return f.read()
    except OSError:
        return default


def read_bytes(path):
    try:
        with open(path, "rb") as f:
            return f.read()
    except OSError:
        return None


def seconds(text):
    m = re.match(r"(?:(\d+)m)?\s*(?:(\d+)s)?", text.strip())
    return int(m.group(1) or 0) * 60 + int(m.group(2) or 0) if m else 0


def flow_result(path):
    """One flow's output folder from --test-output-dir: running until manifest.json exists."""
    try:
        steps = json.loads(read(os.path.join(path, "commands.json"), "[]"))
    except ValueError:
        steps = []
    metas = [s.get("metadata", {}) for s in steps]
    failed = next((m for m in metas if m.get("status") == "FAILED"), None)
    stamps = [m["timestamp"] for m in metas if "timestamp" in m]
    end = max((m.get("timestamp", 0) + m.get("duration", 0) for m in metas), default=0)
    return {"flow": os.path.basename(path), "ok": failed is None,
            "secs": round((end - min(stamps)) / 1000) if stamps else 0,
            "reason": (failed or {}).get("error", {}).get("message", "").split("\n")[0][:200]}


class Grid:
    def __init__(self, run):
        self.run = run
        self.meta = json.load(open(os.path.join(run, "sims.json")))
        self.udids = {s["udid"] for s in self.meta["sims"]}
        self.shots = {}
        self.locks = {u: threading.Lock() for u in self.udids}

    def sim_status(self, s):
        d = os.path.join(self.run, str(s["index"]))
        done = os.path.exists(os.path.join(d, "done"))
        final = [FINAL_LINE.match(line) for line in read(os.path.join(d, "maestro.log")).splitlines()]
        final = [{"flow": m.group(2), "ok": m.group(1) == "Passed", "secs": seconds(m.group(3)),
                  "reason": (m.group(4) or "")[:200]} for m in final if m]
        results, current = [], ""
        out = os.path.join(d, "out")
        runs = sorted(os.listdir(out)) if os.path.isdir(out) else []
        for stamp in runs:
            base = os.path.join(out, stamp)
            flows = [os.path.join(base, f) for f in os.listdir(base) if os.path.isdir(os.path.join(base, f))]
            for path in sorted(flows, key=lambda p: os.stat(p).st_birthtime):
                if os.path.exists(os.path.join(path, "manifest.json")):
                    results.append(flow_result(path))
                else:
                    current = os.path.basename(path)
        if done and final:
            results, current = final, ""
        return {**s, "current": current, "done": done, "results": results,
                "crashed": done and len(results) < len(s["flows"])}

    def status(self):
        started = read(os.path.join(self.run, "started")).strip()
        finished = read(os.path.join(self.run, "finished")).strip()
        return {"project": self.meta.get("project", ""), "branch": self.meta.get("branch", ""), "total": self.meta["total"], "now": int(time.time()),
                "sims": [self.sim_status(s) for s in self.meta["sims"]],
                "started": int(started) if started else None, "finished": int(finished) if finished else None}

    def summary(self):
        s = self.status()
        results = [r for sim in s["sims"] for r in sim["results"]]
        passed = sum(r["ok"] for r in results)
        failed = len(results) - passed
        missing = s["total"] - len(results)
        took = (s["finished"] or s["now"]) - (s["started"] or s["now"])
        lines = [f"{passed} passed, {failed + missing} failed, {s['total']} flows on {len(s['sims'])} simulators "
                 f"in {took // 60}m {took % 60}s" + (f" ({missing} did not run)" if missing else "")]
        lines += [f"  FAIL {r['flow']} — {r['reason']}" for r in results if not r["ok"]]
        for sim in s["sims"]:
            if sim["crashed"]:
                lines.append(f"  {sim['name']}: Maestro stopped early, see {self.run}/{sim['index']}/maestro.log")
        return "\n".join(lines)

    def log(self, index, kind, known):
        """(size, text) for the tail of one simulator's log; text is None when the file is still `known` bytes long."""
        name = LOG_FILES.get(kind)
        if name is None or index not in {s["index"] for s in self.meta["sims"]}:
            return None
        path = os.path.join(self.run, str(index), name)
        try:
            size = os.path.getsize(path)
        except OSError:
            return 0, ""
        if size == known:
            return size, None
        start = max(0, size - LOG_TAIL)
        with open(path, "rb") as f:
            f.seek(start)
            data = f.read()
        if start and b"\n" in data:
            data = data.split(b"\n", 1)[1]
        return size, ANSI.sub("", data.decode(errors="replace"))

    def shot(self, udid):
        if udid not in self.udids:
            return None
        with self.locks[udid]:
            cached = self.shots.get(udid)
            if cached and time.time() - cached[0] < SHOT_TTL:
                return cached[1]
            path = os.path.join(self.run, "shots", f"{udid}.jpg")
            os.makedirs(os.path.dirname(path), exist_ok=True)
            out = subprocess.run(["xcrun", "simctl", "io", udid, "screenshot", "--type=jpeg", path],
                                 capture_output=True, timeout=15)
            image = read_bytes(path) if out.returncode == 0 else None
            if not image:
                return cached[1] if cached else None
            self.shots[udid] = (time.time(), image)
            return image


def handler(grid):
    class Handler(BaseHTTPRequestHandler):
        def send(self, code, body, kind, headers=()):
            self.send_response(code)
            self.send_header("Content-Type", kind)
            for k, v in headers:
                self.send_header(k, v)
            self.send_header("Cache-Control", "no-store")
            self.end_headers()
            self.wfile.write(body)

        def do_GET(self):
            url = urlparse(self.path)
            if url.path == "/":
                self.send(200, read(os.path.join(HERE, "grid.html")).encode(), "text/html; charset=utf-8")
            elif url.path == "/status":
                self.send(200, json.dumps(grid.status()).encode(), "application/json")
            elif url.path == "/shot":
                image = grid.shot(parse_qs(url.query).get("udid", [""])[0])
                self.send(200, image, "image/jpeg") if image else self.send(404, b"", "text/plain")
            elif url.path == "/log":
                q = parse_qs(url.query)
                try:
                    index, known = int(q.get("sim", [""])[0]), int(q.get("since", ["-1"])[0])
                except ValueError:
                    return self.send(400, b"", "text/plain")
                result = grid.log(index, q.get("kind", [""])[0], known)
                if result is None:
                    return self.send(404, b"", "text/plain")
                size, text = result
                head = [("X-Log-Size", str(size))]
                self.send(200, text.encode(), "text/plain; charset=utf-8", head) if text is not None \
                    else self.send(204, b"", "text/plain", head)
            else:
                self.send(404, b"", "text/plain")

        def log_message(self, *args):
            pass

    return Handler


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("--run", required=True)
    parser.add_argument("--port", type=int, default=8765)
    parser.add_argument("--summary", action="store_true")
    args = parser.parse_args()
    grid = Grid(args.run)
    if args.summary:
        print(grid.summary())
    else:
        ThreadingHTTPServer(("127.0.0.1", args.port), handler(grid)).serve_forever()
