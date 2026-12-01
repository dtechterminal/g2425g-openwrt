#!/usr/bin/env python3
"""Watch the G-2425G across a slot-B test boot.

Polls 192.168.1.254:22 once a second and logs every change of SSH banner
(stock = dropbear_2020.81, OpenWrt = "SSH-2.0-dropbear", version hidden), with
timestamps relative to start. While OpenWrt answers, it touches
/tmp/keepalive over SSH (key auth) every KEEPALIVE seconds so the
on-device deadman does not reboot it, and saves dmesg/logread once.

Stops when stock answers again after OpenWrt was seen, or after --max
seconds. Never writes anything to the device except /tmp/keepalive.

usage: slotb-monitor.py <logdir> [--max SECONDS] [--hold SECONDS]
  --hold: keep OpenWrt up (feeding keepalive) this long, then stop feeding
          so the deadman/`reboot` returns it to stock (default 0 = feed
          until stopped by the caller creating <logdir>/STOP).
"""
import os, socket, subprocess, sys, time

HOST = "192.168.1.254"
KEEPALIVE = 60
SSH = ["ssh", "-i", os.path.expanduser("~/.ssh/id_ed25519"),
       "-o", "BatchMode=yes", "-o", "StrictHostKeyChecking=no",
       "-o", "UserKnownHostsFile=/dev/null", "-o", "ConnectTimeout=5",
       "-o", "LogLevel=ERROR", f"root@{HOST}"]

def banner():
    try:
        s = socket.create_connection((HOST, 22), 2)
        s.settimeout(3)
        b = s.recv(64).split(b"\r\n")[0].decode(errors="replace")
        s.close()
        return b or "open-no-banner"
    except OSError as e:
        return "down"

def ssh(cmd, timeout=30):
    try:
        r = subprocess.run(SSH + [cmd], capture_output=True, timeout=timeout)
        return r.returncode, r.stdout.decode(errors="replace") + r.stderr.decode(errors="replace")
    except subprocess.TimeoutExpired:
        return 255, "timeout"

def main():
    logdir = sys.argv[1]
    a = sys.argv[2:]
    mx = int(a[a.index("--max") + 1]) if "--max" in a else 3600
    hold = int(a[a.index("--hold") + 1]) if "--hold" in a else 0
    os.makedirs(logdir, exist_ok=True)
    log = open(os.path.join(logdir, "monitor.log"), "a", buffering=1)
    t0 = time.time()
    def say(m):
        line = f"[{time.time() - t0:7.1f}s] {m}"
        print(line, flush=True); log.write(line + "\n")
    last, seen_owrt, owrt_since, last_ka, saved = None, False, None, 0, False
    say(f"monitor start, max {mx}s, hold {hold}s")
    while time.time() - t0 < mx:
        if os.path.exists(os.path.join(logdir, "STOP")):
            say("STOP file found"); break
        b = banner()
        if b != last:
            say(f"banner: {b}")
            last = b
        # Stock announces "SSH-2.0-dropbear_2020.81"; OpenWrt builds hide
        # the version ("SSH-2.0-dropbear").
        is_owrt = b.startswith("SSH-2.0-dropbear") and "2020.81" not in b
        if is_owrt:
            if not seen_owrt:
                seen_owrt, owrt_since = True, time.time()
            feeding = hold == 0 or time.time() - owrt_since < hold
            if feeding and time.time() - last_ka >= KEEPALIVE:
                rc, out = ssh("touch /tmp/keepalive; uptime")
                say(f"keepalive rc={rc} {out.strip()}")
                if rc == 0:
                    last_ka = time.time()
            if not saved:
                rc, out = ssh("cat /proc/version; uptime; dmesg; echo ===; logread; echo ===; "
                              "ip -br a; ip -br l; ls /dev/watchdog*; "
                              "cat /sys/class/watchdog/watchdog0/{identity,timeout,state,status,bootstatus} 2>/dev/null; "
                              "ps w; cat /proc/mtd; netstat -ltn 2>/dev/null", timeout=60)
                if rc == 0:
                    open(os.path.join(logdir, "owrt-firstboot.txt"), "w").write(out)
                    say(f"saved owrt-firstboot.txt ({len(out)} bytes)")
                    saved = True
        elif seen_owrt and "dropbear_2020" in b:
            say("stock is back after OpenWrt: test cycle complete")
            break
        time.sleep(1)
    say("monitor end")

if __name__ == "__main__":
    main()
