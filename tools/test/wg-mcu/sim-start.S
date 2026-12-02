/* SPDX-License-Identifier: GPL-2.0-or-later
 * Standalone entry for the Andes GNU simulator's default 64 MiB of RAM.
 * syscall 1 is the simulator's libgloss exit, with status in r0.
 */
	.text
	.global _start
_start:
	li	$sp, 0x03fffff0
	la	$gp, _SDA_BASE_
	jal	main
	syscall	1
