/*
 * Minimal ".lzma" (LZMA alone) decoder, see lzmadec.h.
 *
 * Follows the structure of the public-domain LzmaSpec.cpp reference decoder
 * from the LZMA SDK; the output goes through a circular window of
 * min(dictionary, unpacked size) bytes, so a 10 MiB kernel never has to sit
 * in RAM on the stock firmware.
 */
#include "lzmadec.h"

#include <stdlib.h>
#include <string.h>

#define PROB_BITS	11
#define PROB_INIT	(1u << (PROB_BITS - 1))
#define TOP		(1u << 24)
#define NUM_STATES	12
#define POS_BITS_MAX	4
#define LEN_TO_POS	4
#define ALIGN_BITS	4
#define END_POS_MODEL	14
#define FULL_DIST	128
#define MATCH_MIN	2
#define DICT_MAX	(64u << 20)	/* sanity bound for unknown-size streams */

typedef uint16_t prob;

struct rc {
	const uint8_t *in;
	size_t n, pos;
	uint32_t range, code;
	int bad;		/* read past the end of the input or corrupt */
};

static inline uint8_t rc_byte(struct rc *r)
{
	if (r->pos >= r->n) {
		r->bad = 1;
		return 0;
	}
	return r->in[r->pos++];
}

static inline void rc_norm(struct rc *r)
{
	if (r->range < TOP) {
		r->range <<= 8;
		r->code = (r->code << 8) | rc_byte(r);
	}
}

static inline unsigned rc_bit(struct rc *r, prob *p)
{
	uint32_t v = *p, bound = (r->range >> PROB_BITS) * v;
	unsigned bit;

	if (r->code < bound) {
		v += ((1u << PROB_BITS) - v) >> 5;
		r->range = bound;
		bit = 0;
	} else {
		v -= v >> 5;
		r->code -= bound;
		r->range -= bound;
		bit = 1;
	}
	*p = (prob)v;
	rc_norm(r);
	return bit;
}

static uint32_t rc_direct(struct rc *r, unsigned nbits)
{
	uint32_t res = 0;

	do {
		uint32_t t;

		r->range >>= 1;
		r->code -= r->range;
		t = 0 - (r->code >> 31);
		r->code += r->range & t;
		if (r->code == r->range)
			r->bad = 1;
		rc_norm(r);
		res = (res << 1) + (t + 1);
	} while (--nbits);
	return res;
}

static unsigned tree(struct rc *r, prob *p, unsigned nbits)
{
	unsigned m = 1;

	for (unsigned i = 0; i < nbits; i++)
		m = (m << 1) + rc_bit(r, &p[m]);
	return m - (1u << nbits);
}

static unsigned tree_rev(struct rc *r, prob *p, unsigned nbits)
{
	unsigned m = 1, sym = 0;

	for (unsigned i = 0; i < nbits; i++) {
		unsigned bit = rc_bit(r, &p[m]);
		m = (m << 1) + bit;
		sym |= bit << i;
	}
	return sym;
}

struct len_dec {
	prob choice, choice2;
	prob low[1 << POS_BITS_MAX][1 << 3];
	prob mid[1 << POS_BITS_MAX][1 << 3];
	prob high[1 << 8];
};

static unsigned len_decode(struct rc *r, struct len_dec *l, unsigned ps)
{
	if (!rc_bit(r, &l->choice))
		return tree(r, l->low[ps], 3);
	if (!rc_bit(r, &l->choice2))
		return 8 + tree(r, l->mid[ps], 3);
	return 16 + tree(r, l->high, 8);
}

struct win {
	uint8_t *buf;
	uint32_t size, pos, flushed;
	int full;
	uint64_t total;
	lzma_sink sink;
	void *ctx;
};

static inline void win_put(struct win *w, uint8_t b)
{
	w->total++;
	w->buf[w->pos++] = b;
	if (w->pos == w->size) {
		if (w->sink)
			w->sink(w->ctx, w->buf + w->flushed, w->pos - w->flushed);
		w->pos = w->flushed = 0;
		w->full = 1;
	}
}

static inline uint8_t win_get(const struct win *w, uint32_t dist)
{
	return w->buf[dist <= w->pos ? w->pos - dist : w->size - dist + w->pos];
}

static void win_flush(struct win *w)
{
	if (w->sink && w->pos > w->flushed)
		w->sink(w->ctx, w->buf + w->flushed, w->pos - w->flushed);
	w->flushed = w->pos;
}

int lzma_parse_hdr(const uint8_t *in, size_t n, struct lzma_hdr *h)
{
	unsigned d;

	if (n < 13)
		return -1;
	d = in[0];
	if (d >= 9 * 5 * 5)
		return -1;
	h->props = d;
	h->lc = d % 9;
	d /= 9;
	h->lp = d % 5;
	h->pb = d / 5;
	if (h->lc + h->lp > 4)		/* liblzma's LZMA_LCLP_MAX */
		return -1;
	h->dict = (uint32_t)in[1] | (uint32_t)in[2] << 8 |
		  (uint32_t)in[3] << 16 | (uint32_t)in[4] << 24;
	h->usize = 0;
	for (int i = 0; i < 8; i++)
		h->usize |= (uint64_t)in[5 + i] << (8 * i);
	return 0;
}

struct model {
	prob is_match[NUM_STATES << POS_BITS_MAX];
	prob is_rep[NUM_STATES], is_rep_g0[NUM_STATES];
	prob is_rep_g1[NUM_STATES], is_rep_g2[NUM_STATES];
	prob is_rep0_long[NUM_STATES << POS_BITS_MAX];
	prob pos_slot[LEN_TO_POS][1 << 6];
	prob pos_dec[1 + FULL_DIST - END_POS_MODEL];
	prob align[1 << ALIGN_BITS];
	struct len_dec len, rep_len;
};

static void probs_init(prob *p, size_t count)
{
	for (size_t i = 0; i < count; i++)
		p[i] = PROB_INIT;
}

int lzma_decode(const uint8_t *in, size_t n, uint64_t max_out, lzma_sink sink,
		void *ctx, uint64_t *out_len, const char **err)
{
	struct lzma_hdr h;
	struct rc r = { 0 };
	struct win w = { 0 };
	struct model *m = NULL;
	prob *lit = NULL;
	uint32_t dict, rep0 = 0, rep1 = 0, rep2 = 0, rep3 = 0;
	unsigned state = 0;
	int known, rc = -1;
	uint64_t left;

	*out_len = 0;
	if (lzma_parse_hdr(in, n, &h) < 0) {
		*err = "invalid LZMA header (props)";
		return -1;
	}
	known = h.usize != UINT64_MAX;
	if (known && h.usize > max_out) {
		*err = "LZMA unpacked size larger than allowed";
		return -1;
	}
	dict = h.dict < 4096 ? 4096 : h.dict;
	if (!known && dict > DICT_MAX) {
		*err = "LZMA dictionary too large";
		return -1;
	}
	w.size = dict;
	if (known && h.usize < w.size)
		w.size = h.usize ? (uint32_t)h.usize : 1;
	w.buf = malloc(w.size);
	m = malloc(sizeof(*m));
	lit = malloc(sizeof(prob) * (0x300u << (h.lc + h.lp)));
	if (!w.buf || !m || !lit) {
		*err = "out of memory";
		goto out;
	}
	w.sink = sink;
	w.ctx = ctx;
	probs_init((prob *)m, sizeof(*m) / sizeof(prob));
	probs_init(lit, 0x300u << (h.lc + h.lp));

	r.in = in + 13;
	r.n = n - 13;
	r.range = 0xffffffffu;
	if (rc_byte(&r) != 0) {
		*err = "corrupt LZMA data (first range coder byte)";
		goto out;
	}
	for (int i = 0; i < 4; i++)
		r.code = (r.code << 8) | rc_byte(&r);
	if (r.bad || r.code == r.range) {
		*err = "corrupt LZMA data (range coder init)";
		goto out;
	}

	left = h.usize;
	for (;;) {
		unsigned ps, len;

		if (r.bad) {
			*err = "truncated or corrupt LZMA data";
			goto out;
		}
		if (!known && w.total > max_out) {
			*err = "LZMA output larger than allowed";
			goto out;
		}
		if (known && left == 0 && r.code == 0)
			break;			/* finished, no end marker */
		ps = w.total & ((1u << h.pb) - 1);
		if (!rc_bit(&r, &m->is_match[(state << POS_BITS_MAX) + ps])) {
			unsigned prev = (w.total == 0) ? 0 : win_get(&w, 1);
			unsigned sym = 1;
			prob *p;

			if (known && left == 0) {
				*err = "LZMA data continues past its size";
				goto out;
			}
			p = &lit[0x300u * ((((uint32_t)w.total & ((1u << h.lp) - 1)) << h.lc) +
					   (prev >> (8 - h.lc)))];
			if (state >= 7) {
				unsigned mb = win_get(&w, rep0 + 1);
				do {
					unsigned mbit = (mb >> 7) & 1, bit;
					mb <<= 1;
					bit = rc_bit(&r, &p[((1 + mbit) << 8) + sym]);
					sym = (sym << 1) | bit;
					if (mbit != bit)
						break;
				} while (sym < 0x100);
			}
			while (sym < 0x100)
				sym = (sym << 1) | rc_bit(&r, &p[sym]);
			win_put(&w, (uint8_t)(sym - 0x100));
			state = state < 4 ? 0 : state < 10 ? state - 3 : state - 6;
			left--;
			continue;
		}
		if (rc_bit(&r, &m->is_rep[state])) {
			if (known && left == 0) {
				*err = "LZMA data continues past its size";
				goto out;
			}
			if (w.total == 0) {
				*err = "corrupt LZMA data (rep match at start)";
				goto out;
			}
			if (!rc_bit(&r, &m->is_rep_g0[state])) {
				if (!rc_bit(&r, &m->is_rep0_long[(state << POS_BITS_MAX) + ps])) {
					state = state < 7 ? 9 : 11;
					win_put(&w, win_get(&w, rep0 + 1));
					left--;
					continue;
				}
			} else {
				uint32_t dist;

				if (!rc_bit(&r, &m->is_rep_g1[state])) {
					dist = rep1;
				} else {
					if (!rc_bit(&r, &m->is_rep_g2[state])) {
						dist = rep2;
					} else {
						dist = rep3;
						rep3 = rep2;
					}
					rep2 = rep1;
				}
				rep1 = rep0;
				rep0 = dist;
			}
			len = len_decode(&r, &m->rep_len, ps);
			state = state < 7 ? 8 : 11;
		} else {
			unsigned ls, slot;

			rep3 = rep2;
			rep2 = rep1;
			rep1 = rep0;
			len = len_decode(&r, &m->len, ps);
			state = state < 7 ? 7 : 10;
			ls = len < LEN_TO_POS - 1 ? len : LEN_TO_POS - 1;
			slot = tree(&r, m->pos_slot[ls], 6);
			if (slot < 4) {
				rep0 = slot;
			} else {
				unsigned nd = (slot >> 1) - 1;
				uint32_t dist = (2 | (slot & 1)) << nd;

				if (slot < END_POS_MODEL) {
					dist += tree_rev(&r, m->pos_dec + dist - slot, nd);
				} else {
					dist += rc_direct(&r, nd - ALIGN_BITS) << ALIGN_BITS;
					dist += tree_rev(&r, m->align, ALIGN_BITS);
				}
				rep0 = dist;
			}
			if (rep0 == 0xffffffffu) {
				if (r.bad || r.code != 0) {
					*err = "corrupt LZMA end marker";
					goto out;
				}
				if (known && left != 0) {
					*err = "LZMA end marker before the stated size";
					goto out;
				}
				break;		/* finished with end marker */
			}
			if (known && left == 0) {
				*err = "LZMA data continues past its size";
				goto out;
			}
			if (rep0 >= dict || !(rep0 < w.pos || w.full)) {
				*err = "corrupt LZMA data (match distance)";
				goto out;
			}
		}
		len += MATCH_MIN;
		if (known && left < len) {
			*err = "LZMA match runs past the stated size";
			goto out;
		}
		for (unsigned i = 0; i < len; i++)
			win_put(&w, win_get(&w, rep0 + 1));
		left -= len;
	}
	if (r.bad) {
		*err = "truncated LZMA data";
		goto out;
	}
	win_flush(&w);
	*out_len = w.total;
	rc = 0;
out:
	free(w.buf);
	free(m);
	free(lit);
	return rc;
}
