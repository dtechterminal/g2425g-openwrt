"""Exercise the PPE preinit loader, latch and watchdog with fake LAN, phone and reboot commands."""

from pathlib import Path
import os
import subprocess
import tempfile

root = Path(__file__).resolve().parents[3] / "configs/files"
watchdog_src = (root / "usr/sbin/g2425g-ppe-watchdog").read_text()
loader_src = (root / "lib/preinit/05_wait_lan").read_text()
preinit_src = (root / "lib/preinit/81_g2425g_ppe").read_text()

OK, FAIL = ["ok"], ["fail"] * 3  # lan_ok stops at the first port that connects


def stubs(temp):
    scripts = {
        # nc pops one outcome per call; when the script runs out the case ends.
        "nc": '''o=$(head -n 1 "$SEQ"); sed -i 1d "$SEQ"
[ -n "$o" ] || { echo END >> "$MARK"; kill -TERM $PPID; exit 1; }
[ "$o" = ok ] && exit 0
echo $(( $(cat "$UPTIME") + 3 )) > "$UPTIME"; exit 1''',
        "timeout": 'shift; exec "$@"',
        "sleep": 'echo SLEEP >> "$MARK"; echo $(( $(cat "$UPTIME") + $1 )) > "$UPTIME"',
        "ip": 'echo "default via 192.168.1.1 dev br-lan"',
        "pidof": 'test -n "$CALLS"',
        "asterisk": '''n=$(cat "$MARK.calls" 2>/dev/null || echo 0); echo $((n + 1)) > "$MARK.calls"
if [ "$n" -lt "$CALLS" ]; then echo "1 active calls"; else echo "0 active calls"; fi''',
        "sync": 'echo SYNC >> "$MARK"',
        "uci": 'echo "UCI $*" >> "$MARK"',
        "logger": 'echo "LOGGER $*" >> "$MARK"',
        "reboot": 'echo "REBOOT $*" >> "$MARK"; kill -TERM $PPID',
        "insmod": 'echo "INSMOD $*" >> "$MARK"',
    }
    (temp / "bin").mkdir()
    for cmd, body in scripts.items():
        exe = temp / "bin" / cmd
        exe.write_text("#!/bin/sh\n" + body + "\n")
        exe.chmod(0o755)


def run_watchdog(temp, seq, persistent=True, calls="", call_wait=4, resolv="", fxs_up=True):
    log, state, rlog = temp / "markers", temp / "econet-ppe", temp / "recovery.log"
    for f in (log, rlog, Path(f"{log}.calls")):
        f.unlink(missing_ok=True)
    log.write_text("")
    state.write_text("on\n")
    (temp / "uptime").write_text("0\n")
    (temp / "resolv").write_text(resolv)
    (temp / "seq").write_text("".join(o + "\n" for o in seq))
    (temp / "mounts").write_text(
        "/dev/ubi0_1 /overlay ubifs rw,noatime 0 0\n" if persistent else "tmpfs /overlay tmpfs rw 0 0\n")
    src = watchdog_src.replace("/proc/mounts", str(temp / "mounts"))
    src = src.replace("/proc/sysrq-trigger", str(temp / "sysrq"))
    (temp / "wd").write_text(src)
    env = dict(os.environ, PATH=f"{temp}/bin:{os.environ['PATH']}", MARK=str(log),
               SEQ=str(temp / "seq"), CALLS=calls, PPE_STATE=str(state), PPE_LOG=str(rlog),
               PPE_GRACE="20", PPE_LIMIT="20", PPE_UPTIME=str(temp / "uptime"), UPTIME=str(temp / "uptime"), PPE_CALL_WAIT=str(call_wait),
               PPE_RESOLV=str(temp / "resolv"), PPE_FXS_DEV=str(temp / "fxsdev"),
               PPE_FXS_ATTEMPT=str(temp / "fxs-attempt"))
    (temp / "fxs-attempt").write_text("")  # voice loaded the FXS stack < 60 s ago
    (temp / "fxsdev").unlink(missing_ok=True)
    if fxs_up:
        (temp / "fxsdev").write_text("")
    subprocess.run(["sh", str(temp / "wd")], env=env, timeout=10)
    if "REBOOT -f" in log.read_text():
        assert (temp / "fxs-attempt").exists() != fxs_up, "FXS marker handling"
    assert not (temp / "sysrq").exists(), "sysrq fallback ran although reboot -f was called"
    return log.read_text().splitlines(), state.read_text().strip(), \
        rlog.read_text() if rlog.exists() else ""


def watchdog_cases(temp):
    cases = [
        # name, nc outcomes, persistent, calls, call_wait, expect reboot, expect state, reason
        ("healthy", OK * 8, True, "", 4, False, "on", None),
        ("never-up", FAIL * 2, True, "", 4, True, "off", "boot grace"),
        ("up-then-icmp-only", OK * 2 + FAIL * 2, True, "", 4, True, "off", "lost"),
        ("intermittent", (OK + FAIL) * 5 + OK, True, "", 4, False, "on", None),
        ("ram-overlay", FAIL * 2, False, "", 4, True, "on", None),
        ("call-ends", OK + FAIL * 2, True, "2", 4, True, "off", "lost"),
        ("call-stuck", OK + FAIL * 2, True, "999", 4, True, "off", "lost"),
        # the gateway refuses TCP, an upstream DNS server answers (router mode)
        ("dns-answers", (FAIL + OK) * 4, True, "", 4, False, "on", None),
        ("dns-and-gateway-dead", OK + FAIL * 4, True, "", 4, True, "off", "lost"),
        ("lost-fxs-not-loaded", OK + FAIL * 2, True, "", 4, True, "off", "lost"),
    ]
    resolv = "nameserver 127.0.0.1\nnameserver 192.0.2.53\n"
    for name, seq, persistent, calls, call_wait, reboot, want_state, reason in cases:
        events, state, rlog = run_watchdog(temp, seq, persistent, calls, call_wait,
                                           resolv if name.startswith("dns") else "",
                                           fxs_up=name != "lost-fxs-not-loaded")
        rebooted = "REBOOT -f" in events
        assert rebooted == reboot, (name, events)
        assert ("END" in events) == (not reboot), (name, events)
        assert state == want_state, (name, state)
        if reason:
            assert reason in rlog, (name, rlog)
            assert "UCI -q set firewall.@defaults[0].flow_offloading_hw=0" in events, (name, events)
            assert events.index("SYNC") < events.index("REBOOT -f"), (name, events)
        if name == "call-ends":
            tail = events[events.index("SYNC") + 1:]
            assert tail == ["SLEEP", "SLEEP", "SYNC", "REBOOT -f"], (name, tail)
        if name == "call-stuck":
            tail = events[events.index("SYNC") + 1:]
            assert tail == ["SLEEP"] * 4 + ["SYNC", "REBOOT -f"], (name, tail)
        print("watchdog", name, "pass")


def preinit_stubs(temp):
    scripts = {
        # the 60 s overlay fallback and the 300 s insmod timer take 0.5 s here
        "sleep": 'case "$1" in 60|300) exec /bin/sleep 0.5;; *) echo SLEEP >> "$MARK";; esac',
        "insmod": 'echo "INSMOD $*" >> "$MARK"; [ "$HANG" != 1 ] || /bin/sleep 1.5',
        "reboot": 'echo "REBOOT $*" >> "$MARK"',
        "sync": ':',
    }
    (temp / "pbin").mkdir()
    for cmd, body in scripts.items():
        exe = temp / "pbin" / cmd
        exe.write_text("#!/bin/sh\n" + body + "\n")
        exe.chmod(0o755)


def run_preinit(temp, action, mode="on", persistent=True, latch=False, locked=False,
                hang=False, lan1=True):
    etc, tmp, log = temp / "etc", temp / "tmp", temp / "markers"
    for d in (etc, tmp):
        subprocess.run(["rm", "-rf", str(d)], check=True)
        d.mkdir()
    (etc / "econet-ppe").write_text(mode + "\n")
    if latch:
        (etc / "econet-ppe.running").write_text("")
    if locked:
        (tmp / "g2425g-eth.lock").mkdir()  # the fallback won and has loaded the driver
        (tmp / "g2425g-eth.loaded").write_text("")
    (temp / "lan1").unlink(missing_ok=True)
    if lan1:
        (temp / "lan1").write_text("")
    (temp / "kmsg").write_text("")
    (temp / "mounts").write_text(
        "/dev/ubi0_1 /overlay ubifs rw,noatime 0 0\n" if persistent else "tmpfs /overlay tmpfs rw 0 0\n")
    log.write_text("")
    src = loader_src + "\n" + preinit_src
    for a, b in (("/tmp/", f"{tmp}/"), ("/etc/", f"{etc}/"), ("/proc/mounts", str(temp / "mounts")),
                 ("/dev/kmsg", str(temp / "kmsg")), ("/sys/class/net/lan1", str(temp / "lan1"))):
        src = src.replace(a, b)
    script = ('boot_hook_add() { :; }\npreinit_ip() { echo PREINIT_IP >> "$MARK"; }\n'
              f"{src}\n{action}\nwait\n")
    env = dict(os.environ, PATH=f"{temp}/pbin:{os.environ['PATH']}", MARK=str(log),
               HANG="1" if hang else "")
    subprocess.run(["sh", "-c", script], env=env, check=True, timeout=10)
    return (log.read_text().splitlines(), (etc / "econet-ppe").read_text().strip(),
            (etc / "econet-ppe.running").exists(), (etc / "econet-ppe-recovery.log").exists(),
            (temp / "kmsg").read_text())


def preinit_cases(temp):
    preinit_stubs(temp)
    load = "ppe_load_ethernet"
    # name, action, run_preinit options, insmod argument (None: no insmod),
    # state, latch, recovery log, reboot, preinit address on lan1
    for name, action, opts, arg, want_state, want_latch, want_log, reboot, ip in [
        ("on", load, {}, "1", "on", True, False, False, True),
        ("on-after-unclean", load, dict(latch=True), "0", "off", False, True, False, True),
        ("on-ram-overlay", load, dict(persistent=False), "0", "on", False, False, False, True),
        ("off", load, dict(mode="off"), "0", "off", False, False, False, True),
        ("off-with-latch", load, dict(mode="off", latch=True), "0", "off", False, False, False, True),
        ("invalid", load, dict(mode="maybe"), "0", "maybe", False, False, False, True),
        ("on-overlay-late", load, dict(locked=True), None, "on", False, False, False, False),
        ("on-insmod-hangs", load, dict(hang=True), "1", "on", True, False, True, True),
        ("on-no-lan1", load, dict(lan1=False), "1", "on", True, False, False, False),
        ("fallback-overlay-late", "g2425g_eth_fallback", {}, "0", "on", False, False, False, True),
        ("fallback-after-load", "g2425g_eth_fallback", dict(locked=True), None, "on", False, False, False, False),
        ("failsafe", "g2425g_eth_failsafe", {}, "0", "on", False, False, False, True),
    ]:
        events, state, latch, rlog, kmsg = run_preinit(temp, action, **opts)
        insmods = [e for e in events if e.startswith("INSMOD")]
        assert insmods == ([f"INSMOD econet-eth en75_ppe={arg}"] if arg else []), (name, events)
        assert state == want_state, (name, state)
        assert latch == want_latch, (name, latch)
        assert rlog == want_log, (name, rlog)
        assert ("REBOOT -f" in events) == reboot, (name, events)
        assert ("PREINIT_IP" in events) == ip, (name, events)
        if name == "on-no-lan1":
            assert events.count("SLEEP") == 10 and "lan1 did not appear" in kmsg, (name, events, kmsg)
        if name == "on-overlay-late":
            assert "already loaded" in kmsg, (name, kmsg)
        print("preinit", name, "pass")


with tempfile.TemporaryDirectory() as directory:
    temp = Path(directory)
    stubs(temp)
    watchdog_cases(temp)
    preinit_cases(temp)
