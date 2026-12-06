#!/bin/sh
# install-from-pc.sh - install OpenWrt on a Nokia G-2425G whose stock
# firmware has no internet, with the help of a Linux or macOS PC on its LAN.
#
#   curl -fsSL https://github.com/dtechterminal/g2425g-openwrt/releases/latest/download/install-from-pc.sh | sh   (latest release)
#   sh install-from-pc.sh [--bundle DIR] [--ip ADDR] [--port N]
#                         [--ssh USER | --no-ssh] [--serve-only]
#
#   --bundle DIR   use release files already in DIR instead of downloading
#   --ip ADDR      this PC's address on the box's LAN (default: the address
#                  this PC uses to reach 192.168.1.254)
#   --port N       port to serve on (default: a free one the OS picks)
#   --ssh USER     run the installer on the box over SSH as USER (a stock
#                  account with a root shell); --no-ssh: never ask
#   --serve-only   no questions: serve until stopped (Ctrl-C)
#
# It downloads the release files with normal TLS checks, verifies them
# against the SHA-256 values pinned below, serves them over plain HTTP on
# the LAN for a few minutes and prints the one line to paste into the stock
# firmware's root shell. That line checks install.sh against its pinned
# SHA-256, and install.sh checks every other file the same way, so plain
# HTTP on the LAN is fine.

set -u

# ---- pinned by ci/build.sh when a release is made ----------------------
RELEASE='@RELEASE@'
BASE_URL='@BASE_URL@'
FACTORY='@FACTORY@'
PIN_install='@SHA256_install@'
PIN_slotcompose='@SHA256_slotcompose@'
PIN_slotwrite='@SHA256_slotwrite@'
PIN_bootflag='@SHA256_bootflag@'
PIN_factory='@SHA256_factory@'
# ------------------------------------------------------------------------

BOX=192.168.1.254
BUNDLE='' IP='' PORT=0 SSHUSER='' NOSSH=0 SERVEONLY=0

say()  { printf '%s\n' "$*"; }
die()  { printf '\nERROR: %s\n' "$*" >&2; exit 1; }

while [ $# -gt 0 ]; do
	case "$1" in
	--bundle) BUNDLE=$2; shift ;;
	--ip) IP=$2; shift ;;
	--port) PORT=$2; shift ;;
	--ssh) SSHUSER=$2; shift ;;
	--no-ssh) NOSSH=1 ;;
	--serve-only) SERVEONLY=1; NOSSH=1 ;;
	--base-url) BASE_URL=$2; shift ;;	# for testing a release copy
	-h|--help) sed -n '2,16p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
	*) die "unknown option $1 (see --help)" ;;
	esac
	shift
done

case "$RELEASE$FACTORY$PIN_install$PIN_slotcompose$PIN_slotwrite$PIN_bootflag$PIN_factory" in
*@*) die "this is the unreleased template. Download install-from-pc.sh from a release (see README)." ;;
esac

# /dev/tty, so that questions work under "curl ... | sh"
tty_ok() { [ "$SERVEONLY" = 0 ] && (exec </dev/tty) 2>/dev/null; }
ask_tty() { printf '%s' "$1" >/dev/tty; read -r REPLY </dev/tty || REPLY=; }

if command -v sha256sum >/dev/null 2>&1; then
	sha() { sha256sum "$1" | cut -d' ' -f1; }
elif command -v shasum >/dev/null 2>&1; then
	sha() { shasum -a 256 "$1" | cut -d' ' -f1; }
else
	die "need sha256sum or shasum."
fi
PY=
for p in python3 python; do
	if command -v "$p" >/dev/null 2>&1 && "$p" -c 'import sys; assert sys.version_info >= (3, 7)' 2>/dev/null; then
		PY=$p
		break
	fi
done
[ -n "$PY" ] || die "need Python 3.7 or newer for the small web server (python3 -m http.server)."

say "OpenWrt for the Nokia G-2425G, release $RELEASE: offline install helper"

# ---- release files -------------------------------------------------------
DIR=$(mktemp -d "${TMPDIR:-/tmp}/g2425g-$RELEASE.XXXXXX") || die "mktemp failed"
SRV_PID=
cleanup() {
	[ -n "$SRV_PID" ] && kill "$SRV_PID" 2>/dev/null
	rm -rf "$DIR"
}
trap cleanup EXIT
trap 'exit 130' INT TERM HUP

for f in install.sh slotcompose slotwrite bootflag "$FACTORY"; do
	case "$f" in
	install.sh) pin=$PIN_install ;;
	slotcompose) pin=$PIN_slotcompose ;;
	slotwrite) pin=$PIN_slotwrite ;;
	bootflag) pin=$PIN_bootflag ;;
	*) pin=$PIN_factory ;;
	esac
	if [ -n "$BUNDLE" ]; then
		cp "$BUNDLE/$f" "$DIR/$f" || die "$BUNDLE/$f missing."
	else
		say "downloading $f"
		curl -fsSL --retry 3 -o "$DIR/$f" "${BASE_URL%/}/$f" || die "download of ${BASE_URL%/}/$f failed."
	fi
	got=$(sha "$DIR/$f")
	[ "$got" = "$pin" ] || die "$f: SHA-256 mismatch (got $got, expected $pin)."
	say "$f: SHA-256 OK"
done

# ---- this PC's address on the box's LAN ----------------------------------
if [ -z "$IP" ]; then
	if command -v ip >/dev/null 2>&1; then
		IP=$(ip -4 route get "$BOX" 2>/dev/null | sed -n 's/.* src \([0-9.]*\).*/\1/p' | head -n 1)
	elif command -v route >/dev/null 2>&1 && command -v ipconfig >/dev/null 2>&1; then
		ifc=$(route -n get "$BOX" 2>/dev/null | sed -n 's/^ *interface: *//p' | head -n 1)
		[ -n "$ifc" ] && IP=$(ipconfig getifaddr "$ifc" 2>/dev/null)
	fi
fi
[ -n "$IP" ] || die "could not find this PC's address towards $BOX. Pass --ip ADDR (the PC's address on the box's LAN)."
case "$IP" in
192.168.1.*) ;;
*) say "Note: $IP is not in 192.168.1.0/24. The box must be able to reach it." ;;
esac

# ---- serve -----------------------------------------------------------------
PORTFILE=$DIR/.port
"$PY" - "$IP" "$PORT" "$DIR" "$PORTFILE" <<'PYEOF' &
import functools, http.server, os, sys
ip, port, d, pf = sys.argv[1], int(sys.argv[2]), sys.argv[3], sys.argv[4]

class H(http.server.SimpleHTTPRequestHandler):
    def list_directory(self, path):
        self.send_error(404)
        return None
    def log_message(self, fmt, *a):
        sys.stderr.write("  box %s: %s\n" % (self.client_address[0], fmt % a))

s = http.server.ThreadingHTTPServer((ip, port), functools.partial(H, directory=d))
tmp = pf + ".tmp"
with open(tmp, "w") as f:
    f.write(str(s.server_address[1]))
os.rename(tmp, pf)
s.serve_forever()
PYEOF
SRV_PID=$!
i=0
while [ ! -s "$PORTFILE" ] && [ $i -lt 50 ]; do
	kill -0 "$SRV_PID" 2>/dev/null || die "the web server did not start on $IP (port $PORT)."
	sleep 0.1 2>/dev/null || sleep 1
	i=$((i + 1))
done
[ -s "$PORTFILE" ] || die "the web server did not start."
PORT=$(cat "$PORTFILE")
URL="http://$IP:$PORT"

LINE="curl -fsSo /tmp/i.sh $URL/install.sh && echo \"$PIN_install  /tmp/i.sh\" > /tmp/i.sum && sha256sum -c /tmp/i.sum && sh /tmp/i.sh --base-url $URL"
WLINE="wget -qO /tmp/i.sh $URL/install.sh && echo \"$PIN_install  /tmp/i.sh\" > /tmp/i.sum && sha256sum -c /tmp/i.sum && sh /tmp/i.sh --base-url $URL"

say ""
say "Serving the release on $URL"
say ""
say "Paste this into the stock firmware's root shell:"
say ""
say "$LINE"
say ""
say "(no curl on the box? use: $WLINE)"
say ""
say "If the box cannot connect, allow incoming TCP port $PORT in this PC's firewall."

# ---- optionally run it over SSH ------------------------------------------
LEGACY="-o KexAlgorithms=+diffie-hellman-group1-sha1 -o HostKeyAlgorithms=+ssh-rsa -o PubkeyAcceptedAlgorithms=+ssh-rsa"
if [ "$NOSSH" = 0 ] && [ -z "$SSHUSER" ] && tty_ok && command -v ssh >/dev/null 2>&1; then
	say ""
	ask_tty "Run it on the box over SSH now? Stock SSH user with a root shell (empty: skip): "
	SSHUSER=$REPLY
fi
if [ "$NOSSH" = 0 ] && [ -n "$SSHUSER" ]; then
	if ! ssh -Q kex 2>/dev/null | grep -qx 'diffie-hellman-group1-sha1'; then
		say "Your OpenSSH cannot speak diffie-hellman-group1-sha1, which the stock"
		say "firmware's SSH server needs. Log in some other way and paste the line above."
	else
		say "Connecting to $SSHUSER@$BOX (old algorithms the stock firmware needs)..."
		# stdin must not be this script (curl ... | sh): use the terminal
		if tty_ok; then IN=/dev/tty; else IN=/dev/null; fi
		# shellcheck disable=SC2086
		if ssh -tt $LEGACY "$SSHUSER@$BOX" "$LINE" <"$IN"; then
			say "The installer on the box finished."
		else
			say "SSH did not work or the installer stopped (exit $?). Paste the line above"
			say "into the stock shell instead; this PC keeps serving."
		fi
	fi
fi

say ""
if tty_ok; then
	ask_tty "Keep this running until the box has downloaded everything, then press Enter to stop serving. "
else
	say "Serving until stopped (Ctrl-C)."
	wait "$SRV_PID"
fi
