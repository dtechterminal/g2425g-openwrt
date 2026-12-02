"""Exercise the PPE trial's preinit latch and watchdog with fake LAN, phone and reboot commands."""

from pathlib import Path
import os
import subprocess
import tempfile

root = Path(__file__).resolve().parents[3] / "configs/variants/ppe"
watchdog_src = (root / "usr/sbin/g2425g-ppe-watchdog").read_text()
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


def run_watchdog(temp, seq, persistent=True, calls="", call_wait=4):
    log, state, rlog = temp / "markers", temp / "econet-ppe", temp / "recovery.log"
    for f in (log, rlog, Path(f"{log}.calls")):
        f.unlink(missing_ok=True)
    log.write_text("")
    state.write_text("on\n")
    (temp / "uptime").write_text("0\n")
    (temp / "seq").write_text("".join(o + "\n" for o in seq))
    (temp / "mounts").write_text(
        "/dev/ubi0_1 /overlay ubifs rw,noatime 0 0\n" if persistent else "tmpfs /overlay tmpfs rw 0 0\n")
    src = watchdog_src.replace("/proc/mounts", str(temp / "mounts"))
    src = src.replace("/proc/sysrq-trigger", str(temp / "sysrq"))
    (temp / "wd").write_text(src)
    env = dict(os.environ, PATH=f"{temp}/bin:{os.environ['PATH']}", MARK=str(log),
               SEQ=str(temp / "seq"), CALLS=calls, PPE_STATE=str(state), PPE_LOG=str(rlog),
               PPE_GRACE="20", PPE_LIMIT="20", PPE_UPTIME=str(temp / "uptime"), UPTIME=str(temp / "uptime"), PPE_CALL_WAIT=str(call_wait))
    subprocess.run(["sh", str(temp / "wd")], env=env, timeout=10)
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
    ]
    for name, seq, persistent, calls, call_wait, reboot, want_state, reason in cases:
        events, state, rlog = run_watchdog(temp, seq, persistent, calls or "0", call_wait) \
            if calls else run_watchdog(temp, seq, persistent, "", call_wait)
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
            assert tail == ["SLEEP", "SLEEP", "REBOOT -f"], (name, tail)
        if name == "call-stuck":
            tail = events[events.index("SYNC") + 1:]
            assert tail == ["SLEEP"] * 4 + ["REBOOT -f"], (name, tail)
        print("watchdog", name, "pass")


def preinit_cases(temp):
    etc = temp / "etc"
    for name, mode, persistent, latch, want_arg, want_state, want_latch, want_log in [
        ("on", "on", True, False, "1", "on", True, False),
        ("on-after-unclean", "on", True, True, "0", "off", False, True),
        ("on-ram-overlay", "on", False, False, "0", "on", False, False),
        ("off", "off", True, False, "0", "off", False, False),
        ("off-with-latch", "off", True, True, "0", "off", False, False),
        ("invalid", "maybe", True, False, "0", "maybe", False, False),
    ]:
        etc.mkdir(exist_ok=True)
        for f in etc.iterdir():
            f.unlink()
        (etc / "econet-ppe").write_text(mode + "\n")
        if latch:
            (etc / "econet-ppe.running").write_text("")
        (temp / "mounts").write_text(
            "/dev/ubi0_1 /overlay ubifs rw,noatime 0 0\n" if persistent else "tmpfs /overlay tmpfs rw 0 0\n")
        log = temp / "markers"
        log.write_text("")
        src = preinit_src.replace("/etc/", f"{etc}/").replace("/proc/mounts", str(temp / "mounts"))
        src = src.replace("/dev/kmsg", str(temp / "kmsg"))
        script = f'boot_hook_add() {{ "$2"; }}\n{src}\n'
        env = dict(os.environ, PATH=f"{temp}/bin:{os.environ['PATH']}", MARK=str(log))
        subprocess.run(["sh", "-c", script], env=env, check=True, timeout=5)
        assert log.read_text().splitlines()[-1] == f"INSMOD econet-eth en75_ppe={want_arg}", name
        assert (etc / "econet-ppe").read_text().strip() == want_state, name
        assert (etc / "econet-ppe.running").exists() == want_latch, name
        assert (etc / "econet-ppe-recovery.log").exists() == want_log, name
        print("preinit", name, "pass")


with tempfile.TemporaryDirectory() as directory:
    temp = Path(directory)
    stubs(temp)
    watchdog_cases(temp)
    preinit_cases(temp)
