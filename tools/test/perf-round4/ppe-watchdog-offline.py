"""Exercise the PPE preinit loader, latch and watchdog with fake LAN, phone and reboot commands."""

from pathlib import Path
import io
import os
import tarfile
import subprocess
import tempfile

# BUSYBOX=/path/to/busybox runs the scripts under test with "busybox sh"
# (the box's ash) instead of the host's sh; the stubs stay host scripts.
SH = [os.environ["BUSYBOX"], "sh"] if os.environ.get("BUSYBOX") else ["sh"]


def shim(bindir):
    """Some busybox builds run sleep as a built-in applet, ahead of PATH; a
    shell function wins over an applet, so route sleep to the stub."""
    return f'sleep() {{ "{bindir}/sleep" "$@"; }}\n' if os.environ.get("BUSYBOX") else ""


root = Path(__file__).resolve().parents[3] / "configs/files"
watchdog_src = (root / "usr/sbin/g2425g-ppe-watchdog").read_text()
loader_src = (root / "lib/preinit/05_wait_lan").read_text()
rearm_src = (root / "lib/preinit/81_g2425g_ppe_latch").read_text()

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
    (temp / "wd").write_text(shim(temp / "bin") + src)
    env = dict(os.environ, PATH=f"{temp}/bin:{os.environ['PATH']}", MARK=str(log),
               SEQ=str(temp / "seq"), CALLS=calls, PPE_STATE=str(state), PPE_LOG=str(rlog),
               PPE_GRACE="20", PPE_LIMIT="20", PPE_UPTIME=str(temp / "uptime"), UPTIME=str(temp / "uptime"), PPE_CALL_WAIT=str(call_wait),
               PPE_RESOLV=str(temp / "resolv"), PPE_FXS_DEV=str(temp / "fxsdev"),
               PPE_FXS_ATTEMPT=str(temp / "fxs-attempt"))
    (temp / "fxs-attempt").write_text("")  # voice loaded the FXS stack < 60 s ago
    (temp / "fxsdev").unlink(missing_ok=True)
    if fxs_up:
        (temp / "fxsdev").write_text("")
    subprocess.run([*SH, str(temp / "wd")], env=env, timeout=10)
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
        # the 300 s insmod timer takes 0.5 s here
        "sleep": 'case "$1" in 300) exec /bin/sleep 0.5;; *) echo SLEEP >> "$MARK";; esac',
        "insmod": 'echo "INSMOD $*" >> "$MARK"; [ "$HANG" != 1 ] || /bin/sleep 1.5',
        "reboot": 'echo "REBOOT $*" >> "$MARK"',
        "sync": ':',
        # PPE_MNT is the volume's content; mount only records what was asked
        "mount": '''case "$*" in
*remount,rw*) echo "MOUNT rw" >> "$MARK"; [ "$RO" != 1 ];;
*) echo "MOUNT $*" >> "$MARK"; [ "$NOMOUNT" != 1 ];;
esac''',
        "umount": 'echo UMOUNT >> "$MARK"',
        "rmdir": ':',
    }
    (temp / "pbin").mkdir()
    for cmd, body in scripts.items():
        exe = temp / "pbin" / cmd
        exe.write_text("#!/bin/sh\n" + body + "\n")
        exe.chmod(0o755)


def run_preinit(temp, mode="on", latch=False, tgz=None, rom="on", nomount=False, ro=False,
                failsafe=False, hang=False, lan1=True, hostkey=False, tgzkey=None):
    vol, tmp, log = temp / "vol", temp / "tmp", temp / "markers"
    for d in (vol, tmp):
        subprocess.run(["rm", "-rf", str(d)], check=True)
        d.mkdir()
    up = vol / "upper/etc"
    if mode is not None or latch or hostkey:
        up.mkdir(parents=True)
    if hostkey:
        (up / "dropbear").mkdir()
        (up / "dropbear/dropbear_ed25519_host_key").write_text("hostkey\n")
    if mode is not None:
        (up / "econet-ppe").write_text(mode + "\n")
    if latch:
        (up / "econet-ppe.running").write_text("")
    if tgz is not None:
        with tarfile.open(vol / "sysupgrade.tgz", "w:gz") as t:
            files = {"./etc/config/system": b"x\n"}
            if tgz != "absent":
                files["./etc/econet-ppe"] = (tgz + "\n").encode()
            if tgzkey is not None:
                files["./etc/dropbear/dropbear_ed25519_host_key"] = tgzkey.encode()
            for name, data in files.items():
                info = tarfile.TarInfo(name); info.size = len(data)
                t.addfile(info, io.BytesIO(data))
    (temp / "rom-ppe").write_text(rom + "\n")
    (temp / "cmdline").write_text("console=ttyS0" + (" failsafe=true" if failsafe else "") + "\n")
    (temp / "lan1").unlink(missing_ok=True)
    if lan1:
        (temp / "lan1").write_text("")
    (temp / "kmsg").write_text("")
    log.write_text("")
    src = loader_src
    for a, b in (("cat /etc/econet-ppe", f"cat {temp}/rom-ppe"), ("/tmp/g2425g", f"{tmp}/g2425g"),
                 ("/tmp/early_ssh", f"{tmp}/early_ssh"),
                 ("/proc/cmdline", str(temp / "cmdline")), ("/dev/kmsg", str(temp / "kmsg")),
                 ("/sys/class/net/lan1", str(temp / "lan1"))):
        assert a in src, a
        src = src.replace(a, b)
    script = f'{shim(temp / "pbin")}boot_hook_add() {{ :; }}\n{src}\ng2425g_eth_load\nwait\n'
    env = dict(os.environ, PATH=f"{temp}/pbin:{os.environ['PATH']}", MARK=str(log),
               PPE_MNT=str(vol), PPE_VOL="/dev/ubi0_1", HANG="1" if hang else "",
               NOMOUNT="1" if nomount else "", RO="1" if ro else "")
    subprocess.run([*SH, "-c", script], env=env, check=True, timeout=10)
    read = lambda f: f.read_text().strip() if f.exists() else None
    copy = tmp / "early_ssh_ed25519_host_key"
    want = "hostkey" if hostkey else (tgzkey.strip() or None) if tgzkey is not None and tgz else None
    if want and not (failsafe or nomount):
        assert read(copy) == want and (copy.stat().st_mode & 0o777) == 0o400, "host key copy"
        if hostkey:
            assert read(up / "dropbear/dropbear_ed25519_host_key") == "hostkey", "host key on the volume"
    else:
        assert not copy.exists(), "host key copied without a readable volume key"
    if not hostkey:
        assert not (up / "dropbear").exists(), "preinit wrote to the volume"
    return (log.read_text().splitlines(), read(up / "econet-ppe"),
            (up / "econet-ppe.running").exists(), (up / "econet-ppe-recovery.log").exists(),
            (temp / "kmsg").read_text())


def preinit_cases(temp):
    preinit_stubs(temp)
    # name, options, insmod argument, saved state after, latch, recovery log, reboot
    for name, opts, arg, want_state, want_latch, want_log, reboot in [
        ("on", {}, "1", "on", True, False, False),
        ("on-after-unclean", dict(latch=True), "0", "off", False, True, False),
        ("off", dict(mode="off"), "0", "off", False, False, False),
        ("off-with-latch", dict(mode="off", latch=True), "0", "off", False, False, False),
        ("invalid", dict(mode="maybe"), "0", "maybe", False, False, False),
        ("mount-fails", dict(nomount=True), "0", "on", False, False, False),
        ("read-only", dict(ro=True), "0", "on", False, False, False),
        ("read-only-unclean", dict(ro=True, latch=True), "0", "on", True, False, False),
        ("upgrade-saved-off", dict(mode=None, tgz="off"), "0", None, False, False, False),
        ("upgrade-saved-on", dict(mode=None, tgz="on", rom="off"), "1", None, True, False, False),
        ("upgrade-not-saved", dict(mode=None, tgz="absent"), "1", None, True, False, False),
        ("fresh-volume-rom-on", dict(mode=None), "1", None, True, False, False),
        ("fresh-volume-rom-off", dict(mode=None, rom="off"), "0", None, False, False, False),
        ("failsafe-cmdline", dict(failsafe=True), "0", "on", False, False, False),
        ("insmod-hangs", dict(hang=True), "1", "on", True, False, True),
        ("no-lan1", dict(lan1=False), "1", "on", True, False, False),
        # the early SSH host key is copied to tmpfs, the PPE decision is unchanged
        ("hostkey-copied", dict(hostkey=True), "1", "on", True, False, False),
        ("hostkey-ppe-off", dict(mode="off", hostkey=True), "0", "off", False, False, False),
        ("hostkey-mount-fails", dict(nomount=True, hostkey=True), "0", "on", False, False, False),
        ("hostkey-failsafe", dict(failsafe=True, hostkey=True), "0", "on", False, False, False),
        # first boot after a sysupgrade: the key is only in sysupgrade.tgz
        ("hostkey-from-tgz", dict(mode=None, tgz="on", tgzkey="tgzkey\n"), "1", None, True, False, False),
        ("hostkey-from-tgz-ppe-off", dict(mode=None, tgz="off", tgzkey="tgzkey\n"), "0", None, False, False, False),
        ("hostkey-tgz-empty", dict(mode=None, tgz="on", tgzkey=""), "1", None, True, False, False),
        ("hostkey-tgz-without-key", dict(mode=None, tgz="on"), "1", None, True, False, False),
        ("hostkey-upper-wins", dict(tgz="on", tgzkey="tgzkey\n", hostkey=True), "1", "on", True, False, False),
        ("hostkey-tgz-mount-fails", dict(mode=None, tgz="on", tgzkey="tgzkey\n", nomount=True), "0", None, False, False, False),
    ]:
        events, state, latch, rlog, kmsg = run_preinit(temp, **opts)
        insmods = [e for e in events if e.startswith("INSMOD")]
        assert insmods == [f"INSMOD econet-eth en75_ppe={arg}"], (name, events)
        assert state == want_state, (name, state)
        assert latch == want_latch, (name, latch)
        assert rlog == want_log, (name, rlog)
        assert ("REBOOT -f" in events) == reboot, (name, events)
        mounted = any(e.startswith("MOUNT -t ubifs -o ro /dev/ubi0_1") for e in events)
        assert mounted == (not opts.get("failsafe")), (name, events)
        if mounted and not opts.get("nomount"):
            assert "UMOUNT" in events and events.index("UMOUNT") < events.index(insmods[0]), (name, events)
        if name == "no-lan1":
            assert events.count("SLEEP") == 10 and "lan1 did not appear" in kmsg, (name, events, kmsg)
        if name in ("mount-fails", "read-only"):
            assert "PPE off for this boot" in kmsg, (name, kmsg)
        print("preinit", name, "pass")


def rearm_cases(temp):
    for name, param, persistent, latch, want in [
        ("rearm-after-pending-wipe", "Y", True, False, True),
        ("rearm-ppe-off", "N", True, False, False),
        ("rearm-ram-overlay", "Y", False, False, False),
        ("rearm-already-set", "Y", True, True, True),
    ]:
        etc = temp / "retc"
        subprocess.run(["rm", "-rf", str(etc)], check=True); etc.mkdir()
        if latch:
            (etc / "econet-ppe.running").write_text("")
        (temp / "param").write_text(param + "\n")
        (temp / "mounts").write_text(
            "/dev/ubi0_1 /overlay ubifs rw,noatime 0 0\n" if persistent else "tmpfs /overlay tmpfs rw 0 0\n")
        src = rearm_src
        for a, b in (("/sys/module/econet_eth/parameters/en75_ppe", str(temp / "param")),
                     ("/etc/", f"{etc}/"), ("/proc/mounts", str(temp / "mounts"))):
            assert a in src, a
            src = src.replace(a, b)
        subprocess.run([*SH, "-c", f"boot_hook_add() {{ :; }}\n{src}\nppe_rearm_latch"],
                       env=dict(os.environ, PATH=f"{temp}/pbin:{os.environ['PATH']}"), check=True)
        assert (etc / "econet-ppe.running").exists() == want, name
        print("preinit", name, "pass")


def volume_lookup(temp):
    sysubi = temp / "sysubi"
    for vid, name in ((0, "rootfs"), (2, "rootfs_data"), (127, "provisioning")):
        (sysubi / f"ubi0_{vid}").mkdir(parents=True)
        (sysubi / f"ubi0_{vid}" / "name").write_text(name + "\n")
    out = subprocess.run([*SH, "-c", f"boot_hook_add() {{ :; }}\n{loader_src}\ng2425g_data_vol"],
                         env=dict(os.environ, PPE_SYSUBI=str(sysubi)), capture_output=True,
                         text=True, check=True).stdout.strip()
    assert out == "/dev/ubi0_2", out
    print("preinit volume-lookup-by-name pass")


with tempfile.TemporaryDirectory() as directory:
    temp = Path(directory)
    stubs(temp)
    watchdog_cases(temp)
    preinit_cases(temp)
    rearm_cases(temp)
    volume_lookup(temp)
