/* tbclk.S: a bare-metal "ROM" (4MB, reset at 0xfff00100) for the Mac board
 * (ppc_iss --mac / kansas_arm --mac) that checks the timebase against the
 * board's clock: AIX hangs on the FPGA in a TBL busy-wait.  Prints over ESCC
 * channel A (0xf3013030), then spins.
 *   [1] TBL advances: two reads 1000 loop iterations apart
 *   [2] TB ticks across a VIA T2 countdown of 0xffff (783.36 kHz): expect
 *       12.5 MHz / 783.36 kHz * 65535 = ~0x000ff4c4, three times
 *   [3] mttbu 0x12345678 / mttbl 0xfffff000, read back at once, then after
 *       > 4096 ticks: TBU must have carried to 0x12345679
 *   [4] DEC from 0x7fffffff and TB across the same wait: the two deltas match
 */
	.text
	.globl _start
_start:
	/* Grand Central's BAR 0 = 0xf3000000, through Bandit (0xf2000000):
	 * CONFIG_ADDR = IDSEL 16 | reg 0x10, little-endian */
	lis 4, 0xf280
	lis 5, 1
	ori 5, 5, 0x10
	stwbrx 5, 0, 4
	sync
	lis 4, 0xf2c0
	lis 5, 0xf300
	stwbrx 5, 0, 4
	sync
	lis 28, 0xf301
	ori 28, 28, 0x3030	/* ESCC A data */
	lis 29, 0xf301
	ori 29, 29, 0x6000	/* VIA (Cuda) base; reg n at +n*0x200 */

	bl 9f
	.asciz "\r\ntbclk\r\n[1] tbl "
	.balign 4
9:	mflr 3
	bl puts
	mftb 20
	li 4, 1000
	mtctr 4
1:	bdnz 1b
	mftb 21
	mr 3, 20
	bl puthex
	mr 3, 21
	bl puthex
	subf 3, 20, 21
	bl puthex

	/* [2] VIA T2: disable VIA interrupts, then three countdowns */
	li 4, 0x7f
	stb 4, 0x1c00(29)	/* IER: clear all */
	eieio
	li 22, 3
2:	bl 9f
	.asciz "\r\n[2] t2 0xffff: tb ticks "
	.balign 4
9:	mflr 3
	bl puts
	li 4, 0xff
	stb 4, 0x1000(29)	/* T2CL latch */
	eieio
	mftb 20
	stb 4, 0x1200(29)	/* T2CH: start */
	eieio
3:	lbz 5, 0x1200(29)	/* T2CH read: runs a due timeout */
	eieio
	lbz 5, 0x1a00(29)	/* IFR */
	andi. 5, 5, 0x20
	beq 3b
	mftb 21
	subf 3, 20, 21
	bl puthex
	addic. 22, 22, -1
	bne 2b

	/* [3] TB write and carry */
	bl 9f
	.asciz "\r\n[3] tbu:tbl "
	.balign 4
9:	mflr 3
	bl puts
	li 4, 0
	mtspr 284, 4		/* TBL = 0: no carry while TBU is written */
	lis 4, 0x1234
	ori 4, 4, 0x5678
	mtspr 285, 4		/* TBU */
	lis 4, 0xffff
	ori 4, 4, 0xf000
	mtspr 284, 4		/* TBL */
	mftbu 3
	mftb 20
	bl puthex
	mr 3, 20
	bl puthex
	lis 4, 0x1
	mtctr 4
1:	bdnz 1b
	mftbu 3
	mftb 20
	bl puthex
	mr 3, 20
	bl puthex

	/* [4] DEC vs TB */
	bl 9f
	.asciz "\r\n[4] dec delta, tb delta "
	.balign 4
9:	mflr 3
	bl puts
	lis 4, 0x7fff
	ori 4, 4, 0xffff
	mtdec 4
	mftb 20
	mfdec 23
	lis 4, 0x1
	mtctr 4
1:	bdnz 1b
	mfdec 24
	mftb 21
	subf 3, 24, 23
	bl puthex
	subf 3, 20, 21
	bl puthex

	bl 9f
	.asciz "\r\ntbclk done\r\n"
	.balign 4
9:	mflr 3
	bl puts
halt:	b halt

/* puts(r3): the NUL-terminated string; uses r5, r6 */
puts:
1:	lbz 5, 0(3)
	cmpwi 5, 0
	beqlr
	stb 5, 0(28)
	eieio
	addi 3, 3, 1
	b 1b

/* puthex(r3): " xxxxxxxx"; uses r5, r6, ctr */
puthex:
	li 5, 0x20
	stb 5, 0(28)
	eieio
	li 6, 8
	mtctr 6
1:	rlwinm 3, 3, 4, 0, 31
	andi. 5, 3, 0xf
	cmpwi 5, 10
	blt 2f
	addi 5, 5, 0x57		/* 'a' - 10 */
	b 3f
2:	addi 5, 5, 0x30
3:	stb 5, 0(28)
	eieio
	bdnz 1b
	blr
