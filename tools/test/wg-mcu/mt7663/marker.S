/* SPDX-License-Identifier: GPL-2.0-only */
#include "marker.h"

	.text
	.global _start
_start:
	/* This mailbox stays inside the downloaded chip SRAM region. */
	li	$r0, (MARKER_ENTRY + MARKER_OFFSET)
	li	$r1, MARKER_RUNNING
	swi	$r1, [$r0]
	cctl	$r0, L1D_VA_WB
	dsb

	/* Enable counter 0 with event 0 (cycles) in both modes. */
	movi	$r1, 1
	mtsr	$r1, $pfm_ctl
	isb
	mfsr	$r1, $pfmc0
	movi	$r4, 4096
1:
	mfsr	$r2, $pfmc0
	sub	$r3, $r2, $r1
	slt	$r3, $r3, $r4
	bnez	$r3, 1b
	swi	$r2, [$r0 + 4]
	cctl	$r0, L1D_VA_WB
	dsb
	ori	$r1, $r2, 0
	j	1b

	.org MARKER_OFFSET
	.word MARKER_INITIAL
	.word 0
	.org 0x100
