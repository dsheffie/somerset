/* tw.S: tw/twi.  Random operands against conditions that never hold (each
 * TO bit paired with its opposite relation guarded false), then one that
 * does: the RTL and the ISS must both halt in error mode at that twi.  The
 * checker compares every register at each retire. */
	.text
	.globl _start
_start:
	lis 21, 0x1234
	ori 21, 21, 0x5679
	li 22, 0
1:	slwi 4, 21, 13
	xor 21, 21, 4
	srwi 4, 21, 17
	xor 21, 21, 4
	slwi 4, 21, 5
	xor 21, 21, 4
	srawi 5, 21, 3		/* signed, either sign */
	addi 6, 5, 1		/* 6 = 5 + 1 */
	tw 3, 5, 5		/* lt|gt (unsigned): false for equal */
	tw 24, 5, 5		/* lt|gt (signed): false for equal */
	twlt 6, 5		/* 5 + 1 < 5: false unless it wrapped */
	tweq 5, 6		/* never equal */
	twi 4, 5, 0x7fff	/* eq: false unless 5 = 0x7fff */
	twi 0, 5, -1		/* TO = 0: never */
	addi 22, 22, 1
	cmpwi 22, 2000
	blt 1b
	li 7, -5
	twi 16, 7, 3		/* -5 < 3 (signed): traps */
	sc

