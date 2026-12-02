"""Exercise the PPE boot decision and watchdog with fake LAN and reboot commands."""

from pathlib import Path
import os
import subprocess
import tempfile

root = Path(__file__).resolve().parents[3] / "configs/variants/ppe"
source = (root / "usr/sbin/g2425g-ppe-watchdog").read_text()
boot = root / "lib/preinit/81_g2425g_ppe"

with tempfile.TemporaryDirectory() as directory:
    temp = Path(directory)
    (temp / "etc").mkdir()
    (temp / "bin").mkdir()
    (temp / "upper").mkdir()
    (temp / "upper/etc").symlink_to(temp / "etc")
    test_source = source.replace("/overlay/upper/etc", str(temp / "upper/etc"))
    test_source = test_source.replace(" /etc/econet-ppe", f" {temp}/etc/econet-ppe")
    test_source = test_source.replace("=/etc/econet-ppe", f"={temp}/etc/econet-ppe")
    test_source = test_source.replace("/proc/mounts", str(temp / "mounts"))
    watchdog = temp / "watchdog"
    watchdog.write_text(test_source)
    stubs = {
        "ping": 'test "$MODE" = ping',
        "sleep": 'echo SLEEP >> "$LOG"',
        "ip": '''case "$*" in *route*) echo "default via 192.168.1.1 dev br-lan";; *neigh*) [ "$MODE" != neighbour ] || echo "192.168.1.1 dev br-lan REACHABLE";; esac''',
        "pidof": 'test "$MODE" = call',
        "asterisk": '''if [ ! -e "$LOG.call" ]; then touch "$LOG.call"; echo "1 active calls"; else echo "0 active calls"; fi''',
        "sync": 'echo SYNC >> "$LOG"',
        "reboot": 'test "$(cat "$MODE_FILE")" = off && printf "REBOOT %s\\n" "$*" >> "$LOG"',
        "logger": 'echo LOGGER >> "$LOG"',
    }
    for cmd, script in stubs.items():
        exe = temp / "bin" / cmd
        exe.write_text("#!/bin/sh\n" + script + "\n")
        exe.chmod(0o755)
    for mode, persistent, should_reboot in [
        ("ping", True, False), ("neighbour", True, False),
        ("unreachable", True, True), ("unreachable", False, False),
        ("call", True, True),
    ]:
        log = temp / "markers"
        log.write_text("")
        (temp / "mounts").write_text("ubi0:rootfs_data /overlay ubifs rw,noatime 0 0\n" if persistent else "")
        modefile = temp / "etc/econet-ppe"
        modefile.write_text("on\n")
        env = dict(os.environ, PATH=f"{temp}/bin:{os.environ['PATH']}", MODE=mode,
                   LOG=str(log), MODE_FILE=str(modefile))
        command = subprocess.run(["sh", str(watchdog)], env=env, timeout=5)
        assert (command.returncode == 1) == (not persistent), mode
        events = log.read_text().splitlines()
        assert ("REBOOT -f" in events) == should_reboot, (mode, events)
        assert modefile.read_text() == ("off\n" if should_reboot else "on\n"), mode
        if should_reboot:
            assert events.index("SYNC") < events.index("REBOOT -f"), mode
            assert (temp / "etc/econet-ppe-recovery.log").is_file(), mode
            if mode == "call":
                assert events[events.index("SYNC") + 1:] == ["LOGGER", "SLEEP", "REBOOT -f"], events
        print(mode, "persistent=" + str(persistent), "pass")
    for mode in ("on", "off", "invalid"):
        modefile.write_text(mode + "\n")
        function = boot.read_text().replace("/etc/econet-ppe", str(modefile))
        result = subprocess.check_output(["sh", "-c", "boot_hook_add() { :; }; insmod() { echo \"$*\"; };\n" + function + "\nppe_load_ethernet"], text=True)
        assert result.strip() == f"econet-eth en75_ppe={int(mode == 'on')}", result
        print(f"boot switch {mode}: pass")

    service = (root / "etc/init.d/g2425g-ppe-watchdog").read_text()
    service = service.replace("/etc/econet-ppe", str(modefile))
    parameter = temp / "en75_ppe"
    service = service.replace("/sys/module/econet_eth/parameters/en75_ppe", str(parameter))
    procd = """
procd_open_instance() { echo started; }
procd_set_param() { :; }
procd_close_instance() { :; }
"""
    for mode, value, expected_output in (("on", "", "started"), ("off", "N", ""), ("off", "Y", "started")):
        modefile.write_text(mode + "\n")
        if value:
            parameter.write_text(value + "\n")
        else:
            parameter.unlink(missing_ok=True)
        command = ["sh", "-c", procd + service + "\nstart_service"]
        output = subprocess.check_output(command, text=True).strip()
        assert output == expected_output, (mode, value, output)
        print(f"service with switch {mode}, module {value or 'absent'}: pass")
