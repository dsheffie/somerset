/* le.S: MSR[LE], the 604's "PowerPC little-endian" (PEM 3.1.4).  An access of
 * n bytes goes to EA ^ (8 - n) (a doubleword as is), with no byte swap; the
 * instruction at pc is the word at pc ^ 4, so each LE block below is laid out
 * with the words of every doubleword swapped (LE2 a, b: a runs first).  A
 * relative branch counts from the logical pc, so the one branch is a .long.
 * A misaligned access, or any access of lmw/stmw or a string op, takes the
 * alignment exception with DAR = the EA as computed.  rfi enters LE (SRR1
 * LE); every block leaves by an exception, which sets LE = ILE = 0.
 * r3 = buf. */
#include "sys.inc"

.macro LE2 a, b
	\b
	\a
.endm

/* ENTER_LE label: rfi to the LE block at label (supervisor, real mode) */
.macro ENTER_LE label
	LI32 24, \label
	mtspr SRR0, 24
	LI32 24, MSR_ME | 1
	mtspr SRR1, 24
	rfi
.endm

/* ALN n, label, dar: the LE block at label takes the alignment exception
 * with DAR = dar */
.macro ALN n, label, dar
	EXPECT .Lal\n
	ENTER_LE \label
.Lal\n:
	CHECK 30, 0x600, \n
	LI32 24, \dar
	cmpw 27, 24
	beq .Lal_ok\n
	FAIL \n
.Lal_ok\n:
.endm

	MTMSR MSR_ME
	LI32 3, buf
	/* BE data: bytes 08 .. 0f at 8; 0x11111111, 0x22222222 at 16; 0x100 at
	 * 36 (the word LE EA 32 reaches) */
	LI32 5, 0x08090a0b
	stw 5, 8(3)
	LI32 5, 0x0c0d0e0f
	stw 5, 12(3)
	LI32 5, 0x11111111
	stw 5, 16(3)
	LI32 5, 0x22222222
	stw 5, 20(3)
	li 5, 0x100
	stw 5, 36(3)
	mr 22, 3

	EXPECT .Lle1_done
	ENTER_LE le1
.Lle1_done:
	CHECK 30, 0xc00, 1
	CHECK 10, 0x44, 2		/* lbz 0: the word's low byte */
	CHECK 11, 0x11, 3		/* lbz 3 */
	CHECK 12, 0x3344, 4		/* lhz 0 */
	CHECK 13, 0x1122, 5		/* lhz 2 */
	CHECK 14, 0xcdabcafe, 6		/* lwz 4: sth 4 + stb 6 + stb 7 */
	CHECK 15, 0x0c0d0e0f, 7		/* lwz 8 of the BE data */
	CHECK 16, 0x0f, 8		/* lbz 8 */
	CHECK 17, 0x0c0d, 9		/* lhz 10 */
	CHECK 18, 0x0f0e0d0c, 10	/* lwbrx 8 */
	CHECK 21, 0x22222222, 11	/* lwzu 16 */
	subf 24, 3, 22
	CHECK 24, 16, 12		/* lwzu's rA = the EA as computed */
	rlwinm 24, 20, 0, 2, 2
	CHECK 24, 0x20000000, 13	/* stwcx. CR0 EQ */
	CHECK 23, 2, 14			/* the branch skipped li 23, 1 */
	/* back in BE: the images the LE stores left */
	lwz 24, 0(3)
	CHECK 24, 0xcdabcafe, 15
	lwz 24, 4(3)
	CHECK 24, 0x11223344, 16
	lwz 24, 28(3)
	CHECK 24, 0x44332211, 17	/* stwbrx 24 */
	lwz 24, 36(3)
	CHECK 24, 0x101, 18		/* lwarx / stwcx. 32 */

	ALN 20, le_lwz1, buf + 1
	ALN 21, le_lhz1, buf + 1
	ALN 22, le_stw2, buf + 2
	ALN 23, le_lmw, buf
	ALN 24, le_stswi, buf
	ALN 25, le_lhz8, buf + 0x1009
	PASS

	.balign 8
le1:
	LE2 "lis 5, 0x1122",	"ori 5, 5, 0x3344"
	LE2 "stw 5, 0(3)",	"li 6, 0"
	LE2 "ori 6, 6, 0xcafe",	"sth 6, 4(3)"
	LE2 "li 7, 0xab",	"stb 7, 6(3)"
	LE2 "li 7, 0xcd",	"stb 7, 7(3)"
	LE2 "lbz 10, 0(3)",	"lbz 11, 3(3)"
	LE2 "lhz 12, 0(3)",	"lhz 13, 2(3)"
	LE2 "lwz 14, 4(3)",	"lwz 15, 8(3)"
	LE2 "lbz 16, 8(3)",	"lhz 17, 10(3)"
	LE2 "li 9, 8",		"lwbrx 18, 3, 9"
	LE2 "li 9, 24",		"stwbrx 5, 3, 9"
	LE2 "li 9, 32",		"lwarx 19, 3, 9"
	LE2 "addi 19, 19, 1",	"stwcx. 19, 3, 9"
	LE2 "mfcr 20",		"lwzu 21, 16(22)"
	LE2 ".long 0x48000008",	"li 23, 1"	/* b .+8 */
	LE2 "li 23, 2",		"sc"

le_lwz1:
	LE2 "lwz 8, 1(3)",	"nop"
le_lhz1:
	LE2 "lhz 8, 1(3)",	"nop"
le_stw2:
	LE2 "stw 5, 2(3)",	"nop"
le_lmw:
	LE2 "lmw 29, 0(3)",	"nop"
le_stswi:
	LE2 "stswi 5, 3, 4",	"nop"
le_lhz8:
	/* aligned, so it runs (lhz 8 -> 0x0c0d's lane); the misaligned one after
	 * it faults */
	LE2 "lhz 8, 8(3)",	"lwz 8, 0x1009(3)"

	.data
	.balign 64
buf:	.space 0x2000
