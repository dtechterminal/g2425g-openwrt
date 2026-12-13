# Post-quantum crypto on the G-2425G

Where the box stands on post-quantum crypto (PQC), after the PQC audit of
2026-12-09. The owner asked for the box to be future proof for PQC and
approved fixing every finding. All of it is merged (2026-12-13):

| Repo | Pull request | What |
|---|---|---|
| firmware | #37 | plain HTTP on :80 redirects to HTTPS |
| firmware | #39 | provider SIP over TLS checks the CA bundle and allows TLS 1.3 |
| firmware | #40 | the Jio IMS TLS transport loads at all, and checks the server |
| firmware | #41 | dropbear keeps both post-quantum key exchanges, checked at build |
| firmware | #43 | libcurl and ustream (uhttpd, uclient-fetch, apk) on OpenSSL 3.5 |
| firmware | #45 | the owner signs releases with Ed25519 + ML-DSA-65 |
| firmware | #24 (earlier) | no 404 feed lines in the apk feed list |
| luci-cortex | #20 | the box checks that signature before an update |
| luci-cortex | #21 | new WireGuard clients get a preshared key by default |
| firmware | #44 | luci-cortex pin with #20 and #21 |

## Router test, 2026-12-13

One release-flavour image with every change above (dev-pqc-9ea2c13b),
installed on the owner's box with sysupgrade (settings kept): slot B trial
boot, committed by bootcount 126 s after boot, boot_fail_num 0.

| Check | Result |
|---|---|
| SSH, OpenSSH 10.6 default | `mlkem768x25519-sha256` (ML-KEM runs on the 1004Kc) |
| SSH, forced `sntrup761x25519-sha512` / `curve25519-sha256` | both log in |
| SSH, paramiko 3.5.1 | logs in, gets curve25519 |
| Web UI from a PC | TLS 1.3, `X25519MLKEM768` by default; an X25519-only client still connects |
| `http://<router>/` | 307 to https |
| curl and uclient-fetch on the box to Cloudflare | `kex=X25519MLKEM768`, libcurl on OpenSSL 3.5.9 |
| DNS over HTTPS (Cloudflare, Google), `apk update` | answer / OK |
| TR-069 | Inform session ends in success. This ISP's ACS is plain HTTP, so the OpenSSL renegotiation risk does not apply to it |
| Voice add-on, offline install of this build's tar | space check passes; 4080 KB tar, 5096 KB of overlay installed, 3552 KB left; libopenssl3 from the image |
| Landline (UDP SIP) | registered after each Asterisk restart |
| Web phone secure websocket :8089 (enabled for the test, then removed) | TLS 1.3, `X25519MLKEM768` |
| `cortex-sigverify` with throwaway keys | good signature 0 (0.07 s); tampered file, Ed25519 only, untrusted keys: 1 |
| WireGuard `generatePsk` RPC, new VPN page served | works |
| Memory with Asterisk | 61 MB available; https-dns-proxy ~7.6 MB each, easycwmpd 5.6 MB, uhttpd 7.2 MB |

Image: sysupgrade 14.70 MB, about 1.4 MB more than before OpenSSL.

Not tested on the router: SIP over TLS and Jio IMS (no such account on this
box), creating a WireGuard client and importing its QR code (no WireGuard
server here), the signed download path of cortex-update (needs the first
signed release), an HTTPS ACS (another ISP).

## What "post-quantum" means here

- **Key exchange** is the urgent part. Traffic recorded today can be
  decrypted later by a quantum computer ("record now, decrypt later"). The fix
  is a hybrid key exchange: a classical one (X25519) plus a post-quantum one
  (ML-KEM-768, or sntrup761 in SSH). It stays safe if either half holds.
- **Signatures** cannot be broken after the fact. A forged signature only
  matters once a quantum computer exists, so they can wait for upstream
  support. The exception is our own firmware signature, which we control on
  both ends, so it is hybrid now.
- **Symmetric crypto and hashes** (AES, ChaCha20, SHA-256) are already fine.

## Surface by surface

"Peer" is who controls the other end. The box can only offer post-quantum key
exchange; the peer has to take it.

| Surface | Before | After these branches | Stays classical, and why | Peer |
|---|---|---|---|---|
| SSH server (dropbear: :22, dev :2222, dev early SSH :22) | sntrup761 hybrid on only by a Kconfig default; ML-KEM off | `mlkem768x25519-sha256` and `sntrup761x25519-sha512` pinned in the diffconfig, checked at lint, after defconfig and in the image (`ci/build.sh` `SSH_KEX`). curve25519 and group14 stay for paramiko and older Windows ssh | host keys and login keys (ed25519): no post-quantum SSH signature in dropbear or OpenSSH yet | owner's clients. OpenSSH 10 picks ML-KEM; paramiko gets curve25519 |
| dbclient (`cortex-upstream6` to an upstream modem) | offers sntrup761 first | same binary, so ML-KEM too | as above | the modem's SSH server |
| Web UI, uhttpd :443 (and WAN Access) | mbedTLS, X25519/P-256 only; :80 served the whole UI in plain text | libustream-openssl, `X25519MLKEM768` offered first; :80 answers with a 307 to HTTPS (owner can turn it off; the choice is kept) | the certificate: px5g self-signed ECDSA P-256. Browsers take no ML-DSA certificates | LAN browsers (current Chrome takes ML-KEM; others not checked), internet browsers with WAN Access |
| Outbound HTTPS through libcurl: DNS over HTTPS, TR-069 (easycwmp, cwmp-dm), IMS provisioning, cortex-update, speed test, latency, ddns, adblock-fast | mbedTLS, classical | OpenSSL 3.5.9, `X25519MLKEM768` first. A guard bans pinned curve lists and TLS version caps (`ci/ssot.d/tls.tsv`, also run over the cortex feed) | nothing on our side | Cloudflare/Google DoH (likely post-quantum, not checked), GitHub (not checked), the ISP's ACS (unlikely) |
| uclient-fetch and apk downloads | mbedTLS | OpenSSL, through libustream-openssl | apk's package signatures (see below) | GitHub, downloads.openwrt.org |
| Web phone WSS :8089 (Asterisk, OpenSSL) | already `X25519MLKEM768` | unchanged; a guard stops a cipher or group override in the generated http.conf | nothing | LAN browser |
| Web phone media (DTLS-SRTP) | DTLS 1.2, P-256 | unchanged | ML-KEM groups are TLS 1.3 only, and Asterisk and OpenSSL 3.5 speak DTLS 1.2. LAN only | browser and Asterisk |
| Provider SIP over TLS (pjsip) | `method=tlsv1_2` capped TLS 1.2; `ca_list_path` found no CA (ca-bundle has no hash links), so every TLS account would have failed | `method=sslv23` (TLS 1.2 and 1.3), `verify_server=yes`, `ca_list_file` = the bundle. Both values live in `voice.uc` (`SIP_TLS_METHOD`, `CA_BUNDLE`) | nothing on our side | the provider's SBC. Tata and Airtel use plain UDP today |
| Jio IMS SIP over TLS | `protocol=tlsv1_2` is not a valid protocol, so the transport never loaded; no server check; URIs without `;transport=tls` | loads, `method` from the profile (sslv23 by default), server certificate checked, `;transport=tls` on the proxy and registrar | Jio pins TLS 1.2 with static-RSA AES128-SHA256: no forward secrecy and no post-quantum key exchange until Jio changes | Jio |
| WireGuard server (Settings > VPN) | X25519 only unless someone pressed Generate | new clients get a preshared key by default (a 256-bit symmetric key mixed into the handshake, which a quantum computer cannot recover from a recording) | existing clients without a key, and peers made in stock LuCI, until the owner adds a key and imports the configuration again on each device | owner's devices (the official apps take a preshared key) |
| Firmware updates (cortex-update) | SHA256SUMS from the same GitHub release, over TLS only | signed by the owner with Ed25519 **and** ML-DSA-65, checked on the box by `cortex-sigverify` (next section) | nothing; this one is hybrid now | owner on both ends |
| apk packages from upstream feeds | upstream ECDSA P-256 (`openwrt-snapshots.pem`); a 404 cortex feed line in the list | the cortex line and the 404 econet target line are gone | the signature: only upstream OpenWrt can move it. apk caps signatures at 2048 bytes, too small for ML-DSA | upstream OpenWrt |
| Voice add-on packages | apk ECDSA P-256 key made by each CI build | unchanged | see "Still open" | owner's CI |
| WiFi (WPA2 / WPA3-SAE) | SAE on P-256 | unchanged; still on mbedTLS (wpad-basic-mbedtls) | 802.11 has no post-quantum key exchange. A long random passphrase is the real protection | clients |
| Tailscale, AmneziaWG provider configs | classical | unchanged | the provider decides; a preshared key is theirs to issue | the provider |
| GPON PLOAM/OMCI, PPPoE, NTP | fixed by the standard or the ISP | unchanged | no public-key exchange to move (G.984 AES-128, PAP/CHAP, public time) | OLT, BRAS, pool |
| TR-069 ACS | classical (mbedTLS) | the box offers ML-KEM | the ACS decides | the ISP |

Cost: OpenSSL in the image adds about 1.43 MB of squashfs (estimated, not yet
measured). For voice users it is about flash-neutral, because libopenssl and
libatomic leave the voice add-on (`ADDON_KB` 8000 → 6140). ML-KEM in dropbear
adds about 15 KB of squashfs; `cortex-sigverify` about 5 KB.

## Release signature

### Format (v1)

The one home in the firmware repo is `tools/release/lib.sh`; the box's checker
is luci-cortex `packages/cortex-sigverify`. `ci/build.sh lint` checks the
header, size limits and algorithm table of the two against each other.

- Asset `SHA256SUMS.sig` (`ci/build.sh` `SIG_ASSET`), next to `SHA256SUMS`. It
  signs the exact bytes of SHA256SUMS. SHA256SUMS itself is unchanged.
- ASCII, LF line ends, at most 64 KiB. SHA256SUMS at most 1 MiB.
- Line 1: `g2425g-signature v1`.
- Then one line per signature: `<alg> <keyid> <base64>`, single spaces.
  - `alg` is `ed25519` (64-byte signature) or `ml-dsa-65` (FIPS 204, 3309
    bytes). Both are pure signatures over the file (`openssl pkeyutl -sign
    -rawin`, empty ML-DSA context).
  - `keyid` is the first 16 hex digits of SHA-256 over the public key's
    SubjectPublicKeyInfo DER.
- The box's trusted keys live in luci-cortex
  `packages/cortex-update/files/keys/`, named `<alg>-<keyid>.pem`, installed to
  `/usr/share/cortex-update/keys/`. The firmware repo holds no copy;
  `tools/release/check.sh` fetches them at the cortex pin of a tag.

### Keys

- One Ed25519 and one ML-DSA-65 key pair, made once with
  `tools/release/keygen.sh`. The private keys are on the owner's PC, never in
  CI and never in a repository. Signing is `tools/release/sign.sh TAG` on that
  PC (needs OpenSSL 3.5 or later).
- Keep an offline backup of the private keys. If they are lost, boxes in the
  field cannot be moved to new keys, because a rotation needs the old keys to
  sign one more release.
- Rotation: `keygen.sh NAME` makes new pairs next to the old ones and
  `sign.sh` signs with every pair. The order is in `notes/release-pipeline.md`.

### Verification policy

A file is valid only when **at least one `ed25519` line and one `ml-dsa-65`
line** verify under trusted keys. It stays safe if either algorithm falls.

- Lines that name an untrusted keyid are ignored (this is what makes rotation
  work). Lines of unknown algorithms are ignored, so a later release can add
  for example SLH-DSA without breaking older boxes.
- The whole file is invalid if a line names a trusted key and does not verify,
  if a keyid names a key of the other algorithm, or if a line of a known
  algorithm is malformed.
- After the signature, cortex-update downloads `install.sh`, checks its hash
  against the signed SHA256SUMS, and requires its stamped `RELEASE=` to equal
  the release tag. So an old signed release cannot be published again under a
  newer tag.
- On the GitHub side, CI publishes a tag as a **pre-release**, which boxes
  never see. The owner signs it, then the promote job (`release.yml`,
  `promote=TAG`) runs `check.sh`. It needs the signature to verify under the
  keys of the firmware at TAG **and** under the keys of the release that is
  latest now, so a key change cannot lock boxes out.

### Transition, and the planned `require_signature` flip

- Today (`update.uc` `REQUIRE_SIGNATURE = false`):
  - a bad signature always stops the download;
  - an unsigned release is refused for automatic installs;
  - an unsigned release is allowed for a manual install, with a warning in the
    UI ("This release is not signed").
- The uci option `cortex-update.settings.require_signature` ships commented
  out, so the constant in `update.uc` decides on every box. A kept config
  never pins the old value.
- **The flip:** once the first signed release is promoted and a box on it has
  updated with `signed: true`, a later release sets `REQUIRE_SIGNATURE = true`
  in `update.uc`, and changes the `test.uc` check "require_signature is off by
  default" in the same commit. From then on a missing `.sig` also stops a
  manual install, and the UI hides Update for an unsigned release.
- Boxes on v2026.12.31 and older ignore the `.sig` and keep updating as
  before.

## Still open

Could be done here, in later work:

- The voice add-on install (`voice-addon.sh`) trusts SHA256SUMS over TLS and
  does not run `cortex-sigverify` on the `.sig`.
- The PC installers do not check the signature. `tools/release/verify.sh`
  exists but needs OpenSSL 3.5, so Windows has no path.
- `sign.sh` and `check.sh` do not check that SHA256SUMS lists `install.sh` with
  `RELEASE=` equal to the tag. Boxes require it, so a mistake fails safe, but
  the promote gate would pass a release the boxes then refuse.
- `libmbedtls` stays in the image for wpad, apk's signature checks, px5g and
  libimobiledevice. Not a TLS gap, but WiFi stays on mbedTLS.
- An `apk upgrade` from upstream feeds could put mbedTLS builds of libcurl4 or
  libustream back. The guard checks only the build.
- luci-cortex follow-ups: the setup wizard text "Waiting for http://…" after a
  LAN address change; the dev tools that assume plain HTTP; a fallback copy of
  the CA bundle path in `cortex-update.uc`; the voice add-on button still says
  "about 7 MB".
- OpenSSL refuses servers without RFC 5746 secure renegotiation; mbedTLS did
  not. The owner's ISP uses a plain-HTTP ACS, so it is not affected; an ISP
  with an old HTTPS ACS could see TR-069 fail. No workaround ships until
  someone reports one.
- ddns with `use_curl` and `cacert` pointing at a directory breaks (ca-bundle
  has no hash links). Point it at the bundle file instead.

## What to watch upstream

| What | Why it matters | Then |
|---|---|---|
| ML-KEM in TLS 1.3 in mbedTLS / TF-PSA-Crypto (4.3 has none) and OpenWrt moving off mbedTLS 3.6 | would give post-quantum TLS without OpenSSL | could move uhttpd, curl and uclient back to mbedTLS and save about 1.4 MB |
| DTLS 1.3 with ML-KEM groups in OpenSSL, Asterisk `res_rtp_asterisk` and browsers (WebRTC) | web phone media is DTLS 1.2 today | nothing to change on our side if Asterisk picks it up with OpenSSL defaults |
| ML-DSA or SLH-DSA signatures in apk-tools and OpenWrt's feed signing | upstream packages are signed with ECDSA P-256 | swap `openwrt-keyring` when upstream ships it; sign the add-on's index the same way |
| Post-quantum SSH signatures in dropbear and OpenSSH | host and login keys are ed25519 | add a post-quantum host key next to ed25519 |
| ML-DSA certificates in the web PKI and browsers | the UI certificate is P-256 | keep P-256 until browsers accept something else |
| ISP ACS and SBC upgrades, Jio IMS | they decide TR-069 and voice | the box already offers ML-KEM over TLS 1.3, so it is taken up automatically |
| wolfSSL with ML-KEM in OpenWrt | maybe a smaller backend than OpenSSL | do a host build before choosing it |
| 802.11 post-quantum key exchange | none exists | nothing until a standard exists |

## Router test checklist (for later changes)

Slot B only, with a one-shot boot. Never touch slot A or the boot flags. Pick
a time when the landline is quiet: the trial takes the landline and Fibre
down. One combined image covers everything.

1. **Build** the release flavour after all branches merge, the luci-cortex
   pin is bumped and the merge order is followed (https-redirect, sip-tls,
   ims-tls, pqc-ssh, distfeeds, pqc-openssl, release-signing; then the
   luci-cortex PRs and the pin bump). The log must pass every prepare check,
   print the four dropbear key exchanges and "TLS on OpenSSL
   (X25519MLKEM768)", and show the add-on tar under 6140 KB. Record the
   root.squashfs, sysupgrade and factory sizes.
2. **Early SSH** in preinit (:22, key only): OpenSSH picks
   `mlkem768x25519-sha256`; forcing `sntrup761x25519-sha512` and
   `curve25519-sha256` each logs in; paramiko logs in with curve25519.
3. **procd dropbear** (:2222 on dev): the same checks. Then
   `/tmp/g2425g-boot-healthy` exists.
4. **Web UI:** `redirect_https` is 1 with its marker. `curl -sI http://<lan>/`
   gives 307 to https, also over IPv6; an HTTP/1.0 request without Host gives
   200. From a PC, `openssl s_client -groups X25519MLKEM768` on :443
   negotiates that group, and `-groups X25519` still works.
5. **Client TLS on the box:** the Cloudflare trace through curl and through
   uclient-fetch shows `kex=X25519MLKEM768`; libcurl and libustream link
   libssl.so.3. The apk feed list has no cortex line and a commented target
   line; `apk update` reports no failed feed.
6. **DoH:** https-dns-proxy logs no TLS errors and both resolvers answer.
7. **TR-069 (release gate):** force an Inform with `verify_tls` on against the
   real ACS. logread must not show "unsafe legacy renegotiation disabled".
8. **ddns and adblock-fast:** a forced ddns update with `use_curl`, an
   adblock-fast download.
9. **Resources:** RSS of https-dns-proxy, easycwmpd and uhttpd, MemAvailable
   and `df -k /overlay`, against slot A.
10. **Voice add-on:** install it from the release files; the space check
    passes; libopenssl3 and libatomic1 come from the image only; one internal
    web phone call and one FXS call with a test account, never the live line.
11. **SIP over TLS** with a separate test account against an `openssl
    s_server` on a LAN PC: TLS 1.3 with `X25519MLKEM768`, TLS 1.2 also works, a
    certificate from a foreign CA is refused. The web phone :8089 negotiates
    `X25519MLKEM768`. Restore the CA bundle by copying it back, never with rm.
12. **Jio IMS** (only with the owner and a live Jio line): `transport-ims-tls`
    is listed, the URIs carry `;transport=tls`, it registers, one call each way.
13. **WireGuard:** a new client gets a PresharedKey, the QR code imports in the
    official app, `wg show <iface> preshared-keys` matches, renaming keeps the
    key, unticking the box gives a client without one.
14. **Signed updates:** `cortex-sigverify` exits 2 on a missing file, 0 on a
    signed SHA256SUMS, 1 after one byte changes. Against an unsigned release
    the warning shows; `cortex-update auto` refuses it; with
    `require_signature=1` set but not committed, Update is hidden.
15. **Browser:** the setup wizard's LAN address change over HTTPS.
16. Do not click Keep. Reboot, and the box returns to slot A.

After the router test, the first signed release: push the tag (it must show as
a pre-release, not Latest), run `sign.sh TAG --dry-run` and then for real, run
`gh workflow run release.yml -f promote=TAG` (it must print "check: TAG is
signed"), merge `readme/TAG`. A box on v2026.12.31 must still update, and a box
on the new firmware must download with `signed: true`.
