/* SPDX-License-Identifier: GPL-2.0 */
/* The maddu csum_partial() without the 256-byte-ahead prefetch. */
#undef CONFIG_CPU_HAS_PREFETCH
#define csum_partial_maddu csum_partial_maddu_nopref
#include "csum_maddu.S"
