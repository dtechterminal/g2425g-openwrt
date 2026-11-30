#!/usr/bin/env python3
"""Tiny SSH helper for the stock G-2425G firmware (legacy dropbear 2020.81).

usage: nokia.py run '<shell command>'
       nokia.py put <local> <remote under /tmp/>
       nokia.py get <remote> <local>
env:   NOKIA_HOST (default 192.168.1.254), NOKIA_USER, NOKIA_PASS
Needs paramiko < 4 (SHA-1 KEX / ssh-rsa).
"""
import os, sys
import paramiko

def connect():
    t = paramiko.Transport((os.environ.get("NOKIA_HOST", "192.168.1.254"), 22))
    so = t.get_security_options()
    so.kex = tuple(so.kex) + ("diffie-hellman-group1-sha1",)
    so.key_types = tuple(so.key_types) + ("ssh-rsa",)
    t.connect(username=os.environ["NOKIA_USER"], password=os.environ["NOKIA_PASS"])
    return t

def run(t, cmd, stdin=None):
    ch = t.open_session()
    ch.exec_command(cmd)
    if stdin is not None:
        ch.sendall(stdin)
        ch.shutdown_write()
    out = ch.makefile("rb").read()
    rc = ch.recv_exit_status()
    return rc, out

def main():
    op = sys.argv[1]
    t = connect()
    if op == "run":
        rc, out = run(t, sys.argv[2])
        sys.stdout.write(out.decode(errors="replace"))
        sys.exit(rc)
    if op == "put":
        src, dst = sys.argv[2], sys.argv[3]
        if not dst.startswith("/tmp/"):
            sys.exit("put: destination must be under /tmp/")
        rc, _ = run(t, "cat > '%s'" % dst, open(src, "rb").read())
        print(f"put {src} -> {dst} rc {rc}")
        sys.exit(rc)
    if op == "get":
        rc, out = run(t, "cat '%s'" % sys.argv[2])
        open(sys.argv[3], "wb").write(out)
        print(f"get {sys.argv[2]} -> {sys.argv[3]} {len(out)} bytes rc {rc}")
        sys.exit(rc)
    sys.exit("unknown op")

if __name__ == "__main__":
    main()
