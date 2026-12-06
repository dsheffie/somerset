/* freestanding Linux ppc32 user-mode runtime: runs under qemu-ppc and
 * ppc_iss --user.  _start sets its own r1 so register state is deterministic.
 * -DBARE: for ooo_core (no syscalls): puthex appends to out_buf, which the
 * halt-time memory compare checks. */
#ifdef BARE
static volatile unsigned out_buf[4096];
static unsigned out_n;
static void puts_(const char *s) { (void)s; }
static void puthex(unsigned v) { out_buf[out_n++ & 4095] = v; }
int main(void);
static char stack[65536] __attribute__((aligned(16)));
/* bare metal: main's return value in r3, then sc halts the core (error mode) */
__attribute__((naked, section(".text.start"))) void _start(void) {
  asm volatile("lis 1, (%0+65536-64)@ha\n\t"
	       "addi 1, 1, (%0+65536-64)@l\n\t"
	       "bl main\n\t"
	       "sc\n\t" :: "i"(stack));
}
#else
static inline long sys3(long n, long a, long b, long c) {
  register long r0 asm("r0") = n;
  register long r3 asm("r3") = a;
  register long r4 asm("r4") = b;
  register long r5 asm("r5") = c;
  asm volatile("sc" : "+r"(r3), "+r"(r0), "+r"(r4), "+r"(r5) : :
	       "memory", "cr0", "r6", "r7", "r8", "r9", "r10", "r11", "r12", "ctr");
  return r3;
}
static void sys_exit(int c) { sys3(1, c, 0, 0); for(;;) { } }
static unsigned slen(const char *s) { unsigned n = 0; while(s[n]) { n++; } return n; }
static void puts_(const char *s) { sys3(4, 1, (long)s, slen(s)); }
static void puthex(unsigned v) {
  char b[11]; b[0] = '0'; b[1] = 'x';
  for(int i = 0; i < 8; i++) { b[2+i] = "0123456789abcdef"[(v >> (28-4*i)) & 15]; }
  b[10] = '\n';
  sys3(4, 1, (long)b, 11);
}
int main(void);
static char stack[65536] __attribute__((aligned(16)));
__attribute__((naked, section(".text.start"))) void _start(void) {
  asm volatile("lis 1, (%0+65536-64)@ha\n\t"
	       "addi 1, 1, (%0+65536-64)@l\n\t"
	       "bl main\n\t"
	       "li 0, 1\n\t"
	       "sc\n\t" :: "i"(stack));
}
#endif
