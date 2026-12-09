# Native IMS/VoLTE voice for the G-2425G

Status (2026-12-02): Asterisk AMR-NB is built and verified offline and on the
router with a loopback call. IMS provisioning and operator registration still
await separate validation.

## 1. Architecture (final, per the owner's corrections)

The owner's decisions this session, in order, settled on:

1. Do **not** port / ship the Rust `jiofiber-sip-proxy` as a running bridge.
2. The firmware's **own Asterisk** (res_pjsip + chan_en75xx on the FXS line)
   registers to the IMS core directly and handles calls ("native").
3. This is **Jio-specific only**: "No other operator uses custom stuff like
   this." So the design is binary:
   - **Jio detected/selected** → the Jio profile: the proprietary headers, the
     `o=JioCall` SDP owner, the legacy TLS cipher, AND the CCS/ACS provisioner
     with the X_RJIL nodes. All of this is gated behind Jio selection.
   - **Not Jio (default/unknown)** → the standard pjsip / TR-069 / manual-SIP
     path, with none of the Jio headers and no Jio provisioner.

```
  FXS handset            Asterisk (res_pjsip + chan_en75xx)        Jio IMS (P-CSCF)
  ───────────            ──────────────────────────────────        ───────────────
  analog line  ◄──────►  EN75XX/0  ──  ims-jio endpoint      ◄────► SIP/TLS over IPv6
  (G.711)                transcode AMR↔G.711 (codec_amr)             AMR-NB audio
                               ▲
                               │ SIP_* creds + P-CSCF host
                         g2425g-ims provisioner (ucode+curl)
                               │ CCS/ACS, box's own identity (serial from ri)
```

The owner's repo `src/` stays the **authoritative spec** for Jio's exact
expectations; the port here is Asterisk config + a small provisioner, not a
reimplementation of the SIP stack. The proxy was NOT cross-compiled/shipped
(a brief Rust build was started then stopped when the owner corrected course;
rust/host was never built, so there is no mipsel binary size to report — the
earlier concern that Rust+tokio+rustls would be ~6–12 MB and not fit the ~13 MB
release flash is now moot).

## 2. Packages delivered

| Package | Contents | Selection |
|---|---|---|
| `libopencore-amrnb` | OpenCORE AMR-NB, Apache-2.0, `-O2` and DSP ASE r1 | `=y` in the tracked and local configs |
| `asterisk-codec-amr` | `codec_amr.so` (9,378 bytes) and `res_format_attr_amr.so` (8,446 bytes) | `=m` alongside the tracked G.711 codecs, `=y` in the owner's local voice image |
| `g2425g-ims` | Jio provisioner, profile, detection and rpcd | `=m`. Provisioning still defaults to `mode=off` |

The AMR package uses `libopencore-amrnb` as its codec library. The dev image
includes the patched Asterisk core and both modules. Its factory image, sysupgrade image,
manifest and SHA-256 checksums are in `images/amr-default/`.

## 3. Asterisk AMR-NB defaults and qualification

The Asterisk 23.2.2 feed build rebases Alexander Traud's `codec_amr.patch` to
register and cache the built-in AMR-NB format. The modules use Traud's
Unlicense code at revision `420ab33f236e15955351e45bf9fbb256228afe21`, as
credited in `packages/asterisk-codec-amr/NOTICE`. The codec module registers
and removes the dynamic RTP mapping through the Asterisk 23 RTP API. Build
and install the module APK with the port's patched Asterisk core. The
translators use MIPS32r2 and `-O2`.

Asterisk autoloads both modules with `autoload=yes`. The Jio endpoint profile
lists `amr` first, and Asterisk advertises `AMR/8000` with
`octet-align=1;mode-set=7` and 20 ms packetization. LAN softphones still offer
`ulaw,alaw` in that order. The codec handles one frame per RTP packet. The
runtime measurements below use the profile's 12.2 kbps mode (MR122).

To disable AMR-NB, add `noload=codec_amr.so` under `[modules](+)` in
`/etc/g2425g-voice/custom/modules.conf` for generated voice configuration.
In raw configuration, add it to `[modules]` in `/etc/asterisk/modules.conf`.
The directive takes effect on the next Asterisk start. For immediate use while the line is
idle, run `asterisk -rx 'module unload codec_amr.so'`. The codec unload removes
both translation paths and the AMR RTP mapping, so PJSIP skips the AMR offer.
Remove the directive to restore autoloading.

| Test | Result |
|---|---|
| Offline, cross-built Asterisk under MIPS QEMU | Both modules autoloaded. `core show translation paths` listed `slin@8000` ↔ `amr@8000`. A loopback outbound INVITE advertised AMR with the expected fmtp. Unloading the codec removed the translation path and AMR from the offer. |
| Offline bit-exactness | All eight AMR-NB modes passed in octet-aligned and bandwidth-efficient packing, 512 synthetic frames per mode and packing. The encoded payloads and decoded PCM from `tests/res_amr_check.c` in the AMR package matched the plain OpenCORE `amrbench` output after RTP framing. |
| On-box APK and translation check | Checked the live Asterisk had zero calls, backed up its binary, and unpacked the APKs into a private `/tmp` tree. In a separate Asterisk instance, `module load codec_amr.so` and `core show translation` confirmed AMR ↔ signed linear. |
| On-box echo at extension 600 | An AMR-only local SIP call bridged to a µ-law-only echo leg. It negotiated AMR with the expected fmtp, returned 160/160 AMR RTP frames after transcoding, and ended with SIP BYE 200. |
| On-box CPU and bit-exactness | Three runs of 4,000 MR122 frames through the actual Asterisk translators took 5.534%, 5.529% and 5.463% of one VPE. Mean encode time was 911.8 µs and mean decode time was 190.0 µs per 20 ms frame, or **5.51% of one VPE per bidirectional stream**. All three runs matched plain OpenCORE byte for byte. |

CPU uses translator thread time divided by the duration of the audio. The
measurement covers AMR encoding, decoding and Asterisk translation overhead.
The temporary instance was stopped and its files removed. The live phone
service stayed up throughout, and the test used only loopback traffic.

## 4. Mapping every Jio quirk to Asterisk/pjsip

Reference values lifted byte-for-byte from the owner's `src/` (file:line). Each
is reproduced by stock Asterisk config where possible; residual risks flagged.
These are also encoded in `packages/g2425g-ims/files/ims-profiles.json` and emitted
by `ims.jio_pjsip_fragment()` (host-tested, §7).

| Jio quirk (src ref) | Exact value | Asterisk mechanism | Verdict |
|---|---|---|---|
| Contact feature tags (upstream.rs:158) | `+sip.instance="<token>";+g.3gpp.icsi-ref="urn%3Aurn-7%3A3gpp-service.ims.icsi.mmtel"` | `res_pjsip_outbound_registration`: `contact_header_params=` (17.0.0+) + `contact_user=` | **OK** — confirmed by Osmocom VoLTE/IMS test configs doing exactly this |
| INVITE `P-Access-Network-Info: GPON` (invite.rs:50) | `GPON` | `Set(PJSIP_HEADER(add,P-Access-Network-Info)=GPON)` on the IMS-bound leg | **OK** (INVITE only; PJSIP_HEADER does not work on REGISTER) |
| INVITE `P-Preferred-Identity` (invite.rs:51) | `<from-uri>` | `Set(PJSIP_HEADER(add,P-Preferred-Identity)=<sip:...>)` | **OK** |
| `Allow` (upstream.rs:25) | `INVITE, ACK, CANCEL, BYE, UPDATE, PRACK, OPTIONS` | pjsip default allow set + 100rel | OK (verify exact order unimportant) |
| `User-Agent` (config.rs) | `JCOW414/JUICEJFV-1.3.31` | pjsip global `useragent=` | OK |
| 100rel / PRACK | `100rel` | endpoint `100rel=require` | OK |
| SDP owner (sdp.rs:327) | `o=JioCall 1 <ver> IN <fam> <ip>` | endpoint `sdp_owner=JioCall` | **Partial** — sdp_owner sets only the username token; Asterisk owns session-id/version (bumps version per RFC3264). Proxy uses session-id `1`; Asterisk uses its own. **Unknown whether Jio validates the exact session-id — low risk, verify on the box.** |
| Digest username = serial (provisioner.rs) | serial | pjsip `[auth] username=<serial>` | OK |
| TLS cipher (upstream.rs:122) | `TLS_RSA_WITH_AES_128_CBC_SHA256` | pjsip `[transport] protocol=tls method=<ims.tls_method(min_version, max_version)> cipher=AES128-SHA256 verify_server=yes ca_list_file=<CA bundle>` | **Risk** — static RSA, no forward secrecy. OpenSSL 3.5.9 keeps `AES128-SHA256` at its default security level 2 (level 3+ wants forward secrecy) if the server RSA key is 2048 bits or more. `protocol=` takes only udp/tcp/tls/ws/wss; the version goes in `method=`. The endpoint/registration `outbound_proxy` and the registration `server_uri` carry `;transport=tls` (ims.uc `ims_uri()`): without it pjsip picks UDP for a `sip:host:port` URI and the TLS transport refuses to send. |
| IPv6 source in the /64 | line /64 | `[transport] bind=[<ipv6>]` | OK once GPON gives the /64 |
| P-CSCF discovery NAPTR (upstream.rs:30) | NAPTR→SRV from `ue.wln.ims.jio.com` | **Asterisk can't do 3GPP discovery**; the provisioner resolves it and writes `outbound_proxy`/`server_uri` | **OK via provisioner** (verify SRV/NAPTR records resolve on the live line) |
| Number +91 (sip.rs:411) | 10-digit→`+91`, `+e164` passthrough | dialplan | OK (host-tested) |
| SDP AMR fmtp (sdp.rs) | `octet-align=1;mode-set=7` | needs `res_format_attr_amr` (see §3) | **Verified on loopback (§3)** |
| SDP QoS preconditions (sdp.rs) | `a=curr/des:qos ...` | pjsip precondition support is limited | **Risk — verify; may need manipulation** |

The legacy TLS cipher, SDP QoS preconditions, `o=` session ID and REGISTER
feature tags still need a full local IMS conformance run.

## 5. The provisioner (the only non-Asterisk custom piece)

Stock Asterisk cannot do Jio's CCS/ACS provisioning or the device-token Contact,
so a small provisioner is required. It is **not** the Rust proxy.

- Implementation: **ucode orchestrator + `curl`** (libcurl/mbedTLS, already in
  the image). `packages/g2425g-ims/files/ims-provision.uc`.
- **Verdict on a pure-ucode client:** impractical — ucode has no TLS. ucode+curl
  is the lightest native option and stays tiny (a few KB of ucode). curl handles
  TLS, source-address binding (`--interface`), HTTP Digest (`--digest`) and
  cookies; ucode builds the requests and parses the responses, and owns the
  secrets in memory only.
- Flow (faithful to `provisioner.rs` / `upstream.rs`):
  1. CCS HTTPS GET `https://ue.wln.ccs.jio.com/` with the `HGWVoice-3.0` query
     set (rjil_token, serialNumber, terminal_model=JCOW414, …), sourced from an
     IPv6 in the line /64 → rotating SIP profile (Public_User_Identity, realm,
     registrar, proxy, **SIP password** — rotates).
  2. ACS SOAP POST `https://acs.oss.jio.com:8443/ftacs-digest/ACS`, HTTP Digest
     (username = serial, password = TR-069 pw), `GetParameterValues` for
     `Device.X_RJIL_FixedVoice.FLN` → MSISDN (only when unset).
  3. NAPTR→SRV→AAAA of `ue.wln.ims.jio.com` → P-CSCF host:port.
  4. Writes `SIP_*` to `/var/run/g2425g-ims/sip.env` (0600) for the voice
     generator; re-runs hourly (creds rotate) under procd.
- **This provisioner is UNTESTABLE here** (no WAN, no creds, Jio may use
  OTP/anti-replay) and **must be validated against a captured real CCS/ACS
  exchange** before it is trusted — the one remaining Jio-correctness risk. The
  request *construction* is the testable part and follows the Rust exactly; the
  response *parsing* (field names in the CCS profile XML) needs a real sample to
  confirm (the parser tries the documented node names with fallbacks).

## 6. Device identity on a Nokia ONT (vs the Jio/Sercomm path)

The proxy README's easy path telnets into a *separate* Sercomm JCOW414 and reads
`/tmp/acs_passwd`. On the G-2425G **this box is the ONT**, so:

- **Serial:** read from the `ri` partition, read-only (`ims-identity.uc`, same
  method as `cortex-hw`). `YPSerialNum` (ASCII @0x16, 16 B) is the unit serial =
  TR-069 `DeviceInfo.SerialNumber`, the candidate for the ACS Digest username.
  (The GPON G.984 serial = `MfrID`@0x02 + `VSSN`@0x58 is a *separate* PON serial.)
  **Open question for the owner:** confirm which exact serial string Jio
  provisioned the line against — the Digest username must match it byte-for-byte.
- **TR-069 / ACS password:** investigated the stock rootfs dump
  (`backups/mtd-2026-12-01/mtd3_rootfs.bin`, squashfs). Findings (mechanism only,
  no values read):
  - There is **no `/tmp/acs_passwd`** (that is the Sercomm path).
  - Stock (Nokia/ALU) keeps per-operator TR-069 profiles under
    `/usr/etc/tr069_conf/<OP>/` (ALCL, BRTI, VFSP, WLNP, IMSO, NKNA, …) plus
    Nokia client certs (`default_client.pem`, `NokiaPrimaryCert.pem`). The live
    `ManagementServer.Password` is a **per-unit factory secret stored in the
    config DB** (`userfs/romfile.cfg`), **not in `ri`** and **not derivable** from
    the serial.
  - The proxy's Jio ACS leg uses **Digest only** (no client cert), so the Nokia
    certs are not needed for the ACS exchange.
  - **Conclusion:** the ACS password is a config field
    (`g2425g-ims.identity.acs_password`, file mode 0600). The owner supplies it
    once, or it is extracted one time from the stock `romfile.cfg`/config backup.
    It is **never logged, committed or shown** (status shows only `(set)`/`(unset)`).
- **Reusable from the Jio path:** the device-token derivation
  `md5(serial)`→upper-UUID (config.rs) — reused verbatim in `ims.uc`/`identity`
  (unit-tested against the `md5("test")` vector). The CCS/ACS request shapes,
  hosts and data-model nodes. The MSISDN discovery via `X_RJIL_FixedVoice.FLN`.
- **Unknown / needs the owner:** the exact serial Jio expects (above); the
  per-unit ACS password; the line's `/64` and source addresses (GPON dark).

**Privacy:** serial, token, ACS/SIP password and MSISDN are never logged,
committed or exposed; masked everywhere in status (`mask`, `mask_msisdn`,
`mask_serial`). The `--reveal` identity output goes only into the 0600 provision
pipe.

## 7. ASN auto-select + privacy

- `g2425g-ims.main.mode = off | manual | auto` (mirrors the TR-069 design).
  **Default `off`:** nothing provisions, registers or listens.
  **`manual` and `auto` are provisioning only, with no registration**, until
  g2425g-voice renders the `ims-jio` account from `sip.env` (§8). Until then
  `cortex.ims` reports `staged`, not `ok`.
- `manual`: the owner forces `profile = jio | standard`. No network.
- `auto`: map the upstream ASN → `jio|standard`. Unknown ASN ⇒ **standard, never
  jio**. Only the explicit Jio ASN set selects jio.
- **Jio ASNs** (APNIC/PeeringDB/CAIDA, 2026-12): **AS55836** Reliance Jio
  Infocomm Ltd (India, RELIANCEJIO-IN — the fibre/fixed ASN), **AS64049**
  Reliance Jio Infocomm Pte (Singapore), **AS132410** Reliance Jio Infocomm Ltd.
- **Privacy (hard rule):** determining your own ASN usually reveals your public
  IP to a third party. This **never happens by default**. `asn_source`:
  - `none` (default): no lookup; unknown ⇒ standard.
  - `cymru`: Team Cymru IP→ASN over **DNS TXT** (reveals the WAN IP to Cymru's
    resolver only — no HTTP body, no PII). Opt-in.
  - `local`: a bundled/periodic IP→ASN table (not shipped yet).
  The owner can always just pick the ISP manually (`manual`) and never leak the
  IP. Trade-off documented; auto+external is opt-in and off by default.
- **Blocked on GPON:** there is no WAN, so live detection can't run. The mapping
  is unit-tested with fixtures (`is_jio`, `select_profile`). The ASN list is
  g2425g-voice's `PROVIDERS.jio.asns` (voice.uc), the one list of provider
  ASNs, which the codec choice uses too; `ims-profiles.json` owns the other Jio
  constants and has no copy of the ASNs (tests/test-ims.uc checks that).

## 8. Integration with g2425g-voice (loose coupling)

Owned by another agent — **not edited here**. The hand-off:

1. `g2425g-ims` provisioner writes `SIP_*` + the P-CSCF host to
   `/var/run/g2425g-ims/sip.env` (0600) and exposes the Jio pjsip/dialplan
   fragments via `ims.jio_pjsip_fragment()`.
2. The voice generator renders the `ims-jio` endpoint/aor/auth/registration +
   `transport-ims-tls` + the `ims-out` dialplan from those values and binds the
   FXS line (`EN75XX/0`) to it, so IMS calls ring the handset directly.
3. Proposed glue to relay to the voice agent via main (do not co-edit):
   - a voice line-mode `ims` that consumes `sip.env` + the fragment, OR
   - the voice generator reads `g2425g-ims`'s UCI `handoff` section
     (`voice_account`, `line`) and points that account at the rendered profile.
   Prefer the latter (loose coupling). Exact fragment strings: `ims-profiles.json`
   + `ims.uc`.

## 9. rpcd API: `cortex.ims` (for the UI agent — do not edit luci-app-cortex here)

Read-only, fully masked. ACL `cortex-ims.json` grants only `status` and no UCI
read (so secrets can't be read back).

```
ubus call cortex.ims status
-> {
     mode: off|manual|auto,
     profile: jio|standard,
     is_jio: bool,
     detection: manual|none|cymru|local,
     asn_masked: "AS55***" | "(not detected)" | "(n/a)",
     isp: "Reliance Jio" | "standard/other",
     identity: { serial_masked, token_present, acs_password: "(set)"|"(unset ...)",
                 ri_readable, source },
     provisioning: idle|waiting|failed|stale|staged|ok,
     registration: registered|unregistered|unknown,   // the ims-jio registration only
     codec: "AMR-NB (IMS) <-> G.711 (FXS)" | "G.711",
     blocked: "GPON dark (no WAN): ...",
     note: "provisioning only, no registration: ..." | null
   }
```

`provisioning` is `ok` only when `sip.env` is newer than the last failure
(`last_error` vs `last_ok`), less than 2x the re-provision interval old, and the
voice generator has rendered the `ims-jio` account. Fresh credentials that no
voice account uses yet read `staged`, and old ones read `stale`. `registration`
uses the shared `parse_registrations()` from `g2425g.voice`. It is `unknown`
until that parser exists or when Asterisk gives no answer.

## 10. Conformance reference — "how Jio expects the call" (masked)

Captured from the authoritative Rust source (`src/`) with **FAKE** identity
(token `AAAAAAAA-…`, number `+91**…**`, no real serial/MSISDN). This is the
reference the native Asterisk output must match. The local AMR qualification
in §3 covers SDP and media. The full Jio profile still needs a SIP capture
against a local mock P-CSCF and user agent with fake identity.
The `ims.jio_pjsip_fragment()` conformance assertions pass in the host suite
(`packages/g2425g-ims/tests/run.sh`).

REGISTER Contact (what pjsip must emit via `contact_header_params`):
```
Contact: <sip:919*******0@[2405:FAKE::1]:5061;transport=tls>;+sip.instance="<urn:uuid:AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE>";+g.3gpp.icsi-ref="urn%3Aurn-7%3A3gpp-service.ims.icsi.mmtel"
```

INVITE (IMS leg) key headers:
```
Allow: INVITE, ACK, CANCEL, BYE, UPDATE, PRACK, OPTIONS
Supported: 100rel
User-Agent: JCOW414/JUICEJFV-1.3.31
P-Access-Network-Info: GPON
P-Preferred-Identity: <sip:+919*******0@ue.wln.ims.jio.com>
```

SDP offer:
```
v=0
o=JioCall 1 1 IN IP6 2405:FAKE::1
s=-
c=IN IP6 2405:FAKE::1
t=0 0
m=audio <port> RTP/AVP 118 101
a=rtpmap:118 AMR/8000
a=fmtp:118 octet-align=1;mode-set=7
a=rtpmap:101 telephone-event/8000
a=curr:qos local sendrecv
a=des:qos mandatory local sendrecv
a=sendrecv
```
On re-INVITE/answer the `o=` version increments (`o=JioCall 1 2 …`).

## 11. What is blocked

- **Live IMS registration / provisioning:** GPON dark (no WAN) + no real creds.
  All of §5 and §7-auto wait for GPON.
- **The three pjsip risks (§4):** legacy TLS cipher availability, SDP QoS
  preconditions, `o=` session-id — verify on the box.
- **Owner-supplied:** the exact serial Jio provisioned the line with; the
  per-unit ACS password; the line `/64` + source addresses.

## 12. Owner setup steps (once GPON is up)

1. `uci set g2425g-ims.identity.acs_password='<your TR-069 password>'` (0600).
   Confirm the serial `ims-identity` reports matches what Jio has for your line
   (override with `g2425g-ims.identity.serial` if needed).
2. Fill `g2425g-ims.network.ccs_source_ipv6` / `.acs_source_ipv4` from your
   line's `/64` (or leave for auto once interface reading is wired).
3. Choose the mode: `uci set g2425g-ims.main.mode='manual'` +
   `g2425g-ims.main.profile='jio'` (or `auto` + `asn_source='cymru'` to opt into
   ASN detection). `uci commit g2425g-ims; /etc/init.d/g2425g-ims start`.
   Until g2425g-voice renders the `ims-jio` account (§8), this step only
   provisions credentials. Nothing registers, and `cortex.ims` reports `staged`.
4. Confirm `codec_amr.so` is running (`module show like amr`). See §3 for
   the dev image and standalone APK.
5. Verify: `ubus call cortex.ims status`; on the box, `pjsip show registrations`
   shows Registered; place a call.
