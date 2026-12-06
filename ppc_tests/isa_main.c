#include "crt.h"
/* isa.S driver: print every snapshot word */
extern unsigned *isa_run(unsigned *out, unsigned char *scratch);
static unsigned out[1024];
static unsigned char scratch[256] __attribute__((aligned(64)));
int main(void) {
  unsigned *end = isa_run(out, scratch);
  for(unsigned *p = out; p < end; p++) { puthex(*p); }
  puts_("words = "); puthex((unsigned)(end - out));
  return 0;
}
