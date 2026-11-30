# Build environment: OpenWrt main for econet/en7528 (2026-12-01)

Status: **done**. Tree cloned, feeds installed, config seeded, and `tools/install` + `toolchain/install` both finished without errors
(2026-12-01 00:41 to 01:08 IST, about 27 min at -j12). No sudo used.

## Host (verified)
- CachyOS (Arch-based), kernel 7.3.3, 16 threads, 31 GiB RAM (only ~4-10 GiB free while the owner's other workloads run), 146 GB free on /home.
- Host gcc 16.2.1, GNU make 4.4.1, Python 3.14.10. Present: git, gawk, flex, bison, perl, rsync, unzip, wget, curl, file, patch,
  bzip2, xz, zstd, pkg-config, gettext, ncursesw6-config + `/usr/include/ncurses.h`, zlib.h, openssl/ssl.h.
- Not installed: `swig`. OpenWrt's prereq check doesn't require it, and nothing in this config needs it. It is only needed for packages
  that build Python bindings via swig (e.g. some U-Boot/pylibfdt builds). If one ever needs it: no-root option is
  `pip install swig` into a venv under the session scratchpad and put its `bin/` first in PATH, or ask the owner to `pacman -S swig`.
- `make prereq`: passes, nothing missing (verified). Nothing needed root.

## Tree
- `openwrt/` = clone of https://github.com/openwrt/openwrt, branch `main`, HEAD
  **`cbfbf7c3ccf713453f148cf1090d937d73a8d46a`** (2026-11-30 18:20 +0100, "qualcommax: drop 0902 clock label patch").
  `openwrt/` added to the project `.gitignore`.
- Feeds (from `feeds.conf.default`), HEADs after `./scripts/feeds update -a`:
  - packages `cb5ea4b9aa92fe785fe5d3bbba5ed03756ec963f`
  - luci `50e4585f1064f27edb054f7469d6751e3b5fef1b`
  - routing `ea8633da9c461a9bdc62a0323439d31180762e03`
  - telephony `06feffc2c154993f555b43756ef7db6dd7e58225`
  - video `cad79c97f6aa54949a9a5846a8fb69924bc034e8`
- Target econet: `KERNEL_PATCHVER:=6.18`, kernel **6.18.64** (`target/linux/generic/kernel-6.18`). FEATURES `dt source-only squashfs nand usb`.
  en7528 subtarget: `ARCH:=mipsel`, `CPU_TYPE:=24kc` (packages arch `mipsel_24kc`, even though the SoC is a 1004Kc).
- `target/linux/econet/patches-6.18/` has 61 patches. Many are upstream backports tagged v6.19 through **v7.4**, e.g.
  `041-v7.3-PCI-mediatek-Add-support-for-EcoNet-EN7528-SoC`, `045-03-v7.4-pinctrl-airoha-add-support-of-en7528-SoC`,
  `046-v7.3-net-phy-mediatek-add-EcoNet-EN7528-PHY-support`. The rest are local (100-econet-add-en7528-soc, SPI-NAND snfi,
  MTK BMT, USB PHY, UART). So "latest kernel patches" here means 6.18.64 plus these backports. Newer kernels aren't wired up for econet.
- Recent econet history: `4f4a218dcb`, `92b290614c`, `a1b5d54cf9` (6.18.56 bump), `72b6967e22`, `411a8112dd`, ...

## Commands run (in /home/ankur/g2425g-openwrt-port/openwrt)
```
git clone https://github.com/openwrt/openwrt openwrt
./scripts/feeds update -a     > ../openwrt-feeds-update.log 2>&1   # rc=0
./scripts/feeds install -a    > ../openwrt-feeds-install.log 2>&1  # rc=0
printf 'CONFIG_TARGET_econet=y\nCONFIG_TARGET_econet_en7528=y\nCONFIG_TARGET_econet_en7528_DEVICE_en7528_generic=y\nCONFIG_TARGET_ROOTFS_INITRAMFS=y\n' > .config
make defconfig                > ../openwrt-defconfig.log 2>&1       # rc=0
./scripts/diffconfig.sh 2>/dev/null | grep -E '^(CONFIG_|# CONFIG_)' > ../configs/en7528-initramfs.seed
make prereq                                                          # OK
nohup setsid make -j12 tools/install toolchain/install V=s \
    > /home/ankur/g2425g-openwrt-port/openwrt-build-toolchain.log 2>&1 < /dev/null &
```
- I used `-j12` rather than `-j14` because only about 4 GB of RAM was free at launch. 12 GB of swap is available.
- Restore the config: `cp ../configs/en7528-initramfs.seed .config && make defconfig`.

## Config (verified from .config)
Seed (`/home/ankur/g2425g-openwrt-port/configs/en7528-initramfs.seed`):
```
CONFIG_TARGET_econet=y
CONFIG_TARGET_econet_en7528=y
CONFIG_TARGET_econet_en7528_DEVICE_en7528_generic=y
CONFIG_TARGET_INITRAMFS_COMPRESSION_NONE=y
CONFIG_TARGET_ROOTFS_INITRAMFS=y
```
Resulting: `CONFIG_LINUX_6_18=y`, GCC 15.3.0, binutils 2.46.1, musl, `CONFIG_GDB=y` (default), squashfs rootfs also enabled.
Initramfs compression defaults to NONE. That's fine for RAM-boot via `xmdm`+`jump`, but the image recipe still needs checking
against the bootram loader (see the econet image Makefile: `KERNEL_LOADADDR 0x80020000`, LZMA limit 7480k, vmlinuz.bin). Not verified yet.

## Warnings seen (benign, verified)
- `feeds install` prints "has a dependency on 'libpam'/'libtirpc'/..., which does not exist". This comes from the
  core-only scan before the feed packages are linked. Normal.
- `make defconfig` prints 4 kconfig "recursive dependency detected!" errors, all in **feeds/video** qt5base/qt6base
  (`BUILD_qt6base-gui_DRM`, `BUILD_qt5base-gui_OPENGL_OPENGLES2`). Non-fatal (rc=0) and irrelevant to this target. To silence them:
  `./scripts/feeds uninstall -a -p video` or comment out the video feed.
- The build log contains `Error N (ignored)` lines from libtool `distclean` and elfutils `uninstall` in the
  configure/prepare steps. These are expected; make marks them as ignored. Watch for `failed to build` / `make: ***` / `make[1]: ***` instead.

## Build status (final, verified)
- Started 2026-12-01 00:41 IST. All host tools installed by about 00:51 IST (`staging_dir/host/stamp/.tools_compile_*` present, no
  failures; host gcc 16 caused no breakage).
- Toolchain: binutils 2.46.1, fortify-headers, gcc-15.3.0-initial, gdb, kernel headers (6.18.64), musl and gcc-15.3.0-final were all
  installed (`staging_dir/toolchain-mipsel_24kc_gcc-15.3.0_musl/stamp/`). make exited about 01:08 IST with no non-ignored `***` errors.
  `mipsel-openwrt-linux-musl-gcc --version` gives `OpenWrt GCC 15.3.0 toolchain-e27d4eccb3`. The full log is
  `/home/ankur/g2425g-openwrt-port/openwrt-build-toolchain.log` (~100k lines). Tree size after the build: 7.3 GB.
- Only cosmetic notes: "Makeinfo is missing", so no info docs are built. Harmless.
- To re-check a future background build:
  ```
  pgrep -af 'make -j12 tools/install'
  grep -nE 'failed to build|^make: \*\*\*|^make\[1\]: \*\*\*' openwrt-build-toolchain.log
  ls -A openwrt/staging_dir/toolchain-mipsel_24kc_gcc-15.3.0_musl/stamp/
  ```
  The toolchain is done when the gcc_final/musl stamps appear and make has exited without errors.
- Next step after that: `make -j12 target/linux/compile` or `make -j12 V=s` for the en7528_generic initramfs, then a G-2425G DTS
  (separate task).
