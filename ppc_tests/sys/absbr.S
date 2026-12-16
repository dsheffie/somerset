/* absbr.S: absolute branches (AA = 1): ba, bla, bca.  The front end does not
 * steer them (predecode 0), so fetch runs on past one and exec must restart
 * at the absolute target; nothing on the fall-through path may retire (AIX's
 * bootexpand: a ba into its relocated copy fell through into an stmw).  The
 * text is linked at 0, so a label is its absolute address.  r3 = buf. */
#include "sys.inc"

	LI32 3, buf
	li 10, 0
	li 11, 0
	li 13, 0
	li 9, 40
	mtctr 9
	/* 1-2: ba skips its fall-through (an li and a store); a loop, so cold
	 * and warm fetch both */
loop:	ba 1f
	li 10, 1
	stw 9, 0(3)
1:	bdnz loop
	CHECK 10, 0, 1
	lwz 20, 0(3)
	CHECK 20, 0, 2

	/* 3: bla: LR = bla + 4 (a fall-through retired first would see r11 = 0) */
t_bla:	bla absfn
	CHECK 11, t_bla + 4, 3

	/* 6: bca always (BO = 20) */
	.long 0x42800002 + 2f	/* bca 20, 0, 2f (lld has no R_PPC_ADDR14) */
	li 13, 1
	stw 9, 8(3)
2:	CHECK 13, 0, 6

	/* 7-8: bca on cr0[EQ], taken then not taken */
	cmpw 3, 3
	.long 0x41820002 + 3f	/* bca 12, 2, 3f */
	li 13, 2
3:	CHECK 13, 0, 7
	cmpwi 3, 0
	.long 0x41820002 + 4f	/* bca 12, 2, 4f */
	li 13, 3
4:	CHECK 13, 3, 8
	lwz 20, 8(3)
	CHECK 20, 0, 9
	PASS

absfn:	mflr 11
	blr

	.data
	.balign 64
buf:	.space 64
