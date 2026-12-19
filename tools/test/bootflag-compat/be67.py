#!/usr/bin/env python3
"""bootflag on the flag record of issue #67, from both starting states.

  be67.py BOOTFLAG DEVDIR

DEVDIR is a mkfixture.py devset; this turns it into the 14-partition flash
of issue #67 (no mtd14 "data") and runs BOOTFLAG over the whole life of an
install, with the bootloader's own writes in between (it boots next_active,
writes next_active = commit back before loading, counts the boot in w4 and
sets w5 to the slot it boots; bootflag-logic in notes/research):

  slot B start: stock runs from slot B with the record the reporter of #67
  posted (w0..w5 = 1 1 0x01000000 0x01000000 0 1, bytes 0x18-0x7b erased;
  its record sha256 and the one bootflag previewed for commit-slot0 are
  checked), the installer's commit-slot0, the restart into slot A, then the
  slot A start below.

  slot A start: oneshot-slot1 (the install), the trial boot, commit-slot1
  (Keep OpenWrt), a later boot and clear-fail-count (bootcount),
  trial-slot1 and commit-slot1 (sysupgrade), commit-slot0 (Return to stock)
  and the boot into stock.

After every write: the words are the expected ones, flagback equals flag,
w2/w3 still hold 0x01000000, and no byte past w5 differs from the block
before the install (so 0x18-0x7b stay erased).
"""
import hashlib, os, shutil, struct, subprocess, sys, tempfile

bf, dev = sys.argv[1:3]
BE = 0x01000000
BLK = 0x20000
# the reporter's record (bootflag show, v2026.12.39) and the record its
# commit-slot0 dry run previewed (issue #67)
REPORTED = "8a202d580afc56090ee7adfff725f4c4da6cc78ca75be965773838685d334f6e"
REPORTED_C0 = "aab91eedbafc943db267c4f7614e217bb4e7eb921898a45fba164445b873f13e"
env = dict(os.environ, ASAN_OPTIONS="detect_leaks=0")
passed = failed = 0


def ok(cond, desc):
    global passed, failed
    if cond:
        passed += 1
        print("PASS " + desc)
    else:
        failed += 1
        print("FAIL " + desc)


pm = os.path.join(dev, "proc_mtd")
lines = [l for l in open(pm).read().splitlines() if not l.startswith("mtd14:")]
if os.path.exists(os.path.join(dev, "mtd14")):
    os.unlink(os.path.join(dev, "mtd14"))
PM_A = "\n".join(lines) + "\n"
root = next(l.split()[1] for l in lines if l.startswith("mtd3:"))
PM_B = (PM_A.replace('mtd2: 02200000 00020000 "linux"', 'mtd2: 02200000 00020000 "image0"')
        .replace('mtd3: %s 00020000 "rootfs"' % root, 'mtd3: 02200000 00020000 "linux"')
        .replace('mtd4: 02200000 00020000 "image1"', 'mtd4: %s 00020000 "rootfs"' % root))
assert PM_B != PM_A and "data" not in PM_A
# slot B holds a complete HDR2 image (bootflag checks it before pointing at it)
shutil.copyfile(os.path.join(dev, "mtd2"), os.path.join(dev, "mtd4"))
F10, F11 = os.path.join(dev, "mtd10"), os.path.join(dev, "mtd11")
save = tempfile.mkdtemp(dir=os.environ.get("TMPDIR"))


def words():
    return list(struct.unpack("<6I", open(F10, "rb").read(24)))


def set_words(w, erase_all=False):
    for p in (F10, F11):
        b = bytearray(open(p, "rb").read())
        if erase_all:
            b[0:BLK] = b"\xff" * BLK
        b[0:24] = struct.pack("<6I", *w)
        open(p, "wb").write(b)


def boot(slot):
    """the bootloader: boot next_active once, counted, then commit"""
    w = words()
    assert w[1] == slot, (w, slot)
    w[1] = w[0]
    w[4] += 1
    w[5] = slot
    set_words(w)


def bootflag(*args):
    shutil.rmtree(save, ignore_errors=True)
    os.makedirs(save)
    argv = [bf] + [save if a == "@SAVE" else a for a in args] + ["--proc-mtd", pm, "--dev-dir", dev]
    p = subprocess.run(argv, capture_output=True, text=True, env=env)
    return p.returncode, p.stdout + p.stderr


def record_sha():
    return hashlib.sha256(open(F10, "rb").read(0x7c)).hexdigest()


def step(desc, args, want):
    before = open(F10, "rb").read(BLK)
    rc, out = bootflag(*args, "--write", "--save-dir", "@SAVE")
    f, fb = open(F10, "rb").read(BLK), open(F11, "rb").read(BLK)
    ok(rc == 0 and "DONE: flag and flagback updated and verified" in out, desc + " (rc %d)" % rc)
    ok(words() == want, "  words %s (got %s)" % (want, words()))
    ok(f == fb, "  flagback == flag")
    ok(f[24:] == BLOCK[24:], "  bytes past w5 as before the install (0x18-0x7b erased)")
    ok(open(os.path.join(save, "flag.blk0.bin"), "rb").read() == before, "  the block before saved")
    if rc:
        print(out)


def lifecycle_from_a():
    step("A: oneshot-slot1 (install)", ["oneshot-slot1"], [0, 1, BE, BE, 0, 0])
    boot(1)
    ok(words() == [0, 0, BE, BE, 1, 1], "A: trial boot of slot B")
    step("A: commit-slot1 (Keep OpenWrt)", ["commit-slot1"], [1, 1, BE, BE, 0, 1])
    boot(1)
    rc, out = bootflag("clear-fail-count", "--write")
    ok(rc == 0 and words() == [1, 1, BE, BE, 0, 1], "A: clear-fail-count (boot healthy)")
    ok(open(F10, "rb").read(BLK)[24:] == BLOCK[24:] and
       open(F10, "rb").read(BLK) == open(F11, "rb").read(BLK), "  rest of the block unchanged")
    step("A: trial-slot1 (sysupgrade)", ["trial-slot1"], [0, 1, BE, BE, 0, 1])
    boot(1)
    step("A: commit-slot1 (bootcount after the upgrade)", ["commit-slot1"], [1, 1, BE, BE, 0, 1])
    step("A: commit-slot0 (Return to stock)", ["commit-slot0"], [0, 0, BE, BE, 0, 1])
    open(pm, "w").write(PM_A)
    boot(0)
    ok(words() == [0, 0, BE, BE, 1, 0], "A: stock in slot A boots")


# ---- slot B start: the reporter's box ---------------------------------------
open(pm, "w").write(PM_B)
set_words([1, 1, BE, BE, 0, 1], erase_all=True)
BLOCK = open(F10, "rb").read(BLK)
ok(record_sha() == REPORTED, "B: fixture record == the record posted in #67 (sha256)")
rc, out = bootflag("show")
ok(rc == 0 and "format: w2/w3 hold 0x01000000" in out and
   "format: bytes 0x18-0x7b: flag erased, flagback erased" in out, "B: show")
rc, out = bootflag("commit-slot0")
ok(rc == 0 and ("record sha256        = " + REPORTED_C0) in out and "DRY RUN" in out,
   "B: commit-slot0 dry run previews the record bootflag v2026.12.39 previewed in #67")
ok(record_sha() == REPORTED, "  dry run wrote nothing")
for c in ("oneshot-slot1", "commit-slot1"):
    rc, out = bootflag(c, "--write", "--save-dir", "@SAVE")
    ok(rc == 1 and record_sha() == REPORTED and not os.listdir(save),
       "B: %s refused (stock is in slot B), nothing written" % c)
step("B: commit-slot0 (installer: slot A becomes the default)", ["commit-slot0"], [0, 0, BE, BE, 0, 1])
ok(record_sha() == REPORTED_C0, "  the written record == the previewed one")
open(pm, "w").write(PM_A)
boot(0)
ok(words() == [0, 0, BE, BE, 1, 0], "B: restart into stock in slot A")
rc, out = bootflag("clear-fail-count", "--write")
ok(rc == 0 and words() == [0, 0, BE, BE, 0, 0], "B: stock clears its boot count")
lifecycle_from_a()

# ---- slot A start ------------------------------------------------------------
open(pm, "w").write(PM_A)
set_words([0, 0, BE, BE, 0, 0], erase_all=True)
BLOCK = open(F10, "rb").read(BLK)
lifecycle_from_a()

shutil.rmtree(save, ignore_errors=True)
print("RESULT: %d passed, %d failed (issue #67 records)" % (passed, failed))
sys.exit(1 if failed else 0)
