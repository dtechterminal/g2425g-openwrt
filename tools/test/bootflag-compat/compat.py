#!/usr/bin/env python3
"""Run two bootflag builds over the same flag records and compare them.

  compat.py OLD NEW DEVDIR WORKDIR [--full] [--with-be]
      (--full: about 25k runs; --with-be: 0x01000000 in w2/w3 as well, for
      a base that already has the issue #67 change)

DEVDIR is a mkfixture.py devset (15 partitions). For every record of the
matrix and every command (dry run, dry run with --save-dir, --write), both
binaries run on a fresh copy of the record; exit code, stdout, stderr (the
work directory replaced by a placeholder), both flag partitions afterwards
and every saved block must be identical. Validity words are 0, 1 and 7 only:
0x01000000 (issue #67) is the one value whose handling changed on purpose
(be67.py tests it).
"""
import itertools, os, shutil, struct, subprocess, sys

old, new, dev, work = sys.argv[1:5]
full = "--full" in sys.argv[5:]
with_be = "--with-be" in sys.argv[5:]
pm = os.path.join(dev, "proc_mtd")
flag0 = open(os.path.join(dev, "mtd10"), "rb").read()
env = dict(os.environ, ASAN_OPTIONS="detect_leaks=0")
runs = fails = 0


def put(rec10, rec11):
    with open(os.path.join(dev, "mtd10"), "wb") as f:
        f.write(rec10)
    with open(os.path.join(dev, "mtd11"), "wb") as f:
        f.write(rec11)


def one(binary, args, rec10, rec11):
    save = os.path.join(work, "save")
    shutil.rmtree(save, ignore_errors=True)
    os.makedirs(save)
    put(rec10, rec11)
    argv = [binary] + [save if a == "@SAVE" else a for a in args] + \
        ["--proc-mtd", pm, "--dev-dir", dev]
    p = subprocess.run(argv, capture_output=True, env=env)
    saved = {n: open(os.path.join(save, n), "rb").read() for n in sorted(os.listdir(save))}
    return (p.returncode, p.stdout.replace(work.encode(), b"W"),
            p.stderr.replace(work.encode(), b"W"),
            open(os.path.join(dev, "mtd10"), "rb").read(),
            open(os.path.join(dev, "mtd11"), "rb").read(), saved)


def same(desc, args, rec10, rec11):
    global runs, fails
    runs += 1
    a, b = one(old, args, rec10, rec11), one(new, args, rec10, rec11)
    if a != b:
        fails += 1
        what = [n for n, x, y in zip(("rc", "stdout", "stderr", "flag", "flagback", "saved"), a, b) if x != y]
        print(f"FAIL {desc} {' '.join(args)}: differs in {', '.join(what)}")
        if "stdout" in what or "stderr" in what:
            print("--- old\n" + (a[1] + a[2]).decode(errors="replace"))
            print("--- new\n" + (b[1] + b[2]).decode(errors="replace"))


def record(w, tail_ff=False, base=flag0):
    b = bytearray(base)
    b[0:24] = struct.pack("<6I", *w)
    if tail_ff:
        b[0x18:0x7c] = b"\xff" * (0x7c - 0x18)
    return bytes(b)


WRITE_CMDS = ["oneshot-slot1", "trial-slot1", "mark-slot0-valid", "commit-slot0", "commit-slot1"]
mtd4 = os.path.join(dev, "mtd4")
img = open(os.path.join(dev, "mtd2"), "rb").read()     # a complete HDR2 image
erased = b"\xff" * len(img)
w01 = (0, 1, 2)
w23 = (0, 1, 7, 0x01000000) if with_be else (0, 1, 7)
w4s = (0, 3, 8, 9) if full else (0, 9)
w5s = (0, 1, 2) if full else (0, 1)
# the default run keeps the two extra cases small; --full runs every case
# over the whole matrix
small = (w01, w01, w23, w23, (0,), (0, 1))
whole = (w01, w01, w23, w23, w4s, w5s)
cases = [("slot B image", img, False, whole),
         ("slot B erased", erased, False, whole if full else small),
         ("24-byte record", img, True, whole if full else small)]
for name, slotb, tail, axes in cases:
    open(mtd4, "wb").write(slotb)
    n0 = runs
    for w in itertools.product(*axes):
        r = record(w, tail)
        d = f"{name} {w}"
        same(d, ["show"], r, r)
        same(d, ["state"], r, r)
        for c in WRITE_CMDS:
            same(d, [c], r, r)
            same(d, [c, "--save-dir", "@SAVE"], r, r)
            same(d, [c, "--write", "--save-dir", "@SAVE"], r, r)
        same(d, ["clear-fail-count"], r, r)
        same(d, ["clear-fail-count", "--write"], r, r)
    print(f"{name}: {runs - n0} command runs")

# flagback differs from flag
open(mtd4, "wb").write(img)
r = record((0, 0, 1, 1, 0, 0))
rb = record((0, 0, 1, 1, 3, 0))
for c in ["show", "state", "oneshot-slot1", "commit-slot0", "clear-fail-count"]:
    same("records differ", [c], r, rb)
    same("records differ", [c, "--write"] + (["--save-dir", "@SAVE"] if c in WRITE_CMDS else []), r, rb)

# restore: saved blocks with w0..w3 in 0/1/7, and an erased block
saved = os.path.join(work, "saved.bin")
cur = record((0, 0, 1, 1, 0, 0))
for w in itertools.product((0, 1), (0, 1), w23, w23):
    open(saved, "wb").write(record(w + (0, 0))[:0x20000])
    same(f"restore {w}", ["restore", saved], cur, cur)
    same(f"restore {w}", ["restore", saved, "--write"], cur, cur)
open(saved, "wb").write(b"\xff" * 0x20000)
same("restore erased", ["restore", saved, "--write"], cur, cur)

print(f"RESULT: {runs - fails} passed, {fails} failed (identical old/new runs)")
sys.exit(1 if fails else 0)
