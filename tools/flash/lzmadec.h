/*
 * Minimal decoder for ".lzma" (LZMA alone) streams, for slotcompose.
 *
 * Written for this project after the public-domain LzmaSpec reference
 * decoder (Igor Pavlov, LZMA SDK). It is small and slow on purpose: it only
 * has to prove that the stock bootram trailer and the OpenWrt kernel unpack
 * cleanly, as tools/add-bootram.py does with Python's lzma module.
 */
#ifndef FLASH_LZMADEC_H
#define FLASH_LZMADEC_H

#include <stdint.h>
#include <stddef.h>

struct lzma_hdr {
	unsigned props, lc, lp, pb;
	uint32_t dict;		/* as stored in the header */
	uint64_t usize;		/* UINT64_MAX: unknown, end marker required */
};

/* Parse the 13-byte header. 0 ok, -1 invalid (props >= 225 or lc+lp > 4). */
int lzma_parse_hdr(const uint8_t *in, size_t n, struct lzma_hdr *h);

typedef void (*lzma_sink)(void *ctx, const uint8_t *buf, size_t n);

/*
 * Decode a whole .lzma stream held in memory. With a known size it stops
 * after that many bytes (an end marker straight after is accepted, like
 * liblzma); with an unknown size the end marker is required. Corrupt or
 * truncated input is an error, so is output beyond max_out. Output is passed
 * to sink (may be NULL) in chunks. Returns 0 and sets *out_len, or -1 and
 * sets *err.
 */
int lzma_decode(const uint8_t *in, size_t n, uint64_t max_out, lzma_sink sink,
		void *ctx, uint64_t *out_len, const char **err);

#endif
