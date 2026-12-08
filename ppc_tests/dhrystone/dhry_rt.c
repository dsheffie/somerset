/* Bare-metal runtime for Dhrystone on ppc_iss / ooo_core: _start sets r1,
 * calls main and halts with sc (error mode), main's result (0x600d when every
 * final value checks out) left in r3 for the checker's halt compare. */
#include <stddef.h>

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

char *strcpy(char *d, const char *s) {
  char *r = d;
  while((*d++ = *s++) != '\0') {
  }
  return r;
}

int strcmp(const char *a, const char *b) {
  while(*a != '\0' && *a == *b) {
    a++;
    b++;
  }
  return (int)(unsigned char)*a - (int)(unsigned char)*b;
}

void *memcpy(void *d, const void *s, size_t n) {
  unsigned char *dp = d;
  const unsigned char *sp = s;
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
