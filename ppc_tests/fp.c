/* fp.c: FP semantics sweep, ISS vs qemu-ppc.  Special operands (signed zeros,
 * denormals, min/max normals, single-range edges, infinities, QNaN/SNaN with
 * payloads, ties, int32 edges) through every FP instruction, from several
 * starting FPSCRs (each RN, VE, ZE, sticky bits already set).  Each case prints
 * frD (preset to a sentinel, so "unchanged" shows), the FPSCR and the CR. */
#include "crt.h"

typedef unsigned long long u64;
typedef unsigned u32;
typedef union { u64 u; double d; } dbl_t;

static char line[64];
static void hex8(char *p, u32 v) {
  for(int i = 0; i < 8; i++) {
    p[i] = "0123456789abcdef"[(v >> (28 - 4 * i)) & 15];
  }
}
/* one line per case: frD (hi lo), FPSCR, CR */
static void put4(u32 a, u32 b, u32 c, u32 d) {
  hex8(line, a); line[8] = ' ';
  hex8(line + 9, b); line[17] = ' ';
  hex8(line + 18, c); line[26] = ' ';
  hex8(line + 27, d); line[35] = '\n'; line[36] = 0;
  puts_(line);
}

static const u64 vals[] = {
  0x0000000000000000ull, 0x8000000000000000ull,   /* +0 -0 */
  0x3ff0000000000000ull, 0xbff0000000000000ull,   /* 1 -1 */
  0x3ff8000000000000ull, 0xc008000000000000ull,   /* 1.5 -3 */
  0x3fd5555555555555ull,                          /* 1/3 */
  0x0000000000000001ull, 0x800fffffffffffffull,   /* min denorm, -max denorm */
  0x0010000000000000ull,                          /* min normal */
  0x7fefffffffffffffull, 0xffefffffffffffffull,   /* +-max */
  0x7ff0000000000000ull, 0xfff0000000000000ull,   /* +-inf */
  0x7ff8000000000123ull, 0xfff8000000000456ull,   /* QNaNs */
  0x7ff0000000000789ull, 0xfff4000000000abcull,   /* SNaNs */
  0x47efffffe0000000ull, 0x47effffff0000000ull,   /* FLT_MAX, half an ulp above */
  0x3810000000000000ull, 0x36a0000000000000ull,   /* FLT_MIN, single min denorm */
  0x3ff0000010000000ull,                          /* 1 + 2^-24: a single tie */
  0x41e0000000000000ull, 0xc1e0000000100000ull,   /* 2^31, -2^31 - 0.5 */
  0x41dfffffffe00000ull,                          /* 2^31 - 0.5 */
};
#define NV (int)(sizeof(vals) / sizeof(vals[0]))
/* the multiply-add subset */
static const int fsub[] = { 0, 1, 2, 5, 6, 7, 9, 10, 12, 13, 14, 16, 19 };
#define NF (int)(sizeof(fsub) / sizeof(fsub[0]))

/* starting FPSCRs: RN 0..3, VE, ZE, VE|ZE|RN 2, sticky bits already set */
static const u32 inits[] = {
  0x00000000u, 0x00000001u, 0x00000002u, 0x00000003u,
  0x00000080u, 0x00000010u, 0x00000092u, 0x93000001u,
};
#define NI (int)(sizeof(inits) / sizeof(inits[0]))

#define SENT 0x5555555555555555ull

/* frD = op(frA, frC, frB) with Rc = 1, from FPSCR fs and CR = 0 */
#define DEF3(fn, mn)							\
  static void fn(u32 fs, u64 a, u64 b, u64 c) {				\
    dbl_t A = { a }, B = { b }, C = { c }, F = { fs }, D = { SENT }, O;	\
    u32 cr;								\
    asm volatile("mtcrf 0xff, %7\n\t"					\
		 "mtfsf 0xff, %3\n\t"					\
		 mn ". %0, %4, %5, %6\n\t"				\
		 "mffs %1\n\t"						\
		 "mfcr %2"						\
		 : "+f"(D.d), "=&f"(O.d), "=r"(cr)			\
		 : "f"(F.d), "f"(A.d), "f"(C.d), "f"(B.d), "r"(0)	\
		 : "cr0", "cr1", "cr2", "cr3", "cr4", "cr5", "cr6", "cr7"); \
    put4((u32)(D.u >> 32), (u32)D.u, (u32)O.u, cr);			\
  }
/* frD = op(frA, frB) */
#define DEF2(fn, mn)							\
  static void fn(u32 fs, u64 a, u64 b) {				\
    dbl_t A = { a }, B = { b }, F = { fs }, D = { SENT }, O;		\
    u32 cr;								\
    asm volatile("mtcrf 0xff, %6\n\t"					\
		 "mtfsf 0xff, %3\n\t"					\
		 mn ". %0, %4, %5\n\t"					\
		 "mffs %1\n\t"						\
		 "mfcr %2"						\
		 : "+f"(D.d), "=&f"(O.d), "=r"(cr)			\
		 : "f"(F.d), "f"(A.d), "f"(B.d), "r"(0)			\
		 : "cr0", "cr1", "cr2", "cr3", "cr4", "cr5", "cr6", "cr7"); \
    put4((u32)(D.u >> 32), (u32)D.u, (u32)O.u, cr);			\
  }
/* frD = op(frB) */
#define DEF1(fn, mn)							\
  static void fn(u32 fs, u64 b) {					\
    dbl_t B = { b }, F = { fs }, D = { SENT }, O;			\
    u32 cr;								\
    asm volatile("mtcrf 0xff, %5\n\t"					\
		 "mtfsf 0xff, %3\n\t"					\
		 mn ". %0, %4\n\t"					\
		 "mffs %1\n\t"						\
		 "mfcr %2"						\
		 : "+f"(D.d), "=&f"(O.d), "=r"(cr)			\
		 : "f"(F.d), "f"(B.d), "r"(0)				\
		 : "cr0", "cr1", "cr2", "cr3", "cr4", "cr5", "cr6", "cr7"); \
    put4((u32)(D.u >> 32), (u32)D.u, (u32)O.u, cr);			\
  }
/* fcmpu / fcmpo into cr2 */
#define DEFC(fn, mn)							\
  static void fn(u32 fs, u64 a, u64 b) {				\
    dbl_t A = { a }, B = { b }, F = { fs }, O;				\
    u32 cr;								\
    asm volatile("mtcrf 0xff, %5\n\t"					\
		 "mtfsf 0xff, %2\n\t"					\
		 mn " 2, %3, %4\n\t"					\
		 "mffs %0\n\t"						\
		 "mfcr %1"						\
		 : "=&f"(O.d), "=r"(cr)					\
		 : "f"(F.d), "f"(A.d), "f"(B.d), "r"(0)			\
		 : "cr0", "cr1", "cr2", "cr3", "cr4", "cr5", "cr6", "cr7"); \
    put4(0, 0, (u32)O.u, cr);						\
  }

DEF2(t_fadd, "fadd") DEF2(t_fsub, "fsub") DEF2(t_fdiv, "fdiv")
DEF2(t_fadds, "fadds") DEF2(t_fsubs, "fsubs") DEF2(t_fdivs, "fdivs")
DEF2(t_fmul, "fmul") DEF2(t_fmuls, "fmuls")
DEF3(t_fmadd, "fmadd") DEF3(t_fmsub, "fmsub") DEF3(t_fnmadd, "fnmadd") DEF3(t_fnmsub, "fnmsub")
DEF3(t_fmadds, "fmadds") DEF3(t_fmsubs, "fmsubs") DEF3(t_fnmadds, "fnmadds") DEF3(t_fnmsubs, "fnmsubs")
DEF3(t_fsel, "fsel")
DEF1(t_frsp, "frsp") DEF1(t_fctiw, "fctiw") DEF1(t_fctiwz, "fctiwz")
DEF1(t_fres, "fres") DEF1(t_frsqrte, "frsqrte")
DEF1(t_fmr, "fmr") DEF1(t_fneg, "fneg") DEF1(t_fabs, "fabs") DEF1(t_fnabs, "fnabs")
DEFC(t_fcmpu, "fcmpu") DEFC(t_fcmpo, "fcmpo")

/* fmul is frA * frC: give it (a, c) in the frA / frC slots */
static void t_fmul2(u32 fs, u64 a, u64 c) {
  dbl_t A = { a }, C = { c }, F = { fs }, D = { SENT }, O;
  u32 cr;
  asm volatile("mtcrf 0xff, %6\n\t"
	       "mtfsf 0xff, %3\n\t"
	       "fmul. %0, %4, %5\n\t"
	       "mffs %1\n\t"
	       "mfcr %2"
	       : "+f"(D.d), "=&f"(O.d), "=r"(cr)
	       : "f"(F.d), "f"(A.d), "f"(C.d), "r"(0)
	       : "cr0", "cr1", "cr2", "cr3", "cr4", "cr5", "cr6", "cr7");
  put4((u32)(D.u >> 32), (u32)D.u, (u32)O.u, cr);
}
static void t_fmuls2(u32 fs, u64 a, u64 c) {
  dbl_t A = { a }, C = { c }, F = { fs }, D = { SENT }, O;
  u32 cr;
  asm volatile("mtcrf 0xff, %6\n\t"
	       "mtfsf 0xff, %3\n\t"
	       "fmuls. %0, %4, %5\n\t"
	       "mffs %1\n\t"
	       "mfcr %2"
	       : "+f"(D.d), "=&f"(O.d), "=r"(cr)
	       : "f"(F.d), "f"(A.d), "f"(C.d), "r"(0)
	       : "cr0", "cr1", "cr2", "cr3", "cr4", "cr5", "cr6", "cr7");
  put4((u32)(D.u >> 32), (u32)D.u, (u32)O.u, cr);
}

typedef void (*f2_t)(u32, u64, u64);
typedef void (*f3_t)(u32, u64, u64, u64);
typedef void (*f1_t)(u32, u64);

static void sweep2(const char *nm, f2_t f) {
  puts_(nm);
  puts_("\n");
  for(int k = 0; k < NI; k++) {
    for(int i = 0; i < NV; i++) {
      for(int j = 0; j < NV; j++) {
	f(inits[k], vals[i], vals[j]);
      }
    }
  }
}
static void sweep3(const char *nm, f3_t f) {
  puts_(nm);
  puts_("\n");
  for(int k = 0; k < NI; k++) {
    for(int i = 0; i < NF; i++) {
      for(int j = 0; j < NF; j++) {
	for(int l = 0; l < NF; l++) {
	  f(inits[k], vals[fsub[i]], vals[fsub[j]], vals[fsub[l]]);
	}
      }
    }
  }
}
static void sweep1(const char *nm, f1_t f) {
  puts_(nm);
  puts_("\n");
  for(int k = 0; k < NI; k++) {
    for(int i = 0; i < NV; i++) {
      f(inits[k], vals[i]);
    }
  }
}

/* FPSCR moves: every mtfsb0/mtfsb1 bit and mtfsfi field/value, mcrfs of every
 * field, and mtfsf with partial masks */
/* LLVM has no mtfsb0. / mtfsb1.: the words, opcode 63 xo 70 / 38 with Rc */
#define MTFSB(op, n)							\
  asm volatile("mtcrf 0xff, %3\n\t" "mtfsf 0xff, %2\n\t"		\
	       ".long (63 << 26) | (" #n " << 21) | (" op " << 1) | 1\n\t" \
	       "mffs %0\n\t" "mfcr %1"					\
	       : "=&f"(O.d), "=r"(cr) : "f"(F.d), "r"(0)		\
	       : "cr0", "cr1", "cr2", "cr3", "cr4", "cr5", "cr6", "cr7"); \
  put4(0, n, (u32)O.u, cr);
#define MCRFS(n)							\
  asm volatile("mtcrf 0xff, %3\n\t" "mtfsf 0xff, %2\n\t" "mcrfs 3, " #n "\n\t" \
	       "mffs %0\n\t" "mfcr %1"					\
	       : "=&f"(O.d), "=r"(cr) : "f"(F.d), "r"(0)		\
	       : "cr0", "cr1", "cr2", "cr3", "cr4", "cr5", "cr6", "cr7"); \
  put4(1, n, (u32)O.u, cr);
#define MTFSFI(n, v)							\
  asm volatile("mtcrf 0xff, %3\n\t" "mtfsf 0xff, %2\n\t" "mtfsfi. " #n ", " #v "\n\t" \
	       "mffs %0\n\t" "mfcr %1"					\
	       : "=&f"(O.d), "=r"(cr) : "f"(F.d), "r"(0)		\
	       : "cr0", "cr1", "cr2", "cr3", "cr4", "cr5", "cr6", "cr7"); \
  put4(2, (n << 4) | v, (u32)O.u, cr);
#define MTFSF(m)							\
  asm volatile("mtcrf 0xff, %4\n\t" "mtfsf 0xff, %2\n\t" "mtfsf. " #m ", %3\n\t" \
	       "mffs %0\n\t" "mfcr %1"					\
	       : "=&f"(O.d), "=r"(cr) : "f"(F.d), "f"(G.d), "r"(0)	\
	       : "cr0", "cr1", "cr2", "cr3", "cr4", "cr5", "cr6", "cr7"); \
  put4(3, m, (u32)O.u, cr);

static void fpscr_moves(u32 fs, u32 g) {
  dbl_t F = { fs }, G = { g }, O;
  u32 cr;
  MTFSB("38", 0) MTFSB("38", 1) MTFSB("38", 2) MTFSB("38", 3)
  MTFSB("38", 4) MTFSB("38", 5) MTFSB("38", 6) MTFSB("38", 7)
  MTFSB("38", 8) MTFSB("38", 9) MTFSB("38", 10) MTFSB("38", 11)
  MTFSB("38", 12) MTFSB("38", 13) MTFSB("38", 14) MTFSB("38", 15)
  MTFSB("38", 16) MTFSB("38", 19) MTFSB("38", 21) MTFSB("38", 22)
  MTFSB("38", 23) MTFSB("38", 24) MTFSB("38", 27) MTFSB("38", 29)
  MTFSB("38", 30) MTFSB("38", 31)
  MTFSB("70", 0) MTFSB("70", 1) MTFSB("70", 2) MTFSB("70", 3)
  MTFSB("70", 7) MTFSB("70", 13) MTFSB("70", 14) MTFSB("70", 16)
  MTFSB("70", 24) MTFSB("70", 31)
  MCRFS(0) MCRFS(1) MCRFS(2) MCRFS(3) MCRFS(4) MCRFS(5) MCRFS(6) MCRFS(7)
  MTFSFI(0, 15) MTFSFI(0, 0) MTFSFI(0, 6) MTFSFI(1, 9) MTFSFI(2, 15)
  MTFSFI(3, 5) MTFSFI(5, 7) MTFSFI(6, 8) MTFSFI(7, 3)
  MTFSF(0x80) MTFSF(0x40) MTFSF(0x01) MTFSF(0xc3) MTFSF(0xff) MTFSF(0x00)
}

/* qemu-user runs with MSR[FE0,FE1] set, so an enabled exception (VE/ZE) traps
 * there: step over the trapping op.  Its frD and FPSCR are then what the
 * architecture leaves (frD unchanged, exception bits set).  The ISS takes no FP
 * traps in user mode (and its rt_sigaction installs nothing). */
#ifndef BARE
struct ksigaction {
  void (*handler)(int, void *, void *);
  unsigned long flags;
  void (*restorer)(void);
  unsigned mask[2];
};
static long sys4(long n, long a, long b, long c, long d) {
  register long r0 asm("r0") = n;
  register long r3 asm("r3") = a;
  register long r4 asm("r4") = b;
  register long r5 asm("r5") = c;
  register long r6 asm("r6") = d;
  asm volatile("sc" : "+r"(r3), "+r"(r0), "+r"(r4), "+r"(r5), "+r"(r6) : :
	       "memory", "cr0", "r7", "r8", "r9", "r10", "r11", "r12", "ctr");
  return r3;
}
static void on_sigfpe(int sig, void *info, void *uc) {
  (void)sig;
  (void)info;
  /* ppc32 ucontext: uc_regs (mcontext *) at offset 48; gregs[32] is the NIP */
  unsigned *mc = *(unsigned **)((char *)uc + 48);
  mc[32] += 4;
}
#endif

int main(void) {
#ifndef BARE
  struct ksigaction sa = { on_sigfpe, 4 /* SA_SIGINFO */, 0, { 0, 0 } };
  sys4(173, 8 /* SIGFPE */, (long)&sa, 0, 8 /* sigset size */);
#endif
  sweep2("fadd", t_fadd);
  sweep2("fsub", t_fsub);
  sweep2("fmul", t_fmul2);
  sweep2("fdiv", t_fdiv);
  sweep2("fadds", t_fadds);
  sweep2("fsubs", t_fsubs);
  sweep2("fmuls", t_fmuls2);
  sweep2("fdivs", t_fdivs);
  sweep3("fmadd", t_fmadd);
  sweep3("fmsub", t_fmsub);
  sweep3("fnmadd", t_fnmadd);
  sweep3("fnmsub", t_fnmsub);
  sweep3("fmadds", t_fmadds);
  sweep3("fmsubs", t_fmsubs);
  sweep3("fnmadds", t_fnmadds);
  sweep3("fnmsubs", t_fnmsubs);
  sweep3("fsel", t_fsel);
  sweep1("frsp", t_frsp);
  sweep1("fctiw", t_fctiw);
  sweep1("fctiwz", t_fctiwz);
  sweep1("fres", t_fres);
  sweep1("frsqrte", t_frsqrte);
  sweep1("fmr", t_fmr);
  sweep1("fneg", t_fneg);
  sweep1("fabs", t_fabs);
  sweep1("fnabs", t_fnabs);
  sweep2("fcmpu", t_fcmpu);
  sweep2("fcmpo", t_fcmpo);
  puts_("fpscr\n");
  fpscr_moves(0x00000000u, 0xffffffffu);
  fpscr_moves(0xfff7f0ffu, 0x00000000u);
  fpscr_moves(0x6f0ff0f2u, 0x9a5a5a5au);
  return 0;
}
