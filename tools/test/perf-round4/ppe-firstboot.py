#!/usr/bin/env python3
"""Run from the wired LAN client after booting the dedicated PPE image."""

import argparse
import fcntl
import ipaddress
import os
import secrets
import shlex
import socket
import ssl
import subprocess
import sys
import time
import urllib.error
import urllib.request
from pathlib import Path

REPO = Path(__file__).resolve().parents[3]
GUARD = """#!/bin/sh
sleep 90
[ -e "$1/done" ] && exit 0
nft delete table inet "$2" 2>/dev/null
reboot -f
"""


def check(box, ssh, http_url):
    def router(cmd, stdin=None):
        return subprocess.run(ssh + [cmd], input=stdin, text=True, check=True,
                              capture_output=True, timeout=12).stdout

    subprocess.run(["ping", "-n", "-c", "3", "-W", "2", box],
                   check=True, timeout=10)
    router('test -f /tmp/g2425g-boot-healthy && '
           'grep -qx RELEASE=dev-ppe-recover /etc/g2425g-release && '
           'test "$(cat /sys/module/econet_eth/parameters/en75_ppe)" = Y')
    print("LAN, SSH, boot health and PPE module checks passed", flush=True)

    subprocess.run(["nslookup", "openwrt.org", box], stdout=subprocess.DEVNULL,
                   check=True, timeout=10)
    tls = ssl._create_unverified_context()  # LuCI uses a locally generated certificate.
    try:
        response = urllib.request.urlopen(http_url, context=tls, timeout=10)
    except urllib.error.HTTPError as error:
        if error.code != 403:
            raise
        response = error  # LuCI uses 403 when it renders its login form.
    with response:
        page = response.read(262144)
        if b"luci_username" not in page or b"luci_password" not in page:
            raise RuntimeError("LuCI login page did not load")
    print("DNS and LuCI checks passed", flush=True)

    router("test -r /proc/net/nf_conntrack && "
           'test "$(uci get firewall.@defaults[0].flow_offloading)" = 1 && '
           'test "$(uci get firewall.@defaults[0].flow_offloading_hw)" = 1 && '
           "nft list flowtable inet fw4 ft | grep -q 'flags offload' && "
           """nft list chain inet fw4 forward | grep -Eq 'flow (add|offload) @ft' && """
           """asterisk -rx 'core show channels' | grep -x '0 active calls'""")

    with socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as source, \
            socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as sink:
        source.connect((box, 53))
        client, sport = source.getsockname()
        if ipaddress.IPv4Address(client) not in ipaddress.IPv4Network(f"{box}/24", strict=False):
            raise RuntimeError("run from a wired client on the router's LAN subnet")
        router(f"ip route get {client} | grep -q ' dev br-lan '")
        sink.bind((client, 0))
        sink.settimeout(0.15)
        source.settimeout(0.15)
        dport = sink.getsockname()[1]
        test_port = 49152 + secrets.randbelow(16384)
        source.connect((box, test_port))
        table = f"perf4_ppe_{secrets.token_hex(4)}"
        temp = router("mktemp -d /tmp/perf4-ppe.XXXXXX").strip()
        cleanup = f"nft delete table inet {table}"
        try:
            router(f"cat > {temp}/guard", GUARD)
            router(f"start-stop-daemon -S -b -m -p {temp}/pid -x /bin/sh -- "
                   f"{temp}/guard {temp} {table} && "
                   f"kill -0 \"$(cat {temp}/pid)\"")
            # The stock fw4 forward hook adds the flow to its own table.
            # This fixture adds only the exact UDP tuple's NAT rules.
            rules = f"""table inet {table} {{
    chain pre {{
        type nat hook prerouting priority dstnat - 5; policy accept;
        iifname "br-lan" ip saddr {client} ip daddr {box} udp sport {sport} udp dport {test_port} dnat ip to {client}:{dport}
    }}
    chain post {{
        type nat hook postrouting priority srcnat - 5; policy accept;
        oifname "br-lan" ip saddr {client} ip daddr {client} udp sport {sport} udp dport {dport} masquerade
    }}
}}
"""
            router("nft -f -", rules)
            payload = secrets.token_bytes(48)
            # A stateful firewall on this PC drops the hairpinned datagram,
            # which arrives unsolicited from box:sport. Create the flow, then
            # send one datagram from the sink along its reply direction so the
            # PC's own conntrack treats both directions as established.
            source.send(payload)
            time.sleep(0.05)
            sink.sendto(b"punch", (box, sport))
            time.sleep(0.05)
            replies = 0
            deadline = time.monotonic() + 5
            while time.monotonic() < deadline:
                source.send(payload)
                try:
                    packet, address = sink.recvfrom(256)
                    if packet == payload and address[0] == box:
                        sink.sendto(packet, address)
                    replies += source.recv(256) == payload
                except TimeoutError:
                    pass
                time.sleep(0.002)
            match = f"src={client} dst={box} sport={sport} dport={test_port}"
            entries = router("cat /proc/net/nf_conntrack")
            offloaded = any(match in line and "[HW_OFFLOAD]" in line
                            for line in entries.splitlines())
            if replies == 0 or not offloaded:
                raise RuntimeError(f"{replies} UDP replies, HW_OFFLOAD={offloaded}")
            print(f"fw4 hairpin passed with {replies} UDP replies and HW_OFFLOAD", flush=True)
        finally:
            router(f"set -e; if nft list table inet {table} >/dev/null 2>&1; "
                   f"then {cleanup}; fi; touch {temp}/done; "
                   f"if [ -r {temp}/pid ]; then pid=$(cat {temp}/pid); "
                   "kill \"$pid\" 2>/dev/null || true; "
                   "for attempt in 1 2 3 4 5; do "
                   "kill -0 \"$pid\" 2>/dev/null || break; sleep 1; done; "
                   "if kill -0 \"$pid\" 2>/dev/null; then exit 1; fi; fi; "
                   f"rm -rf {temp}")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--box", default="192.168.1.254")
    parser.add_argument("--luci-url")
    parser.add_argument("--ssh", default=os.getenv("BOX_SSH"),
                        help="SSH command or wrapper targeting the box")
    args = parser.parse_args()
    box = str(ipaddress.IPv4Address(args.box))
    ssh = shlex.split(args.ssh) if args.ssh else [
        "ssh", "-o", "BatchMode=yes", "-o", "ConnectTimeout=5", f"root@{box}",
    ]
    with (REPO / ".box.lock").open("a") as lock:
        try:
            fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError:
            sys.exit("The router is in use. Retry when the shared box lock is free.")
        check(box, ssh, args.luci_url or f"https://{box}/cgi-bin/luci/")


if __name__ == "__main__":
    try:
        main()
    except subprocess.CalledProcessError as error:
        sys.exit(f"Router check failed: {error.stderr or error}")
    except (OSError, RuntimeError, ValueError, subprocess.TimeoutExpired) as error:
        sys.exit(str(error))
