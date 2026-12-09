# Release pipeline: design decisions

The owner was away when this was built (2026-12-01), so the choices are recorded here.

## Pieces

| Piece | Where | What |
|---|---|---|
| on-box composer | `tools/flash/slotcompose.c`, `lzmadec.c` | C twin of `compose-slot.py` + `add-bootram.py`: reads the factory image and the bootram trailer from slot A (read-only), runs the same checks, writes the slot-B image. Byte-identical output; tested against the Python on synthetic and real images (`test-compose.sh`) |
| installer | `installer/install.sh` | busybox 1.16 ash; preflight, pinned downloads, compose, slotwrite dry run then write, `bootflag oneshot-slot1`, prints the old flag block, reboots |
| offline helper | `installer/install-from-pc.sh` | PC downloads over TLS, verifies, serves the bundle over HTTP on the LAN, prints a hash-pinned line for the stock shell, optionally runs it over SSH |
| stamping | `ci/stamp.py` | writes release name, base URL, factory size and every SHA-256 into the two scripts; refuses if a placeholder is left |
| build | `ci/build.sh` | prepare / toolchain / image / bundle / readme, plus lint, check, base, tckey, notes; same script in Actions and locally |
| drift checks | `ci/build.sh lint`, `ci/test-lint.sh` | lint runs at the start of prepare and on its own; `ci/test-lint.sh` (CI host tests) breaks one thing at a time in a scratch tree and expects lint, the dev-key check or the image check (`check` stage, on fixture images) to fail |
| CI | `.github/workflows/release.yml` | two jobs. **build** (`contents: read`, checkout with `persist-credentials: false`): host tests, prepare, toolchain, image, bundle; uploads the checked `dist/` as an artifact. **publish** (`v*` tags only, `needs: build`, `contents: write`): downloads that artifact, `sha256sum -c SHA256SUMS`, refuses any listed name that is not a plain file name, uploads exactly those files plus SHA256SUMS **as a pre-release** (boxes are not offered it yet), then opens a pull request with the README one-liner (`readme/<tag>`). push to `main` (except README/`notes/`-only pushes): build only (artifact), which keeps the caches in main's scope where every tag run can restore them (caches saved on a tag ref are invisible to the next tag); `workflow_dispatch`: build only (artifact); with `promote=TAG`: check out TAG, check the release signature (`tools/release/check.sh`), then mark that release latest. Only `GITHUB_TOKEN` |
| release signature | `tools/release/` | `keygen.sh` (once: the owner's Ed25519 and ML-DSA-65 key pairs), `sign.sh TAG` (owner's PC: signs the release's SHA256SUMS, uploads SHA256SUMS.sig), `verify.sh` (the check the box's `cortex-sigverify` does), `check.sh TAG` (the promote job's check); `lib.sh` holds the format. Host test: `tools/test/release-sign/test.sh` |
| Keep / Return | `configs/files/usr/share/rpcd/ucode/g2425g-slot.uc` + ACL; `luci-app-cortex` `cortex/slot.js` | rpcd object `g2425g.slot` (status, keep, revert, keepalive), dry run unless `dry_run: false`; Firmware tab in Settings > System and a dashboard banner during a trial boot |

## Decisions

- **Release signature (2026-12-10).** Before this, a firmware update was
  checked only against the SHA256SUMS of the same GitHub release: whoever
  controlled the GitHub account or CI could ship firmware every box would
  take. Now the owner signs SHA256SUMS on his PC with two keys that never
  touch GitHub: Ed25519 (classical) and ML-DSA-65 (post-quantum, FIPS 204).
  A box (cortex-update with `cortex-sigverify`, luci-cortex) accepts a
  signature only when **both** verify, so it stays safe if either algorithm
  is broken. The file is `SHA256SUMS.sig`, format v1 (`tools/release/lib.sh`):
  a header line `g2425g-signature v1`, then one `<alg> <keyid> <base64>`
  line per signature. Lines of other algorithms are ignored, so a later
  release can add e.g. SLH-DSA without breaking older boxes; lines naming
  an untrusted key are ignored, so keys can be rotated by signing with old
  and new keys for a while. The keys the box trusts live in luci-cortex
  (`packages/cortex-update/files/keys`, named `<alg>-<keyid>.pem`), not in
  this repository: `check.sh` fetches them at the cortex pin of the tag it
  checks. The asset name has one home, `ci/build.sh` `SIG_ASSET`, checked
  against update.uc `SIG`; the format's header, size limit and algorithms
  are checked against `cortex-sigverify.c` (both skipped, with a note, for a
  cortex pin from before signatures).
- **Release order.** Tag → CI builds and publishes a **pre-release** (the
  box asks GitHub for `/releases/latest`, which never returns a pre-release,
  so no box sees it) → the owner runs `tools/release/sign.sh <tag>` on his
  PC (it checks the new signature before and after the upload) → the owner
  runs `gh workflow run release.yml -f promote=<tag>`; the promote job
  checks out the tag and runs `tools/release/check.sh <tag>`, and only marks
  the release latest when SHA256SUMS.sig verifies under the keys that
  firmware trusts. Then merge the `readme/<tag>` pull request. GitHub's
  ubuntu-24.04 runners have OpenSSL 3.0 (no ML-DSA), so `check.sh` and the
  host test run in a digest-pinned Alpine 3.22 container (OpenSSL 3.5,
  `lib.sh` `OPENSSL_IMAGE`) there. The owner's PC needs OpenSSL 3.5 or later.

- **Trust anchor.** The one-line command pins `install.sh` by SHA-256; `install.sh`
  pins every other file. The stock curl has no CA bundle, hence `-k`; integrity comes
  from the hashes, not TLS. The offline helper downloads with TLS on the PC and
  serves plain HTTP on the LAN for the same reason.
- **Flag block output.** Stock busybox 1.16 has no `base64` applet, but has
  `uuencode -m`, so the installer prints `gzip | uuencode -m` (`begin-base64 … ====`)
  and falls back to `base64` if uuencode is missing.
- **busybox `sha256sum -c`** in 1.16 needs two spaces between hash and name; the
  one-liner uses two. Newer busyboxes and coreutils accept one as well.
- **Flavour switch at runtime, fixed at build time.** `/lib/g2425g/flavour.sh` says
  `dev` when the read-only image carries a non-empty
  `etc/dropbear/authorized_keys`, else `release`. The owner's builds (key present)
  behave exactly as before. Release: LAN .254/24 with DHCP on, RA as stock
  OpenWrt, Wi-Fi off, dropbear :22 with password logins, no preinit SSH, rc.local
  does not restart one, dead-man 15 min (dev: 10). A password-enabled preinit
  dropbear is never started: preinit sees only the ROM shadow (empty root password).
- **Release overlay.** `ci/build.sh` copies `configs/files` without
  `authorized_keys` instead of symlinking it, and refuses to replace a `files` it did
  not create unless `FORCE_FILES=1` (then it is moved to `files.ci-saved`).
- **Modules dropped in release.** `=m` packages (Asterisk and its libraries) are not in
  the image, so CI does not build them; `ci/build.sh` proves the `=y` set is unchanged
  after dropping them. `g2425g-dxs-firmware` (the owner's MaxLinear blobs) is not even
  linked into a release tree.
- **Feeds pinned** in `configs/feeds.conf` to the revisions of the owner's tree,
  through the GitHub mirrors.
- **CI caches** `dl/` and `staging_dir/{host,toolchain-*}`, keyed on the OpenWrt base,
  the patches and the `.config` hash; after a restore the stamp files are touched so
  OpenWrt does not rebuild tools and toolchain (its timestamp check compares stamps
  with the freshly checked-out sources). The toolchain cache is saved right after the
  toolchain step, so a failed image build still leaves a warm cache.
- **Run time** on a 4-core `ubuntu-24.04` runner: estimated ~2.5–3 h cold (tools
  ~25 min, toolchain ~40 min, kernel + packages + LuCI ~90 min), ~1–1.5 h warm. The
  job timeout is 340 min. Not yet measured: the workflow has never run.
- **README one-liners.** The hash changes with every release, so the README block
  between the `one-liner` markers shows the shape; `ci/build.sh readme` stamps the
  real lines for a release. The workflow's publish job runs it after the release is
  out, pushes the README commit to a `readme/<tag>` branch and opens a pull
  request for it (main is protected; the only step with a push token; a
  failure there does not fail the release). The release notes always carry the
  real lines.
- **Derived values, not literals.** The slot geometry (kernel maximum
  `HDR2_MAX_KERNEL`, the UBI offset `UBI_OFF`, 0x700000 until common.h has it) comes
  from `tools/flash/common.h`; the dead-man minutes come from the single
  `= release ] && LIMIT=N` line in `sbin/g2425g-deadman` (exactly one such line, N
  whole minutes in seconds). The release notes print these values, and lint fails
  when `install.sh` or `README.md` disagree with them.
- **Dev builds need a key.** `FLAVOUR=dev` without
  `configs/files/etc/dropbear/authorized_keys` fails at the start of prepare, before
  the tree or the files overlay is touched, and again in the image check: such an
  image is stamped dev but boots as release (no early SSH).
- **Keep / Return backend** is a ucode rpcd plugin calling `g2425g-bootflag`
  (`commit-slot1` / `commit-slot0`), saving the old block under
  `/root/g2425g-flag-save/<date>-keep|revert`. Keep also stops the dead-man and clears
  `/etc/g2425g-commit-pending`. Return reboots 3 s after the flag write, detached from
  rpcd. "More time" touches `/tmp/keepalive`; the dead-man writes
  `/tmp/deadman.state` (`<epoch> <window>`) for the countdown.
- **Git history.** Local `main` still has the pre-public history; the public README
  commit (29767a1 on origin/main) was cherry-picked onto it (same patch-id) so the
  README could be extended. `git rebase --onto origin/main <old-root> main` drops it.

## Tested / not tested

- Host: `tools/flash/test.sh` (incl. `test-compose.sh`), `installer/test.sh` under
  busybox 1.16 (the stock version), 1.38 and plain sh; one end-to-end run of the
  release `install.sh` with the real factory image and a real slot-A backup copy
  (host-built tools, file-backed partitions).
- Box (OpenWrt, slot B committed): the rpcd plugin's status and dry runs; the UI
  against the live box with the repo's view files served by request interception and
  `g2425g.slot` stubbed in the browser (keep/revert never reached the box).
- **Not tested:** the static MIPS tools inside `install.sh` on a real stock box; a
  release image booting; the GitHub workflow itself (never run).
