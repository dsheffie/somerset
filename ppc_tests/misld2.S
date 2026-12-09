/* misld2.S: line-crossing loads that miss, behind other misses (the split
 * load's first half answered from the miss queue after a BLK_MISS block must
 * still replay as its second half).  Walks a 64KB buffer at a 1KB stride so
 * every line is cold.  Bare metal, ends with sc; the checker compares every
 * register at each retire and the memory at the halt. */
	.text
	.globl _start
_start:
	lis 13, buf@ha
	addi 13, 13, buf@l
	li 3, 0
	li 20, 0
1:	add 4, 13, 3
	lbz 5, 0(4)		/* a miss */
	lwz 6, 79(4)		/* crosses lines 64 / 80, both cold */
	lhz 7, 143(4)		/* crosses 128 / 144 */
	lwz 8, 205(4)		/* crosses 192 / 208 */
	add 20, 20, 5
	add 20, 20, 6
	add 20, 20, 7
	add 20, 20, 8
	addi 3, 3, 1024
	cmplwi 3, 0xfc00
	ble 1b
	sc

	.data
	.balign 16
buf:
	.rept 16384
	.long 0x01020304 + . - buf
	.endr
