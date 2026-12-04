# Wi-Fi: channel, security and queueing tests (2026-12-04)

Radios: MT7603E (2.4 GHz, mt7603) and MT7663 (5 GHz, mt7615 driver, `mt7663_n9_rebb` +
`mt7663pr2h_rebb` AP firmware). Tests ran a temporary hostapd on its own interface (country IN,
reverted afterwards) against an Intel AX200 client on the build host; nothing persistent changed.

## Results

| Band | Channels / widths | AP up, beacon correct | Client joins (WPA3-SAE) | TCP down / up |
|---|---|---|---|---|
| 2.4 GHz | 1-13 at 20 MHz, 1/5/9/13 at 40 MHz | all | all | 68-90 / 60-85 Mb/s |
| 5 GHz | 36-48, 149-165 at 20/40/80 MHz | all | all, **after mt76 patch 108** | 115-135 / 60-110 Mb/s |
| 5 GHz | 52-64, 100-144 (DFS) | no: hostapd `start_dfs_cac() failed` | - | - |

Throughput is limited by the router CPU running `nc`, not by the radio.
Beacons carried the right country element, width and centre segment, RSN with SAE and MFP required.

## MT7663 dropped everything received after a channel switch (fixed, patch 108)

Symptom: only the channel the radio started on (36) worked. On any other channel the AP beaconed,
the survey showed receive time, but clients' SAE authentication frames were never answered
("network not found" in NetworkManager; `SME: Trying to authenticate` then `CONN_FAILED` in
wpa_supplicant).

Cause: `mt7615_set_channel()` reads `MT_CHFREQ` straight after the CHANNEL_SWITCH MCU command. The
firmware answers that command before it updates the register, so the read can return the old
channel. Without offload firmware `mt7615_mac_fill_rx()` drops every frame whose RXD channel differs
from `phy->chfreq`. Debug prints showed `ch 36 -> chfreq reg 44` followed by
`rx drop: rxd ch 36, phy chfreq 44`. Whether a switch worked was timing luck.

Fix: `package/kernel/mt76/patches/108-wifi-mt76-mt7615-wait-for-MT_CHFREQ-after-a-channel-switch.patch`
polls the register for the new primary channel (up to 200 ms) before storing it. With it, 11 of 11
client-reachable combinations joined first time (channel 173 is outside the AX200's list), no
"switch not confirmed" warnings. A candidate for upstream.

The stock driver (MediaTek mt_wifi, built into the 3.18 kernel) waits for the firmware's channel
switch (`MtCmdChannelSwitch`) and does not filter received frames by channel tag, so it never hit this.
It also keeps a per-channel RF calibration cache (`rlmCalCache*`: TX LPF/IQ/DC, RX FI/FD); mt76 only
applies flash calibration (DCOC/DPD) on MT7615, and that was not needed here.

160 MHz, re-checked with patch 108 and a print at the channel-tag drop: a receive-only monitor
interface on primary 100 got 6,400-7,800 frames per 20 s at 80 MHz and 0 at 160 MHz (centre 5570),
three rounds each. `MT_CHFREQ` read back 100 correctly at 160 and nothing was dropped by the tag
check in the 160 windows, so no frames reach the driver: the MT7663 does not receive at 160 MHz,
matching the vendor driver's 80 MHz limit.

## DFS on the MT7663: not available with mt76

Upstream mt76 leaves radar detection out for MT7663 on purpose: `mt7615_init_wiphy()` gives MT7663
the interface combinations without `radar_detect_widths`, and `mt7615_dfs_init_radar_detector()`
returns early for it. hostapd then fails the CAC (`start_dfs_cac() failed, -1`). The wireless-regdb entry for IN is also `DFS-UNSET`, which makes nl80211
refuse a CAC even on a radio that supports it. Using channels 52-144
legally would need working radar detection in the driver, which is a compliance feature and not
something to improvise. Cortex already shows DFS as "not available on this radio".

The stock 5 GHz profile (`/etc/Wireless/RT2860AP_AC/RT2860AP.dat`) ships with `IEEE80211H=0`,
`CountryRegionABand=0` and automatic channel selection; its kernel has the full vendor radar stack
(radar detection, CAC, zero-wait DFS) but the shipped profile turns 802.11h off.

## WPA3: the current suite works on both radios

hostapd (wpad-basic-mbedtls) with `wpa_key_mgmt=SAE`, `sae_pwe=1` (hash-to-element only),
`ieee80211w=2`, `beacon_prot=1`, `ocv=1`, `transition_disable=0x01`:

- CCMP-128 + BIP-CMAC-128: joins on both bands (above).
- GCMP-256 + BIP-GMAC-256: joins on both bands (wpa_supplicant reports pairwise and group GCMP-256,
  `mgmt_group_cipher=BIP-GMAC-256`, `sae_group=19`, `sae_h2e=1`, `pmf=2`) and carries data (router to
  client ping 3/3, ~1.4 ms). MT7663 does GCMP-256 in hardware; MT7603 has hardware keys only for
  TKIP/CCMP, so GCMP-256 on 2.4 GHz is done by mac80211 in software.
- WPA2/WPA3 mixed (`WPA-PSK SAE`, `sae_pwe=2`, `ieee80211w=1`) and WPA2-PSK also join.

NetworkManager cannot pin GCMP-256 (its pairwise setting only knows TKIP/CCMP); the test drove the
client with wpa_supplicant directly.

## Bufferbloat through the router (5 GHz, channel 36, 80 MHz)

Client on the test AP, NAT through the router; ping to a public anycast resolver every 0.2 s, idle and
under four parallel download / upload streams.

| | Download | Added latency | Upload | Added latency |
|---|---|---|---|---|
| No SQM | 91.9 Mb/s | +8.3 ms | 93.0 Mb/s | +28.7 ms (p95 41.6) |
| SQM cake (piece_of_cake), 85 % of measured rate | 72.5 Mb/s | +4.2 ms | 74.1 Mb/s | +1.7 ms |

Cake almost removes the upload queueing delay, at the cost of the 15 % shaping margin and some CPU.
The router CPU stayed ~66 % idle without SQM at these rates.
