/* bdzlr.S: decrementing bclr (BO[2] = 0): bdzlr, bdnzlr and the CR-tested
 * forms.  CTR is decremented whether or not the branch is taken, and a taken
 * one goes to LR.  AIX's strncpy exits its unrolled copy loop with bdzlr; the
 * RTL decoded it as illegal.  Each case calls a stub with bl so LR = the
 * return point; r10 counts the stubs that fell through (not taken). */
#include "sys.inc"

	li 10, 0

	/* 1-2: bdzlr, CTR 3 -> 2: not taken (falls through), CTR = 2 */
	li 9, 3
	mtctr 9
	bl f_bdzlr
	CHECK 10, 1, 1
	mfctr 11
	CHECK 11, 2, 2

	/* 3-4: bdzlr, CTR 1 -> 0: taken, CTR = 0 */
	li 9, 1
	mtctr 9
	bl f_bdzlr
	CHECK 10, 1, 3
	mfctr 11
	CHECK 11, 0, 4

	/* 5-6: bdnzlr, CTR 2 -> 1: taken */
	li 9, 2
	mtctr 9
	bl f_bdnzlr
	CHECK 10, 1, 5
	mfctr 11
	CHECK 11, 1, 6

	/* 7: bdnzlr, CTR 1 -> 0: not taken */
	bl f_bdnzlr
	CHECK 10, 2, 7

	/* 8: bdnzlr in a loop: five passes, the last falls out */
	li 9, 5
	mtctr 9
	li 12, 0
	bl f_loop
	CHECK 12, 5, 8

	/* 9-10: bdzlr- with cr0[EQ] set (bdzt eq): CTR 1 -> 0 and EQ: taken */
	li 9, 1
	mtctr 9
	cmpw 9, 9
	bl f_bdztlr
	CHECK 10, 2, 9
	/* 10: CTR 1 -> 0 but EQ clear: not taken */
	li 9, 1
	mtctr 9
	cmpwi 9, 0
	bl f_bdztlr
	CHECK 10, 3, 10

	/* 11-13: bdnzl taken (CTR 2 -> 1): calls f_ret, LR = the return point */
	li 9, 2
	mtctr 9
	li 14, 0
t_bdnzl:
	bdnzl f_mark
	CHECK 14, 1, 11		/* f_mark ran */
	mfctr 11
	CHECK 11, 1, 12
	CHECK 15, t_bdnzl + 4, 13	/* f_mark saw LR = the bdnzl + 4 */

	/* 14-16: bdnzl not taken (CTR 1 -> 0): no call, but LR still written */
	li 14, 0
	li 9, 0
	mtlr 9
t_bdnzl2:
	bdnzl f_mark
	CHECK 14, 0, 14
	mflr 11
	CHECK 11, t_bdnzl2 + 4, 15
	mfctr 11
	CHECK 11, 0, 16

	/* 17: bdzl taken (CTR 1 -> 0) */
	li 9, 1
	mtctr 9
	li 14, 0
	bdzl f_mark
	CHECK 14, 1, 17

	/* 18-20: bdnzlrl taken (CTR 2 -> 1): goes to the OLD LR, LR = return point */
	li 9, 2
	mtctr 9
	li 14, 0
	LI32 9, f_mark
	mtlr 9
t_bdnzlrl:
	bdnzlrl
	CHECK 14, 1, 18
	CHECK 15, t_bdnzlrl + 4, 19
	mfctr 11
	CHECK 11, 1, 20

	/* 21-22: bdzlrl not taken (CTR 3 -> 2): no call, LR written, CTR 2 */
	li 9, 3
	mtctr 9
	li 14, 0
	LI32 9, f_mark
	mtlr 9
t_bdzlrl:
	bdzlrl
	CHECK 14, 0, 21
	mflr 11
	CHECK 11, t_bdzlrl + 4, 22
	PASS

/* f_mark: r14 = 1, r15 = LR (the return point), return */
f_mark:
	li 14, 1
	mflr 15
	blr

f_bdzlr:
	bdzlr
	addi 10, 10, 1
	blr

f_bdnzlr:
	bdnzlr
	addi 10, 10, 1
	blr

/* r12 += 1 per pass: LR = the loop head, bdnzlr loops until CTR is 0 */
f_loop:
	mflr 13
	bl 1f
1:	addi 12, 12, 1
	bdnzlr
	mtlr 13
	blr

f_bdztlr:
	.long 0x4d420020	/* bdztlr eq (BO = 01010, BI = 2) */
	addi 10, 10, 1
	blr
