// SPDX-License-Identifier: GPL-2.0-only
/*
 * Software download (G.988 A.2.25-A.2.30: Start software download,
 * Download section, End software download, Activate image, Commit image).
 *
 * POLICY: an image the OLT pushes never reaches flash and no program is
 * started for it. Two behaviours (uci g2425g-omci.main.download):
 *
 *   emulate (default)  answer every step as G.988 describes, check the
 *       image CRC and size, keep only the current window (at most
 *       256 x 31 bytes) and the first 0x118 bytes (image header, for the
 *       version string) in RAM, then drop them. End/Activate/Commit only
 *       change the image state the daemon REPORTS (software image ME,
 *       in RAM): after an emulated activation the OLT sees the version it
 *       pushed as active and stops pushing it. A real reboot of the
 *       router returns to the versions in the config, so the OLT may push
 *       once per router boot; it does not loop or alarm within a boot.
 *   refuse  Start software download is answered "not supported" (2).
 *       Simpler, but an OLT with a planned version keeps retrying.
 *
 * Optional capture (main.capture, default off): the image bytes are also
 * copied to a file in capture_dir, which must be on tmpfs/ramfs; RAM
 * only, size-capped, for looking at what the ISP pushes.
 *
 * Every file this daemon writes is opened by ram_open_write() below. It
 * refuses /dev, /sys and /proc paths, symlinks, non-regular files and
 * anything whose filesystem is not tmpfs or ramfs, so there is no code
 * path that can open an MTD or UBI device or a file on flash.
 */
#include <errno.h>
#include <fcntl.h>
#include <libgen.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <sys/vfs.h>
#include <unistd.h>
#include "omci.h"

#ifndef TMPFS_MAGIC
#define TMPFS_MAGIC	0x01021994
#endif
#ifndef RAMFS_MAGIC
#define RAMFS_MAGIC	0x858458f6
#endif

unsigned ram_write_opens;

static bool ram_fs(long type)
{
	return type == (long)TMPFS_MAGIC || type == (long)RAMFS_MAGIC;
}

int ram_open_write(const char *path)
{
	char dir[256];
	struct statfs sfs;
	struct stat st;
	int fd;

	if (!path || path[0] != '/' || strstr(path, "/..") || strlen(path) >= sizeof(dir) ||
	    !strncmp(path, "/dev/", 5) || !strncmp(path, "/sys/", 5) || !strncmp(path, "/proc/", 6)) {
		errno = EPERM;
		return -1;
	}
	strcpy(dir, path);
	if (statfs(dirname(dir), &sfs) || !ram_fs((long)sfs.f_type)) {
		logmsg(4, "refusing to write outside tmpfs/ramfs");
		errno = EPERM;
		return -1;
	}
	fd = open(path, O_WRONLY | O_CREAT | O_TRUNC | O_NOFOLLOW | O_CLOEXEC, 0600);
	if (fd < 0)
		return -1;
	if (fstat(fd, &st) || !S_ISREG(st.st_mode) || fstatfs(fd, &sfs) || !ram_fs((long)sfs.f_type)) {
		close(fd);
		errno = EPERM;
		return -1;
	}
	ram_write_opens++;
	return fd;
}

/* ------------------------------------------------------------ state */

void sw_state_init(struct omci_ctx *ctx)
{
	memcpy(ctx->img, ctx->cfg.sw, sizeof(ctx->img));
}

void sw_state_save(struct omci_ctx *ctx)
{
	char path[200];
	FILE *f;
	int fd;

	if (!ctx->cfg.state_dir[0])
		return;
	snprintf(path, sizeof(path), "%s/software.json", ctx->cfg.state_dir);
	fd = ram_open_write(path);
	if (fd < 0 || !(f = fdopen(fd, "w"))) {
		if (fd >= 0)
			close(fd);
		return;
	}
	fprintf(f, "{\"policy\":\"%s\",\"images\":[", ctx->cfg.download_policy ? "emulate" : "refuse");
	for (unsigned i = 0; i < SW_IMAGES; i++) {
		fprintf(f, "%s{\"instance\":%u,\"version\":\"", i ? "," : "", i);
		for (const char *p = ctx->img[i].version; *p; p++)
			if (*p >= 0x20 && *p < 0x7f && *p != '"' && *p != '\\')
				fputc(*p, f);
		fprintf(f, "\",\"committed\":%u,\"active\":%u,\"valid\":%u}", ctx->img[i].committed,
			ctx->img[i].active, ctx->img[i].valid);
	}
	fprintf(f, "],\"download\":{\"active\":%s,\"instance\":%u,\"size\":%u,\"received\":%u,"
		"\"windows_ok\":%u,\"windows_bad\":%u}}\n", ctx->sw.active ? "true" : "false",
		ctx->sw.inst, ctx->sw.size, ctx->sw.received, ctx->sw.windows_ok, ctx->sw.windows_bad);
	fclose(f);
}

/* ---------------------------------------------------------- download */

void swdl_reset(struct omci_ctx *ctx)
{
	struct swdl *s = &ctx->sw;

	if (s->cap_fd >= 0)
		close(s->cap_fd);
	memset(s, 0, sizeof(*s));
	s->cap_fd = -1;
}

/* the version string of a Nokia HDR2 image (the format of tools/hdr2.py:
 * magic "HDR2", version at 0x10); false for anything else */
bool swdl_header_version(const uint8_t *head, size_t len, char out[15])
{
	size_t n = 0;

	out[0] = 0;
	if (len < 0x10 + 14 || memcmp(head, "HDR2", 4))
		return false;
	while (n < 14 && head[0x10 + n] >= 0x21 && head[0x10 + n] < 0x7f) {
		out[n] = (char)head[0x10 + n];
		n++;
	}
	out[n] = 0;
	return n > 0;
}

void swdl_start(struct omci_ctx *ctx, uint16_t inst, const uint8_t *c, uint8_t *r)
{
	struct swdl *s = &ctx->sw;
	unsigned window = c[0] + 1u;
	uint32_t size = be32(c + 1);

	r[1] = c[0];
	r[2] = 1;
	put16(r + 3, inst);
	if (!ctx->cfg.download_policy) {
		r[0] = RC_NOT_SUPP;
		r[5] = RC_NOT_SUPP;
		logmsg(5, "software download to image %u refused (policy refuse)", inst);
		return;
	}
	if (inst >= SW_IMAGES || ctx->img[inst].active || size == 0 || size > SWDL_MAX_SIZE ||
	    window > SWDL_WINDOW_MAX) {
		r[0] = RC_PARAM_ERR;
		r[5] = RC_PARAM_ERR;
		return;
	}
	swdl_reset(ctx);
	s->active = true;
	s->inst = inst;
	s->size = size;
	s->window = window;
	s->crc_be = 0xffffffffu;
	s->crc_le = 0xffffffffu;
	/* the inactive bank is being "overwritten": invalid until End */
	memset(&ctx->img[inst], 0, sizeof(ctx->img[inst]));
	sw_images_apply(ctx);
	if (ctx->cfg.capture && ctx->cfg.capture_dir[0] && size <= ctx->cfg.capture_max) {
		char path[200];

		snprintf(path, sizeof(path), "%s/omci-image%u.bin", ctx->cfg.capture_dir, inst);
		s->cap_fd = ram_open_write(path);
	}
	logmsg(5, "software download to image %u started: %u bytes, window %u (kept in RAM only)",
	       inst, size, window);
	r[0] = RC_OK;
	r[5] = RC_OK;
	sw_state_save(ctx);
}

int swdl_section(struct omci_ctx *ctx, const uint8_t *c, bool last)
{
	struct swdl *s = &ctx->sw;
	unsigned sec = c[0];

	if (!s->active)
		return RC_PARAM_ERR;
	if (sec < s->window) {
		memcpy(s->win[sec], c + 1, 31);
		s->have[sec] = 1;
	}
	if (!last)
		return RC_OK;

	for (unsigned i = 0; i <= sec && i < s->window; i++)
		if (!s->have[i]) {
			memset(s->have, 0, sizeof(s->have));
			s->windows_bad++;
			return RC_PROC_ERR;	/* the OLT sends the window again */
		}
	if (sec >= s->window) {
		memset(s->have, 0, sizeof(s->have));
		s->windows_bad++;
		return RC_PARAM_ERR;
	}
	for (unsigned i = 0; i <= sec; i++) {
		uint32_t left = s->size - s->received;
		unsigned n = left < 31 ? left : 31;

		if (!n)
			break;
		s->crc_be = crc32_be(s->crc_be, s->win[i], n);
		s->crc_le = crc32_le(s->crc_le, s->win[i], n);
		if (s->received < SWDL_HEAD) {
			unsigned k = SWDL_HEAD - s->received < n ? SWDL_HEAD - s->received : n;

			memcpy(s->head + s->received, s->win[i], k);
		}
		if (s->cap_fd >= 0 && write(s->cap_fd, s->win[i], n) != (ssize_t)n) {
			close(s->cap_fd);
			s->cap_fd = -1;
		}
		s->received += n;
	}
	memset(s->have, 0, sizeof(s->have));
	memset(s->win, 0, sizeof(s->win));
	s->windows_ok++;
	return RC_OK;
}

void swdl_end(struct omci_ctx *ctx, uint16_t inst, const uint8_t *c, uint8_t *r)
{
	struct swdl *s = &ctx->sw;
	uint32_t crc = be32(c), size = be32(c + 4);
	uint8_t rc = RC_OK;

	r[1] = 1;
	put16(r + 2, inst);
	if (!s->active || inst != s->inst)
		rc = RC_PARAM_ERR;
	else if (size != s->size || s->received != s->size ||
		 (crc != ~s->crc_be && crc != ~s->crc_le))
		rc = RC_PROC_ERR;
	if (rc == RC_OK) {
		struct sw_image *im = &ctx->img[inst];

		if (!swdl_header_version(s->head, s->received, s->version))
			logmsg(5, "image %u: no HDR2 header, version unknown", inst);
		memset(im, 0, sizeof(*im));
		memcpy(im->version, s->version, sizeof(im->version));
		im->version[sizeof(im->version) - 1] = 0;
		im->valid = 1;
		sw_images_apply(ctx);
		logmsg(5, "software download to image %u complete (%u bytes, CRC ok, version \"%s\"); "
		       "discarded, nothing written", inst, s->received, im->version);
	} else if (s->active) {
		logmsg(4, "software download to image %u failed the size/CRC check", inst);
	}
	r[0] = rc;
	r[4] = rc;
	if (s->active && inst == s->inst) {
		uint32_t ok = s->windows_ok, bad = s->windows_bad;

		swdl_reset(ctx);
		s->windows_ok = ok;
		s->windows_bad = bad;
	}
	sw_state_save(ctx);
}

int swdl_activate(struct omci_ctx *ctx, uint16_t inst)
{
	if (!ctx->cfg.download_policy)
		return RC_NOT_SUPP;
	if (inst >= SW_IMAGES || !ctx->img[inst].valid)
		return RC_PARAM_ERR;
	/* banks pair up as 0/1, 2/3, 4/5 (stock: one active per pair) */
	ctx->img[inst].active = 1;
	ctx->img[inst ^ 1].active = 0;
	sw_images_apply(ctx);
	logmsg(5, "activate image %u: reported as active, nothing booted or written", inst);
	sw_state_save(ctx);
	return RC_OK;
}

int swdl_commit(struct omci_ctx *ctx, uint16_t inst)
{
	if (!ctx->cfg.download_policy)
		return RC_NOT_SUPP;
	if (inst >= SW_IMAGES || !ctx->img[inst].valid)
		return RC_PARAM_ERR;
	ctx->img[inst].committed = 1;
	ctx->img[inst ^ 1].committed = 0;
	sw_images_apply(ctx);
	logmsg(5, "commit image %u: reported as committed, nothing written", inst);
	sw_state_save(ctx);
	return RC_OK;
}
