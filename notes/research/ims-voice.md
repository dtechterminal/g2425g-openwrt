# Native IMS/VoLTE voice for the G-2425G

Status: 2026-12-01. Build-tree work only — GPON is dark (no WAN), the box is
shared and locked, and no live IMS registration / real credentials are used or
possible. Everything below is packaging, host tests and research.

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

| Package | What | Built? | Size |
|---|---|---|---|
| `opencore-amr` (libopencore-amrnb / -amrwb) | 3GPP AMR reference codec | **Yes, cross-compiles clean for mipsel_24kc** | amrnb.so **143 KB**, amrwb.so **73 KB** (stripped .so.0.0.5) |
| `asterisk-codec-amr` | codec_amr + res_format_attr_amr | **No — needs an Asterisk source patch (see §3)** | .so expected ~20–40 KB each once patched |
| `g2425g-ims` | Jio provisioner + profile + detect + rpcd | Yes (files only, no compile) | ~tens of KB (ucode text + json); =m |

`opencore-amr` licence: Apache-2.0 (3GPP reference; ships in Debian/Fedora).
AMR-NB core patents are largely expired; nothing here needs a commercial AMR
licence. `asterisk-codec-amr` glue is public-domain (Unlicense).

diffconfig: `libopencore-amrnb=m`, `libopencore-amrwb=m`, `g2425g-ims=m` added.
`asterisk-codec-amr` deliberately NOT enabled yet (see §3).

## 3. AMR codec for Asterisk — honest verdict

AMR-NB is the IMS media codec, so Asterisk must transcode AMR-NB ↔ G.711. The
maintained source is Alexander Traud's `traud/asterisk-amr`
(commit `420ab33f236e15955351e45bf9fbb256228afe21`, Unlicense), linking
opencore-amr.

**It cannot be built as a clean out-of-tree package.** Verified by compiling the
sources against this tree's Asterisk 23.2.2 headers with the mipsel toolchain:

- `res_format_attr_amr.c` → `ast_format_amr` / `ast_format_amrwb` **undeclared**.
- `codec_amr.c` → needs `<vo-amrwbenc/enc_if.h>` (a second lib, the AMR-**WB**
  encoder) which opencore-amr does not provide.

Traud's `codec_amr.patch` patches the **Asterisk source** — `format_cache.h`,
`main/format_cache.c`, `main/codec_builtin.c`, `main/rtp_engine.c` — to register
the AMR format objects and RTP payload map; `build_tools.patch` patches
`configure.ac` / menuselect / `makeopts`. These patches target **Asterisk 13**
and must be **rebased to 23.2.2** (those four `main/` files have diverged a lot
over ten majors). For Jio (AMR-NB only) the AMR-WB paths and the libvo-amrwbenc
dependency can be dropped (`-DWITHOUT_AMRWB`), shrinking the rebase.

**Plan / remaining work (untestable here; do on the box):**
1. Rebase `codec_amr.patch` to Asterisk 23.2.2, NB-only.
2. Either add the patch to the telephony feed's asterisk build, or keep
   `asterisk-codec-amr` out-of-tree and apply the format-cache patch to asterisk.
3. On the box: `module load codec_amr.so`, `core show codecs` lists `amr`, then
   a G.711↔AMR transcode (originate to the echo test forcing AMR, or
   `core show translation` shows the amr↔slin paths).

Until that rebase is done + verified, `asterisk-codec-amr` stays disabled.
`opencore-amr` itself is ready and cross-compiles.

## 4. Mapping every Jio quirk to Asterisk/pjsip

Reference values lifted byte-for-byte from the owner's `src/` (file:line). Each
is reproduced by stock Asterisk config where possible; residual risks flagged.
These are also encoded in `packages/g2425g-ims/files/profiles.json` and emitted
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
| TLS cipher (upstream.rs:122) | `TLS_RSA_WITH_AES_128_CBC_SHA256` | pjsip `[transport] protocol=tlsv1_2 cipher=AES128-SHA256` | **Risk** — cipher takes OpenSSL names; IANA `TLS_RSA_WITH_AES_128_CBC_SHA256` = OpenSSL `AES128-SHA256`. **VERIFY the OpenWrt libopenssl build exposes this legacy non-PFS RSA-kx cipher** (`pjsip list ciphers`, `openssl ciphers`); it may be disabled and need an openssl build option. |
| IPv6 source in the /64 | line /64 | `[transport] bind=[<ipv6>]` | OK once GPON gives the /64 |
| P-CSCF discovery NAPTR (upstream.rs:30) | NAPTR→SRV from `ue.wln.ims.jio.com` | **Asterisk can't do 3GPP discovery**; the provisioner resolves it and writes `outbound_proxy`/`server_uri` | **OK via provisioner** (verify SRV/NAPTR records resolve on the live line) |
| Number +91 (sip.rs:411) | 10-digit→`+91`, `+e164` passthrough | dialplan | OK (host-tested) |
| SDP AMR fmtp (sdp.rs) | `octet-align=1;mode-set=7` | needs `res_format_attr_amr` (see §3) | **Blocked on §3** |
| SDP QoS preconditions (sdp.rs) | `a=curr/des:qos ...` | pjsip precondition support is limited | **Risk — verify; may need manipulation** |

Net: nearly everything maps to stock pjsip config. The **three real risks** are
(a) the legacy TLS cipher being present in libopenssl, (b) the AMR codec patch
rebase (§3), and (c) the SDP QoS-precondition lines. The `o=` session-id and the
REGISTER feature tags are expressible; verify on the box.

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
  is unit-tested with fixtures (`is_jio`, `select_profile` — 11 cases pass).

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
   Prefer the latter (loose coupling). Exact fragment strings: `profiles.json`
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
     provisioning: idle|ok|waiting|failed,
     registration: registered|unregistered|unknown,   // from pjsip show registrations
     codec: "AMR-NB (IMS) <-> G.711 (FXS)" | "G.711",
     blocked: "GPON dark (no WAN): ..."
   }
```

## 10. Conformance reference — "how Jio expects the call" (masked)

Captured from the authoritative Rust source (`src/`) with **FAKE** identity
(token `AAAAAAAA-…`, number `+91**…**`, no real serial/MSISDN). This is the
reference the native Asterisk output must match. A live capture harness (start
Asterisk with the Jio profile against a local mock P-CSCF/UA, FAKE identity, and
diff the header set + SDP against this) is the on-box conformance test — it
cannot run here (Asterisk AMR codec blocked on §3, no box access this session).
The `ims.jio_pjsip_fragment()` host test (§7, 38 assertions pass) already proves
the *generated pjsip config* carries every quirk string below.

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
- **AMR in Asterisk:** blocked on the Asterisk-23 codec patch rebase (§3).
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
4. Enable AMR in Asterisk (after the §3 rebase): install `asterisk-codec-amr`.
5. Verify: `ubus call cortex.ims status`; on the box, `pjsip show registrations`
   shows Registered; place a call.
