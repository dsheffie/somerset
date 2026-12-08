#include <sys/stat.h>
#include <fcntl.h>
#include <sys/mman.h>
#include <unistd.h>
#include <errno.h>

#include <cstdlib>
#include <cstdio>
#include <cstring>
#include <cassert>
#include <utility>
#include <cstdint>
#include <list>
#include <functional>


#include "helper.hh"
#include "interpret.hh"
#include "loadelf.hh"
#include "globals.hh"

#ifdef __APPLE__
#include "TargetConditionals.h"
#ifdef TARGET_OS_MAC
#include "osx_elf.h"
#endif
#else
#include <elf.h>
#endif


#define INTEGRAL_ENABLE_IF(SZ,T) typename std::enable_if<std::is_integral<T>::value and (sizeof(T)==SZ),T>::type* = nullptr

template <typename T, INTEGRAL_ENABLE_IF(1,T)>
T bswap_(T x) {
  return x;
}

template <typename T, INTEGRAL_ENABLE_IF(2,T)> 
T bswap_(T x) {
  static_assert(__BYTE_ORDER__ == __ORDER_LITTLE_ENDIAN__, "must be little endian machine");
  return  __builtin_bswap16(x);
}

template <typename T, INTEGRAL_ENABLE_IF(4,T)>
T bswap_(T x) {
  static_assert(__BYTE_ORDER__ == __ORDER_LITTLE_ENDIAN__, "must be little endian machine");
  return  __builtin_bswap32(x);
}

template <typename T, INTEGRAL_ENABLE_IF(8,T)> 
T bswap_(T x) {
  static_assert(__BYTE_ORDER__ == __ORDER_LITTLE_ENDIAN__, "must be little endian machine");
  return  __builtin_bswap64(x);
}

#undef INTEGRAL_ENABLE_IF


static const uint8_t magicArr[4] = {0x7f, 'E', 'L', 'F'};
bool checkElf(const Elf32_Ehdr *eh32) {
  uint8_t *identArr = (uint8_t*)eh32->e_ident;
  return memcmp((void*)magicArr, identArr, 4)==0;
}

bool check32Bit(const Elf32_Ehdr *eh32) {
  return (eh32->e_ident[EI_CLASS] == ELFCLASS32);
}

bool checkBigEndian(const Elf32_Ehdr *eh32) {
  return (eh32->e_ident[EI_DATA] == ELFDATA2MSB);
}

bool checkLittleEndian(const Elf32_Ehdr *eh32) {
  return (eh32->e_ident[EI_DATA] == ELFDATA2LSB);
}

void load_elf(const char* fn, state_t *ms) {
  struct stat s;
  Elf32_Ehdr *eh32 = nullptr;
  Elf32_Phdr* ph32 = nullptr;
  Elf32_Shdr* sh32 = nullptr;
  int32_t e_phnum=-1,e_shnum=-1,e_phoff=-1;
  size_t pgSize = getpagesize();
  int fd,rc;
  char *buf = nullptr;
  sparse_mem &mem = ms->mem;

  ms->mem.clear();
  
  fd = open(fn, O_RDONLY);
  if(fd<0) {
    printf("INTERP: open() returned %d\n", fd);
    exit(-1);
  }
  rc = fstat(fd,&s);
  if(rc<0) {
    printf("INTERP: fstat() returned %d\n", rc);
    exit(-1);
  }
  buf = (char*)mmap(nullptr, s.st_size, PROT_READ, MAP_PRIVATE, fd, 0);
  eh32 = (Elf32_Ehdr *)buf;
  close(fd);
    
  if(!checkElf(eh32) || !check32Bit(eh32)) {
    printf("INTERP: Bogus binary\n");
    exit(-1);
  }

  /* Check for a 32-bit PowerPC machine (EM_PPC=20) */
  assert(checkBigEndian(eh32));

  if(bswap_(eh32->e_machine) != 20) {
    printf("INTERP : non-ppc binary..goodbye\n");
    exit(-1);
  }

  uint32_t lAddr = bswap_(eh32->e_entry);

  e_phnum = bswap_(eh32->e_phnum);
  e_phoff = bswap_(eh32->e_phoff);
  ph32 = reinterpret_cast<Elf32_Phdr*>(buf + e_phoff);
  e_shnum = bswap_(eh32->e_shnum);
  sh32 = reinterpret_cast<Elf32_Shdr*>(buf + bswap_(eh32->e_shoff));
  ms->pc = lAddr;

  uint32_t loaddr = ~0U, hiaddr = 0;
  /* Find instruction segments and copy to
   * the memory buffer */
  for(int32_t i = 0; i < e_phnum; i++, ph32++) {
    int32_t p_memsz = bswap_(ph32->p_memsz);
    int32_t p_offset = bswap_(ph32->p_offset);
    int32_t p_filesz = bswap_(ph32->p_filesz);
    int32_t p_type = bswap_(ph32->p_type);
    uint32_t p_vaddr = bswap_(ph32->p_vaddr);
    /* stolen from QEMU */
    if(p_type == PT_LOAD) {
      uint32_t sz = (p_vaddr + p_memsz);
      loaddr = std::min(loaddr, (p_vaddr - p_offset));
      hiaddr = std::max(hiaddr, sz);
    }
    uint32_t vaddr_ef = p_vaddr + p_filesz;
    uint32_t vaddr_em = p_vaddr + p_memsz;
    
    if(p_type == SHT_PROGBITS && p_memsz) {
      if( (p_vaddr + p_memsz) > lAddr) {
        lAddr = (p_vaddr + p_memsz);
      }
      // std::cerr << "loading ELF segment at virtual address "
      // 		<< std::hex << p_vaddr << std::dec << " of memsz "
      // 		<< p_memsz << " and filesz "
      // 		<< p_filesz
      // 		<< " end virtual address "
      // 		<< std::hex
      // 		<< (p_vaddr + p_memsz)
      // 		<< std::dec
      // 		<< "\n";
      
      
      /* not strictly required, prefault fills with zeros */
      for(int32_t cc = 0; cc < p_memsz; cc++) {
	mem.set<uint8_t>(cc+p_vaddr, 0);
      }
      
      for(int32_t cc = 0; cc < p_filesz; cc++) {
	uint32_t v_addr = cc+p_vaddr;
	mem.set<uint8_t>(v_addr,
			 reinterpret_cast<uint8_t*>(buf + p_offset)[cc]);
      }
    }
    
  }
  /* --user: the Linux ppc32 process entry state static glibc expects */
  if(ms->user_emu) {
    uint32_t phdr = 0;
    ph32 = reinterpret_cast<Elf32_Phdr*>(buf + e_phoff);
    for(int32_t i = 0; i < e_phnum; i++) {
      if(bswap_(ph32[i].p_type) == PT_LOAD and bswap_(ph32[i].p_offset) == 0) {
	phdr = bswap_(ph32[i].p_vaddr) + e_phoff;
      }
    }
    setup_user_stack(ms, fn, phdr, e_phnum, bswap_(eh32->e_entry), hiaddr);
  }
  /* again, stolen from QEMU */
  munmap(buf, s.st_size);
  //exit(-1);
}

/* the initial stack of a Linux ppc32 process: argc, argv, envp, then the aux
 * vector (as the kernel's create_elf_tables: AT_IGNOREPPC pairs and the cache
 * block sizes first), and r1 pointing at argc.  The kernel also passes argc /
 * argv / envp / auxv in r3-r6.  The break starts at the page above the image. */
void setup_user_stack(state_t *ms, const char *fn, uint32_t phdr, uint32_t phnum,
		      uint32_t entry, uint32_t image_end) {
  sparse_mem &mem = ms->mem;
  const uint32_t top = 0xbf000000u;
  uint32_t sp = top;
  auto put_bytes = [&](const void *p, uint32_t n) {
    sp -= n;
    for(uint32_t i = 0; i < n; i++) {
      mem.set<uint8_t>(sp + i, static_cast<const uint8_t *>(p)[i]);
    }
    return sp;
  };
  const char *base = strrchr(fn, '/');
  base = base ? (base + 1) : fn;
  const uint32_t argv0 = put_bytes(base, strlen(base) + 1);
  std::vector<uint32_t> argp(1, argv0);
  for(const std::string &a : ms->args) {
    argp.push_back(put_bytes(a.c_str(), a.size() + 1));
  }
  const uint32_t argc = argp.size();
  const uint32_t platform = put_bytes("ppc", 4);
  uint8_t rnd[16];
  for(uint32_t i = 0; i < 16; i++) {
    rnd[i] = static_cast<uint8_t>(0x5a ^ (i * 37));
  }
  const uint32_t random = put_bytes(rnd, 16);
  const uint32_t aux[][2] = {
    {22, 22}, {22, 22},		/* AT_IGNOREPPC x2 */
    {19, DCBZ_BLOCK}, {20, DCBZ_BLOCK}, {21, 0},	/* AT_{D,I,U}CACHEBSIZE */
    {16, 0x80000000u | 0x08000000u | 0x04000000u},	/* AT_HWCAP: 32-bit, FPU, MMU */
    {6, 4096}, {17, 100},		/* AT_PAGESZ, AT_CLKTCK */
    {3, phdr}, {4, 32}, {5, phnum},	/* AT_PHDR, AT_PHENT, AT_PHNUM */
    {7, 0}, {8, 0}, {9, entry},	/* AT_BASE, AT_FLAGS, AT_ENTRY */
    {11, 1000}, {12, 1000}, {13, 1000}, {14, 1000}, {23, 0},	/* uid euid gid egid secure */
    {25, random}, {15, platform}, {31, argv0},	/* AT_RANDOM, AT_PLATFORM, AT_EXECFN */
    {0, 0}
  };
  const uint32_t n_aux = sizeof(aux) / sizeof(aux[0]);
  /* argc, argv[], NULL, envp NULL, auxv: 16-byte aligned at argc */
  const uint32_t words = argc + 3 + 2 * n_aux;
  sp = (sp - 4 * words) & ~15u;
  const uint32_t argc_at = sp;
  uint32_t w = sp;
  auto put_word = [&](uint32_t v) {
    mem.set<uint32_t>(w, bswap_(v));
    w += 4;
  };
  put_word(argc);
  for(uint32_t a : argp) {
    put_word(a);
  }
  put_word(0);
  put_word(0);
  for(uint32_t i = 0; i < n_aux; i++) {
    put_word(aux[i][0]);
    put_word(aux[i][1]);
  }
  ms->gpr(1) = argc_at;
  ms->gpr(3) = argc;
  ms->gpr(4) = argc_at + 4;
  ms->gpr(5) = argc_at + 8 + 4 * argc;
  ms->gpr(6) = argc_at + 12 + 4 * argc;
  ms->gpr(7) = 0;
  ms->brk_base = (image_end + 4095) & ~4095u;
  ms->brk_cur = ms->brk_base;
}


bool for_each_elf_segment(const char *fn,
			  const std::function<void(uint32_t, const uint8_t *, uint32_t, uint32_t)> &f,
			  uint32_t *entry, uint64_t *total) {
  int fd = open(fn, O_RDONLY);
  if(fd < 0) {
    return false;
  }
  struct stat st;
  if(fstat(fd, &st) < 0 or static_cast<size_t>(st.st_size) < sizeof(Elf32_Ehdr)) {
    close(fd);
    return false;
  }
  const uint8_t *buf = static_cast<const uint8_t *>(mmap(nullptr, st.st_size, PROT_READ, MAP_PRIVATE, fd, 0));
  close(fd);
  if(buf == MAP_FAILED) {
    return false;
  }
  const Elf32_Ehdr *eh = reinterpret_cast<const Elf32_Ehdr *>(buf);
  bool ok = checkElf(eh) and check32Bit(eh) and checkBigEndian(eh) and
    (bswap_(eh->e_machine) == 20);
  if(ok) {
    *entry = bswap_(eh->e_entry);
    *total = 0;
    const Elf32_Phdr *ph = reinterpret_cast<const Elf32_Phdr *>(buf + bswap_(eh->e_phoff));
    for(uint32_t i = 0; i < bswap_(eh->e_phnum); i++, ph++) {
      if(bswap_(ph->p_type) != PT_LOAD) {
	continue;
      }
      uint32_t memsz = bswap_(ph->p_memsz);
      f(bswap_(ph->p_vaddr), buf + bswap_(ph->p_offset), bswap_(ph->p_filesz), memsz);
      *total += memsz;
    }
  }
  munmap(const_cast<uint8_t *>(buf), st.st_size);
  return ok;
}
