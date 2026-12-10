/* fma_tb: fpu_fma.sv alone against the ISS's fp_arith (SoftFloat + the PowerPC
 * rules).  Cases with a NaN operand or an invalid operation are skipped: the
 * RTL decides those before the unit (fp_ppc.vh ppc_fp_pre).  Compared: the
 * result, and FR, FI, OX, UX, XX.
 *   tb [-n N] [-s seed] */
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <cstdint>
#include <cmath>
#include <deque>
#include <random>
#include "Vfpu_fma.h"
#include "verilated.h"
#include "../fp_iss.hh"

struct case_t {
  int mode;      /* 0 madd, 1 add, 2 mul */
  bool negb, sgl;
  int rm;
  uint64_t a, b, c;
};

static std::mt19937_64 g_rng;

static uint64_t bits(double d) {
  uint64_t u;
  memcpy(&u, &d, 8);
  return u;
}
static double dbl(uint64_t u) {
  double d;
  memcpy(&d, &u, 8);
  return d;
}

/* an operand: random bits, a biased exponent, a denormal, a special, or a value
 * already in single format */
static uint64_t gen_opnd(bool sgl) {
  const uint64_t r = g_rng();
  const uint64_t s = r & (1ull << 63);
  const uint64_t frac = g_rng() & ((1ull << 52) - 1);
  switch(g_rng() % 10)
    {
    case 0:
      return r;
    case 1: /* denormal */
      return s | (frac >> (g_rng() % 52));
    case 2: { /* special */
      static const uint64_t sp[] = {0, 0x7ff0000000000000ull, 0x0010000000000000ull,
				    0x7fefffffffffffffull, 0x3ff0000000000000ull, 1,
				    0x000fffffffffffffull, 0x3810000000000000ull,
				    0x47efffffe0000000ull, 0x36a0000000000000ull};
      return s | sp[g_rng() % 10];
    }
    case 3: /* near the double range ends */
      return s | ((uint64_t)((g_rng() % 2) ? (g_rng() % 60) : (2046 - g_rng() % 60)) << 52) | frac;
    case 4: /* near the single range ends */
      return s | ((uint64_t)(((g_rng() % 2) ? 874 : 1120) + g_rng() % 40) << 52) | frac;
    case 5: /* short fraction (rounding ties) */
      return s | ((uint64_t)(1023 + (int)(g_rng() % 64) - 32) << 52) | (frac & ~((1ull << (g_rng() % 52)) - 1));
    default: { /* ordinary, in single format when sgl */
      uint64_t e = 1023 + (int)(g_rng() % 200) - 100;
      uint64_t f = sgl ? (frac & ~((1ull << 29) - 1)) : frac;
      return s | (e << 52) | f;
    }
    }
}

static case_t gen_case() {
  case_t k;
  k.mode = g_rng() % 4;
  if(k.mode == 3) {
    k.mode = 0;
  }
  k.negb = g_rng() & 1;
  k.sgl = (g_rng() % 3) == 0;
  k.rm = g_rng() % 4;
  k.a = gen_opnd(k.sgl);
  k.b = gen_opnd(k.sgl);
  k.c = gen_opnd(k.sgl);
  /* cancellation: b near -(a*c) (or -a for an add) */
  const int m = g_rng() % 4;
  if(m == 0 or m == 1) {
    const double p = (k.mode == 1) ? dbl(k.a) : dbl(k.a) * dbl(k.c);
    uint64_t t = bits(k.negb ? p : -p);
    if(m == 1) {
      t += (int64_t)(g_rng() % 7) - 3;
    }
    if(!std::isnan(dbl(t))) {
      k.b = t;
    }
  }
  return k;
}

static bool is_nan(uint64_t x) {
  return ((x >> 52) & 0x7ff) == 0x7ff and (x & ((1ull << 52) - 1));
}

/* the reference; false: a NaN operand or an invalid operation (not the unit's) */
static bool ref(const case_t &k, uint64_t *y, uint32_t *f) {
  fp_op_t op;
  if(is_nan(k.a) or is_nan(k.b) or is_nan(k.c)) {
    return false;
  }
  switch(k.mode)
    {
    case 1:
      op = k.negb ? fp_op_t::sub : fp_op_t::add;
      break;
    case 2:
      op = fp_op_t::mul;
      break;
    default:
      op = k.negb ? fp_op_t::msub : fp_op_t::madd;
      break;
    }
  const fp_out_t o = fp_arith(op, k.sgl, k.a, k.b, k.c, k.rm);
  if(o.fpscr & FPSCR_VX_ALL) {
    return false;
  }
  *y = o.v;
  *f = o.fpscr & (FPSCR_FR | FPSCR_FI | FPSCR_OX | FPSCR_UX | FPSCR_XX);
  return true;
}

int main(int argc, char **argv) {
  uint64_t n = 1000000, seed = 1;
  for(int i = 1; i < argc; i++) {
    if(!strcmp(argv[i], "-n") and i + 1 < argc) {
      n = strtoull(argv[++i], nullptr, 0);
    }
    else if(!strcmp(argv[i], "-s") and i + 1 < argc) {
      seed = strtoull(argv[++i], nullptr, 0);
    }
  }
  g_rng.seed(seed);
  Verilated::commandArgs(argc, argv);
  Vfpu_fma *u = new Vfpu_fma;
  const int LAT = 5;
  std::deque<case_t> pipe;
  uint64_t checked = 0, skipped = 0, bad = 0;
  /* coverage: UX, OX, exact zero, denormal (or single-denormal) result, inexact */
  uint64_t n_ux = 0, n_ox = 0, n_zero = 0, n_den = 0, n_x = 0;
  for(uint64_t i = 0; i < n + LAT; i++) {
    case_t k = gen_case();
    u->a = k.a;
    u->b = k.b;
    u->c = k.c;
    u->mode = k.mode;
    u->negb = k.negb;
    u->rm = k.rm;
    u->sgl = k.sgl;
    u->clk = 0;
    u->eval();
    u->clk = 1;
    u->eval();
    pipe.push_back(k);
    /* inputs are captured at this edge: the result is out after LAT edges */
    if(pipe.size() < (size_t)LAT) {
      continue;
    }
    const case_t d = pipe.front();
    pipe.pop_front();
    uint64_t ry;
    uint32_t rf;
    if(!ref(d, &ry, &rf)) {
      skipped++;
      continue;
    }
    const uint32_t ff = u->fflags;
    uint32_t hf = 0;
    hf |= u->fr ? FPSCR_FR : 0;
    hf |= (ff & 1) ? (FPSCR_FI | FPSCR_XX) : 0;
    hf |= (ff & 2) ? FPSCR_UX : 0;
    hf |= (ff & 4) ? FPSCR_OX : 0;
    checked++;
    n_ux += (rf & FPSCR_UX) != 0;
    n_ox += (rf & FPSCR_OX) != 0;
    n_x += (rf & FPSCR_XX) != 0;
    n_zero += (ry << 1) == 0;
    {
      const uint64_t e = (ry >> 52) & 0x7ff;
      n_den += (ry << 1) != 0 and (e == 0 or (d.sgl and e < 897));
    }
    if(u->y != ry or hf != rf) {
      if(bad < 20) {
	printf("MISMATCH mode %d negb %d sgl %d rm %d a %016lx c %016lx b %016lx: "
	       "rtl %016lx f %08x  ref %016lx f %08x\n", d.mode, d.negb, d.sgl, d.rm,
	       d.a, d.c, d.b, (unsigned long)u->y, hf, ry, rf);
      }
      bad++;
    }
  }
  printf("coverage: %lu UX, %lu OX, %lu inexact, %lu exact zero, %lu denormal results\n",
	 n_ux, n_ox, n_x, n_zero, n_den);
  printf("%s: %lu checked, %lu skipped (NaN/invalid), %lu mismatches\n",
	 bad ? "FAIL" : "PASS", checked, skipped, bad);
  delete u;
  return bad ? 1 : 0;
}
