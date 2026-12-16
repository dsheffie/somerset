#include <cstdio>
#include <cstring>
#include <cstdlib>
#include <algorithm>
#include <unistd.h>
#include <sys/socket.h>
#include <netinet/in.h>
#include <netinet/tcp.h>
#include <arpa/inet.h>

#include "gdb_stub.hh"
#include "interpret.hh"

/* gdb's register numbers for powerpc:common (power-core + power-fpu), then
 * the OEA registers an OS debug needs (a feature of our own: gdb shows them
 * as plain registers, "info registers srr0") */
enum {
  GR_F0 = 32, GR_PC = 64, GR_MSR, GR_CR, GR_LR, GR_CTR, GR_XER, GR_FPSCR,
  GR_SRR0, GR_SRR1, GR_DAR, GR_DSISR, GR_SPRG0, GR_SPRG1, GR_SPRG2, GR_SPRG3, GR_SDR1,
  GR_N
};
static const char *g_oea_names[] = {
  "srr0", "srr1", "dar", "dsisr", "sprg0", "sprg1", "sprg2", "sprg3", "sdr1"
};

static const char *g_hex = "0123456789abcdef";

static std::string hex_be(uint64_t v, int bytes) {
  std::string out;
  for(int i = bytes - 1; i >= 0; i--) {
    const uint8_t b = static_cast<uint8_t>(v >> (8 * i));
    out += g_hex[b >> 4];
    out += g_hex[b & 15];
  }
  return out;
}

static int hex_nib(char c) {
  if(c >= '0' and c <= '9') {
    return c - '0';
  }
  if(c >= 'a' and c <= 'f') {
    return c - 'a' + 10;
  }
  if(c >= 'A' and c <= 'F') {
    return c - 'A' + 10;
  }
  return -1;
}

/* a big-endian value of 'bytes' bytes from hex; *end = past it */
static uint64_t parse_be(const char *p, int bytes, const char **end) {
  uint64_t v = 0;
  for(int i = 0; i < 2 * bytes and hex_nib(p[i]) >= 0; i++) {
    v = (v << 4) | static_cast<uint64_t>(hex_nib(p[i]));
  }
  if(end) {
    *end = p + 2 * bytes;
  }
  return v;
}

/* a hex number of any length (addresses, lengths) */
static uint32_t parse_num(const char *p, const char **end) {
  uint32_t v = 0;
  while(hex_nib(*p) >= 0) {
    v = (v << 4) | static_cast<uint32_t>(hex_nib(*p));
    p++;
  }
  if(end) {
    *end = p;
  }
  return v;
}

static std::string target_xml() {
  std::string x =
    "<?xml version=\"1.0\"?><!DOCTYPE target SYSTEM \"gdb-target.dtd\">"
    "<target version=\"1.0\"><architecture>powerpc:common</architecture>"
    "<feature name=\"org.gnu.gdb.power.core\">";
  for(int r = 0; r < 32; r++) {
    x += "<reg name=\"r" + std::to_string(r) + "\" bitsize=\"32\" type=\"uint32\" regnum=\"" +
      std::to_string(r) + "\"/>";
  }
  x += "<reg name=\"pc\" bitsize=\"32\" type=\"code_ptr\" regnum=\"64\"/>"
    "<reg name=\"msr\" bitsize=\"32\" type=\"uint32\"/>"
    "<reg name=\"cr\" bitsize=\"32\" type=\"uint32\"/>"
    "<reg name=\"lr\" bitsize=\"32\" type=\"code_ptr\"/>"
    "<reg name=\"ctr\" bitsize=\"32\" type=\"uint32\"/>"
    "<reg name=\"xer\" bitsize=\"32\" type=\"uint32\"/>"
    "</feature><feature name=\"org.gnu.gdb.power.fpu\">";
  for(int r = 0; r < 32; r++) {
    x += "<reg name=\"f" + std::to_string(r) + "\" bitsize=\"64\" type=\"ieee_double\" regnum=\"" +
      std::to_string(GR_F0 + r) + "\"/>";
  }
  x += "<reg name=\"fpscr\" bitsize=\"32\" group=\"float\" regnum=\"70\"/></feature>"
    "<feature name=\"org.somerset.power.oea\">";
  for(int r = GR_SRR0; r < GR_N; r++) {
    x += std::string("<reg name=\"") + g_oea_names[r - GR_SRR0] + "\" bitsize=\"32\" type=\"uint32\" regnum=\"" +
      std::to_string(r) + "\"/>";
  }
  x += "</feature></target>";
  return x;
}

gdb_stub_t::gdb_stub_t(state_t *s, int port) : s(s) {
  listen_fd = socket(AF_INET, SOCK_STREAM, 0);
  const int one = 1;
  setsockopt(listen_fd, SOL_SOCKET, SO_REUSEADDR, &one, sizeof(one));
  sockaddr_in a;
  memset(&a, 0, sizeof(a));
  a.sin_family = AF_INET;
  a.sin_addr.s_addr = htonl(INADDR_LOOPBACK);   /* this machine only */
  a.sin_port = htons(static_cast<uint16_t>(port));
  if(bind(listen_fd, reinterpret_cast<sockaddr *>(&a), sizeof(a)) != 0 or listen(listen_fd, 1) != 0) {
    perror("ISS: gdb socket");
    exit(1);
  }
  fprintf(stderr, "ISS: waiting for gdb on 127.0.0.1:%d\n", port);
  fd = accept(listen_fd, nullptr, nullptr);
  if(fd < 0) {
    perror("ISS: gdb accept");
    exit(1);
  }
  /* one connection: free the port (a detached ISS that runs on holds it no more) */
  close(listen_fd);
  listen_fd = -1;
  setsockopt(fd, IPPROTO_TCP, TCP_NODELAY, &one, sizeof(one));
  fprintf(stderr, "ISS: gdb attached\n");
  stepping = true;   /* stop before the first instruction */
}

gdb_stub_t::~gdb_stub_t() {
  close_conn();
  if(listen_fd >= 0) {
    close(listen_fd);
  }
}

void gdb_stub_t::close_conn() {
  if(fd >= 0) {
    close(fd);
    fd = -1;
  }
  bps.clear();
  stepping = false;
}

bool gdb_stub_t::check_slow(uint32_t pc) {
  if(fd < 0) {
    return false;
  }
  if(stepping) {
    stop_sig = 5;
    return true;
  }
  if(std::find(bps.begin(), bps.end(), pc) != bps.end()) {
    stop_sig = 5;
    return true;
  }
  if((poll_ctr & POLL_MASK) == 0 and interrupted()) {
    stop_sig = 2;
    return true;
  }
  return false;
}

/* gdb sends a bare 0x03 for ^C while the target runs */
bool gdb_stub_t::interrupted() {
  uint8_t c = 0;
  const ssize_t n = recv(fd, &c, 1, MSG_DONTWAIT);
  if(n == 0) {
    fprintf(stderr, "ISS: gdb went away; running on\n");
    close_conn();
    return false;
  }
  return n == 1 and c == 0x03;
}

/* $body#cs, acked with + */
bool gdb_stub_t::get_packet(std::string &pkt) {
  char c = 0;
  while(true) {
    if(recv(fd, &c, 1, 0) != 1) {
      return false;
    }
    if(c == '$') {
      break;
    }
  }
  pkt.clear();
  while(true) {
    if(recv(fd, &c, 1, 0) != 1) {
      return false;
    }
    if(c == '#') {
      break;
    }
    pkt += c;
  }
  char cs[2];
  if(recv(fd, cs, 2, MSG_WAITALL) != 2) {
    return false;
  }
  return send(fd, "+", 1, 0) == 1;
}

void gdb_stub_t::put_packet(const std::string &body) {
  uint8_t sum = 0;
  for(char c : body) {
    sum = static_cast<uint8_t>(sum + static_cast<uint8_t>(c));
  }
  const std::string out = "$" + body + "#" + hex_be(sum, 1);
  for(int tries = 0; tries < 3; tries++) {
    if(send(fd, out.data(), out.size(), 0) != static_cast<ssize_t>(out.size())) {
      return;
    }
    char ack = 0;
    if(recv(fd, &ack, 1, 0) != 1 or ack == '+') {
      return;
    }
  }
}

std::string gdb_stub_t::read_reg(int n) {
  if(n < 32) {
    return hex_be(s->gpr(n), 4);
  }
  if(n < GR_PC) {
    return hex_be(s->f[n - GR_F0], 8);
  }
  switch(n)
    {
    case GR_PC:    return hex_be(s->pc, 4);
    case GR_MSR:   return hex_be(s->msr, 4);
    case GR_CR:    return hex_be(s->get_cr(), 4);
    case GR_LR:    return hex_be(s->r[AR_LR], 4);
    case GR_CTR:   return hex_be(s->r[AR_CTR], 4);
    case GR_XER:   return hex_be(s->get_xer(), 4);
    case GR_FPSCR: return hex_be(s->fpscr, 4);
    case GR_SRR0:  return hex_be(s->srr0, 4);
    case GR_SRR1:  return hex_be(s->srr1, 4);
    case GR_DAR:   return hex_be(s->dar, 4);
    case GR_DSISR: return hex_be(s->dsisr, 4);
    case GR_SPRG0: case GR_SPRG1: case GR_SPRG2: case GR_SPRG3:
      return hex_be(s->sprg[n - GR_SPRG0], 4);
    case GR_SDR1:  return hex_be(s->sdr1, 4);
    default:       return "";
    }
}

void gdb_stub_t::write_reg(int n, const char *hex) {
  if(n < 32) {
    s->gpr(n) = static_cast<uint32_t>(parse_be(hex, 4, nullptr));
    return;
  }
  if(n < GR_PC) {
    s->f[n - GR_F0] = parse_be(hex, 8, nullptr);
    return;
  }
  const uint32_t v = static_cast<uint32_t>(parse_be(hex, 4, nullptr));
  switch(n)
    {
    case GR_PC:    s->pc = v; break;
    case GR_MSR:   s->msr = v; break;
    case GR_CR:    s->set_cr(v); break;
    case GR_LR:    s->r[AR_LR] = v; break;
    case GR_CTR:   s->r[AR_CTR] = v; break;
    case GR_XER:   s->set_xer(v); break;
    case GR_FPSCR: s->fpscr = v; break;
    case GR_SRR0:  s->srr0 = v; break;
    case GR_SRR1:  s->srr1 = v; break;
    case GR_DAR:   s->dar = v; break;
    case GR_DSISR: s->dsisr = v; break;
    case GR_SPRG0: case GR_SPRG1: case GR_SPRG2: case GR_SPRG3:
      s->sprg[n - GR_SPRG0] = v;
      break;
    case GR_SDR1:  s->sdr1 = v; break;
    default:       break;
    }
}

/* one packet; true: resume the ISS */
bool gdb_stub_t::handle(const std::string &pkt) {
  const char *p = pkt.c_str();
  const char *e = nullptr;
  switch(p[0])
    {
    case '?':
      put_packet("S" + hex_be(stop_sig ? stop_sig : 5, 1));
      return false;
    case 'g': {
      std::string out;
      for(int n = 0; n < GR_N; n++) {
	out += read_reg(n);
      }
      put_packet(out);
      return false;
    }
    case 'G': {
      const char *q = p + 1;
      for(int n = 0; n < GR_N and *q; n++) {
	write_reg(n, q);
	q += (n >= GR_F0 and n < GR_PC) ? 16 : 8;
      }
      put_packet("OK");
      return false;
    }
    case 'p': {
      const std::string r = read_reg(static_cast<int>(parse_num(p + 1, nullptr)));
      put_packet(r.empty() ? "E01" : r);
      return false;
    }
    case 'P': {
      const int n = static_cast<int>(parse_num(p + 1, &e));
      write_reg(n, e + 1);
      put_packet("OK");
      return false;
    }
    case 'm': {
      const uint32_t a = parse_num(p + 1, &e);
      const uint32_t len = parse_num(e + 1, nullptr);
      std::string out;
      for(uint32_t i = 0; i < len; i++) {
	uint8_t b = 0;
	if(not dbg_rd8(s, a + i, b)) {
	  break;
	}
	out += hex_be(b, 1);
      }
      put_packet(out.empty() ? "E01" : out);
      return false;
    }
    case 'M': {
      const uint32_t a = parse_num(p + 1, &e);
      const uint32_t len = parse_num(e + 1, &e);
      const char *d = e + 1;
      bool ok = true;
      for(uint32_t i = 0; i < len and ok; i++) {
	ok = dbg_wr8(s, a + i, static_cast<uint8_t>(parse_be(d + 2 * i, 1, nullptr)));
      }
      put_packet(ok ? "OK" : "E01");
      return false;
    }
    case 'c':
    case 's':
      if(p[1]) {
	s->pc = parse_num(p + 1, nullptr);
      }
      /* the main loop runs the instruction at pc before checking again, so
       * a breakpoint at the resume pc does not stop at once, and a step
       * stops after exactly one */
      stepping = (p[0] == 's');
      return true;
    case 'Z':
    case 'z':
      /* Z0 software / Z1 hardware breakpoint: both a PC to stop at */
      if(p[1] == '0' or p[1] == '1') {
	const uint32_t a = parse_num(p + 3, nullptr);
	auto it = std::find(bps.begin(), bps.end(), a);
	if(p[0] == 'Z' and it == bps.end()) {
	  bps.push_back(a);
	}
	if(p[0] == 'z' and it != bps.end()) {
	  bps.erase(it);
	}
	put_packet("OK");
      }
      else {
	put_packet("");   /* watchpoints: not yet */
      }
      return false;
    case 'k':
      s->brk = true;
      close_conn();
      return true;
    case 'D':
      put_packet("OK");
      close_conn();
      return true;
    case 'H':
    case 'T':
      put_packet("OK");
      return false;
    case 'q':
      if(pkt.compare(0, 10, "qSupported") == 0) {
	put_packet("PacketSize=4000;qXfer:features:read+");
      }
      else if(pkt.compare(0, 31, "qXfer:features:read:target.xml:") == 0) {
	const uint32_t off = parse_num(p + 31, &e);
	const uint32_t len = parse_num(e + 1, nullptr);
	static const std::string xml = target_xml();
	if(off >= xml.size()) {
	  put_packet("l");
	}
	else {
	  const std::string part = xml.substr(off, len);
	  put_packet(((off + part.size() >= xml.size()) ? "l" : "m") + part);
	}
      }
      else if(pkt.compare(0, 6, "qRcmd,") == 0) {
	/* "monitor CMD": hex in, the reply text as one O packet, then OK */
	std::string cmd;
	for(size_t i = 6; i + 1 < pkt.size(); i += 2) {
	  cmd += static_cast<char>(parse_be(p + i, 1, nullptr));
	}
	const std::string text = monitor(cmd);
	std::string out = "O";
	for(char c : text) {
	  out += hex_be(static_cast<uint8_t>(c), 1);
	}
	put_packet(out);
	put_packet("OK");
      }
      else if(pkt == "qAttached") {
	put_packet("1");
      }
      else if(pkt == "qC") {
	put_packet("QC1");
      }
      else if(pkt == "qfThreadInfo") {
	put_packet("m1");
      }
      else if(pkt == "qsThreadInfo") {
	put_packet("l");
      }
      else {
	put_packet("");
      }
      return false;
    default:
      put_packet("");   /* unsupported */
      return false;
    }
}

/* monitor pchist [N]: the last N (default 64, at most 256) pcs, oldest
 * first; an entry is an instruction or an exception taken there */
std::string gdb_stub_t::monitor(const std::string &cmd) {
  char line[96];
  if(cmd == "mmu") {   /* monitor mmu: BATs, segment registers, SDR1 */
    std::string out;
    for(int n = 0; n < 4; n++) {
      snprintf(line, sizeof(line), "ibat%d %08x %08x  dbat%d %08x %08x\n",
               n, s->ibat[n][0], s->ibat[n][1], n, s->dbat[n][0], s->dbat[n][1]);
      out += line;
    }
    for(int n = 0; n < 16; n++) {
      snprintf(line, sizeof(line), "sr%-2d %08x%s", n, s->sr[n], (n & 3) == 3 ? "\n" : "  ");
      out += line;
    }
    snprintf(line, sizeof(line), "sdr1 %08x msr %08x\n", s->sdr1, s->msr);
    return out + line;
  }
  if(cmd.compare(0, 6, "pchist") != 0) {
    return "monitor commands: pchist [N], mmu\n";
  }
  uint64_t n = 64;
  if(cmd.size() > 7) {
    n = strtoull(cmd.c_str() + 7, nullptr, 0);
  }
  n = std::min<uint64_t>(std::min<uint64_t>(n, HIST_N), hist_n);
  std::string out;
  for(uint64_t i = hist_n - n; i < hist_n; i++) {
    snprintf(line, sizeof(line), "%08x\n", hist[i & (HIST_N - 1)]);
    out += line;
  }
  return out;
}

void gdb_stub_t::stopped(int sig) {
  static bool first = true;
  if(sig) {
    stop_sig = sig;
  }
  if(not first) {
    put_packet("S" + hex_be(stop_sig, 1));   /* the reply to gdb's c / s */
  }
  first = false;
  stepping = false;
  std::string pkt;
  while(fd >= 0) {
    if(not get_packet(pkt)) {
      fprintf(stderr, "ISS: gdb went away; running on\n");
      close_conn();
      return;
    }
    if(handle(pkt)) {
      return;
    }
  }
}

void gdb_stub_t::exited(int code) {
  if(fd >= 0) {
    put_packet("W" + hex_be(static_cast<uint8_t>(code), 1));
    close_conn();
  }
}
