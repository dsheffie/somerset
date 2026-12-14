/* fp_iss.cc: the ISS's PowerPC FP arithmetic.  Berkeley SoftFloat does the IEEE
 * rounding; this file adds what PowerPC defines on top: NaN propagation (frA,
 * then frB, then frC, quieted -- SoftFloat never sees a NaN operand, so its x86
 * NaN rules don't matter), the invalid-operation causes, FR/FI/FPRF, the
 * enabled-invalid / enabled-zero-divide "frD unchanged" rule, and single
 * precision.
 *
 * Single precision (fadds ... frsp, fres): the operands are doubles, the result
 * is rounded to single once.  Each op runs in double with round-to-odd, then
 * f64_to_f32 rounds in the real mode: exact because 53 >= 2*24 + 2 (for
 * mulAdd too: SoftFloat's f64_mulAdd rounds the exact a*c+b once).
 *
 * FR ("the fraction was incremented"): the op is re-run toward zero, and FR is
 * set when the rounded magnitude is larger.
 *
 * Tininess is detected before rounding (PowerPC), and SoftFloat raises underflow
 * only when tiny AND inexact, which is the UE = 0 rule.  OE = 1 / UE = 1 scale
 * the result instead; that is reported as unimpl, not modeled. */
#include "fp_iss.hh"

extern "C" {
#include "softfloat.h"
}

static const uint64_t SIGN64 = 1ull << 63;
static const uint64_t QBIT64 = 1ull << 51;
static const uint64_t FRAC64 = (1ull << 52) - 1;
static const uint64_t DEFAULT_QNAN = 0x7ff8000000000000ull;
static const uint64_t ONE64 = 0x3ff0000000000000ull;

static inline bool is_nan(uint64_t x) {
  return ((x >> 52) & 0x7ff) == 0x7ff and (x & FRAC64) != 0;
}
static inline bool is_snan(uint64_t x) {
  return is_nan(x) and not (x & QBIT64);
}
static inline bool is_inf(uint64_t x) {
  return (x & ~SIGN64) == 0x7ff0000000000000ull;
}
static inline bool is_zero(uint64_t x) {
  return (x & ~SIGN64) == 0;
}
static inline bool sgn(uint64_t x) {
  return (x >> 63) != 0;
}
static inline float64_t f64(uint64_t x) {
  float64_t r;
  r.v = x;
  return r;
}

/* FPSCR[RN] -> SoftFloat */
static const uint8_t rm_map[4] = {
  softfloat_round_near_even, softfloat_round_minMag, softfloat_round_max, softfloat_round_min
};

uint32_t fpscr_summary(uint32_t f) {
  f &= ~(FPSCR_VX | FPSCR_FEX);
  if(f & FPSCR_VX_ALL) {
    f |= FPSCR_VX;
  }
  const bool fex =
    ((f & FPSCR_VX) and (f & FPSCR_VE)) or
    ((f & FPSCR_OX) and (f & FPSCR_OE)) or
    ((f & FPSCR_UX) and (f & FPSCR_UE)) or
    ((f & FPSCR_ZX) and (f & FPSCR_ZE)) or
    ((f & FPSCR_XX) and (f & FPSCR_XE));
  if(fex) {
    f |= FPSCR_FEX;
  }
  return f;
}

/* f (the new non-exception fields) plus the exceptions exc raised; FX when any
 * exception bit goes 0 -> 1 relative to the old FPSCR */
static uint32_t fpscr_raise(uint32_t old, uint32_t f, uint32_t exc) {
  f |= exc;
  if(exc & ~old & FPSCR_EXC_ALL) {
    f |= FPSCR_FX;
  }
  return fpscr_summary(f);
}

/* FPRF of a result; a single-precision result is classed as a single (a single
 * denormal is a normal double, exponent below 897) */
static uint32_t fprf_of(uint64_t v, bool single) {
  const bool s = sgn(v);
  const uint32_t e = (v >> 52) & 0x7ff;
  if(is_nan(v)) {
    return 0x11;
  }
  if(is_inf(v)) {
    return s ? 0x09 : 0x05;
  }
  if(is_zero(v)) {
    return s ? 0x12 : 0x02;
  }
  if(e == 0 or (single and e < 897)) {
    return s ? 0x18 : 0x14;
  }
  return s ? 0x08 : 0x04;
}

/* frsqrte of a positive normal b: the RTL's estimate (fp_ppc.vh ppc_rsqrte, the
 * same table; worst 0.84%, the architecture asks 1/32).  This is not qemu's or
 * DingusPPC's value (they return the rounded 1 / sqrt) */
static uint64_t rsqrte_est(uint64_t b) {
  static const uint8_t tab[64] = {103, 98, 93, 88, 83, 78, 74, 70, 66, 62, 58, 55, 51, 48, 44, 41, 38, 35, 32, 29, 27, 24, 21, 19, 16, 14, 12, 10, 7, 5, 3, 1, 252, 244, 237, 230, 223, 217, 211, 205, 199, 194, 188, 183, 178, 173, 169, 164, 160, 156, 152, 148, 144, 140, 136, 133, 129, 126, 123, 119, 116, 113, 110, 107};
  int32_t e = static_cast<int32_t>((b >> 52) & 0x7ff);
  uint64_t m = b & 0xfffffffffffffull;
  if(e == 0) {
    /* a denormal, 2^(-lz - 1023) * 1.m: biased exponent -lz (fp_ppc.vh ppc_rsqrte) */
    const int32_t lz = __builtin_clzll(m) - 12;
    m = (m << (lz + 1)) & 0xfffffffffffffull;
    e = -lz;
  }
  const uint64_t r = static_cast<uint64_t>((3068 - e - (e & 1)) >> 1);
  const uint64_t f = tab[((e & 1) << 5) | ((m >> 47) & 31)];
  return (r << 52) | (f << 44);
}

/* one IEEE operation at SoftFloat's current rounding mode (no NaN operands) */
static uint64_t sf_op(fp_op_t op, uint64_t a, uint64_t b, uint64_t c) {
  switch(op)
    {
    case fp_op_t::add:
      return f64_add(f64(a), f64(b)).v;
    case fp_op_t::sub:
      return f64_sub(f64(a), f64(b)).v;
    case fp_op_t::mul:
      return f64_mul(f64(a), f64(c)).v;
    case fp_op_t::div:
      return f64_div(f64(a), f64(b)).v;
    case fp_op_t::sqrt:
      return f64_sqrt(f64(b)).v;
    case fp_op_t::madd:
    case fp_op_t::nmadd:
      return f64_mulAdd(f64(a), f64(c), f64(b)).v;
    case fp_op_t::msub:
    case fp_op_t::nmsub:
      return f64_mulAdd(f64(a), f64(c), f64(b ^ SIGN64)).v;
    case fp_op_t::frsp:
      return b;
    case fp_op_t::fres:
      return f64_div(f64(ONE64), f64(b)).v;
    default:
      break;
    }
  return 0;
}

/* op rounded in rm, to single or double; *flags = SoftFloat's exception flags */
static uint64_t sf_round(fp_op_t op, bool single, uint64_t a, uint64_t b, uint64_t c,
			 uint8_t rm, uint8_t *flags) {
  uint64_t r;
  softfloat_exceptionFlags = 0;
  if(single) {
    softfloat_roundingMode = softfloat_round_odd;
    uint64_t d = sf_op(op, a, b, c);
    softfloat_roundingMode = rm;
    /* round-to-odd never rounds a nonzero to zero, so a zero here is exact, and an
     * exact zero's sign depends on the real mode (x + -x = -0 rounding down) */
    if(is_zero(d)) {
      d = sf_op(op, a, b, c);
    }
    r = f32_to_f64(f64_to_f32(f64(d))).v;
  }
  else {
    softfloat_roundingMode = rm;
    r = sf_op(op, a, b, c);
  }
  *flags = softfloat_exceptionFlags;
  return r;
}

/* the invalid-operation cause of op on non-NaN operands (0: none) */
static uint32_t invalid_cause(fp_op_t op, uint64_t a, uint64_t b, uint64_t c) {
  switch(op)
    {
    case fp_op_t::add:
      return (is_inf(a) and is_inf(b) and sgn(a) != sgn(b)) ? FPSCR_VXISI : 0;
    case fp_op_t::sub:
      return (is_inf(a) and is_inf(b) and sgn(a) == sgn(b)) ? FPSCR_VXISI : 0;
    case fp_op_t::mul:
      return ((is_inf(a) and is_zero(c)) or (is_zero(a) and is_inf(c))) ? FPSCR_VXIMZ : 0;
    case fp_op_t::div:
      if(is_inf(a) and is_inf(b)) {
	return FPSCR_VXIDI;
      }
      return (is_zero(a) and is_zero(b)) ? FPSCR_VXZDZ : 0;
    case fp_op_t::sqrt:
    case fp_op_t::frsqrte:
      return (sgn(b) and not is_zero(b)) ? FPSCR_VXSQRT : 0;
    case fp_op_t::madd:
    case fp_op_t::msub:
    case fp_op_t::nmadd:
    case fp_op_t::nmsub: {
      if((is_inf(a) and is_zero(c)) or (is_zero(a) and is_inf(c))) {
	return FPSCR_VXIMZ;
      }
      const bool sub = (op == fp_op_t::msub or op == fp_op_t::nmsub);
      if((is_inf(a) or is_inf(c)) and is_inf(b) and ((sgn(a) != sgn(c)) != (sgn(b) != sub))) {
	return FPSCR_VXISI;
      }
      return 0;
    }
    default:
      return 0;
    }
}

fp_out_t fp_arith(fp_op_t op, bool single, uint64_t a, uint64_t b, uint64_t c, uint32_t fpscr) {
  fp_out_t o;
  o.v = 0;
  o.write = true;
  o.unimpl = false;
  softfloat_detectTininess = softfloat_tininess_beforeRounding;

  const bool fma = (op == fp_op_t::madd or op == fp_op_t::msub or
		    op == fp_op_t::nmadd or op == fp_op_t::nmsub);
  /* the operands op reads, in PowerPC's NaN priority order */
  uint64_t opnd[3];
  int n = 0;
  switch(op)
    {
    case fp_op_t::add:
    case fp_op_t::sub:
    case fp_op_t::div:
      opnd[n++] = a;
      opnd[n++] = b;
      break;
    case fp_op_t::mul:
      opnd[n++] = a;
      opnd[n++] = c;
      break;
    case fp_op_t::madd:
    case fp_op_t::msub:
    case fp_op_t::nmadd:
    case fp_op_t::nmsub:
      opnd[n++] = a;
      opnd[n++] = b;
      opnd[n++] = c;
      break;
    default:
      opnd[n++] = b;
      break;
    }

  uint32_t exc = 0;
  bool have_nan = false, fi = false, fr = false;
  uint64_t nan = 0;
  for(int i = 0; i < n; i++) {
    if(is_snan(opnd[i])) {
      exc |= FPSCR_VXSNAN;
    }
    if(is_nan(opnd[i]) and not have_nan) {
      have_nan = true;
      nan = opnd[i] | QBIT64;
    }
  }
  /* inf * 0 in a multiply-add is invalid even when frB is a NaN (qemu agrees) */
  if(fma and not is_nan(a) and not is_nan(c) and
     ((is_inf(a) and is_zero(c)) or (is_zero(a) and is_inf(c)))) {
    exc |= FPSCR_VXIMZ;
  }

  if(have_nan) {
    /* a single NaN result keeps the top 23 fraction bits */
    o.v = single ? (nan & ~0x1fffffffull) : nan;
  }
  else {
    exc |= invalid_cause(op, a, b, c);
    if(exc & FPSCR_VX_ALL) {
      o.v = DEFAULT_QNAN;
    }
    else if(op == fp_op_t::frsqrte) {
      /* the estimate: never inexact (FR, FI clear) */
      if(is_zero(b)) {
	exc |= FPSCR_ZX;
	o.v = (b & SIGN64) | 0x7ff0000000000000ull;
      }
      else if(is_inf(b)) {
	o.v = 0;
      }
      else {
	o.v = rsqrte_est(b);
      }
    }
    else {
      const uint8_t rm = rm_map[fpscr & FPSCR_RN];
      uint8_t flags;
      o.v = sf_round(op, single, a, b, c, rm, &flags);
      if(flags & softfloat_flag_infinite) {
	exc |= FPSCR_ZX;
      }
      if(flags & softfloat_flag_overflow) {
	exc |= FPSCR_OX;
	o.unimpl |= (fpscr & FPSCR_OE) != 0;
      }
      if(flags & softfloat_flag_underflow) {
	exc |= FPSCR_UX;
      }
      if((fpscr & FPSCR_UE) and ((flags & softfloat_flag_underflow) or
				 fprf_of(o.v, single) == 0x14 or fprf_of(o.v, single) == 0x18)) {
	o.unimpl = true;
      }
      if(flags & softfloat_flag_inexact) {
	fi = true;
	exc |= FPSCR_XX;
	uint8_t zflags;
	const uint64_t rz = sf_round(op, single, a, b, c, softfloat_round_minMag, &zflags);
	fr = (o.v & ~SIGN64) > (rz & ~SIGN64);
      }
    }
  }

  if((exc & FPSCR_VX_ALL) and (fpscr & FPSCR_VE)) {
    o.write = false;
  }
  if((exc & FPSCR_ZX) and (fpscr & FPSCR_ZE)) {
    o.write = false;
  }
  /* fnmadd / fnmsub negate the rounded result, but never a NaN */
  if((op == fp_op_t::nmadd or op == fp_op_t::nmsub) and not is_nan(o.v)) {
    o.v ^= SIGN64;
  }

  uint32_t f = fpscr & ~(FPSCR_FR | FPSCR_FI);
  if(o.write) {
    if(fr) {
      f |= FPSCR_FR;
    }
    if(fi) {
      f |= FPSCR_FI;
    }
    f = (f & ~FPSCR_FPRF) | (fprf_of(o.v, single) << 12);
  }
  o.fpscr = fpscr_raise(fpscr, f, exc);
  return o;
}

fp_out_t fp_fctiw(uint64_t b, bool rz, uint32_t fpscr) {
  fp_out_t o;
  o.write = true;
  o.unimpl = false;
  uint32_t exc = 0, r;
  bool fi = false, fr = false;
  if(is_nan(b)) {
    exc |= FPSCR_VXCVI | (is_snan(b) ? FPSCR_VXSNAN : 0);
    r = 0x80000000u;
  }
  else {
    const uint8_t rm = rz ? softfloat_round_minMag : rm_map[fpscr & FPSCR_RN];
    softfloat_exceptionFlags = 0;
    const int32_t v = f64_to_i32(f64(b), rm, true);
    const uint8_t flags = softfloat_exceptionFlags;
    if(flags & softfloat_flag_invalid) {
      /* out of range: SoftFloat's x86 indefinite is not PowerPC's saturation */
      exc |= FPSCR_VXCVI;
      r = sgn(b) ? 0x80000000u : 0x7fffffffu;
    }
    else {
      r = static_cast<uint32_t>(v);
      if(flags & softfloat_flag_inexact) {
	fi = true;
	exc |= FPSCR_XX;
	const int32_t t = f64_to_i32(f64(b), softfloat_round_minMag, false);
	const int64_t av = (v < 0) ? -static_cast<int64_t>(v) : v;
	const int64_t at = (t < 0) ? -static_cast<int64_t>(t) : t;
	fr = av > at;
      }
    }
  }
  if((exc & FPSCR_VX_ALL) and (fpscr & FPSCR_VE)) {
    o.write = false;
  }
  o.v = FPR_UNDEF_HI | r;
  /* FPRF is undefined after fctiw: left alone */
  uint32_t f = fpscr & ~(FPSCR_FR | FPSCR_FI);
  if(o.write) {
    if(fr) {
      f |= FPSCR_FR;
    }
    if(fi) {
      f |= FPSCR_FI;
    }
  }
  o.fpscr = fpscr_raise(fpscr, f, exc);
  return o;
}

uint32_t fp_fcmp(uint64_t a, uint64_t b, bool ordered, uint32_t *fpscr) {
  uint32_t c, exc = 0;
  if(is_nan(a) or is_nan(b)) {
    c = 1;
    const bool sn = is_snan(a) or is_snan(b);
    if(sn) {
      exc |= FPSCR_VXSNAN;
    }
    /* fcmpo: a QNaN, or an SNaN with VE = 0, is also VXVC */
    if(ordered and (not sn or not (*fpscr & FPSCR_VE))) {
      exc |= FPSCR_VXVC;
    }
  }
  else if(f64_lt_quiet(f64(a), f64(b))) {
    c = 8;
  }
  else if(f64_eq(f64(a), f64(b))) {
    c = 2;
  }
  else {
    c = 4;
  }
  const uint32_t f = (*fpscr & ~FPSCR_FPCC) | (c << 12);
  *fpscr = fpscr_raise(*fpscr, f, exc);
  return c;
}

uint64_t fp_single_to_double(uint32_t w) {
  const uint64_t s = static_cast<uint64_t>(w >> 31) << 63;
  const uint32_t e = (w >> 23) & 0xff;
  uint64_t m = w & 0x7fffff;
  if(e == 0xff) {
    return s | 0x7ff0000000000000ull | (m << 29);
  }
  if(e == 0) {
    if(m == 0) {
      return s;
    }
    /* a single denormal is a normal double */
    uint64_t exp = 897;
    while(not (m & 0x800000)) {
      m <<= 1;
      exp--;
    }
    return s | (exp << 52) | ((m & 0x7fffff) << 29);
  }
  return s | (static_cast<uint64_t>(e - 127 + 1023) << 52) | (m << 29);
}

/* stfs (the architecture's store-single algorithm): no rounding.  In single range
 * (and zero, inf, NaN) the bits are copied; below it the value is denormalized
 * by truncation; tinier values (undefined) shift to a signed zero. */
uint32_t fp_double_to_single(uint64_t d) {
  const uint32_t e = (d >> 52) & 0x7ff;
  if(e > 896 or is_zero(d)) {
    return static_cast<uint32_t>((d >> 32) & 0xc0000000u) | static_cast<uint32_t>((d >> 29) & 0x3fffffffu);
  }
  const uint32_t sign = static_cast<uint32_t>(d >> 63) << 31;
  const uint64_t frac = (1ull << 52) | (d & FRAC64);
  const uint32_t k = 897 - e;
  const uint64_t sh = (k >= 64) ? 0 : (frac >> k);
  return sign | static_cast<uint32_t>((sh >> 29) & 0x7fffff);
}
