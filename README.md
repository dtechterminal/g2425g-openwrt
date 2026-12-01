# OpenWrt for the Nokia G-2425G (EcoNet EN7528)

OpenWrt (current `main`, Linux 6.18) on the Nokia/Alcatel-Lucent **G-2425G-A** GPON ONT.
OpenWrt is installed into the box's **second firmware slot (slot B)**. The stock Nokia
firmware stays untouched in slot A as a fallback, and the bootloader returns to it on
its own if OpenWrt keeps failing to boot.

> **Status: experimental.** This has been developed and tested on one unit. It works
> as a LAN router or access point on an existing network. **GPON (fibre) does not work
> yet**, so this can't replace the ONT on a fibre line today. Read the whole page before
> flashing. You need an SSH key, a Linux PC, and root access to the stock firmware
> (see below; no UART is needed).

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
| LEDs | mapped in the device tree; the Wi-Fi LEDs aren't yet checked by eye |
| GPON / fibre WAN | ❌ research only, see [notes/research/gpon.md](notes/research/gpon.md) |
| FXS phone port (PEF32001) | 🧪 packaged, disabled by default, never run, see [notes/research/fxs.md](notes/research/fxs.md) |
| USB | not tested |

There is no Wi-Fi 6: neither radio supports 802.11ax.

## Repository layout

| Path | What |
|---|---|
| `openwrt-patches/` | The OpenWrt tree changes (`git format-patch`), plus build instructions in its README |
| `packages/` | Extra OpenWrt packages: `luci-theme-cortex`, `luci-app-cortex` (UniFi-style UI), the FXS stack |
| `configs/` | Build config (`g2425g-test.diffconfig`) and the files overlay (early SSH, boot-count/commit logic) |
| `tools/flash/` | `slotwrite`, `bootflag`, `kernelwrite`: small C tools that write slot B and the boot flag, with a host test suite |
| `tools/compose-slot.py` | Builds the slot-B image from the OpenWrt factory image plus the bootram trailer from *your* slot A |
| `notes/` | Port plan and research notes: bootloader slot logic, image format, hardware, GPON, FXS, UI |
| `gpon/`, `fxs/` | Offline research tools and prototypes for the fibre and phone ports |

## 1. Build

Tested on Arch-based Linux. You need the usual [OpenWrt build prerequisites](https://openwrt.org/docs/guide-developer/toolchain/install-buildsystem).

```sh
git clone https://github.com/dtechterminal/g2425g-openwrt-port.git
cd g2425g-openwrt-port

# Your SSH public key. REQUIRED: the image only allows SSH by key, and you
# need a shell to finish the install. This file is gitignored.
mkdir -p configs/files/etc/dropbear
cat ~/.ssh/id_ed25519.pub > configs/files/etc/dropbear/authorized_keys

# OpenWrt tree with the port's patches (exact commit in openwrt-patches/README.md)
git clone https://github.com/openwrt/openwrt.git openwrt
cd openwrt
git checkout -b nokia-g2425g "$(sed -n 's/^    \([0-9a-f]\{40\}\).*/\1/p' ../openwrt-patches/README.md | head -1)"
git am ../openwrt-patches/*.patch
ln -s ../configs/files files
./scripts/feeds update -a && ./scripts/feeds install -a
for p in ../packages/*; do ln -s "../$p" package/; done
cp ../configs/g2425g-test.diffconfig .config && make defconfig
make -j"$(nproc)" toolchain/install      # the flash tools need the toolchain
cd ..

make -C tools/flash all files test         # cross-builds the tools, runs the host tests
make -C openwrt -j"$(nproc)"
```

This gives you:
- `openwrt/bin/targets/econet/en7528/openwrt-econet-en7528-nokia_g-2425g-squashfs-factory.bin`, for the first install;
- `…-squashfs-sysupgrade.bin`, for later updates;
- `tools/flash/build/mipsel/{slotwrite,bootflag}`, static binaries that run on the stock firmware.

### Defaults of the image

These are tuned for using the box **behind an existing router** (the author's setup):
- LAN `192.168.1.254/24`, with gateway and DNS `192.168.1.1`.
- DHCP and IPv6 RA servers are **off**, and Wi-Fi radios are configured but **disabled**.
- SSH is by key only: preinit SSH on port **22** from early boot, and the normal dropbear on port **2222**.
- LuCI runs at `https://192.168.1.254/` with a self-signed certificate. **Set a root password** under System → Administration.

To change these defaults, edit `configs/files/etc/uci-defaults/99-g2425g-slotb-test` before building.
It runs once, and your own settings survive later sysupgrades.

## 2. Get a root shell on the stock firmware

The installer runs from the stock firmware's root shell, so no UART is needed. Some ISP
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

## 3. Back up everything first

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

## 4. First install (from stock, into slot B)

```sh
# compose the slot-B image: OpenWrt kernel + YOUR stock bootram trailer + UBI at 7 MiB
python3 tools/compose-slot.py \
  openwrt/bin/targets/econet/en7528/openwrt-econet-en7528-nokia_g-2425g-squashfs-factory.bin \
  backup/mtd2.bin slotb.trx

# upload the tools and the image to the stock firmware's /tmp
for f in tools/flash/build/mipsel/slotwrite tools/flash/build/mipsel/bootflag slotb.trx; do
  ssh <stock-ssh-opts> <user>@192.168.1.254 "cat > /tmp/$(basename $f)" < "$f"
done
```

On the stock shell:

```sh
cd /tmp && chmod 755 slotwrite bootflag
./slotwrite /dev/mtd4 image1 slotb.trx --ubi-at 0x700000           # dry run: checks only
./slotwrite /dev/mtd4 image1 slotb.trx --ubi-at 0x700000 --write   # must end with VERIFY OK
mkdir -p save && ./bootflag oneshot-slot1 --write --save-dir /tmp/save
# copy /tmp/save/* to your PC now (it's the original flag block), then:
reboot
```

`slotwrite` writes slot B (`image1`) only, and verifies everything it writes. It refuses
to touch any other partition. `oneshot-slot1` arms a **single trial boot** of slot B.

The box now boots OpenWrt **once**:
- Log in within 10 minutes with `ssh root@192.168.1.254` (port 22, your key).
- During a trial boot, a dead-man timer reboots back to stock after 10 minutes unless
  `/tmp/keepalive` is touched. If anything is wrong, just wait or power-cycle: you're
  back on stock.

If everything looks good, make OpenWrt the default on the OpenWrt shell:

```sh
g2425g-bootflag commit-slot1 --write --save-dir /root/flag-save
```

From then on:
- The box boots OpenWrt by default.
- After each healthy boot (SSH up and the LAN has an address), `/etc/init.d/g2425g-bootcount`
  clears the bootloader's failure counter.
- After 9 failed boots in a row, the bootloader switches back to stock by itself.

## 5. Updating

Use normal sysupgrade from the shell (tested) or LuCI (System → Backup / Flash firmware). Use the
`…-sysupgrade.bin` file:

```sh
sysupgrade -v /tmp/openwrt-econet-en7528-nokia_g-2425g-squashfs-sysupgrade.bin
```

The platform upgrade code runs these steps:
1. Arms a trial boot.
2. Rewrites the kernel area of slot B (validated, then verified after writing).
3. Updates the UBI root.
4. Reboots.

The first healthy boot commits slot B again. If the new image doesn't come up, the
bootloader falls back to stock (slot A).

## 6. Going back to stock

From OpenWrt:

```sh
g2425g-bootflag commit-slot0 --write --save-dir /root/flag-save && reboot
```

Stock in slot A was never modified. To restore the original flag block saved during the install exactly, run
`bootflag restore <saved-block-file> --write` on stock, or `g2425g-bootflag restore …` on OpenWrt.

## Recovery

- **OpenWrt doesn't boot:** after 9 failed boots in a row the bootloader switches to stock
  by itself. A trial boot (first install or sysupgrade) falls back on the next reboot.
- **SSH from early boot:** port 22 answers from preinit on, before most of the system starts,
  so a broken init or network config can still be fixed or reflashed.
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

## License

GPL-2.0-only, the same as OpenWrt, unless a file or package says otherwise. Packages that
ship third-party data or assets carry their own licence files. No vendor firmware or blobs
are included: the FXS firmware is extracted from your own backup at build time.
