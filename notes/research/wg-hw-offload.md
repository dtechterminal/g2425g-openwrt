# WireGuard cipher offload on the Nokia G-2425G

WireGuard still encrypts and authenticates on the four MIPS VPEs. The
candidate MT7663 instruction set can run the cipher. An Andes N9 simulator
produced the correct ciphertexts and tags, and the router's Linux crypto
library independently matched the same 64 packet-format test cases.
Neither radio has processed a WireGuard packet in this experiment.

## What the board and stock firmware expose

Both PCIe functions were bound to their stock drivers on a healthy boot.
Both wireless devices had `disabled=1`. This setting establishes the
administrative state. It does not measure MCU idle time.

| Question | MT7663 (MT7613BE), `mt7615e` | MT7603E, `mt7603e` |
|---|---|---|
| What Linux loads | AP N9 image `mt7663_n9_rebb.bin`, 346,216 bytes, version `7663mp1827`, plus the 211,518-byte AP ROM patch | `mt7603_e2.bin`, 72,180 bytes, version `ap_pcie` |
| What the host loader establishes | The driver acquires a patch-download semaphore and starts the vendor patch. The AP image has three region descriptors. All three set `FW_FEATURE_SET_ENCRYPT`, which the driver translates into encrypted download mode. | The trailer gives the version, build date and a 72,140-byte length. The uploader includes four further bytes and requests a response. |
| Does ROM authenticate a replacement? | Unknown. The semaphore controls patch loading and the region flags select decryption. Neither supplies a signature verdict. | Unknown. The Linux trailer has no signature field. The device returns its own download and start status. |
| Instruction set | mt76 identifies the core as N9. Andes documents N9 as a 32-bit AndeStar V3 family. Little-endian GCC `-mcpu=n9` was tested in simulation. The exact silicon configuration is unverified. | MediaTek documents the PCIe interface and Wi-Fi DMA. The public product page and mt76 loader do not identify this MCU's instruction set. |
| Memory and clock | The three **image region lengths** are 273,584, 57,616 and 14,736 bytes. They do not establish spare SRAM or the capacities of ILM, DLM and SYSRAM. The MCU clock is unverified. | The upload length establishes the size of this vendor program. MCU clock, working RAM and instruction memory capacities are unverified. |

The MT7663BSN family brief describes a configurable 32-bit controller,
boot ROM, local SRAM and DMA on a sibling with an SDIO host interface.
The crystal frequency and PCIe link rate would each give the wrong input
to a cipher-throughput estimate. [Andes N9 specification](https://www.andestech.com/en/products-solutions/andescore-processors/v3-n9/) · [MediaTek MT7663BSN brief](https://mediatek-marketing.files.svdcdn.com/production/documents/MT7663BSN-Datasheet-Brief_v1.3.pdf) · [MediaTek MT7603E specifications](https://www.mediatek.com/products/broadband-wifi/mt7603e)

These observations use the package's existing firmware and the publicly
available host loader. The firmware distribution license permits use and
redistribution in unmodified binary form and restricts disassembly.
No modified firmware or plaintext replacement was loaded, so there is no
ROM acceptance or rejection code to report. The public LinkIt uploader
identifies MT7687 and MT7697 as its targets. I found no firmware-side
application entry or radio-off compute service for either of this board's
two devices in the reviewed material. [MT7663 loader](https://github.com/openwrt/mt76/blob/0936617d/mt7615/mcu.c) · [MT7603E loader](https://github.com/openwrt/mt76/blob/0936617d/mt7603/mcu.c) · [Firmware license](https://github.com/openwrt/mt76/blob/0936617d/firmware/LICENSE) · [MediaTek LinkIt uploader](https://github.com/MediaTek-Labs/mt76x7-uploader)

### Host-to-MCU transport

Both drivers have a DMA-backed WM command TX queue and an MCU event RX
queue. Host buffers use the Linux DMA mapping and synchronization APIs.
These establish transport for commands the firmware implements. They do
not establish a firmware handler for AEAD, an MCU-owned host-memory
window, or throughput for a custom request. The stock MT7603E probe also
initializes its PHY and MAC after loading the firmware. [MT7603E DMA](https://github.com/openwrt/mt76/blob/0936617d/mt7603/dma.c) · [MT7663 DMA](https://github.com/openwrt/mt76/blob/0936617d/mt7615/dma.c) · [Shared DMA implementation](https://github.com/openwrt/mt76/blob/0936617d/dma.c)

MT7663 exposes a read-only temperature sensor. Each fresh read calls
`mt7615_mcu_get_temperature()`, submits a four-byte `THERMAL_CTRL`
request and waits for the matching MCU reply. The on-router timer includes
sysfs open/read/close, driver locking, the firmware operation and host
scheduling. On the recovered router (Linux 6.18.66), the stock MT7663
completed this command in **2.021 ms median** as seen by the caller.
[Sensor read path](https://github.com/openwrt/mt76/blob/0936617d/mt7615/init.c) · [Command and event parsing](https://github.com/openwrt/mt76/blob/0936617d/mt7615/mcu.c)

| MT7663 sysfs operation | Samples | Min (µs) | Median (µs) | p95 (µs) | Max (µs) |
|---|---:|---:|---:|---:|---:|
| Read PHY index (host-only control) | 96 | 62.4 | 72.7 | 153.7 | 184.6 |
| Read temperature (one MCU reply) | 96 | 1,841.4 | 2,021.0 | 2,066.7 | 2,201.0 |

The router timed three runs per operation with 32 samples per run after three
warm-ups each. The thermal run medians were 2,021.1, 2,019.6 and 2,021.0 µs.
The timer uses the router's monotonic clock around each open/read/close, so
SSH transit is outside the measurement. The p95 values use nearest rank.
Both drivers stayed bound with both radios administratively disabled.
The stock MT7603E driver exposed no hwmon temperature file on this boot.
To repeat the measurement, cross-compile `hwmon-rtt.c` for the router, then
run `sh stock-rtt.sh ./hwmon-rtt` from a RAM directory on the router under
the host's box lock. [Timing tools](../../tools/test/wg-mcu)

The router also timed reads of the four-byte vendor and device ID from each
endpoint's PCI configuration space. The EN7528 controller sends a configuration
read and waits for its completion. Each timed group used an already-open file
descriptor and checked every returned ID. Times include the host syscall and
driver. Each row summarizes 32 groups after three warm-ups. [PCI timing source](../../tools/test/wg-mcu/pcie-read-rtt.c)

| Endpoint | Serial reads per group | Median group time (µs) | p95 (µs) |
|---|---:|---:|---:|
| MT7603E | 1 | 15.12 | 18.90 |
| MT7603E | 8 | 113.72 | 114.66 |
| MT7663 | 1 | 15.12 | 15.22 |
| MT7663 | 8 | 113.72 | 130.94 |

These reads exercise PCI configuration transactions. The thermal request
exercises an MCU command with a four-byte payload. Timing a WireGuard
batch requires packet DMA, the firmware transform and completion back to
the host.

## Crypto results

The freestanding program uses Monocypher 4.0.3. Each record initializes
a fresh IETF ChaCha20-Poly1305 context. The test checks the RFC block
function, Poly1305 MAC and AEAD example, then 64 independently generated
WireGuard-format cases with empty associated data and a 64-bit
little-endian counter following four zero nonce bytes. Lengths cover zero,
block boundaries, 1,424 bytes, 1,500 bytes and random sizes. The test
compares every ciphertext and tag byte, decrypts, and rejects a corrupted
tag. libsodium 1.0.22 generated the expected packet outputs. The host C
build and all three N9 compiler settings passed. A temporary test module
checked 64 records from the same corpus as the first N9 run using the
router's native `chacha20poly1305_encrypt/decrypt` and was removed after
success. Changing one expected ChaCha20 byte in a disposable test build made the simulator exit with status 1. [RFC 8439](https://www.rfc-editor.org/rfc/rfc8439.html) · [WireGuard protocol](https://www.wireguard.com/protocol/) · [Monocypher API](https://monocypher.org/manual/aead)

The table gives **simulated dynamic instructions per 1,424-byte record**.
The measurement covers fresh context setup and one complete transform.
The Andes GNU interpreter advances its cycle event and its instruction
event once per dispatch. It cannot measure silicon cycles, cache stalls,
PCIe transfers, or CPU usage on the router.

| GCC setting | Encrypt instructions | Decrypt instructions | Decrypt instructions/byte | Test text + read-only data |
|---|---:|---:|---:|---:|
| `-Os` | 53,361 | 53,533 | 37.59 | 2,850 B |
| `-O2` | 45,822 | 45,945 | 32.26 | 2,980 B |
| `-O3` | 44,456 | 44,498 | 31.25 | 7,156 B |

Each footprint is for the standalone timing program and excludes the test
corpus, stack and any device integration. Its input, output and other
static storage add 2,908 bytes. Assuming one sustained retired instruction
per cycle, the fastest tested build would require **352 MHz** for
90 Mbit/s of decrypt work, or **1.14 GHz** to match the measured
293 Mbit/s MIPS VPE. These are clock requirements under that assumption.
At 90 Mbit/s, a serialized implementation has **126.6 µs per 1,424-byte
packet** for all transfer, firmware and completion work. Lower-rate
offload may still save MIPS time. [Andes simulator source](https://github.com/andestech/gdb/blob/4327fa948f903c0705e0d87eed4cb182e24a6b6c/sim/nds32/interp.c)

| Router measurement | Recorded CPU path | Radio MCU crypto |
|---|---:|---|
| PC → box, single peer | 88.2 Mbit/s, 322 CPU%/100 Mbit/s, 1% busiest-VPE headroom | Unmeasured |
| Box → PC, single peer | 89.9 Mbit/s, 232 CPU%/100 Mbit/s, 21% headroom | Unmeasured |
| Box-only, single peer | 99.3–99.6 Mbit/s on stock queues | Unmeasured |
| Two peers PC → box / box → PC | 90.0 / 90.1 Mbit/s, 390 / 260 CPU%/100 Mbit/s | Unmeasured |

The baseline comes from the earlier same-boot stock-queue control with
100 µs QDMA moderation. No WireGuard acceleration driver or firmware was
installed in this trial, so a second iperf run would measure the CPU path
again. Patch 731 remains opt-in and both peer crypto switches were read
back as `N` on the router. [CPU comparison and measurements](wg-offload.md)

## Other hardware and remaining work

**Hold the WireGuard integration.** At 30 Mbit/s, 1,424-byte records arrive
every 379.7 µs. The fastest simulated decrypt needs 117.2 million retired
instructions per second at that rate, before transfers and completions.
The follow-up reran the simulator with 64 fresh WireGuard records and
reproduced 44,456 encrypt and 44,498 decrypt instructions per 1,424 bytes.
Neither radio has a measured MCU clock, silicon AEAD rate, or completion
time for a batch of these records. Firmware acceptance is untested on both
chips. The control measurements give no physical throughput verdict at
30 Mbit/s. Patch 731 has no radio backend to compare against a same-boot
MIPS baseline.

The EN7528 EIP-93 supports fixed AES, DES-family, ARC4 and hash functions.
Neither WireGuard primitive is available. GDMA can copy buffers, QDMA and
the PPE can move or classify frames, and the PON MAC has AES for GPON.
None supplies the add/rotate/XOR rounds or arbitrary modular multiply
needed here. Stock voice codecs run as MIPS DSP ASE instructions with PCM
DMA. The live USB inventory contained only the USB 2 and USB 3 root hubs.
[Board accelerator inventory](hw-accel.md) · [Stock voice implementation](chip-docs.md) · [PON registers](gpon.md)

The missing hardware result is a computation request serviced by an actual
radio MCU. A matching development firmware or a documented application
runtime for either chip would enable the next comparison. A separately
attached programmable USB accelerator could also run the same vectors and
would need its own transfer-latency and CPU tests. At 30 Mbit/s of payload,
1,424 bytes out and 1,440 bytes back per encryption would require about
7.54 MB/s of combined USB payload bandwidth before headers, rising to
22.6 MB/s at 90 Mbit/s. With a working endpoint,
measure one request and a batch with 1,424-byte buffers, then compare
verified encrypt and decrypt throughput plus MIPS CPU cost before changing
the WireGuard queues. No physical AEAD rate, host↔MCU AEAD latency,
interoperability result through an MCU, or hardware throughput gain has
been established.

## Reproducing the instruction experiment

The test directory builds the NDS32 toolchain from pristine OpenWrt download
archives, fetches the pinned Andes simulator, checks archive hashes and
installs the tools under the chosen build directory. The host needs GCC,
GNU build tools, Python 3, a libsodium runtime, and GMP/MPFR/MPC development
headers. The Monocypher tarball matches the OpenWrt package hash. Run from
the repository root with a scratch directory on a filesystem with several
GiB free. [Test sources](../../tools/test/wg-mcu) · [GNU target notes](https://gcc.gnu.org/install/specific.html) · [Monocypher downloads](https://monocypher.org/download/)

```sh
work=$(mktemp -d)
tools/test/wg-mcu/build-tools.sh openwrt/dl "$work/toolchain"
curl -fL https://monocypher.org/download/monocypher-4.0.3.tar.gz -o "$work/monocypher.tar.gz"
(cd "$work" && echo '8cc9bc341a66249016db9bd70e9142d8d0aef9945973744b1ac05dbc55d8ee66  monocypher.tar.gz' | sha256sum -c -)
tar -xf "$work/monocypher.tar.gz" -C "$work"
PATH="$work/toolchain/prefix/bin:$PATH" tools/test/wg-mcu/run-sim.sh \
    "$work/monocypher-4.0.3/src" "$work/toolchain/prefix/bin/nds32le-elf-run" "$work/test"
```

The optional kernel comparator uses `kernel_check.c`, `Kbuild` and the
generated `vectors.h` in an external module build directory. It has no
device binding or network hooks. The test programs have no boot-time
installation or router configuration.

## On-box firmware load test, MT7603E (2026-12-02, coordinator)

- The MT7603E RAM firmware (`mt7603_e2.bin`, 72,180 B) is **plaintext**: its debug strings and source paths are readable (e.g. `src/wifi_uni_mac/ROM/nic/hal/MT7603/hal_rom.c`). The trailer gives `dl_len` 72,140. The driver downloads `dl_len + 4` bytes. The extra word (`0xbafc0ded`) matched none of the 32 common CRC-32 variants tried over the image (CRC-32 and CRC-32C polynomials, both bit orders, init and final XOR each 0 or all ones). Its role is unknown.
- **Test:** one byte changed in an unused log string (`WatchDogResetAndes` → `watchDog…`), loaded through `firmware_class.path`, then the PCI function unbound and rebound on `mt7603e`. Guard: restore path and driver after 120 s, then `reboot -f` after 60 s more unless confirmed.
- **Result: inconclusive.** The modified image failed with "Timeout waiting for firmware to initialize" (-EIO). **The stock image fails the same way** after the same unbind/rebind, even after a PCI function reset (`reset_method`: pm, bus). After `mt7603_mcu_exit()` (MCU restart on unbind), the chip doesn't return to the ROM-ready state the driver expects within its 500 ms poll. So a runtime rebind can't tell "image rejected" from "chip not re-initialisable".
- Side effects: the 2.4 GHz radio (disabled in the owner's config) stays unbound until the next reboot. Unbinding printed `__netif_napi_del_locked` and `page_pool_disable_direct_recycling` warnings in `mt76_dma_cleanup`, an mt76 teardown issue, harmless here. No other effect: LAN, WAN and the phone line were unaffected.
- **Next step for a valid answer:** test at first probe after a reboot. A one-shot boot-time `firmware_class.path` (e.g. a preinit hook that copies the test blob to /tmp and sets the path before `mt7603e` loads), with the stock path restored on the following boot. That needs the owner's OK for the reboots. The alternative is to find the chip-level reset mt76's full-reset path uses (`mt7603_mac_watchdog_reset` / WPDMA + `MT_TOP_MISC2` handling) and replicate it in a private loader module.
