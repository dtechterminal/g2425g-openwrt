# OpenWrt for the Nokia G-2425G (EcoNet EN7528)

[![Latest release](https://img.shields.io/github/v/release/dtechterminal/g2425g-openwrt-port?include_prereleases&sort=semver)](https://github.com/dtechterminal/g2425g-openwrt-port/releases/latest)
[![release build](https://github.com/dtechterminal/g2425g-openwrt-port/actions/workflows/release.yml/badge.svg)](https://github.com/dtechterminal/g2425g-openwrt-port/actions/workflows/release.yml)

OpenWrt (current `main`, Linux 6.18) on the Nokia/Alcatel-Lucent **G-2425G-A** GPON ONT.
OpenWrt is installed into the box's **second firmware slot (slot B)**. The stock Nokia
firmware stays untouched in slot A as a fallback, and the bootloader returns to it on
its own if OpenWrt keeps failing to boot.

> **Status: experimental.** This has been developed and tested on one unit. It works
> as a LAN router or access point on an existing network. **GPON (fibre) does not work
> yet**, so this can't replace the ONT on a fibre line today. Read the whole page before
> flashing. All you need is root access to the stock firmware's shell (see below; no
> UART is needed). [Releases](https://github.com/dtechterminal/g2425g-openwrt-port/releases) install with one command.

## What works

| Area | State |
|---|---|
| Boot from NAND slot B, stock kept in slot A | ✅ with an automatic fallback to stock |
| 4× Gigabit LAN (EN7528 switch) | ✅ |
| Wi-Fi 2.4 GHz (MT7603E, 802.11n 2×2) | ✅ driver up, WPA2/WPA3-SAE |
| Wi-Fi 5 GHz (MT7663, 802.11ac 2×2) | ✅ driver up, WPA2/WPA3-SAE |
| Hardware watchdog, sysupgrade (safe trial + auto-commit) | ✅ |
| LuCI over HTTPS, with the Cortex UniFi-style theme and views | ✅ |
| SQM, nlbwmon, WireGuard, adblock-fast, UPnP, DDNS | ✅ in the image |
| Internet speed test (speedtest.net servers, from the dashboard or on a schedule) | ✅ measures the router's own path to the internet, so a slower link on that path caps it |
| Internet latency to Google, Microsoft and Cloudflare (editable, up to 6 hosts) | ✅ every minute from the router: ICMP, or the TCP handshake to port 443 for hosts that drop ping; favicons fetched by the router |
| LEDs | mapped in the device tree; the Wi-Fi LEDs aren't yet checked by eye |
| GPON / fibre WAN | ❌ research only, see [notes/research/gpon.md](notes/research/gpon.md) |
| FXS phone port (PEF32001) | 🧪 driver works on the box (dial tone, ringing, audio both ways checked without a handset); needs **your own** firmware, see [Phone port](#phone-port-fxs) |
| SIP account from the ISP over TR-069 | 🧪 packaged, **off by default**, tested against a local ACS simulator only, see [notes/research/voice-tr069.md](notes/research/voice-tr069.md) |
| USB | not tested |

There is no Wi-Fi 6: neither radio supports 802.11ax.

## Repository layout

| Path | What |
|---|---|
| `openwrt-patches/` | The OpenWrt tree changes (`git format-patch`), plus build instructions in its README |
| `packages/` | Extra OpenWrt packages: `luci-theme-cortex`, `luci-app-cortex` (UniFi-style UI), the FXS stack, the voice config and TR-069 client (`g2425g-voice`, `g2425g-cwmp`, `easycwmp`), client naming (`cortex-clientid`), the speed test (`cortex-speedtest`) and internet latency (`cortex-latency`) |
| `configs/` | Build config (`g2425g-test.diffconfig`, pinned `feeds.conf`) and the files overlay (first-boot defaults, early SSH, boot-count/commit logic, the slot backend for the web UI) |
| `tools/flash/` | `slotcompose`, `slotwrite`, `bootflag`, `kernelwrite`: small static C tools that build and write slot B and the boot flag, with a host test suite |
| `tools/compose-slot.py` | The PC-side twin of `slotcompose`: slot-B image = OpenWrt factory image + the bootram trailer from *your* slot A |
| `installer/` | `install.sh` (runs on the stock firmware), `install-from-pc.sh` (offline helper) and their tests |
| `ci/`, `.github/workflows/` | `ci/build.sh` builds a release (in GitHub Actions on a `v*` tag, or locally) |
| `notes/` | Port plan and research notes: bootloader slot logic, image format, hardware, GPON, FXS, UI |
| `gpon/`, `fxs/` | Offline research tools and prototypes for the fibre and phone ports |

## 1. Get a root shell on the stock firmware

Every install method runs from the stock firmware's root shell, so no UART is needed. Some ISP
builds have SSH/telnet enabled with an `ONTUSER` style account. Otherwise the usual
community route is:
1. Log in to the stock web UI as admin (the password is on the sticker).
2. Export the configuration backup.
3. Decrypt it with [rajkosto's `nokia-router-cfg-tool.py`](https://gist.github.com/rajkosto/e2b2455d457cc2be82dbb5c85e22d708), which has G2425 support.
4. Enable SSH/telnet and root access, then re-encrypt and import it.

Newer firmwares use a per-device encryption that needs extra device info; see the tool's notes.

The stock dropbear only speaks old algorithms, so connect with:
```sh
ssh -o KexAlgorithms=+diffie-hellman-group1-sha1 -o HostKeyAlgorithms=+ssh-rsa \
    -o PubkeyAcceptedAlgorithms=+ssh-rsa <user>@192.168.1.254
```

## 2. Back up everything first

From the stock shell, copy every MTD partition to your PC and keep it somewhere safe.
`ri`, `bosa` and `romfile` hold **per-unit data**: serials, MACs, the PLOAM password and
optics calibration. Never share them or commit them.

```sh
mkdir -p backup && for n in $(seq 0 14); do
  ssh <stock-ssh-opts> <user>@192.168.1.254 "cat /dev/mtd$n" > backup/mtd$n.bin
done
ssh <stock-ssh-opts> <user>@192.168.1.254 "cat /proc/mtd" > backup/proc_mtd.txt
```

Check that `backup/proc_mtd.txt` lists `mtd2: "linux"` and `mtd4: "image1"` before you go
on. The tools refuse to run on any other layout.

## 3. Install in one line

On the **stock firmware's root shell**, with internet access on the box, paste the
first line. If the stock firmware has no internet (it usually has none without a fibre
line), run the second line on a Linux or macOS PC connected to a LAN port instead.

<!-- one-liner:begin (ci/build.sh readme) -->
Release **v2026.12.1**. On the stock firmware's root shell, with internet:

```
cd /tmp && curl -kfsSLo i.sh https://github.com/dtechterminal/g2425g-openwrt-port/releases/download/v2026.12.1/install.sh && echo "37d37c45eaa0dedaf08221f30ba4c56ec5975e468df611d241749ceb14e95ea2  i.sh" > i.sum && sha256sum -c i.sum && sh i.sh
```

Without internet on the stock firmware, on a Linux or macOS PC on the box's LAN:

```
curl -fsSL https://github.com/dtechterminal/g2425g-openwrt-port/releases/download/v2026.12.1/install-from-pc.sh | sh
```
<!-- one-liner:end -->

**What the first line does:**
1. Downloads `install.sh` and runs it only if its SHA-256 matches the one in the line.
   `-k` is needed because the stock curl has no CA certificates. The pinned hash is
   what makes the download trustworthy, not TLS.
2. `install.sh` checks the box: the exact stock G-2425G-A flash layout (`/proc/mtd`),
   the SoC and model, that stock runs from slot A with nothing armed, and that `/tmp`
   and RAM have room. It refuses on anything unexpected, before writing anything.
3. It downloads `slotcompose`, `slotwrite`, `bootflag` and the factory image, each
   checked against a SHA-256 pinned inside `install.sh`.
4. `slotcompose` checks slot A and builds the slot-B image in `/tmp`. The Nokia
   bootram loader that slot B needs is copied from **your** slot A; it is never
   shipped.
5. `slotwrite` does a dry run, then asks before writing slot B (`image1`), and
   verifies the write by reading it back.
6. `bootflag oneshot-slot1` saves the original boot-flag blocks and arms **one** trial
   boot of slot B. `install.sh` prints the saved block (gzip + base64). Copy it
   somewhere safe.
7. It asks before rebooting (`sh i.sh -y` answers yes to both questions).

**What the second line does:** `install-from-pc.sh` downloads the release over normal
TLS and checks every file. It then serves the files on your LAN over plain HTTP, on a
port the OS picks, bound to the PC's LAN address. It prints a hash-pinned line to paste
into the stock shell, which runs `install.sh --base-url http://<pc>:<port>`. If you
give it a stock SSH user, it can run that line over SSH itself, with the old algorithms
the stock dropbear needs. Otherwise paste it. It needs `curl`, `sha256sum` (or
`shasum`) and Python 3.

**Why this is safe:**
- **Slot A (stock) is never written**, and neither are the bootloader or the per-unit
  partitions (`ri`, `bosa`, `romfile`).
- **The first OpenWrt boot is a one-shot trial.** The bootloader consumes it, so the
  next restart, for any reason, starts stock again.
- **A dead-man timer** reboots the trial back to stock after **15 minutes** unless you
  confirm. Pulling the power does the same.
- **You confirm in the web UI.** Open `https://192.168.1.254/` (self-signed
  certificate), log in as `root` with an empty password, and set a password. Then
  click **Keep OpenWrt** in the dashboard banner, or under Settings → System →
  Firmware. Only then does slot B become the default. **More time** pushes the
  dead-man timer back, and **Return to stock** goes back right away.
- Before an install or a Keep changes the boot flag, the old block is saved.

After **Keep OpenWrt**, the bootloader still falls back to stock by itself after 9
failed boots in a row (see [Recovery](#recovery)).

### Release defaults

Release images behave like a stock router's LAN side, so a PC cabled to a LAN port just
works:
- LAN `192.168.1.254/24` with the **DHCP server on**. dnsmasq stays quiet if it sees
  another DHCP server. IPv6 RA/DHCPv6 are as in stock OpenWrt.
- **No WAN**: GPON does not work yet. To use the box behind your router, set the LAN
  gateway and DNS, and turn DHCP off if your router serves it (Settings → Networks).
- Wi-Fi is configured but **disabled**. Turn it on under Settings → WiFi.
- SSH: the normal dropbear on port **22**, password login. Root has no password until
  you set one.

## 4. Manual install

The same steps by hand, with the files from a [release](https://github.com/dtechterminal/g2425g-openwrt-port/releases). Do §1 and §2
first. On the stock shell (replace `<tag>`):

```sh
cd /tmp
U=https://github.com/dtechterminal/g2425g-openwrt-port/releases/download/<tag>
F=openwrt-econet-en7528-nokia_g-2425g-squashfs-factory.bin
for f in slotcompose slotwrite bootflag $F SHA256SUMS; do curl -kfsSLO "$U/$f"; done
# verify: compare SHA256SUMS with the release page (or download it on a PC over TLS)
grep -e slot -e bootflag -e factory SHA256SUMS > s.sum && sha256sum -c s.sum
chmod 755 slotcompose slotwrite bootflag

./bootflag show                       # expect commit=0 next_active=0 active=0, records MATCH
./slotcompose --check-stock /dev/mtd2 # slot A: valid stock image + bootram trailer
./slotcompose $F /dev/mtd2 slotb.bin  # slot-B image = factory image + YOUR bootram
rm $F                                 # frees RAM

./slotwrite /dev/mtd4 image1 slotb.bin --ubi-at 0x700000           # dry run: checks only
./slotwrite /dev/mtd4 image1 slotb.bin --ubi-at 0x700000 --write   # must end with VERIFY OK

mkdir -p /tmp/save && ./bootflag oneshot-slot1 --write --save-dir /tmp/save
# copy /tmp/save/flag.blk0.bin to your PC now (the original flag block), e.g.:
#   gzip -c /tmp/save/flag.blk0.bin | uuencode -m flag.blk0.bin.gz
reboot
```

If the box has no internet, put the files on it some other way. One option: serve
them from a PC with `python3 -m http.server` and fetch them with
`curl -O http://<pc>:8000/<file>`. The SHA-256 check is what counts.

**Confirm.** Within 15 minutes, open `https://192.168.1.254/` and click **Keep
OpenWrt**. Over SSH instead:

```sh
g2425g-bootflag commit-slot1 --write --save-dir /root/flag-save
```

Until then, any restart or the dead-man timer brings stock back. On your own **dev**
builds (see §7) the timer is 10 minutes, and `touch /tmp/keepalive` resets it.

## 5. Updating

Use the release's `…-sysupgrade.bin` file with LuCI (System → Backup / Flash
Firmware) or from the shell:

```sh
sysupgrade -v /tmp/openwrt-econet-en7528-nokia_g-2425g-squashfs-sysupgrade.bin
```

The platform upgrade code runs these steps:
1. Arms a trial boot.
2. Rewrites the kernel area of slot B (validated, then verified after writing).
3. Updates the UBI root.
4. Reboots.

The first healthy boot commits slot B again by itself. If the new image doesn't come
up, the bootloader falls back to stock (slot A). Don't run `install.sh` on a box that
already runs OpenWrt. It refuses to.

## 6. Going back to stock

In the web UI: Settings → System → Firmware → **Return to stock**. It sets the boot
flags to slot A (after a dry run and a confirmation) and reboots. From the OpenWrt
shell:

```sh
g2425g-bootflag commit-slot0 --write --save-dir /root/flag-save && reboot
```

Stock in slot A was never modified. To put the original flag block back exactly, run
`bootflag restore flag.blk0.bin --write` on stock. That is the block `install.sh`
printed, or the one from `--save-dir`. On OpenWrt, use `g2425g-bootflag restore …`.
To decode the printed block, paste it into `uudecode` on stock or macOS, or into
`sed '1d;$d' | base64 -d | gunzip > flag.blk0.bin` on Linux.

## 7. Build from source

Tested on Arch-based Linux. You need the usual [OpenWrt build prerequisites](https://openwrt.org/docs/guide-developer/toolchain/install-buildsystem).

```sh
git clone https://github.com/dtechterminal/g2425g-openwrt-port.git
cd g2425g-openwrt-port

# Optional: your SSH public key makes a "dev" image (see the flavours below).
# Without it you get the same image as a release. This file is gitignored.
mkdir -p configs/files/etc/dropbear
cat ~/.ssh/id_ed25519.pub > configs/files/etc/dropbear/authorized_keys

# OpenWrt tree with the port's patches (exact commit in openwrt-patches/README.md)
git clone https://github.com/openwrt/openwrt.git openwrt
cd openwrt
git checkout -b nokia-g2425g "$(sed -n 's/^    \([0-9a-f]\{40\}\).*/\1/p' ../openwrt-patches/README.md | head -1)"
git am ../openwrt-patches/*.patch
ln -s ../configs/files files
cp ../configs/feeds.conf feeds.conf      # feeds pinned to the tested revisions
./scripts/feeds update -a && ./scripts/feeds install -a
for p in ../packages/*; do ln -s "../$p" package/; done
cat ../configs/g2425g-test.diffconfig $(ls ../configs/local.diffconfig 2>/dev/null) > .config && make defconfig
make -j"$(nproc)" toolchain/install      # the flash tools need the toolchain
cd ..

make -C tools/flash all files test         # cross-builds the tools, runs the host tests
make -C openwrt -j"$(nproc)"
```

`configs/local.diffconfig` (gitignored, optional) is a local package list appended to the config; CI never reads it.

This gives you:
- `openwrt/bin/targets/econet/en7528/openwrt-econet-en7528-nokia_g-2425g-squashfs-factory.bin`, for the first install;
- `…-squashfs-sysupgrade.bin`, for later updates;
- `tools/flash/build/mipsel/{slotcompose,slotwrite,bootflag}`, static binaries that run on the stock firmware.

For a profiling (debug) image, layer `configs/debug.diffconfig` on the test config in the `openwrt`
step above. It adds `perf` (about 3 MB more in the image), kernel perf events with the 1004K hardware
counters, and module symbols. It changes the kernel config, so it is not for releases:

```sh
cat ../configs/g2425g-test.diffconfig ../configs/debug.diffconfig $(ls ../configs/local.diffconfig 2>/dev/null) > .config && make defconfig
```

**Or build a whole release bundle** the way CI does: OpenWrt tree, pinned feeds,
config, image, then `dist/` with `install.sh` and the files it pins.

```sh
FLAVOUR=release ci/build.sh          # stages: prepare build bundle (see the script's header)
cd dist && sh install.sh --help      # install.sh in dist/ pins this build's files
```

Copy `dist/` to the box (or serve it, see §4) and run `sh install.sh --bundle .`
there. `ci/build.sh readme` puts a release's one-liners into this README.
Tagging `v*` on GitHub runs the same script in Actions and publishes the release.

### Image flavours

The image's first-boot defaults depend on whether
`configs/files/etc/dropbear/authorized_keys` held a key at build time. The check is
in `/lib/g2425g/flavour.sh`, which reads the read-only image, so adding a key later
doesn't change the flavour.

- **release** (no key, what CI builds): the [release defaults](#release-defaults)
  above. No SSH runs before the normal dropbear, and the dead-man timer is 15 minutes.
- **dev** (with your key), tuned for using the box **behind an existing router** (the
  author's setup):
  - LAN `192.168.1.254/24`, with gateway and DNS `192.168.1.1`.
  - DHCP and IPv6 RA servers **off**, Wi-Fi configured but **disabled**.
  - SSH by key only: preinit SSH on port **22** from early boot, and the normal
    dropbear on port **2222**.
  - Dead-man timer 10 minutes.

In both, LuCI runs at `https://192.168.1.254/` with a self-signed certificate. **Set
a root password.** To change the defaults, edit
`configs/files/etc/uci-defaults/99-g2425g-slotb-test` before building. It runs once,
and your own settings survive later sysupgrades.

### Installing your own build

Use the manual steps of §4 with your own files: `tools/flash/build/mipsel/*` and the
factory image. Or compose on the PC with `python3 tools/compose-slot.py <factory.bin>
backup/mtd2.bin slotb.bin`, which gives the same bytes as `slotcompose`, and upload
`slotb.bin`.



## Phone port (FXS)

The image has the phone-port drivers (`en75xx-voip`, `g2425g-fxs`) and the device-tree
nodes, but **not the voice chip's firmware**: the MaxLinear PEF32001 firmware and its
DC/DC coefficient file belong to the stock firmware and are not redistributed. You copy
them from your own box once. Nothing loads the phone drivers at boot. Without the files,
only the `identify` test works, the kernel log says `DXS firmware missing`, and
Settings → Phone shows "Firmware missing".

**Get the two files.** On a Linux PC on the box's LAN (needs `python3` and an
`unsquashfs` built with the legacy LZMA compressor), with this repository
checked out. Stock slot A is still on the box, so read it from OpenWrt:

```
ssh root@192.168.1.254 'cat /dev/mtd2ro' > slot-a.bin        # stock slot A, ~34 MB, read-only
fxs/tools/extract-dxs-firmware.sh slot-a.bin dxs-fw            # checks the SHA-256 of both files
ssh root@192.168.1.254 'mkdir -p /lib/firmware/airoha-voice'
for f in DXS_FW.bin DXS_BBD_IBB12.bin; do
  ssh root@192.168.1.254 "cat > /lib/firmware/airoha-voice/$f" < dxs-fw/airoha-voice/$f
done
```

If you made the stock backup in [step 2](#2-back-up-everything-first),
`fxs/tools/extract-dxs-firmware.sh backup/mtd2.bin dxs-fw` works too. The files stay in
`/lib/firmware/airoha-voice/` across sysupgrades (keep.d).

**Bring the line up.** The voice service `g2425g-voice` owns the line: once the boot is
marked healthy it loads the phone drivers and starts Asterisk with `chan_en75xx` (it has a
crash-loop guard). It is off by default:

```
uci set g2425g-voice.main.enabled=1; uci commit g2425g-voice
/etc/init.d/g2425g-voice enable; /etc/init.d/g2425g-voice start
/etc/init.d/g2425g-fxs info           # stage result, firmware, loaded drivers
```

Asterisk itself is not in the image (flash space), so install it with `apk` from a build of
this repository (`configs/g2425g-test.diffconfig` builds it as packages). The SIP account
is set up as described in the next section. The handset test (dial tone, echo, ringing)
and the bring-up log are in
[notes/research/fxs.md §9.7](notes/research/fxs.md#97-how-to-test-and-the-owners-handset-test).
For debugging only, `/etc/init.d/g2425g-fxs load MODE` / `unload` runs single bring-up
stages, and `fxs/asterisk-test/` has a hand-made LAN-only Asterisk setup
(`g2425g-fxs-test`), which refuses to run while g2425g-voice is active.

## Phone line: SIP account and TR-069

The SIP account for the phone port lives in `/etc/config/g2425g-voice`;
the `g2425g-voice` service turns it into Asterisk's config in tmpfs (it never
touches `/etc/asterisk`) and, with `g2425g-voice.main.enabled=1`, loads the FXS
drivers (once the boot is marked healthy) and runs Asterisk on the phone line. Owner
steps: [notes/research/fxs.md §9.7](notes/research/fxs.md). Many ISPs only hand the SIP password to their ACS,
so `g2425g-cwmp` (EasyCwmp with a G-2425G data model) can fetch it over TR-069.
It has three modes in `g2425g-cwmp.main.mode`:

- `off` (default): nothing runs, nothing listens, no firewall rule.
- `voice-only`: the ACS may read the device info and read and write only the
  voice service. Firmware download, reboot, factory reset and every other
  write are refused and logged.
- `full`: standard TR-069, but firmware download is still refused unless
  `main.allow_firmware_download=1` (an ISP image would not boot from slot B).

```
uci set g2425g-cwmp.acs.url='https://acs.isp.example/...'   # plus acs.username/password if needed
uci set g2425g-cwmp.main.mode='voice-only'
uci set g2425g-voice.main.enabled='1'
uci commit && /etc/init.d/g2425g-cwmp restart
```

To turn it off, set `mode` back to `off` and restart; `/etc/init.d/g2425g-cwmp show`
confirms that nothing listens on 7547. For a SIP account you enter yourself, leave
TR-069 off. The parameter mapping (InternetGatewayDevice and Device roots), the policy
table, the web UI API and the test procedure are in
[notes/research/voice-tr069.md](notes/research/voice-tr069.md).

## Recovery

- **OpenWrt doesn't boot:** after 9 failed boots in a row the bootloader switches to stock
  by itself. A trial boot (first install or sysupgrade) falls back on the next reboot.
- **A trial boot that went wrong:** wait 15 minutes, or power-cycle. You're back on stock.
- **SSH from early boot (dev images):** port 22 answers from preinit on, before most of
  the system starts, so a broken init or network config can still be fixed or reflashed.
  Release images don't run it: preinit only sees the image's empty root password.
- **UART (last resort):** the second-stage bootloader (`bootram>`) can load an initramfs into
  RAM over xmodem and `jump` to it. Its TFTP/`httpd` upgrade paths flash partitions **by file
  name, including the bootloader** (`tcboot.bin`). Don't use them unless you know exactly
  what they will write. See [notes/PORT_PLAN.md](notes/PORT_PLAN.md) (S2/S3) and
  [notes/research/bootloader-slot-logic.md](notes/research/bootloader-slot-logic.md).

## Credits

- The OpenWrt `econet` target and its maintainers (EN751221/EN7528 support).
- [bhvym-sudo/openwrt-port-dev-nokia-G-2425G-a-](https://github.com/bhvym-sudo/openwrt-port-dev-nokia-G-2425G-a-): the first G-2425G RAM-boot port and its hardware notes.
- [rajkosto's nokia-router-cfg-tool](https://gist.github.com/rajkosto/e2b2455d457cc2be82dbb5c85e22d708) (based on [0x41.cf's work](https://0x41.cf/reversing/2019/10/08/unlocking-nokia-g240wa.html)): Nokia config backup decryption.
- [Sirherobrine23/airoha_voip](https://github.com/Sirherobrine23/airoha_voip) and [airoha_kernel](https://github.com/Sirherobrine23/airoha_kernel): the FXS/voice and GPON driver bases.
- Inter font (OFL), Lucide icons (ISC).

The Cortex UI is inspired by the layout and interaction style of UniFi Network. It
contains no Ubiquiti code, assets, icons or trademarks, and this project is not affiliated
with Ubiquiti or Nokia.

## Notice

Nokia and the Nokia logo are trademarks of Nokia Corporation. This project is not
affiliated with or endorsed by Nokia; the logo is used only to identify the hardware it
runs on. The file is
`packages/luci-theme-cortex/htdocs/luci-static/cortex/brand-logo.svg`, the 2023 wordmark
from Wikimedia Commons: <https://commons.wikimedia.org/wiki/File:Nokia_2023.svg> (listed
there as public-domain text, but trademarked). A logo uploaded under Settings › System ›
Appearance replaces it on that router.

OpenWrt logo © OpenWrt project, CC BY-SA 4.0, source:
<https://commons.wikimedia.org/wiki/File:OpenWrt_Logo.svg>. The login page shows it
(`packages/luci-theme-cortex/htdocs/luci-static/cortex/openwrt-logo.svg`, Inkscape metadata
removed) in the "White & Blue" colourway of OpenWrt's
[logo usage guidelines](https://openwrt.org/_media/docs/guide-graphic-designer/openwrt-logo-usage-guidelines.pdf).

## License

GPL-2.0-only, the same as OpenWrt, unless a file or package says otherwise. Packages that
ship third-party data or assets carry their own licence files. No vendor firmware or blobs
are included: the FXS firmware is copied from your own box's stock firmware ([Phone port](#phone-port-fxs)).
