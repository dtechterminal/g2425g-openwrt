/* SPDX-License-Identifier: GPL-2.0-only */
/*
 * Nokia G-2425G GPON ONU: which of the OLT's Extended VLAN rules (from
 * omcid) a pon0 frame follows. Kept free of skbs and hardware so the host
 * tests in ../test can check it.
 *
 * A rule for one VID wins over a rule for any VID, both ways, whatever
 * order the OLT sent them in (G.988 Extended VLAN tagging: the more
 * specific filter applies). An Airtel OLT (#77) sends "any VID,
 * transparent" before "VID 100 <-> 2958": a first match passed the PADO
 * up on VLAN 2958, so pon0.100 never saw it.
 */
#ifndef G2425G_ONU_VLAN_H
#define G2425G_ONU_VLAN_H

#include "onu-compat.h"
#include "g2425g_omci_uapi.h"

/* upstream rule for a router-side frame: exact VID, else "any" */
static inline const struct g2425g_omci_vlan *
onu_vlan_us(const struct g2425g_omci_vlan *vl, unsigned int n, bool tagged, u16 vid)
{
	const struct g2425g_omci_vlan *any = NULL;
	unsigned int i;

	for (i = 0; i < n; i++) {
		const struct g2425g_omci_vlan *v = &vl[i];

		if (v->double_tagged)
			continue;
		if (!tagged) {
			if (v->uni_vid == G2425G_VID_UNTAGGED)
				return v;
			continue;
		}
		if (v->uni_vid == vid)
			return v;
		if (v->uni_vid == G2425G_VID_ANY && !any)
			any = v;
	}
	return any;
}

/* downstream: the rule whose network side matches the received frame,
 * exact VID first, else a transparent "any" rule */
static inline const struct g2425g_omci_vlan *
onu_vlan_ds(const struct g2425g_omci_vlan *vl, unsigned int n, bool tagged, u16 vid)
{
	const struct g2425g_omci_vlan *any = NULL;
	unsigned int i;

	for (i = 0; i < n; i++) {
		const struct g2425g_omci_vlan *v = &vl[i];

		if (v->double_tagged || v->action == G2425G_VLAN_DROP)
			continue;
		if (v->action == G2425G_VLAN_TRANSPARENT) {
			if (!tagged) {
				if (v->uni_vid == G2425G_VID_UNTAGGED)
					return v;
			} else if (v->uni_vid == vid) {
				return v;
			} else if (v->uni_vid == G2425G_VID_ANY && !any) {
				any = v;
			}
			continue;
		}
		if (tagged ? v->net_vid == vid : v->net_vid == 0xffff)
			return v;
	}
	return any;
}

#endif
