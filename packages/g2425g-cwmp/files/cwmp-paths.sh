# SPDX-License-Identifier: GPL-2.0-only
#
# /usr/share/g2425g-cwmp/paths.sh: what the shell side of the TR-069
# client shares with its ucode side (the init script, the DHCP hook and
# the package's prerm source it with "."). Plain assignments and one
# function, no ucode. Every value is the g2425g.voice cwmp_paths() /
# CWMP_* or g2425g.cwmp value named in its comment; ci/ssot.d/tr069.sh and
# tests/run.sh check that they agree.

# runtime state (tmpfs): voice.cwmp_paths() state, and its dhcp_acs_url
# (the init names the other files in it as $STATE/<the same name>)
STATE=/var/run/g2425g-cwmp
DHCP_ACS_URL=$STATE/dhcp_acs_url
# the firewall includes the init writes: voice.cwmp_paths() fw_wan, fw_lan
FW_WAN=/usr/share/nftables.d/chain-pre/input_wan/30-g2425g-cwmp.nft
FW_LAN=/usr/share/nftables.d/chain-pre/input_lan/30-g2425g-cwmp.nft
# the ISP's pre-configuration files, newest first: the configuration
# images omcid received (cwmp.OLT_IMAGE_DIR, RAM), then the kept copy and
# the owner's (voice.cwmp_paths() etc + /preconfig, persistent)
OLT_IMAGE_DIR=/var/run/g2425g-omci/config-images
PRECONFIG_DIR=/etc/g2425g-cwmp/preconfig

# main.mode values (voice.CWMP_MODES) and the default (CWMP_MODE_DEFAULT)
MODES="off voice-only provision full"
MODE_DEFAULT=off
# connreq.port when unset (voice.CWMP_CONNREQ_PORT.default)
CONNREQ_PORT=7547
# the longest ACS URL (voice.ACS_URL_MAX)
ACS_URL_MAX=500

# acs_url_ok URL: an ACS URL we may hand on (voice.valid_acs_url():
# ACS_URL_RE http(s)://, no blanks, " < or >, at most ACS_URL_MAX
# characters); the shell also refuses ' and every other blank, as the URL
# may meet a shell. ci/ssot.d/tr069.sh and tests/run.sh check this.
acs_url_ok() {
	case $1 in http://?*|https://?*) ;; *) return 1 ;; esac
	case $1 in *[[:space:]\"\<\>\']*) return 1 ;; esac
	[ ${#1} -le "$ACS_URL_MAX" ]
}

# cwmp_running MODE: the client runs in this mode (voice.cwmp_running():
# not for off, an unset or an unknown mode)
cwmp_running() {
	[ -n "$1" ] && [ "$1" != "$MODE_DEFAULT" ] || return 1
	case $1 in *[!a-z-]*) return 1 ;; esac
	case " $MODES " in
	*" $1 "*) return 0 ;;
	esac
	return 1
}
