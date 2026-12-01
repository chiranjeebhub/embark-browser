#!/usr/bin/env python3
"""Compares Embark with Chrome (or any Chromium browser) on this Mac.

Every test runs each browser the same way, from outside the browser, so the numbers are fair:

  launch       time from launching the app until a local test page has loaded
  memory       memory of all the browser's processes with the same sites open
  pageload     load time and request count for a list of sites (ads and trackers included)
  speedometer  Speedometer 3.1 score (page and JavaScript speed)
  jetstream    JetStream 2.2 score (JavaScript speed)
  tabs         Embark's own tab switch times, from the log EMBARK_PERF_LOG writes
  all          everything above except tabs, for every browser given, as a Markdown table

Both browsers run with a fresh, throwaway profile (your own tabs and logins are untouched)
and are quit first. Uses only the Python that ships with macOS. See docs/BENCHMARKS.md.

  scripts/bench/bench.py all --browser /Applications/Embark.app --browser "/Applications/Google Chrome.app"
"""

import argparse
import base64
import datetime
import http.server
import json
import os
import plistlib
import shutil
import socket
import statistics
import struct
import subprocess
import sys
import tempfile
import threading
import time
import urllib.request

HERE = os.path.dirname(os.path.abspath(__file__))
EMBARK_ID = "dev.embark.browser"
SPEEDOMETER_URL = "https://browserbench.org/Speedometer3.1/?startAutomatically=true"
JETSTREAM_URL = "https://browserbench.org/JetStream2.2/"


# MARK: - Browsers


class Browser:
    """One browser app, launched with a throwaway profile and, when asked, the DevTools port."""

    def __init__(self, path):
        self.path = os.path.abspath(path.rstrip("/"))
        with open(os.path.join(self.path, "Contents", "Info.plist"), "rb") as f:
            info = plistlib.load(f)
        self.bundle_id = info["CFBundleIdentifier"]
        self.name = info.get("CFBundleDisplayName") or info.get("CFBundleName") or os.path.basename(self.path)
        self.is_embark = self.bundle_id == EMBARK_ID
        self.profile = None
        self.port = None
        self._saved_little_windows = None

    def processes(self):
        """(pid, rss in KB) of every process running from inside the app bundle."""
        out = subprocess.run(["ps", "-axo", "pid=,rss=,args="], capture_output=True, text=True).stdout
        found = []
        for line in out.splitlines():
            parts = line.strip().split(None, 2)
            if len(parts) == 3 and parts[2].startswith(self.path + "/"):
                found.append((int(parts[0]), int(parts[1])))
        return found

    def quit(self):
        if not self.processes():
            return
        subprocess.run(["osascript", "-e", f'tell application id "{self.bundle_id}" to quit'], capture_output=True)
        deadline = time.time() + 30
        while self.processes() and time.time() < deadline:
            time.sleep(0.25)
        for pid, _ in self.processes():
            try:
                os.kill(pid, 9)
            except ProcessLookupError:
                pass
        time.sleep(1)

    def launch(self, urls=(), debugging=False):
        """Starts the app with a new empty profile and opens `urls`. Returns the time just
        before launching."""
        self.quit()
        self.profile = tempfile.mkdtemp(prefix=f"bench-{self.bundle_id}-")
        self.port = free_port() if debugging else None
        command = ["open", "-n", "-F"]
        if self.is_embark:
            # Links from other apps open in the front window's space instead of Little windows.
            self._saved_little_windows = read_default(EMBARK_ID, "opensLinksInLittleWindow")
            subprocess.run(["defaults", "write", EMBARK_ID, "opensLinksInLittleWindow", "-bool", "NO"])
            # The ad and tracker list Embark already downloaded, so blocking works from the
            # first page instead of after the fresh profile fetches its own.
            saved_list = os.path.expanduser("~/Library/Application Support/Embark/Blocklist.txt")
            if os.path.exists(saved_list):
                shutil.copy(saved_list, os.path.join(self.profile, "Blocklist.txt"))
            command += ["--env", f"EMBARK_DATA_DIR={self.profile}"]
            if self.port:
                command += ["--env", f"EMBARK_REMOTE_DEBUGGING_PORT={self.port}"]
            command += ["-a", self.path] + list(urls)
        else:
            args = [f"--user-data-dir={self.profile}", "--no-first-run", "--no-default-browser-check"]
            if self.port:
                args.append(f"--remote-debugging-port={self.port}")
            command += ["-a", self.path, "--args"] + args + list(urls)
        start = time.time()
        subprocess.run(command, check=True)
        if self.port:
            wait_for(lambda: devtools_targets(self.port) is not None, 60, f"{self.name} DevTools port")
        return start

    def open_urls(self, urls):
        """Opens more tabs in the running app."""
        for url in urls:
            subprocess.run(["open", "-a", self.path, url])
            time.sleep(0.5)

    def close(self):
        self.quit()
        if self._saved_little_windows is not None:
            value = self._saved_little_windows
            if value == "":
                subprocess.run(["defaults", "delete", EMBARK_ID, "opensLinksInLittleWindow"], capture_output=True)
            else:
                subprocess.run(["defaults", "write", EMBARK_ID, "opensLinksInLittleWindow", "-bool",
                                "YES" if value == "1" else "NO"])
            self._saved_little_windows = None
        if self.profile:
            shutil.rmtree(self.profile, ignore_errors=True)
            self.profile = None


def read_default(domain, key):
    result = subprocess.run(["defaults", "read", domain, key], capture_output=True, text=True)
    return result.stdout.strip() if result.returncode == 0 else ""


def free_port():
    with socket.socket() as s:
        s.bind(("127.0.0.1", 0))
        return s.getsockname()[1]


def wait_for(check, timeout, what):
    deadline = time.time() + timeout
    while time.time() < deadline:
        if check():
            return
        time.sleep(0.25)
    raise TimeoutError(f"Timed out waiting for {what}")


# MARK: - Local test pages


class TestServer:
    """Serves /launch (reports when it has loaded) and /start (a blank page to drive over
    DevTools) on 127.0.0.1."""

    def __init__(self):
        self.loaded = {}
        self.event = threading.Event()
        server = self

        class Handler(http.server.BaseHTTPRequestHandler):
            def do_GET(self):
                if self.path.startswith("/loaded"):
                    server.loaded[self.path.split("=", 1)[-1]] = time.time()
                    server.event.set()
                    body = b""
                else:
                    token = self.path.split("?", 1)[-1]
                    body = (f"<!doctype html><title>bench</title><p>bench {token}</p>"
                            f"<script>addEventListener('load', () => fetch('/loaded?t={token}'))</script>").encode()
                self.send_response(200)
                self.send_header("Content-Type", "text/html")
                self.send_header("Cache-Control", "no-store")
                self.send_header("Content-Length", str(len(body)))
                self.end_headers()
                self.wfile.write(body)

            def log_message(self, *args):
                pass

        self.httpd = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Handler)
        self.port = self.httpd.server_address[1]
        threading.Thread(target=self.httpd.serve_forever, daemon=True).start()

    def url(self, path, token):
        return f"http://127.0.0.1:{self.port}/{path}?{token}"

    def wait_loaded(self, token, timeout):
        deadline = time.time() + timeout
        while token not in self.loaded:
            left = deadline - time.time()
            if left <= 0:
                raise TimeoutError("The test page never loaded")
            self.event.wait(left)
            self.event.clear()
        return self.loaded[token]

    def stop(self):
        self.httpd.shutdown()


# MARK: - DevTools protocol


def devtools_targets(port):
    try:
        with urllib.request.urlopen(f"http://127.0.0.1:{port}/json/list", timeout=2) as response:
            return json.load(response)
    except OSError:
        return None


class DevTools:
    """A minimal WebSocket client for one page's DevTools endpoint (standard library only)."""

    def __init__(self, ws_url):
        host_port, path = ws_url[len("ws://"):].split("/", 1)
        host, port = host_port.split(":")
        self.sock = socket.create_connection((host, int(port)), timeout=30)
        key = base64.b64encode(os.urandom(16)).decode()
        self.sock.sendall((f"GET /{path} HTTP/1.1\r\nHost: {host_port}\r\nUpgrade: websocket\r\n"
                           f"Connection: Upgrade\r\nSec-WebSocket-Key: {key}\r\nSec-WebSocket-Version: 13\r\n\r\n").encode())
        response = b""
        while b"\r\n\r\n" not in response:
            chunk = self.sock.recv(4096)
            if not chunk:
                raise ConnectionError("DevTools closed the connection")
            response += chunk
        if b" 101 " not in response.split(b"\r\n", 1)[0]:
            raise ConnectionError(response.split(b"\r\n", 1)[0].decode())
        self.buffer = response.split(b"\r\n\r\n", 1)[1]
        self.next_id = 0

    def _recv_exact(self, n):
        while len(self.buffer) < n:
            chunk = self.sock.recv(65536)
            if not chunk:
                raise ConnectionError("DevTools closed the connection")
            self.buffer += chunk
        data, self.buffer = self.buffer[:n], self.buffer[n:]
        return data

    def _recv_message(self):
        message = b""
        while True:
            first, second = self._recv_exact(2)
            length = second & 0x7F
            if length == 126:
                length = struct.unpack(">H", self._recv_exact(2))[0]
            elif length == 127:
                length = struct.unpack(">Q", self._recv_exact(8))[0]
            payload = self._recv_exact(length)
            opcode = first & 0x0F
            if opcode == 8:
                raise ConnectionError("DevTools closed the connection")
            if opcode in (0, 1, 2):
                message += payload
                if first & 0x80:
                    return json.loads(message)

    def call(self, method, **params):
        self.next_id += 1
        payload = json.dumps({"id": self.next_id, "method": method, "params": params}).encode()
        mask = os.urandom(4)
        header = bytes([0x81])
        if len(payload) < 126:
            header += bytes([0x80 | len(payload)])
        elif len(payload) < 65536:
            header += bytes([0x80 | 126]) + struct.pack(">H", len(payload))
        else:
            header += bytes([0x80 | 127]) + struct.pack(">Q", len(payload))
        masked = bytes(b ^ mask[i % 4] for i, b in enumerate(payload))
        self.sock.sendall(header + mask + masked)
        while True:
            message = self._recv_message()
            if message.get("id") == self.next_id:
                if "error" in message:
                    raise RuntimeError(f"{method}: {message['error']}")
                return message.get("result", {})

    def evaluate(self, expression):
        result = self.call("Runtime.evaluate", expression=expression, returnByValue=True, awaitPromise=True)
        return result.get("result", {}).get("value")

    def navigate(self, url, timeout=60):
        """Loads `url` and waits for its load event. A marker on the old page tells it apart
        from the new one, so a "complete" from the page being left isn't mistaken for it."""
        try:
            self.evaluate("window.__benchPreviousPage = true")
        except (RuntimeError, ConnectionError):
            pass
        self.call("Page.navigate", url=url)
        deadline = time.time() + timeout
        while time.time() < deadline:
            time.sleep(0.25)
            try:
                if self.evaluate("!window.__benchPreviousPage && document.readyState === 'complete'"):
                    return True
            except (RuntimeError, ConnectionError):
                pass
        return False

    def close(self):
        self.sock.close()


def visible_page(browser, server):
    """Opens a blank local page in a front tab and connects to it. Benchmarks must run in a
    visible tab, since hidden ones are throttled."""
    token = f"start-{time.time_ns()}"
    browser.open_urls([server.url("start", token)])
    page = {}

    def find():
        for target in devtools_targets(browser.port) or []:
            if target.get("type") == "page" and token in target.get("url", ""):
                page.update(target)
                return True
        return False

    wait_for(find, 30, "the test tab")
    return DevTools(page["webSocketDebuggerUrl"])


# MARK: - Tests


def test_launch(browser, server, runs):
    times = []
    for i in range(runs):
        token = f"launch-{i}-{time.time_ns()}"
        start = browser.launch([server.url("launch", token)])
        loaded = server.wait_loaded(token, 120)
        times.append((loaded - start) * 1000)
        print(f"  {browser.name} launch {i + 1}/{runs}: {times[-1]:.0f} ms", flush=True)
        browser.close()
        time.sleep(2)
    return {"launch_ms_median": statistics.median(times), "launch_ms_min": min(times), "launch_runs": times}


def test_memory(browser, sites, settle):
    browser.launch()
    time.sleep(5)
    browser.open_urls(sites)
    print(f"  {browser.name}: {len(sites)} sites open, settling {settle}s", flush=True)
    time.sleep(settle)
    processes = browser.processes()
    total_mb = sum(rss for _, rss in processes) / 1024
    browser.close()
    return {"memory_mb": total_mb, "memory_processes": len(processes), "memory_sites": len(sites)}


def test_pageload(browser, server, sites):
    browser.launch(debugging=True)
    page = visible_page(browser, server)
    # Browsers keep only 250 resource entries by default; busy pages make more requests.
    page.call("Page.enable")
    page.call("Page.addScriptToEvaluateOnNewDocument", source="performance.setResourceTimingBufferSize(100000)")
    results = []
    for url in sites:
        row = {"url": url}
        for attempt in ("cold", "warm"):
            ok = page.navigate(url, timeout=60)
            time.sleep(2)  # let late requests (ads, analytics) start
            stats = page.evaluate("""(() => {
              const nav = performance.getEntriesByType('navigation')[0] || {};
              const res = performance.getEntriesByType('resource');
              return {load: nav.loadEventEnd || null, requests: res.length + 1,
                      kb: Math.round(res.reduce((t, r) => t + (r.transferSize || 0), nav.transferSize || 0) / 1024)};
            })()""") if ok else None
            # Some sites answer automated visits with a near-empty stub page (a bot check or
            # consent wall). That isn't the site loading, so it doesn't count as a load.
            if stats and stats.get("requests", 0) < 15:
                stats = dict(stats, load=None, stub=True)
            row[attempt] = stats
        results.append(row)
        cold = row["cold"]
        print(f"  {browser.name} {url}: " + (f"{cold['load']:.0f} ms, {cold['requests']} requests" if cold and cold.get("load")
                                            else "did not finish loading in 60 s"), flush=True)
    page.close()
    browser.close()
    loads = [r["cold"]["load"] for r in results if r["cold"] and r["cold"]["load"]]
    requests = [r["cold"]["requests"] for r in results if r["cold"]]
    return {"pageload_ms_median": statistics.median(loads) if loads else None,
            "pageload_requests_total": sum(requests), "pageload_sites": results}


def test_speedometer(browser, server):
    browser.launch(debugging=True)
    page = visible_page(browser, server)
    page.navigate(SPEEDOMETER_URL)
    print(f"  {browser.name}: running Speedometer 3.1 (a few minutes, keep the window in front)", flush=True)
    score = None
    deadline = time.time() + 900
    while time.time() < deadline and score is None:
        time.sleep(5)
        text = page.evaluate("document.querySelector('#result-number')?.textContent || ''")
        if text and text.strip():
            score = float(text.strip())
    page.close()
    browser.close()
    return {"speedometer": score}


def test_jetstream(browser, server):
    browser.launch(debugging=True)
    page = visible_page(browser, server)
    page.navigate(JETSTREAM_URL)
    time.sleep(3)
    # Not awaited: start() resolves only when the whole run is over.
    page.evaluate("typeof JetStream !== 'undefined' && (JetStream.start(), true)")
    print(f"  {browser.name}: running JetStream 2.2 (a few minutes, keep the window in front)", flush=True)
    score = None
    deadline = time.time() + 1200
    while time.time() < deadline and score is None:
        time.sleep(5)
        text = page.evaluate("document.querySelector('#result-summary .score')?.textContent || ''")
        if text and text.strip():
            score = float(text.strip().split()[0])
    page.close()
    browser.close()
    return {"jetstream": score}


def summarize_tabs(log_path):
    times = []
    with open(log_path) as f:
        for line in f:
            try:
                entry = json.loads(line)
            except ValueError:
                continue
            if entry.get("name") == "tab.switch":
                times.append(entry["ms"])
    if not times:
        print("No tab switches in the log yet. Launch Embark with EMBARK_PERF_LOG set and click between tabs.")
        return
    times.sort()
    p95 = times[min(len(times) - 1, int(len(times) * 0.95))]
    print(f"Tab switches: {len(times)}  median {statistics.median(times):.1f} ms  p95 {p95:.1f} ms  worst {times[-1]:.1f} ms")


# MARK: - Report


def compare_page_loads(results):
    """Page load numbers over only the sites every browser finished, so a site one browser
    timed out on doesn't count against the other."""
    rows = {name: {r["url"]: r["cold"] for r in data.get("pageload_sites", [])} for name, data in results.items()}
    rows = {name: sites for name, sites in rows.items() if sites}
    if not rows:
        return
    finished = set.intersection(*[{url for url, cold in sites.items() if cold and cold.get("load")}
                                  for sites in rows.values()])
    for name, sites in rows.items():
        loads = [sites[url]["load"] for url in finished]
        results[name]["pageload_ms_median"] = statistics.median(loads) if loads else None
        results[name]["pageload_requests_total"] = sum(sites[url]["requests"] for url in finished) if finished else None
        results[name]["pageload_compared_sites"] = len(finished)
        results[name]["pageload_timeouts"] = sum(1 for cold in sites.values() if not (cold and cold.get("load")))


ROWS = [
    ("Launch to first page (median, ms)", "launch_ms_median", "lower"),
    ("Memory, all processes (MB)", "memory_mb", "lower"),
    ("Processes", "memory_processes", "lower"),
    ("Page load (median, ms)", "pageload_ms_median", "lower"),
    ("Requests on test sites", "pageload_requests_total", "lower"),
    ("Sites compared (all browsers loaded)", "pageload_compared_sites", "none"),
    ("Sites that didn't load in 60 s", "pageload_timeouts", "none"),
    ("Speedometer 3.1", "speedometer", "higher"),
    ("JetStream 2.2", "jetstream", "higher"),
]


def report(results):
    names = list(results)
    lines = ["| Test | " + " | ".join(names) + " |", "|---|" + "---|" * len(names)]
    for label, key, better in ROWS:
        values = [results[n].get(key) for n in names]
        if all(v is None for v in values):
            continue
        present = [v for v in values if v is not None]
        best = None if better == "none" else (min if better == "lower" else max)(present)
        cells = []
        for v in values:
            text = "n/a" if v is None else (f"{v:.1f}" if isinstance(v, float) and v < 100 else f"{v:,.0f}")
            cells.append(f"**{text}**" if v == best and len(present) > 1 else text)
        lines.append(f"| {label} | " + " | ".join(cells) + " |")
    return "\n".join(lines)


def read_sites(path):
    with open(path) as f:
        return [line.strip() for line in f if line.strip() and not line.startswith("#")]


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("test", choices=["launch", "memory", "pageload", "speedometer", "jetstream", "tabs", "all"])
    parser.add_argument("--browser", action="append", default=[], help="path to an app; repeat to compare")
    parser.add_argument("--runs", type=int, default=10, help="launches to time (default 10)")
    parser.add_argument("--sites", default=os.path.join(HERE, "sites.txt"), help="sites for memory")
    parser.add_argument("--load-sites", default=os.path.join(HERE, "ad-heavy-sites.txt"), help="sites for pageload")
    parser.add_argument("--settle", type=int, default=60, help="seconds to wait before measuring memory")
    parser.add_argument("--log", help="EMBARK_PERF_LOG file, for the tabs test")
    parser.add_argument("--out", default=os.path.join(HERE, "results"), help="folder for the results")
    args = parser.parse_args()

    if args.test == "tabs":
        if not args.log:
            parser.error("tabs needs --log, the file EMBARK_PERF_LOG pointed to")
        summarize_tabs(args.log)
        return
    if not args.browser:
        args.browser = ["/Applications/Embark.app", "/Applications/Google Chrome.app"]
    browsers = [Browser(path) for path in args.browser]
    tests = ["launch", "memory", "pageload", "speedometer", "jetstream"] if args.test == "all" else [args.test]

    print("Each browser is quit before its tests and runs with a throwaway profile.")
    server = TestServer()
    results = {b.name: {} for b in browsers}
    try:
        for test in tests:
            print(f"\n== {test}", flush=True)
            for browser in browsers:
                try:
                    if test == "launch":
                        results[browser.name].update(test_launch(browser, server, args.runs))
                    elif test == "memory":
                        results[browser.name].update(test_memory(browser, read_sites(args.sites), args.settle))
                    elif test == "pageload":
                        results[browser.name].update(test_pageload(browser, server, read_sites(args.load_sites)))
                    elif test == "speedometer":
                        results[browser.name].update(test_speedometer(browser, server))
                    elif test == "jetstream":
                        results[browser.name].update(test_jetstream(browser, server))
                except Exception as error:  # keep going with the other browsers and tests
                    print(f"  {browser.name} {test} failed: {error}", file=sys.stderr, flush=True)
                finally:
                    browser.close()
    finally:
        server.stop()

    compare_page_loads(results)
    table = report(results)
    print("\n" + table)
    os.makedirs(args.out, exist_ok=True)
    stamp = datetime.datetime.now().strftime("%Y-%m-%d-%H%M")
    machine = subprocess.run(["sysctl", "-n", "machdep.cpu.brand_string"], capture_output=True, text=True).stdout.strip()
    with open(os.path.join(args.out, f"{stamp}.json"), "w") as f:
        json.dump({"machine": machine, "results": results}, f, indent=2)
    with open(os.path.join(args.out, f"{stamp}.md"), "w") as f:
        f.write(f"# Benchmarks {stamp}\n\n{machine}\n\n{table}\n")
    print(f"\nSaved to {args.out}/{stamp}.md and .json")


if __name__ == "__main__":
    main()
