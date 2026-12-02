#!/usr/bin/env bash
# ci/build.sh - build the G-2425G OpenWrt release (GitHub Actions or locally).
#
#   ci/build.sh [prepare] [build] [bundle]     (default: all three)
#
# Stages
#   prepare  OpenWrt at the pinned base + openwrt-patches/, pinned feeds,
#            the packages/ symlinks, the files overlay for FLAVOUR and the
#            .config (diffconfig, then modules (=m) dropped in release)
#   build    = toolchain + image:
#     toolchain  downloads, host tools and the cross toolchain
#     image      the flash tools for the box (static mipsel), then the image
#   bundle   dist/: install.sh, install-from-pc.sh (hashes pinned), the
#            flash tools, the factory and sysupgrade images, SHA256SUMS and
#            release-notes.md (changelog since the previous v* tag, then
#            the install text); checks the image before it is published
#   notes    (only when named) print the changelog section
#   readme   (only when named) put this release's one-liners in README.md
#   tckey    (only when named) print the host-tools/toolchain cache key
#
# Environment
#   OPENWRT_DIR  OpenWrt tree (default ./openwrt). Cloned if missing; an
#                existing tree is used only if it holds exactly the base +
#                these patches.
#   FLAVOUR      release (default) or dev. dev keeps the owner's files
#                overlay (authorized_keys -> early SSH); release ships none.
#   RELEASE      release name (default: the tag, else dev-<commit>)
#   REPO         owner/name on GitHub (default: GITHUB_REPOSITORY or
#                dtechterminal/g2425g-openwrt-port), for the download URLs
#   DIST         output directory (default ./dist)
#   JOBS         make -j (default: nproc)
#   CCACHE       1: build with ccache (CONFIG_CCACHE, dir openwrt/.ccache);
#                CI caches that directory between runs
#   MAKE_WRAP    command prefixed to every OpenWrt make, e.g.
#                "flock /path/.build.lock" when the tree is shared
#   FORCE_FILES  1: replace an existing openwrt/files that this script did
#                not create (it is moved to openwrt/files.ci-saved)
set -euo pipefail

TOP=$(cd "$(dirname "$0")/.." && pwd)
cd "$TOP"

OPENWRT_URL=${OPENWRT_URL:-https://github.com/openwrt/openwrt.git}
OPENWRT_BASE=43276866f7fd98951943de8110351b317e382f82
DEVICE=nokia_g-2425g
TARGET=econet/en7528
IMG_PREFIX=openwrt-econet-en7528-$DEVICE
KERNEL_MAX=$((0x5f0000))		# what the stock bootram copies

OPENWRT_DIR=$(realpath -m "${OPENWRT_DIR:-$TOP/openwrt}")
FLAVOUR=${FLAVOUR:-release}
REPO=${REPO:-${GITHUB_REPOSITORY:-dtechterminal/g2425g-openwrt-port}}
DIST=$(realpath -m "${DIST:-$TOP/dist}")
JOBS=${JOBS:-$(nproc)}
MAKE_WRAP=${MAKE_WRAP:-}
if [ -z "${RELEASE:-}" ]; then
	if [ "${GITHUB_REF_TYPE:-}" = tag ]; then
		RELEASE=$GITHUB_REF_NAME
	else
		RELEASE=dev-$(git -C "$TOP" rev-parse --short=10 HEAD)
	fi
fi
BASE_URL=https://github.com/$REPO/releases/download/$RELEASE

log() { printf '\n### %s\n' "$*"; }
die() { printf 'ci/build.sh: %s\n' "$*" >&2; exit 1; }
owmake() { $MAKE_WRAP make -C "$OPENWRT_DIR" "$@"; }

case "$FLAVOUR" in release|dev) ;; *) die "FLAVOUR must be release or dev";; esac
case "$RELEASE" in *[!A-Za-z0-9._+-]*|'') die "bad RELEASE name: $RELEASE";; esac

patch_ids() { git patch-id --stable | cut -d' ' -f1 | sort; }

prepare_tree() {
	if [ ! -d "$OPENWRT_DIR/.git" ]; then
		log "OpenWrt $OPENWRT_BASE + openwrt-patches"
		git init -q "$OPENWRT_DIR"
		git -C "$OPENWRT_DIR" fetch -q --depth 1 "$OPENWRT_URL" "$OPENWRT_BASE"
		git -C "$OPENWRT_DIR" checkout -q -b g2425g FETCH_HEAD
		git -C "$OPENWRT_DIR" -c user.name=ci -c user.email=ci@localhost \
			am -q --committer-date-is-author-date "$TOP"/openwrt-patches/*.patch
	else
		log "existing tree $OPENWRT_DIR"
		git -C "$OPENWRT_DIR" cat-file -e "$OPENWRT_BASE^{commit}" 2>/dev/null ||
			die "$OPENWRT_DIR does not contain the base commit $OPENWRT_BASE"
		local want have
		want=$(cat "$TOP"/openwrt-patches/*.patch | patch_ids)
		have=$(git -C "$OPENWRT_DIR" format-patch -q --stdout "$OPENWRT_BASE..HEAD" | patch_ids)
		[ "$want" = "$have" ] ||
			die "$OPENWRT_DIR is not base + openwrt-patches (patch-ids differ)"
		git -C "$OPENWRT_DIR" diff --quiet HEAD -- . ':!feeds.conf' ||
			die "$OPENWRT_DIR has uncommitted changes to tracked files"
	fi
}

prepare_feeds() {
	cp "$TOP/configs/feeds.conf" "$OPENWRT_DIR/feeds.conf"
	local stale=0 name url rev
	while read -r _ name url; do
		rev=${url#*^}
		[ "$(git -C "$OPENWRT_DIR/feeds/$name" rev-parse HEAD 2>/dev/null)" = "$rev" ] || stale=1
	done < <(grep '^src-git ' "$TOP/configs/feeds.conf")
	if [ "$stale" = 1 ]; then
		log "feeds: update (pinned)"
		(cd "$OPENWRT_DIR" && ./scripts/feeds update -a)
	else
		log "feeds: already at the pinned revisions"
	fi
	(cd "$OPENWRT_DIR" && ./scripts/feeds install -a >/dev/null)
	install -C -m 0644 "$TOP"/packages/asterisk-codec-amr/patches-asterisk/*.patch \
		"$OPENWRT_DIR/feeds/telephony/net/asterisk/patches/"
	for p in "$TOP"/packages/*/; do
		p=${p%/}
		# never even offer the package that installs the owner's DXS blobs
		[ "$(basename "$p")" = g2425g-dxs-firmware ] && [ "$FLAVOUR" = release ] && continue
		ln -sfn "$(realpath --relative-to="$OPENWRT_DIR/package" "$p")" "$OPENWRT_DIR/package/$(basename "$p")"
	done
}

# files overlay: dev = the owner's configs/files (with authorized_keys),
# release = a copy without any key, so nothing but the normal dropbear runs
prepare_files() {
	local f=$OPENWRT_DIR/files
	if [ -e "$f" ] || [ -L "$f" ]; then
		if [ ! -e "$f/.g2425g-ci" ] && ! { [ -L "$f" ] && [ "$(readlink "$f")" = ../configs/files ]; }; then
			[ "${FORCE_FILES:-0}" = 1 ] || die "$f exists and was not made by ci/build.sh (FORCE_FILES=1 moves it to files.ci-saved)"
			rm -rf "$f.ci-saved"
			mv "$f" "$f.ci-saved"
		elif [ -L "$f" ] && [ "$FLAVOUR" = release ]; then
			[ "${FORCE_FILES:-0}" = 1 ] || die "$f is the dev overlay symlink; FORCE_FILES=1 moves it to files.ci-saved for a release build"
			rm -rf "$f.ci-saved"
			mv "$f" "$f.ci-saved"
		else
			rm -rf "$f"
		fi
	fi
	if [ "$FLAVOUR" = dev ]; then
		ln -s ../configs/files "$f"
	else
		mkdir "$f"
		cp -a "$TOP/configs/files/." "$f/"
		rm -f "$f/etc/dropbear/authorized_keys" "$f/usr/sbin/g2425g-bootflag" "$f/usr/sbin/g2425g-kernelwrite"
		touch "$f/.g2425g-ci"
	fi
	# the release name, for the updater (cortex-update) and the web UI;
	# dev builds are dev-<commit> and never count as a release
	mkdir -p "$f/etc"
	printf 'RELEASE=%s\nFLAVOUR=%s\n' "$RELEASE" "$FLAVOUR" > "$f/etc/g2425g-release"
	log "files overlay: $FLAVOUR, release $RELEASE"
}

prepare_config() {
	local c=$OPENWRT_DIR/.config
	cp "$TOP/configs/g2425g-test.diffconfig" "$c"
	if [ "${CCACHE:-0}" = 1 ]; then
		printf 'CONFIG_DEVEL=y\nCONFIG_CCACHE=y\n' >> "$c"
	fi
	owmake defconfig >/dev/null
	if [ "$FLAVOUR" = release ]; then
		# Packages built as modules (=m) are not in the image; building them
		# only costs CI time. Drop them and prove the image set is unchanged.
		local y0 y1
		y0=$(grep '^CONFIG_PACKAGE_.*=y$' "$c" | sort)
		for _ in 1 2 3; do
			grep -q '^CONFIG_PACKAGE_.*=m$' "$c" || break
			sed -i 's/^\(CONFIG_PACKAGE_[^=]*\)=m$/# \1 is not set/' "$c"
			owmake defconfig >/dev/null
		done
		y1=$(grep '^CONFIG_PACKAGE_.*=y$' "$c" | sort)
		[ "$y0" = "$y1" ] || { diff <(echo "$y0") <(echo "$y1") || true; die "dropping =m packages changed the image package set"; }
		grep -q '^CONFIG_PACKAGE_.*=m$' "$c" && die "=m packages keep coming back: $(grep '^CONFIG_PACKAGE_.*=m$' "$c" | head -3)"
		grep -q '^CONFIG_PACKAGE_g2425g-dxs-firmware=y' "$c" && die "g2425g-dxs-firmware selected"
	fi
	grep -q "^CONFIG_TARGET_econet_en7528_DEVICE_$DEVICE=y" "$c" || die "device not selected after defconfig"
	log "config: $(grep -c '^CONFIG_PACKAGE_.*=y$' "$c") packages in the image, $(grep -c '^CONFIG_PACKAGE_.*=m$' "$c" || true) as modules"
}

stage_prepare() {
	prepare_tree
	prepare_feeds
	prepare_files
	prepare_config
}

# Cache key for staging_dir/host + toolchain: only what the host tools and
# the toolchain are built from (the OpenWrt base, our changes under tools/,
# toolchain/, include/, scripts/, the kernel version files, and the
# toolchain-related .config lines). Package or image changes keep the key.
stage_tckey() {
	[ -f "$OPENWRT_DIR/.config" ] || die "run the prepare stage first"
	{
		echo "$OPENWRT_BASE"
		git -C "$OPENWRT_DIR" diff "$OPENWRT_BASE" HEAD -- tools toolchain include scripts rules.mk \
			'target/linux/generic/kernel-*'
		grep -E '^CONFIG_(GCC|BINUTILS|LIBC|MUSL|GDB|TOOLCHAIN|EXTERNAL_TOOLCHAIN|KERNEL_HEADERS|LINUX_|USE_|SSP|PKG_FORTIFY|PKG_CC|CCACHE|DEVEL|SOFT_FLOAT|CPU_TYPE|ARCH|TARGET_(ARCH|BOARD|SUBTARGET|SUFFIX|OPTIMIZATION|CFLAGS|mips|econet))' \
			"$OPENWRT_DIR/.config" | sort
	} | sha256sum | cut -c1-16
}

stage_toolchain() {
	[ -f "$OPENWRT_DIR/.config" ] || die "run the prepare stage first"
	log "download"
	owmake -j"$JOBS" download || owmake -j1 download V=s
	log "tools and toolchain"
	owmake -j"$JOBS" tools/install toolchain/install || owmake -j1 V=s tools/install toolchain/install
}

stage_image() {
	[ -f "$OPENWRT_DIR/.config" ] || die "run the prepare stage first"
	log "flash tools (static mipsel)"
	make -C "$TOP/tools/flash" clean >/dev/null
	make -C "$TOP/tools/flash" mipsel STAGING_DIR="$OPENWRT_DIR/staging_dir"
	# the image ships bootflag and kernelwrite in /usr/sbin
	install -D -m 0755 "$TOP/tools/flash/build/mipsel/bootflag" "$OPENWRT_DIR/files/usr/sbin/g2425g-bootflag"
	install -D -m 0755 "$TOP/tools/flash/build/mipsel/kernelwrite" "$OPENWRT_DIR/files/usr/sbin/g2425g-kernelwrite"
	log "image"
	owmake -j"$JOBS" || owmake -j1 V=s
}

u32le() { od -An -tu4 -j "$2" -N4 "$1" | tr -d ' '; }

check_image() {
	local fac=$1 sup=$2 kl tmp
	log "checking the image"
	[ "$(head -c 4 "$fac")" = HDR2 ] || die "factory image has no HDR2 header"
	kl=$(u32le "$fac" $((0x50)))
	[ "$kl" -le "$KERNEL_MAX" ] || die "kernel_len $(printf 0x%x "$kl") > $(printf 0x%x $KERNEL_MAX): the stock bootram cannot load it"
	printf 'HDR2 kernel_len 0x%x (max 0x%x)\n' "$kl" "$KERNEL_MAX"
	[ "$(dd if="$fac" bs=1 skip=$((0x700000)) count=4 2>/dev/null)" = "UBI#" ] || die "no UBI at 7 MiB in the factory image"

	tmp=$(mktemp -d)
	tar -xOf "$sup" "sysupgrade-$DEVICE/root" > "$tmp/root"
	"$OPENWRT_DIR/staging_dir/host/bin/unsquashfs4" -no-progress -d "$tmp/r" "$tmp/root" \
		etc/dropbear etc/uci-defaults etc/g2425g-release lib/preinit usr/share/rpcd sbin/g2425g-deadman usr/sbin >/dev/null
	if [ "$FLAVOUR" = release ]; then
		[ ! -e "$tmp/r/etc/dropbear/authorized_keys" ] || [ ! -s "$tmp/r/etc/dropbear/authorized_keys" ] ||
			die "release image contains etc/dropbear/authorized_keys"
	fi
	grep -qx "RELEASE=$RELEASE" "$tmp/r/etc/g2425g-release" && grep -qx "FLAVOUR=$FLAVOUR" "$tmp/r/etc/g2425g-release" ||
		die "the image's /etc/g2425g-release is not $RELEASE ($FLAVOUR)"
	for f in etc/uci-defaults/99-g2425g-slotb-test lib/preinit/15_early_ssh sbin/g2425g-deadman \
	         usr/sbin/g2425g-bootflag usr/share/rpcd/ucode/g2425g-slot.uc usr/share/rpcd/acl.d/g2425g-slot.json; do
		[ -s "$tmp/r/$f" ] || die "image is missing /$f"
	done
	cmp -s "$tmp/r/usr/sbin/g2425g-bootflag" "$TOP/tools/flash/build/mipsel/bootflag" ||
		die "the image's g2425g-bootflag is not this build's bootflag"
	echo "rootfs: authorized_keys $( [ -s "$tmp/r/etc/dropbear/authorized_keys" ] && echo present || echo absent), overlay files present"
	rm -rf "$tmp"
}

stage_bundle() {
	local bin=$OPENWRT_DIR/bin/targets/$TARGET
	local fac=$IMG_PREFIX-squashfs-factory.bin sup=$IMG_PREFIX-squashfs-sysupgrade.bin
	[ -f "$bin/$fac" ] && [ -f "$bin/$sup" ] || die "images missing in $bin (build stage)"
	check_image "$bin/$fac" "$bin/$sup"

	log "bundle $RELEASE -> $DIST"
	rm -rf "$DIST"
	mkdir -p "$DIST"
	cp "$bin/$fac" "$bin/$sup" "$DIST/"
	cp "$TOP/tools/flash/build/mipsel/slotcompose" "$TOP/tools/flash/build/mipsel/slotwrite" \
	   "$TOP/tools/flash/build/mipsel/bootflag" "$DIST/"
	file "$DIST/slotcompose" 2>/dev/null | grep -q 'MIPS.*statically linked' ||
		{ command -v file >/dev/null && die "slotcompose is not a static MIPS binary"; }
	ISHA=$(python3 "$TOP/ci/stamp.py" "$DIST" "$RELEASE" "$BASE_URL" "$fac")
	(cd "$DIST" && sha256sum install.sh install-from-pc.sh slotcompose slotwrite bootflag "$fac" "$sup" > SHA256SUMS)
	# the pins inside install.sh must be the published hashes
	local name pin
	for name in slotcompose slotwrite bootflag factory; do
		pin=$(sed -n "s/^PIN_$name='\([0-9a-f]\{64\}\)'$/\1/p" "$DIST/install.sh")
		grep -q "^$pin  " "$DIST/SHA256SUMS" || die "install.sh pin for $name is not in SHA256SUMS"
	done
	write_notes "$fac" "$sup"
	sed -n "/^## What's new/,/^## About/p" "$DIST/release-notes.md" | head -n 40
	sed -n '/^## Install/,/^## Manual/p' "$DIST/release-notes.md" | head -n 20
	ls -l "$DIST"
}

# "## What's new in RELEASE": the commit subjects since the previous v* tag,
# one bullet each, without merges and commits that only touch docs, notes
# or CI (the box's update popup shows this section)
changelog() {
	local prev range c subj files
	prev=$(git -C "$TOP" describe --tags --abbrev=0 --match 'v[0-9]*' HEAD^ 2>/dev/null || true)
	range=${prev:+$prev..}HEAD
	echo "## What's new in $RELEASE"
	echo
	# Hand-written, plain-language notes win: notes/releases/<tag>.md
	if [ -f "$TOP/notes/releases/$RELEASE.md" ]; then
		sed -e '/^# /d' "$TOP/notes/releases/$RELEASE.md"
		echo
		return
	fi
	[ -n "$prev" ] || echo "First release."
	git -C "$TOP" log --no-merges --format=%H "$range" | while read -r c; do
		subj=$(git -C "$TOP" log -1 --format=%s "$c")
		case "$subj" in
		docs:*|doc:*|notes:*|notes/*|ci:*|README*|Merge\ *|tools:*|research:*|vpn-bench:*|bench:*) continue ;;
		esac
		files=$(git -C "$TOP" diff-tree --no-commit-id --name-only -r "$c" |
			grep -Ev '^(notes/|handoff/|docs/|ci/|\.github/)|\.md$' || true)
		[ -n "$files" ] || continue
		# Markdown: keep the subject as text
		printf -- '- %s\n' "$(printf '%s' "$subj" | sed 's/[<>]/\\&/g')"
	done
	[ -z "$prev" ] || printf '\nChanges since %s.\n' "$prev"
	echo
}

write_notes() {
	local fac=$1 sup=$2 kl
	kl=$(u32le "$DIST/$fac" $((0x50)))
	changelog > "$DIST/release-notes.md"
	cat >> "$DIST/release-notes.md" <<EOF
## About

OpenWrt for the Nokia G-2425G (EcoNet EN7528), installed into the second
firmware slot. The stock firmware in slot A is never touched, and the first
boot is a one-shot trial: if you do not click **Keep OpenWrt** in the web UI
within 15 minutes, or the box restarts, it goes back to stock by itself.

Read the [README](https://github.com/$REPO#readme) before installing.

## Install in one line

Log in to the **stock firmware's root shell** (telnet or SSH) and paste:

\`\`\`
cd /tmp && curl -kfsSLo i.sh $BASE_URL/install.sh && echo "$ISHA  i.sh" > i.sum && sha256sum -c i.sum && sh i.sh
\`\`\`

The box needs internet access for this. \`-k\` is there because the stock curl
has no CA certificates; the SHA-256 in the line pins install.sh, and
install.sh pins every file it downloads.

**No internet on the stock firmware?** Connect a Linux or macOS PC to a LAN
port and run on the PC:

\`\`\`
curl -fsSL $BASE_URL/install-from-pc.sh | sh
\`\`\`

It downloads and verifies the release, serves it on your LAN, and prints the
line to paste into the stock shell (it can also run it over SSH for you).

After the reboot open https://192.168.1.254/, set a password, and click
**Keep OpenWrt**.

## Manual install

\`\`\`
cd /tmp
for f in slotcompose slotwrite bootflag $fac SHA256SUMS; do curl -kfsSLO $BASE_URL/\$f; done
grep -v -e install -e sysupgrade SHA256SUMS > s.sum && sha256sum -c s.sum
chmod +x slotcompose slotwrite bootflag
./bootflag show                              # commit=0 next_active=0 active=0
./slotcompose --check-stock /dev/mtd2
./slotcompose $fac /dev/mtd2 slotb.bin
./slotwrite /dev/mtd4 image1 slotb.bin --ubi-at 0x700000           # dry run
./slotwrite /dev/mtd4 image1 slotb.bin --ubi-at 0x700000 --write
mkdir -p /tmp/flag-save
./bootflag oneshot-slot1 --write --save-dir /tmp/flag-save
reboot
\`\`\`

Copy /tmp/flag-save off the box before the reboot. Details, updating and the
way back to stock: [README](https://github.com/$REPO#readme).

## Updating an installed box

Boxes running a release show this update in the web UI (Settings > System >
Firmware, and a popup) and install it with one click. By hand: use
\`$sup\` with sysupgrade (LuCI: System > Backup / Flash Firmware).

## Files

| File | What |
|---|---|
| install.sh | installer for the stock firmware's shell |
| install-from-pc.sh | offline helper for a PC on the box's LAN |
| slotcompose, slotwrite, bootflag | static MIPS tools the installer runs (source: tools/flash) |
| $fac | slot-B image without the stock loader (slotcompose adds the box's own) |
| $sup | sysupgrade image for a box that already runs OpenWrt |
| SHA256SUMS | SHA-256 of every file |

Kernel image 0x$(printf %x "$kl") bytes (the stock loader takes up to 0x5f0000).
Built from $(git -C "$TOP" rev-parse HEAD) on OpenWrt $OPENWRT_BASE.
No Nokia or vendor binaries are included: the stock boot loader slot B needs
is copied from your own slot A by slotcompose.
EOF
}

# README: replace the block between the one-liner markers with this
# release's lines (run after bundle; commit the README with the tag)
stage_readme() {
	[ -f "$DIST/install.sh" ] || die "run the bundle stage first"
	local isha
	isha=$(sha256sum "$DIST/install.sh" | cut -d' ' -f1)
	python3 - "$TOP/README.md" "$RELEASE" "$BASE_URL" "$isha" <<'PYEOF'
import re, sys
p, rel, url, sha = sys.argv[1:]
s = open(p).read()
block = f"""<!-- one-liner:begin (ci/build.sh readme) -->
Release **{rel}**. On the stock firmware's root shell, with internet:

```
cd /tmp && curl -kfsSLo i.sh {url}/install.sh && echo "{sha}  i.sh" > i.sum && sha256sum -c i.sum && sh i.sh
```

Without internet on the stock firmware, on a Linux or macOS PC on the box's LAN:

```
curl -fsSL {url}/install-from-pc.sh | sh
```
<!-- one-liner:end -->"""
n = re.subn(r"<!-- one-liner:begin.*?<!-- one-liner:end -->", lambda m: block, s, flags=re.S)
if n[1] != 1:
    sys.exit("README.md: one-liner markers not found")
open(p, "w").write(n[0])
PYEOF
	log "README.md one-liners set to $RELEASE"
}

stages=("$@")
[ ${#stages[@]} -gt 0 ] || stages=(prepare build bundle)
for s in "${stages[@]}"; do
	case "$s" in
	prepare) stage_prepare ;;
	build) stage_toolchain; stage_image ;;
	toolchain) stage_toolchain ;;
	image) stage_image ;;
	bundle) stage_bundle ;;
	readme) stage_readme ;;
	notes) changelog ;;
	tckey) stage_tckey ;;
	*) die "unknown stage $s" ;;
	esac
done
