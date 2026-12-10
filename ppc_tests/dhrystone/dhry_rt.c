/* Bare-metal runtime for Dhrystone on ppc_iss / ooo_core: _start sets r1,
 * calls main and halts with sc (error mode), main's result (0x600d when every
 * final value checks out) left in r3 for the checker's halt compare. */
#include <stddef.h>
#include <stdint.h>

int main(int argc, char *argv[]);
static char stack[65536] __attribute__((aligned(16)));
__attribute__((naked, section(".text.start"))) void _start(void) {
  asm volatile("lis 1, (%0+65536-64)@ha\n\t"
	       "addi 1, 1, (%0+65536-64)@l\n\t"
	       "li 3, 0\n\t"
	       "li 4, 0\n\t"
	       "bl main\n\t"
	       "sc\n\t" :: "i"(stack));
}

/* Word-at-a-time string/memory routines, as the vendor libcs of the netlib
 * Dhrystone era did (byte loops cost 4-7 instructions a byte).  Word accesses
 * whatever the alignment: big-endian PowerPC lwz/stw take misaligned addresses in
 * hardware, and Dhrystone's char[31] strings sit at odd offsets.  Bare metal, so a
 * string word read past the terminator is harmless.  has_zero: a word with a zero
 * byte (the classic (w - 0x01..) & ~w & 0x80.. test). */
typedef uint32_t __attribute__((may_alias)) word_t;

static inline uint32_t has_zero(uint32_t w) {
  return (w - 0x01010101u) & ~w & 0x80808080u;
}

char *strcpy(char *d, const char *s) {
  char *r = d;
  {
    word_t *dw = (word_t *)d;
    const word_t *sw = (const word_t *)s;
    uint32_t w = *sw;
    while(!has_zero(w)) {
      *dw++ = w;
      w = *++sw;
    }
    d = (char *)dw;
    s = (const char *)sw;
  }
  while((*d++ = *s++) != '\0') {
  }
  return r;
}

int strcmp(const char *a, const char *b) {
  {
    const word_t *aw = (const word_t *)a;
    const word_t *bw = (const word_t *)b;
    while(*aw == *bw && !has_zero(*aw)) {
      aw++;
      bw++;
    }
    a = (const char *)aw;
    b = (const char *)bw;
  }
  while(*a != '\0' && *a == *b) {
    a++;
    b++;
  }
  return (int)(unsigned char)*a - (int)(unsigned char)*b;
}

void *memcpy(void *d, const void *s, size_t n) {
  unsigned char *dp = d;
  const unsigned char *sp = s;
  {
    word_t *dw = (word_t *)dp;
    const word_t *sw = (const word_t *)sp;
    for(; n >= 4; n -= 4) {
      *dw++ = *sw++;
    }
    dp = (unsigned char *)dw;
    sp = (const unsigned char *)sw;
  }
  while(n--) {
    *dp++ = *sp++;
  }
  return d;
}

void *memset(void *d, int c, size_t n) {
  unsigned char *dp = d;
  while(n--) {
    *dp++ = (unsigned char)c;
  }
  return d;
}
