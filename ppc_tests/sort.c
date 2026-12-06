#include "crt.h"
/* arrays, byte/half loads, shifts, rotates, CR-heavy compares, switch tables */
static unsigned seed = 0x2545f491;
static unsigned rnd(void) { seed ^= seed << 13; seed ^= seed >> 17; seed ^= seed << 5; return seed; }
static int a[512];
static unsigned char bytes[300];
static short halves[200];
static void qs(int *v, int lo, int hi) {
  while(lo < hi) {
    int p = v[(lo + hi) >> 1], i = lo, j = hi;
    while(i <= j) {
      while(v[i] < p) { i++; }
      while(v[j] > p) { j--; }
      if(i <= j) { int t = v[i]; v[i] = v[j]; v[j] = t; i++; j--; }
    }
    if(j - lo < hi - i) { qs(v, lo, j); lo = i; } else { qs(v, i, hi); hi = j; }
  }
}
static unsigned classify(unsigned x) {
  switch(x % 7) {
  case 0: return x >> 3;
  case 1: return (x << 5) | (x >> 27);
  case 2: return ~x;
  case 3: return x * 3;
  case 4: return x ^ 0xdeadbeef;
  case 5: return (unsigned)((int)x >> 9);
  default: return x + 1;
  }
}
int main(void) {
  for(int i = 0; i < 512; i++) { a[i] = (int)rnd(); }
  qs(a, 0, 511);
  unsigned h = 0;
  for(int i = 0; i < 512; i++) { h = h * 31 + (unsigned)a[i]; if(i && a[i-1] > a[i]) { h = 0xbad; break; } }
  puts_("sort = "); puthex(h);
  for(int i = 0; i < 300; i++) { bytes[i] = (unsigned char)rnd(); }
  for(int i = 0; i < 200; i++) { halves[i] = (short)rnd(); }
  int sb = 0, sh = 0;
  for(int i = 0; i < 300; i++) { sb += (signed char)bytes[i]; }
  for(int i = 0; i < 200; i++) { sh += halves[i]; }
  puts_("sums = "); puthex((unsigned)sb); puthex((unsigned)sh);
  unsigned c = 0;
  for(unsigned i = 0; i < 1000; i++) { c += classify(rnd()); }
  puts_("classify = "); puthex(c);
  unsigned long long acc = 1;
  for(int i = 0; i < 100; i++) { acc = acc * 0x9e3779b97f4a7c15ULL + rnd(); acc ^= acc >> 29; }
  puts_("u64 = "); puthex((unsigned)(acc >> 32)); puthex((unsigned)acc);
  return 0;
}
