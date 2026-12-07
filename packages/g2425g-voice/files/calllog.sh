#!/bin/sh
# SPDX-License-Identifier: GPL-2.0-only
#
# /usr/libexec/g2425g-voice/calllog start|save|keeper|clear
#
# The phone's call log. Asterisk (cdr_custom, rendered by the generator)
# appends one CSV line per call record to $LOG in tmpfs; cortex.voice
# reads it. This script keeps it small and, with
# g2425g-voice.main.call_log_keep=1 (default), keeps a copy on flash:
#   start   create $DIR for Asterisk; bring the flash copy back after a
#           reboot. call_log=0: delete both copies instead. keep=0: delete
#           the flash copy.
#   save    trim $LOG to the newest $MAX lines and copy it to $KEEP when it
#           differs (the service's stop: restart, reboot)
#   keeper  run by procd next to Asterisk: save once an hour (a write only
#           when a call came or went since the last one)
#   clear   delete both copies (cortex.voice clear_call_log)
# Writes nothing else; never prints a record.

DIR=/var/log/g2425g-voice
LOG=$DIR/calls.csv
KEEP=/etc/g2425g-voice/calls.csv
# one call is 1-4 lines (one per phone it rang); the UI shows 200 calls
MAX=1000

opt() { # name default
	local v
	v=$(uci -q get "g2425g-voice.main.$1")
	echo "${v:-$2}"
}

clear_log() {
	rm -f "$LOG" "$LOG.tmp" "$KEEP" "$KEEP.tmp" /var/run/g2425g-voice/calls.seen
}

start() {
	if [ "$(opt call_log 1)" = 0 ]; then
		clear_log
		return 0
	fi
	[ "$(opt call_log_keep 1)" = 0 ] && rm -f "$KEEP" "$KEEP.tmp"
	mkdir -p "$DIR"
	chmod 0750 "$DIR"
	chown asterisk:asterisk "$DIR" 2>/dev/null
	if [ ! -s "$LOG" ] && [ -s "$KEEP" ]; then
		cp "$KEEP" "$LOG.tmp" && mv "$LOG.tmp" "$LOG"
	fi
	[ -e "$LOG" ] && chown asterisk:asterisk "$LOG" 2>/dev/null
	return 0
}

trim() {
	[ -s "$LOG" ] || return 0
	[ "$(wc -l < "$LOG")" -gt "$MAX" ] || return 0
	# Asterisk opens the file for each record: a record written between
	# the tail and the rename is lost, which is rare and harmless
	tail -n "$MAX" "$LOG" > "$LOG.tmp" && chown asterisk:asterisk "$LOG.tmp" 2>/dev/null
	mv "$LOG.tmp" "$LOG"
}

save() {
	[ "$(opt call_log 1)" = 0 ] && return 0
	trim
	[ "$(opt call_log_keep 1)" = 0 ] && return 0
	[ -s "$LOG" ] || return 0
	cmp -s "$LOG" "$KEEP" && return 0
	mkdir -p "${KEEP%/*}"
	( umask 077; cp "$LOG" "$KEEP.tmp" ) && mv "$KEEP.tmp" "$KEEP"
}

case "$1" in
start) start ;;
save) save ;;
keeper)
	while :; do
		sleep 3600
		save
	done
	;;
clear) clear_log ;;
*)
	echo "usage: $0 start|save|keeper|clear" >&2
	exit 2
	;;
esac
