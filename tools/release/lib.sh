# tools/release/lib.sh - the release signature, format v1, as the owner's
# tools see it. Sourced (POSIX sh) by keygen.sh, sign.sh, verify.sh and
# check.sh; this file is the one home in this repository of the format's
# header, size limits, algorithms, key file names and key directory.
#
# Format v1 (the box's checker, luci-cortex packages/cortex-sigverify,
# reads the same; ci/build.sh checks its HEADER, SIG_MAX, DATA_MAX and
# algorithm table (names, OpenSSL names, signature lengths) against this
# file when the cortex feed has it):
#   - the release asset ci/build.sh names SIG_ASSET, signing the exact
#     bytes of the release's SHA256SUMS
#   - ASCII text, LF line ends, at most SIG_MAX bytes; line 1 is SIG_HEADER
#   - every further non-empty line: "<alg> <keyid> <base64>", single spaces.
#     keyid: lower-case hex of the first 8 bytes of SHA-256 over the public
#     key's SubjectPublicKeyInfo DER. base64: standard, one line, of a pure
#     signature over SHA256SUMS (openssl pkeyutl -sign -rawin: pure Ed25519,
#     pure ML-DSA-65 with an empty context)
#   - valid when at least one line of every SIG_ALGS algorithm verifies
#     under a trusted key whose keyid it names. Lines naming an untrusted
#     key are ignored (key rotation); a line naming a trusted key that does
#     not verify, or a malformed line of a known algorithm, makes the whole
#     file invalid; lines of other algorithms are ignored (later versions
#     may add e.g. slh-dsa-sha2-128s)

SIG_HEADER='g2425g-signature v1'
SIG_MAX=65536			# bytes, the signature file
DATA_MAX=1048576		# bytes, the signed SHA256SUMS
# every one must verify (hybrid: classical + post-quantum)
SIG_ALGS='ed25519 ml-dsa-65'
# the owner's private keys: on the owner's PC only, never in a repository
KEY_DIR=${G2425G_RELEASE_KEYS:-${HOME:?}/.config/g2425g-release}
# where luci-cortex keeps the public keys the box trusts (*.pem, named
# <alg>-<keyid>.pem); check.sh reads them at configs/feeds.conf's pin
FEED_KEYS=packages/cortex-update/files/keys
# a container with OpenSSL >= 3.5, for check.sh on a host without ML-DSA
# (GitHub's ubuntu-24.04 runners have OpenSSL 3.0)
OPENSSL_IMAGE=alpine:3.22@sha256:49340b346798875b5592e5d420241f2f9cfba5f47e62ebb1446a1b34734e898f

# per algorithm: key file stem, OpenSSL's name (also the label of
# "openssl pkey -text": "<name> Public-Key:"), signature bytes
alg_stem() { case $1 in ed25519) echo ed25519 ;; ml-dsa-65) echo mldsa65 ;; esac; }
alg_ossl() { case $1 in ed25519) echo ED25519 ;; ml-dsa-65) echo ML-DSA-65 ;; esac; }
alg_siglen() { case $1 in ed25519) echo 64 ;; ml-dsa-65) echo 3309 ;; esac; }
# base64 characters of one signature
alg_b64len() { echo $((4 * (($(alg_siglen "$1") + 2) / 3))); }

# The owner's key pairs in KEY_DIR: <stem>.key.pem + <stem>.pub.pem, and
# during a key rotation also <stem>-<name>.key.pem + .pub.pem (keygen.sh
# NAME makes those; <name> is KEY_NAME_RE). sign.sh signs with every pair.
KEY_NAME_RE='[a-z0-9]{1,32}'
# key_privs ALG: the private key files of ALG in KEY_DIR, one per line
key_privs() {
	local s k n
	s=$(alg_stem "$1")
	for k in "$KEY_DIR/$s.key.pem" "$KEY_DIR/$s"-*.key.pem; do
		[ -f "$k" ] || continue
		n=${k#"$KEY_DIR/$s"}
		n=${n%.key.pem}
		case $n in '') ;; -*) printf '%s\n' "${n#-}" | grep -Eqx -- "$KEY_NAME_RE" || continue ;; *) continue ;; esac
		echo "$k"
	done
}

# need_openssl: the openssl on PATH is OpenSSL (not LibreSSL) >= 3.5 and
# has every SIG_ALGS algorithm; otherwise says why on stderr, returns 1
need_openssl() {
	local v a list
	v=$(openssl version 2>/dev/null) || { echo "no openssl on PATH" >&2; return 1; }
	case $v in
	"OpenSSL 3."[5-9]* | "OpenSSL 3."[1-9][0-9]* | "OpenSSL "[4-9].* | "OpenSSL "[1-9][0-9].*) ;;
	*) echo "need OpenSSL 3.5 or later for ML-DSA, found: $v" >&2; return 1 ;;
	esac
	list=$(openssl list -signature-algorithms 2>/dev/null)
	for a in $SIG_ALGS; do
		printf '%s\n' "$list" | grep -qiw -- "$(alg_ossl "$a")" ||
			{ echo "$v has no $(alg_ossl "$a")" >&2; return 1; }
	done
}

# pub_pem KEY: the public key (SubjectPublicKeyInfo PEM) of PEM key file
# KEY, public or private; empty when it does not load
pub_pem() {
	openssl pkey -pubin -in "$1" -pubout 2>/dev/null ||
		openssl pkey -in "$1" -pubout 2>/dev/null || true
}
# keyid PUB: the key id of PEM public key PUB (empty when it does not load)
keyid() {
	openssl pkey -pubin -in "$1" -noout 2>/dev/null || return 0
	openssl pkey -pubin -in "$1" -outform DER | sha256sum | cut -c1-16
}
# key_alg PUB: the SIG_ALGS algorithm of PEM public key PUB, or nothing
key_alg() {
	local l a
	l=$(openssl pkey -pubin -in "$1" -noout -text 2>/dev/null | head -n 1)
	for a in $SIG_ALGS; do
		[ "$l" != "$(alg_ossl "$a") Public-Key:" ] || { echo "$a"; return 0; }
	done
}
