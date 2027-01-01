#!/usr/bin/env python3
"""Serves a read-only fake of the daemon's API with tidy demo data: four
tailnets with smooth throughput and a Mullvad exit node. Used for the app, website and README screenshots.

usage: scripts/demo-daemon.py [port]      (default 21099)
then:  TAILMUX_API=http://127.0.0.1:21099 TailmuxBar --snapshot docs/panel-dark.png --dark
"""

import json
import math
import sys
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

TAILNETS = [
    # name, suffix, online/peers, routes, peak bytes/s, phase
    ("work", "corp.ts.net", (14, 17), ["10.20.0.0/16 via gw", "10.30.0.0/16 via gw"], 1.5e6, 0.0),
    ("home", "tail1234.ts.net", (6, 6), ["192.168.50.0/24 via router"], 1.1e6, 1.7),
    ("lab", "lab.example.com", (9, 12), ["10.1.0.0/24 via r1", "10.2.0.0/24 via r2", "10.3.0.0/24 via r3"], 1.4e6, 3.1),
    ("staging", "tail9876.ts.net", (21, 26), [], 2.0e6, 4.4),
]

EXIT = {
    "tailnet": "home",
    "node": "se-sto-wg-001.mullvad.ts.net",
    "name": "se-sto-wg-001",
    "fqdn": "se-sto-wg-001.mullvad.ts.net",
    "online": True,
    "active": True,
    "location": {"country": "Sweden", "country_code": "SE", "city": "Stockholm", "city_code": "sto", "priority": 100},
}


def series(peak, phase, n=120):
    """A smooth, wavy throughput history, oldest first."""
    out = []
    for i in range(n):
        t = i / n * 2 * math.pi
        v = 0.5 + 0.42 * math.sin(1.5 * t + phase) + 0.06 * math.sin(11 * t + 2 * phase)
        out.append(max(0.0, v) * peak)
    return out


def status():
    return {
        "version": "1.0.0",
        "tun": {"interface": "utun7", "fake_range": "198.18.0.0/15", "dns": True, "exit_routes": True, "exit_ipv6": True},
        "exit_node": EXIT,
        "tailnets": [
            {"name": n, "enabled": True, "state": "Running", "suffix": s, "self_ips": ["100.64.0.90"],
             "peers": p, "online": o, "routes": r}
            for n, s, (o, p), r, _, _ in TAILNETS
        ],
    }


def stats():
    return {"interval_ms": 1000, "tailnets": [
        {"name": n, "enabled": True, "state": "Running", "conns": 12, "rx_total": 1 << 30, "tx_total": 1 << 26,
         "rx": series(peak, ph), "tx": series(peak / 20, ph + 1.2)}
        for n, _, _, _, peak, ph in TAILNETS
    ]}


def exit_nodes():
    node = {k: EXIT[k] for k in ("tailnet", "name", "fqdn", "online", "location")}
    nodes = [{"id": "gateway", "tailnet": "home", "name": "gateway", "fqdn": "gateway.tail1234.ts.net",
              "ips": ["100.64.0.2"], "online": True}]
    for cc, country, city, code in [
        ("au", "Australia", "Sydney", "syd"), ("br", "Brazil", "Sao Paulo", "sao"),
        ("ca", "Canada", "Toronto", "tor"), ("ca", "Canada", "Vancouver", "van"),
        ("fr", "France", "Paris", "par"), ("de", "Germany", "Berlin", "ber"),
        ("de", "Germany", "Frankfurt", "fra"), ("jp", "Japan", "Tokyo", "tyo"),
        ("nl", "Netherlands", "Amsterdam", "ams"), ("no", "Norway", "Oslo", "osl"),
        ("sg", "Singapore", "Singapore", "sin"), ("es", "Spain", "Madrid", "mad"),
        ("se", "Sweden", "Gothenburg", "got"), ("se", "Sweden", "Stockholm", "sto"),
        ("ch", "Switzerland", "Zurich", "zrh"), ("gb", "United Kingdom", "London", "lon"),
        ("us", "United States", "Chicago", "chi"), ("us", "United States", "New York", "nyc"),
        ("us", "United States", "Seattle", "sea"),
    ]:
        for i in range(1, 4):
            name = f"{cc}-{code}-wg-{i:03}"
            nodes.append(dict(node, id=name, name=name, fqdn=name + ".mullvad.ts.net", mullvad=True,
                              selected=name == EXIT["name"], location={"country": country, "country_code": cc.upper(),
                                                                      "city": city, "city_code": code}))
    return {"current": EXIT, "nodes": nodes}


DEVICES = [
    ("db", "linux"), ("gateway", "linux"), ("atlas", "macOS"), ("grafana", "linux"), ("storage", "freebsd"),
    ("media", "linux"), ("phone", "iOS"), ("desktop", "windows"), ("tablet", "android"), ("laptop", "macOS"),
]


def peers():
    result = []
    for tailnet, suffix, (online, total), routes, _, _ in TAILNETS:
        for i in range(total):
            name, system = DEVICES[i] if i < len(DEVICES) else (f"worker-{i:02}", "linux")
            peer = {"tailnet": tailnet, "name": name, "alias": f"{name}.{tailnet}", "fqdn": f"{name}.{suffix}",
                    "ips": [f"100.64.0.{i + 1}"], "online": i < online, "os": system,
                    "routes": [r.split(" via ")[0] for r in routes] if i == 1 else []}
            if i >= online:
                peer["last_seen"] = int(time.time()) - 7000 * (i - online + 1) ** 3
            result.append(peer)
    return result


LOGS = [
    "09:14:00 starting tailmux",
    "09:14:01 work connected",
    "09:14:02 home connected",
    "09:14:03 lab connected",
    "09:14:05 staging connected",
    "09:14:07 DNS listening on 127.0.0.1:1053",
    "09:14:12 connect db.work:5432 via work",
    "09:14:15 socks media.home:443 via home",
    "09:14:20 connect atlas.lab:22 via lab",
    "09:14:23 connect db.staging:5432",
    "09:14:24 socks grafana.work:443",
    "09:14:29 connect db.home:22 via home",
    "09:14:32 connect atlas.work:22 via work",
    "09:14:39 socks storage.lab:443 via lab",
]


ROUTES = {
    "/status": status,
    "/stats": stats,
    "/exit-nodes": exit_nodes,
    "/peers": peers,
    "/logs": lambda: LOGS,
    "/config": lambda: {"path": "/opt/homebrew/etc/tailmux/config.json", "state_dir": "/opt/homebrew/var/lib/tailmux", "config": {"hostname": "studio", "tun": {"enabled": True}}},
}


class Handler(BaseHTTPRequestHandler):
    def log_message(self, *args):
        pass

    def do_GET(self):
        f = ROUTES.get(self.path.split("?")[0])
        if f is None:
            self.send_error(404)
            return
        body = json.dumps(f()).encode()
        self.send_response(200)
        self.send_header("Content-Type", "application/json")
        self.end_headers()
        self.wfile.write(body)


if __name__ == "__main__":
    port = int(sys.argv[1]) if len(sys.argv) > 1 else 21099
    ThreadingHTTPServer(("127.0.0.1", port), Handler).serve_forever()
