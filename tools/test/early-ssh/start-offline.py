"""Exercise g2425g_early_ssh_start (/lib/g2425g/flavour.sh) with fake dropbear tools."""

from pathlib import Path
import os
import subprocess
import tempfile

# BUSYBOX=/path/to/busybox runs flavour.sh with "busybox sh" (the box's
# ash) instead of the host's sh; the stubs stay host scripts.
SH = [os.environ["BUSYBOX"], "sh"] if os.environ.get("BUSYBOX") else ["sh"]
root = Path(__file__).resolve().parents[3] / "configs/files"
flavour_src = (root / "lib/g2425g/flavour.sh").read_text()
preinit_src = (root / "lib/preinit/15_early_ssh").read_text()
rclocal_src = (root / "etc/rc.local").read_text()

STUBS = {
    # dropbearkey -y -f K: valid unless the key's content is "bad";
    # dropbearkey -t T -f K: writes a key unless $NOKEY names that type
    "dropbearkey": '''echo "DROPBEARKEY $*" >> "$MARK"
if [ "$1" = -y ]; then [ "$(cat "$3")" != bad ]; exit; fi
case " $NOKEY " in *" $2 "*) exit 1;; esac
for k; do :; done; echo "$2-key" > "$k"''',
    "dropbear": '''echo "DROPBEAR $*" >> "$MARK"; [ "$DBFAIL" != 1 ]''',
    "logger": 'echo "LOGGER $*" >> "$MARK"',
    "chmod": 'echo "CHMOD $*" >> "$MARK"; /bin/chmod "$@"',
}


def run(temp, rom=False, etc_key=None, tmp_key=None, nokey="", dbfail=False, log="kmsg"):
    fs = temp / "fs"
    subprocess.run(["rm", "-rf", str(fs)], check=True)
    for d in ("tmp", "etc/dropbear", "dev"):
        (fs / d).mkdir(parents=True)
    if rom:
        (fs / "rom/etc").mkdir(parents=True)
    if etc_key is not None:
        (fs / "etc/dropbear/dropbear_ed25519_host_key").write_text(etc_key + "\n")
    if tmp_key is not None:
        (fs / "tmp/early_ssh_ed25519_host_key").write_text(tmp_key + "\n")
    (fs / "dev/kmsg").write_text("")
    mark = temp / "markers"
    mark.write_text("")
    src = flavour_src
    for a in ("/rom/etc", "/etc/dropbear", "/tmp/early_ssh", "/dev/kmsg"):
        assert a in src, a
        src = src.replace(a, f"{fs}{a}")
    env = dict(os.environ, PATH=f"{temp}/bin:{os.environ['PATH']}", MARK=str(mark),
               NOKEY=nokey, DBFAIL="1" if dbfail else "")
    rc = subprocess.run([*SH, "-c", f"{src}\ng2425g_early_ssh_start {log} test"],
                        env=env, cwd=temp, timeout=10).returncode
    key = fs / "tmp/early_ssh_ed25519_host_key"
    return (rc, mark.read_text().splitlines(), (fs / "dev/kmsg").read_text(),
            key.read_text().strip() if key.exists() else None, fs)


def cases(temp):
    def dropbear_key(events):
        runs = [e for e in events if e.startswith("DROPBEAR ")]
        assert len(runs) == 1, events
        args = runs[0].split()
        assert args[1:5] == ["-s", "-p", "22", "-r"] and args[6:] == ["-P", args[7]], runs
        assert args[7].endswith("/tmp/early_ssh.pid"), runs
        return args[5]

    # preinit, no key anywhere: a new ed25519 key in tmpfs, read-only
    rc, ev, kmsg, key, fs = run(temp)
    assert rc == 0 and key == "ed25519-key", (ev, key)
    assert dropbear_key(ev) == f"{fs}/tmp/early_ssh_ed25519_host_key"
    assert f"CHMOD 0400 {fs}/tmp/early_ssh_ed25519_host_key" in ev, ev
    assert "early_ssh: dropbear listening on :22 (test)" in kmsg, kmsg
    print("early-ssh preinit-new-key pass")

    # preinit, 05_wait_lan copied the overlay key: used as is
    rc, ev, kmsg, key, fs = run(temp, tmp_key="copied")
    assert rc == 0 and key == "copied", (ev, key)
    assert not any(e.startswith("DROPBEARKEY -t") for e in ev), ev
    assert dropbear_key(ev) == f"{fs}/tmp/early_ssh_ed25519_host_key"
    print("early-ssh preinit-copied-key pass")

    # preinit, a broken copy: replaced by a new key
    rc, ev, kmsg, key, fs = run(temp, tmp_key="bad")
    assert rc == 0 and key == "ed25519-key", (ev, key)
    print("early-ssh preinit-bad-copy pass")

    # preinit, the /etc key is ignored before mount_root (no /rom)
    rc, ev, kmsg, key, fs = run(temp, etc_key="overlay")
    assert rc == 0 and dropbear_key(ev) == f"{fs}/tmp/early_ssh_ed25519_host_key", ev
    print("early-ssh preinit-ignores-etc pass")

    # no ed25519 support: RSA fallback
    rc, ev, kmsg, key, fs = run(temp, nokey="ed25519")
    assert rc == 0 and key == "rsa-key", (ev, key)
    assert any(e.startswith("DROPBEARKEY -t rsa -s 2048") for e in ev), ev
    print("early-ssh rsa-fallback pass")

    # no key at all: no dropbear, logged, non-zero
    rc, ev, kmsg, key, fs = run(temp, nokey="ed25519 rsa")
    assert rc != 0 and not any(e.startswith("DROPBEAR ") for e in ev), ev
    assert "early_ssh: no host key" in kmsg, kmsg
    print("early-ssh no-key pass")

    # dropbear fails: logged, non-zero
    rc, ev, kmsg, key, fs = run(temp, dbfail=True)
    assert rc != 0 and "early_ssh: dropbear failed to start (test)" in kmsg, kmsg
    print("early-ssh dropbear-fails pass")

    # rc.local (overlay mounted): the box's own /etc/dropbear key, never chmodded
    rc, ev, kmsg, key, fs = run(temp, rom=True, etc_key="overlay", tmp_key="copied", log="logger")
    assert rc == 0 and dropbear_key(ev) == f"{fs}/etc/dropbear/dropbear_ed25519_host_key", ev
    assert not any(e.startswith("CHMOD") for e in ev), ev
    assert "LOGGER -t early_ssh dropbear listening on :22 (test)" in ev and kmsg == "", (ev, kmsg)
    print("early-ssh rclocal-etc-key pass")

    # rc.local, the /etc key is not usable yet: falls back to the tmpfs key
    rc, ev, kmsg, key, fs = run(temp, rom=True, etc_key="bad", tmp_key="copied", log="logger")
    assert rc == 0 and dropbear_key(ev) == f"{fs}/tmp/early_ssh_ed25519_host_key", ev
    print("early-ssh rclocal-tmp-fallback pass")


def callers():
    # both starters use the shared function; nothing else starts a :22 dropbear
    assert "g2425g_early_ssh_start kmsg preinit" in preinit_src
    assert "g2425g_early_ssh_start logger rc.local" in rclocal_src
    for name, src in (("15_early_ssh", preinit_src), ("rc.local", rclocal_src)):
        assert "dropbear -s" not in src and "dropbearkey" not in src, name
    # preinit still gates on the dev flavour before touching the marker
    assert preinit_src.index('= dev ] || return 0') < preinit_src.index("touch /tmp/early_ssh.enabled") \
        < preinit_src.index("g2425g_early_ssh_start")
    assert "[ -e /tmp/early_ssh.enabled ]" in rclocal_src
    print("early-ssh callers pass")


with tempfile.TemporaryDirectory() as directory:
    temp = Path(directory)
    (temp / "bin").mkdir()
    for cmd, body in STUBS.items():
        exe = temp / "bin" / cmd
        exe.write_text("#!/bin/sh\n" + body + "\n")
        exe.chmod(0o755)
    cases(temp)
    callers()
