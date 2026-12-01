/* iwbench <n> <ifname...>: the libiwinfo calls that rpcd's iwinfo plugin, luci-bwc
 * and the LuCI status pages make per wireless interface (mode, channel, frequency,
 * txpower, bitrate, signal, noise, quality, ssid, bssid, encryption, hwmodes,
 * assoclist), n times. Read-only nl80211 queries. CPU time of the loop. */
#include <iwinfo.h>
#include <stdio.h>
#include <stdlib.h>
#include <time.h>

static double cpu(void)
{
	struct timespec t;
	clock_gettime(CLOCK_PROCESS_CPUTIME_ID, &t);
	return t.tv_sec + t.tv_nsec / 1e9;
}

int main(int argc, char **argv)
{
	int n = atoi(argv[1]), i, j, v, len, ok = 0;
	char buf[IWINFO_BUFSIZE];
	struct iwinfo_crypto_entry c;
	double t0 = cpu();
	for (i = 0; i < n; i++)
		for (j = 2; j < argc; j++) {
			const struct iwinfo_ops *iw = iwinfo_backend(argv[j]);
			if (!iw) continue;
			iw->mode(argv[j], &v); iw->channel(argv[j], &v); iw->frequency(argv[j], &v);
			iw->txpower(argv[j], &v); iw->bitrate(argv[j], &v); iw->signal(argv[j], &v);
			iw->noise(argv[j], &v); iw->quality(argv[j], &v); iw->quality_max(argv[j], &v);
			iw->hwmodelist(argv[j], &v); iw->htmodelist(argv[j], &v);
			iw->ssid(argv[j], buf); iw->bssid(argv[j], buf);
			iw->encryption(argv[j], (char *)&c);
			if (!iw->assoclist(argv[j], buf, &len)) ok++;
		}
	double t1 = cpu();
	iwinfo_finish();
	printf("n=%d ok=%d cpu_s=%.3f\n", n, ok, t1 - t0);
	return 0;
}
