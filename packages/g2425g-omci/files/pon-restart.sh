#!/bin/sh
# SPDX-License-Identifier: GPL-2.0-only
# Restart the fibre link for an emulated ONU reboot (omcid, after the OLT
# activated an image or asked for a reboot): laser off, the ONU modules
# reloaded, ranging again. omcid keeps running and keeps its state. The
# same sequence clears an ONU halt. Started detached by the apply script.
exec >/dev/null 2>&1
logger -t g2425g-omci "PON restart: fibre link going down for an emulated ONU reboot"
/etc/init.d/g2425g-fibre stop
/usr/sbin/g2425g-gpon-onu unload
/etc/init.d/g2425g-fibre start
logger -t g2425g-omci "PON restart: fibre link started again"
