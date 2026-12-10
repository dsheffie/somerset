#!/usr/bin/env python3
"""fp_cmp.py ISS_OUT QEMU_OUT: compare fp.c's output from ppc_iss and qemu-ppc.

qemu-ppc is the reference except where it departs from the architecture (or the
architecture leaves a value undefined).  Each such case is a named rule below;
anything else is a mismatch.  The rules, and why the ISS keeps its behavior:
  fr        qemu never computes FPSCR[FR]; the ISS's FR is checked against the
            host's exact results by the host cross-check instead.
  trapped   qemu-user runs with MSR[FE0,FE1] set, so an enabled exception traps
            before CR1 is written (fp.c steps over it).  The target (Linux,
            FE0 = FE1 = 0) never traps: the record form writes CR1.
  fctiw_hi  fctiw(z)'s high word is undefined: qemu sign-extends, the ISS writes
            0xfff80000 (the 750's value).
  fctiw_fprf  FPRF after fctiw(z) is undefined: qemu sets the NaN class on
            VXCVI, the ISS leaves FPRF.
  fnm_round fnmadd/fnmsub: the architecture rounds, then negates; qemu negates,
            then rounds, so directed modes differ.  (The host cross-check covers
            these.)
  single_c  a single-precision denormal result is classed as a single denormal
            (C set, as Dolphin's hardware-tested 750 model does); qemu classes
            the double.
  fcmpo     qemu sets FPRF[C] on an unordered fcmpo, and VXVC for an SNaN even
            when VE = 1; the architecture writes only FPCC, and VXVC only when
            VE = 0.
  imz_snan  inf * 0 + SNaN: qemu sets only VXIMZ; an SNaN operand always sets
            VXSNAN.
  mtfsb1_fx mtfsb1 of an exception bit 0 -> 1 sets FX (every FP instruction but
            mtfsf/mtfsfi does); qemu doesn't.
  mtfsb1_ni qemu can't set FPSCR[NI].
  fres_zero fres(+-0) is +-inf (ZX); qemu returns +-0.5.
"""
import collections
import sys

NV, NF = 26, 13
INITS = [0, 1, 2, 3, 0x80, 0x10, 0x92, 0x93000001]
VALS = [
    0x0000000000000000, 0x8000000000000000, 0x3ff0000000000000, 0xbff0000000000000,
    0x3ff8000000000000, 0xc008000000000000, 0x3fd5555555555555, 0x0000000000000001,
    0x800fffffffffffff, 0x0010000000000000, 0x7fefffffffffffff, 0xffefffffffffffff,
    0x7ff0000000000000, 0xfff0000000000000, 0x7ff8000000000123, 0xfff8000000000456,
    0x7ff0000000000789, 0xfff4000000000abc, 0x47efffffe0000000, 0x47effffff0000000,
    0x3810000000000000, 0x36a0000000000000, 0x3ff0000010000000, 0x41e0000000000000,
    0xc1e0000000100000, 0x41dfffffffe00000,
]
FSUB = [0, 1, 2, 5, 6, 7, 9, 10, 12, 13, 14, 16, 19]
TWO = {'fadd', 'fsub', 'fmul', 'fdiv', 'fadds', 'fsubs', 'fmuls', 'fdivs', 'fcmpu', 'fcmpo'}
ONE = {'frsp', 'fctiw', 'fctiwz', 'fres', 'frsqrte', 'fmr', 'fneg', 'fabs', 'fnabs'}
FMA = {'fmadd', 'fmsub', 'fnmadd', 'fnmsub', 'fmadds', 'fmsubs', 'fnmadds', 'fnmsubs'}

FX, FEX, VX = 1 << 31, 1 << 30, 1 << 29
VXSNAN, VXIMZ, VXVC = 1 << 24, 1 << 20, 1 << 19
FR, C, NI, VE = 1 << 18, 1 << 16, 1 << 2, 1 << 7
FPRF = 0x1f << 12


def is_snan(v):
    return ((v >> 52) & 0x7ff) == 0x7ff and (v & ((1 << 52) - 1)) and not (v >> 51) & 1


def case(sec, i):
    """(initial FPSCR, operand list) of case i of section sec"""
    if sec in TWO:
        return INITS[i // (NV * NV)], [VALS[(i // NV) % NV], VALS[i % NV]]
    if sec in ONE:
        return INITS[i // NV], [VALS[i % NV]]
    if sec in FMA or sec == 'fsel':
        n = i % (NF ** 3)
        return INITS[i // NF ** 3], [VALS[FSUB[n // (NF * NF)]], VALS[FSUB[(n // NF) % NF]],
                                     VALS[FSUB[n % NF]]]
    return None, []


def main():
    iss = open(sys.argv[1]).read().split('\n')
    qemu = open(sys.argv[2]).read().split('\n')
    if len(iss) != len(qemu):
        print('FAIL fp: %d vs %d lines' % (len(iss), len(qemu)))
        return 1
    used = collections.Counter()
    bad = []
    sec, idx = None, 0
    for x, y in zip(iss, qemu):
        if len(x.split()) != 4:
            if x != y:
                bad.append(('header', x, y))
            sec, idx = x, 0
            continue
        i = idx
        idx += 1
        if x == y:
            continue
        xa, ya = x.split(), y.split()
        hx, lx, fx, cx = xa[0], xa[1], int(xa[2], 16), int(xa[3], 16)
        hy, ly, fy, cy = ya[0], ya[1], int(ya[2], 16), int(ya[3], 16)
        init, ops = case(sec, i)

        def rule(name):
            used[name] += 1

        if (fx ^ fy) & FR:
            fx &= ~FR
            fy &= ~FR
            rule('fr')
        if (fy & FEX) and hy == '55555555' and not (cy & 0x0f000000) and cx != cy:
            cx &= ~0x0f000000
            rule('trapped')
        if sec in ('fctiw', 'fctiwz'):
            if hx != hy:
                hx = hy
                rule('fctiw_hi')
            if (fx ^ fy) == (fy & FPRF) ^ (fx & FPRF) and (fy & FPRF) == 0x11 << 12:
                fx = (fx & ~FPRF) | (fy & FPRF)
                rule('fctiw_fprf')
        if sec in ('fnmadd', 'fnmsub', 'fnmadds', 'fnmsubs') and (init & 3) in (2, 3):
            if (hx, lx) != (hy, ly) or fx != fy:
                hx, lx, fx, cx = hy, ly, fy, cy
                rule('fnm_round')
        if (fx ^ fy) == C and (hx, lx) == (hy, ly):
            e = (int(hx, 16) >> 20) & 0x7ff
            if 0 < e < 897:
                fx = fy
                rule('single_c')
        if sec == 'fcmpo':
            d = fx ^ fy
            if d & C and (fy & 0xf000) == 0x1000:
                fx ^= C
                rule('fcmpo')
            if (fx ^ fy) & VXVC and (init & VE) and any(is_snan(v) for v in ops):
                fx ^= VXVC
                rule('fcmpo')
        if sec in FMA and (fx ^ fy) == VXSNAN and (fy & VXIMZ) and any(is_snan(v) for v in ops):
            fx = fy
            rule('imz_snan')
        if sec == 'fpscr':
            if xa[0] == '00000000' and (fx ^ fy) == FX and (cx ^ cy) == 0x08000000:
                fx, cx = fy, cy
                rule('mtfsb1_fx')
            if xa[0] == '00000000' and int(xa[1], 16) == 29 and (fx ^ fy) == NI:
                fx = fy
                rule('mtfsb1_ni')
        if sec == 'fres' and (ops[0] & ~(1 << 63)) == 0 and (hy, ly) in (('3fe00000', '00000000'),
                                                                        ('bfe00000', '00000000')):
            hx, lx = hy, ly
            fx = fy
            rule('fres_zero')
        if (hx, lx, fx, cx) != (hy, ly, fy, cy):
            bad.append((sec, i, x, y))
    for name, n in sorted(used.items()):
        print('  rule %-10s %6d lines' % (name, n))
    if bad:
        print('FAIL fp: %d unexplained mismatches' % len(bad))
        for b in bad[:20]:
            print('  ', b)
        return 1
    print('PASS fp (%d cases)' % sum(1 for l in iss if len(l.split()) == 4))
    return 0


if __name__ == '__main__':
    sys.exit(main())
