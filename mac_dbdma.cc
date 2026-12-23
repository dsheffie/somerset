/* mac_dbdma.cc: a DBDMA channel for ppc_iss --mac (mac_board.hh), ported from
 * DingusPPC's DMAChannel so the guest sees the same status at the same
 * instruction.  Descriptors are 16 bytes, little-endian: req_count, cmd_bits,
 * cmd_key (command << 4 | key), address, cmd_arg, res_count, xfer_stat. */
#include <cstdio>
#include <cstdlib>
#include <algorithm>
#include <vector>
#include "mac_board.hh"
#include "mac_scsi.hh"

#define CH_STAT_BT     0x0100u
#define CH_STAT_ACTIVE 0x0400u
#define CH_STAT_DEAD   0x0800u
#define CH_STAT_WAKE   0x1000u
#define CH_STAT_FLUSH  0x2000u
#define CH_STAT_PAUSE  0x4000u
#define CH_STAT_RUN    0x8000u

enum {
  OUTPUT_MORE = 0, OUTPUT_LAST = 1, INPUT_MORE = 2, INPUT_LAST = 3,
  STORE_QUAD = 4, LOAD_QUAD = 5, NOP = 6, STOP = 7
};

static uint16_t rd16(mac_board_t *b, uint32_t a) {
  return static_cast<uint16_t>(b->dma_rd8(a) | (b->dma_rd8(a + 1) << 8));
}
static uint32_t rd32(mac_board_t *b, uint32_t a) {
  return rd16(b, a) | (static_cast<uint32_t>(rd16(b, a + 2)) << 16);
}
static void wr16(mac_board_t *b, uint32_t a, uint16_t v) {
  b->dma_wr8(a, static_cast<uint8_t>(v));
  b->dma_wr8(a + 1, static_cast<uint8_t>(v >> 8));
}
static void wr32(mac_board_t *b, uint32_t a, uint32_t v) {
  wr16(b, a, static_cast<uint16_t>(v));
  wr16(b, a + 2, static_cast<uint16_t>(v >> 16));
}

/* the RTL testbench: wait (retrying every microsecond) until the range is
 * snooped clean; never in the ISS */
bool mac_dbdma_t::snoop_wait(uint32_t a, uint32_t len) {
  if(board->dma_rd_ready(a, len)) {
    snoop_waiting = false;
    return false;
  }
  snoop_waiting = true;
  if(not snoop_timer.active) {
    board->add_oneshot(snoop_timer, 1000, [this]() {
	if(cmd_in_progress) {
	  xfer_retry();
	}
	else {
	  interpret_until_blocked();
	}
      });
  }
  return true;
}

void mac_dbdma_t::interpret_cmd() {
  if(cmd_in_progress) {
    if(queue_len) {
      return;
    }
    finish_cmd();
    /* still in progress: its w (wait) condition holds, so the channel stalls
     * on this command until a status change (reg_write) -- DEVIATION from
     * DingusPPC, whose interpret_cmd refetches and reruns the command: an
     * OUTPUT with w set (Rhapsody's MaceEnet transmit) recursed until the
     * host stack overflowed */
    if(cmd_in_progress) {
      return;
    }
  }
  if(snoop_wait(cmd_ptr, 16)) {
    return;
  }
  cur_addr = cmd_ptr;
  cur_writable = board->dma_writable(cmd_ptr);
  const uint16_t req_count = rd16(board, cur_addr);
  const uint8_t cmd_key = board->dma_rd8(cur_addr + 3);
  ch_stat &= ~CH_STAT_WAKE;
  cur_cmd = cmd_key >> 4;
  switch(cur_cmd)
    {
    case OUTPUT_MORE: case OUTPUT_LAST: case INPUT_MORE: case INPUT_LAST:
      if(cmd_key & 7) {
	fprintf(stderr, "MAC: DBDMA key > 0 not implemented\n");
	break;
      }
      if(req_count) {
	queue_addr = rd32(board, cur_addr + 4);
	res_count = req_count;
	queue_len = req_count;
	cmd_in_progress = true;
	/* no device: the data waits (DingusPPC's xfer_to/from_device with no
	 * dev_obj return at once) */
	if(cur_cmd == OUTPUT_MORE or cur_cmd == OUTPUT_LAST) {
	  xfer_to_device();
	}
	else {
	  xfer_from_device();
	}
      }
      else {
	queue_len = 0;
	res_count = 0;
	finish_cmd();
      }
      break;
    case STORE_QUAD:
      xfer_quad(true);
      break;
    case LOAD_QUAD:
      xfer_quad(false);
      break;
    case NOP:
      finish_cmd();
      break;
    case STOP:
      ch_stat &= ~CH_STAT_ACTIVE;
      cmd_in_progress = false;
      finish_cmd();
      break;
    default:
      fprintf(stderr, "MAC: DBDMA unsupported command %x\n", cur_cmd);
      ch_stat |= CH_STAT_DEAD;
      ch_stat &= ~CH_STAT_ACTIVE;
      break;
    }
}

void mac_dbdma_t::interpret_until_blocked() {
  while(is_active()) {
    interpret_cmd();
    if(cmd_in_progress or snoop_waiting) {
      break;
    }
  }
}

void mac_dbdma_t::update_cmd() {
  if(cur_writable) {
    if(cur_cmd < STOP) {
      wr16(board, cur_addr + 14, static_cast<uint16_t>(ch_stat | CH_STAT_ACTIVE));
    }
    if(cur_cmd < NOP) {
      wr16(board, cur_addr + 12, res_count);
    }
  }
  ch_stat &= ~(CH_STAT_FLUSH | CH_STAT_BT);
}

/* the condition of a wait / branch / interrupt field: 3 always, 1 if the
 * selected status bits match, 2 if they do not */
static bool sel_cond(uint8_t field, uint16_t stat, uint32_t sel) {
  if(field == 3) {
    return true;
  }
  const uint16_t mask = static_cast<uint16_t>(sel >> 16);
  const bool c = (stat & mask) == (sel & mask);
  return (field == 2) ? not c : c;
}

static const bool g_dbdma_dbg = getenv("SCSI_DBG") != nullptr;

void mac_dbdma_t::finish_cmd() {
  bool branch_taken = false;
  const uint8_t cmd_bits = board->dma_rd8(cur_addr + 2);
  if(g_dbdma_dbg and irq_bit == 1u) {
    fprintf(stderr, "SCSI: %llu DBDMA curio finish cmd %u at %08x res %u stat %04x in_prog %d\n",
	    static_cast<unsigned long long>(board->now()), cur_cmd, cur_addr, res_count, ch_stat, cmd_in_progress ? 1 : 0);
  }
  if(cur_cmd < STOP) {
    if((cmd_bits & 3) and sel_cond(cmd_bits & 3, ch_stat, wait_select)) {
      return;   /* wait */
    }
    ch_stat &= ~CH_STAT_BT;
    if((cmd_bits & 0xc) and sel_cond((cmd_bits >> 2) & 3, ch_stat, branch_select)) {
      cmd_ptr = rd32(board, cur_addr + 8);
      branch_taken = true;
      ch_stat |= CH_STAT_BT;
    }
  }
  update_cmd();
  if(cur_cmd < STOP and not branch_taken) {
    cmd_ptr += 16;
  }
  if(cur_cmd < STOP) {
    update_irq(cmd_bits);
  }
  cmd_in_progress = false;
}

void mac_dbdma_t::xfer_quad(bool store) {
  uint32_t addr = rd32(board, cur_addr + 4);
  const uint16_t req_count = rd16(board, cur_addr);
  const uint32_t arg = rd32(board, cur_addr + 8);
  const uint32_t size = (req_count & 4) ? 4 : (req_count & 2) ? 2 : 1;
  res_count = req_count;
  addr &= ~(size - 1);
  if(store) {
    if(board->dma_writable(addr)) {
      for(uint32_t i = 0; i < size; i++) {
	board->dma_wr8(addr + i, static_cast<uint8_t>(arg >> (8 * i)));
      }
    }
    else {
      /* a device register (dbdma.cpp: the MMIO write gets the argument
       * byte-swapped to the CPU's view).  Rhapsody's MESH driver issues MESH
       * commands from a channel program this way */
      const uint32_t v = (size == 4) ? __builtin_bswap32(arg) :
	(size == 2) ? __builtin_bswap16(static_cast<uint16_t>(arg)) : (arg & 0xffu);
      board->st(addr, size, v);
    }
  }
  else {
    uint32_t v = 0;
    if(board->dma_writable(addr)) {
      for(uint32_t i = 0; i < size; i++) {
	v |= static_cast<uint32_t>(board->dma_rd8(addr + i)) << (8 * i);
      }
    }
    else {
      /* a device register, as dbdma.cpp: the MMIO read's value unswapped */
      v = static_cast<uint32_t>(board->ld(addr, size));
    }
    if(cur_writable) {
      wr32(board, cur_addr + 8, v);
    }
  }
  finish_cmd();
}

void mac_dbdma_t::update_irq(uint8_t cmd_bits) {
  if(cur_cmd < STOP and (cmd_bits & 0x30) and sel_cond((cmd_bits >> 4) & 3, ch_stat, int_select)) {
    if(not interrupt_timer.active) {
      board->add_timer(interrupt_timer, 0, 0, [this]() {
	  board->gc_irq(irq_bit, true);
	});
    }
  }
}

void mac_dbdma_t::start() {
  if(ch_stat & CH_STAT_PAUSE) {
    ch_stat &= ~CH_STAT_ACTIVE;
    return;
  }
  queue_len = 0;
  cmd_in_progress = false;
  if(start_cb) {
    start_cb();
  }
  interpret_until_blocked();
}

bool mac_dbdma_t::pull(uint32_t len) {
  return pull_to(nullptr, len) != 0;
}

uint32_t mac_dbdma_t::pull_to(uint8_t *buf, uint32_t len) {
  if(not is_active()) {
    return 0;
  }
  interpret_until_blocked();
  if(queue_len) {
    const uint32_t n = (queue_len >= len) ? len : queue_len;
    if(buf) {
      for(uint32_t i = 0; i < n; i++) {
        buf[i] = board->dma_rd8(queue_addr + i);
      }
    }
    queue_addr += n;
    queue_len -= n;
    res_count = static_cast<uint16_t>(res_count - n);
    return n;
  }
  return 0;
}

uint32_t mac_dbdma_t::reg_read(uint32_t off, uint32_t size) {
  uint32_t r = 0;
  switch(off & ~3u)
    {
    case 0x00: r = 0; break;
    case 0x04: r = ch_stat; break;
    case 0x0c: r = cmd_ptr; break;
    case 0x10: r = int_select; break;
    case 0x14: r = branch_select; break;
    case 0x18: r = wait_select; break;
    default:
      fprintf(stderr, "MAC: DBDMA read of register %02x\n", off);
      break;
    }
  return dbdma_reg_lanes(r, off, size);
}

void mac_dbdma_t::reg_write(uint32_t off, uint32_t size, uint32_t v) {
  if(size != 4) {
    fprintf(stderr, "MAC: DBDMA %u byte register write\n", size);
    return;
  }
  v = __builtin_bswap32(v);
  switch(off)
    {
    case 0x00: {
      const uint16_t mask = static_cast<uint16_t>(v >> 16);
      const uint16_t data = static_cast<uint16_t>(v);
      if(mask & 0xff) {
	ch_stat = static_cast<uint16_t>((ch_stat & ~(mask & 0xff)) | (data & mask & 0xff));
	/* a command stalled on its wait condition may now go on */
	if(is_active() and cmd_in_progress and queue_len == 0 and not (ch_stat & CH_STAT_PAUSE)) {
	  interpret_until_blocked();
	}
      }
      if(mask & CH_STAT_FLUSH) {
	if((data & CH_STAT_FLUSH) and (cur_cmd == INPUT_MORE or cur_cmd == INPUT_LAST) and is_active()) {
	  ch_stat |= CH_STAT_FLUSH;
	  update_cmd();
	}
	ch_stat &= ~CH_STAT_FLUSH;
      }
      if(mask & CH_STAT_RUN) {
	if(data & CH_STAT_RUN) {
	  if((mask & CH_STAT_PAUSE) and not (data & CH_STAT_PAUSE)) {
	    ch_stat &= ~CH_STAT_PAUSE;
	  }
	  if(not (ch_stat & CH_STAT_ACTIVE)) {
	    ch_stat |= CH_STAT_ACTIVE | CH_STAT_RUN;
	    start();
	  }
	}
	else {
	  if(ch_stat & CH_STAT_ACTIVE) {
	    if(stop_cb) {
	      stop_cb();
	    }
	    update_irq(board->dma_rd8(cur_addr + 2));
	    cmd_in_progress = false;
	  }
	  ch_stat &= ~(CH_STAT_RUN | CH_STAT_ACTIVE | CH_STAT_DEAD);
	}
      }
      else if(mask & CH_STAT_PAUSE) {
	if(data & CH_STAT_PAUSE) {
	  if(ch_stat & CH_STAT_ACTIVE) {
	    if(stop_cb) {
	      stop_cb();
	    }
	    is_paused = true;
	  }
	  ch_stat |= CH_STAT_PAUSE;
	  ch_stat &= ~CH_STAT_ACTIVE;
	}
	else {
	  ch_stat &= ~CH_STAT_PAUSE;
	  if(not (ch_stat & CH_STAT_ACTIVE) and is_paused) {
	    is_paused = false;
	    ch_stat |= CH_STAT_ACTIVE;
	    interpret_until_blocked();   /* resume: PAUSE is clear */
	  }
	}
      }
      else if(mask & CH_STAT_WAKE) {
	if((data & CH_STAT_WAKE) and not (ch_stat & CH_STAT_ACTIVE)) {
	  ch_stat |= CH_STAT_ACTIVE;
	  if(not (ch_stat & CH_STAT_PAUSE)) {
	    interpret_until_blocked();
	  }
	}
      }
      break;
    }
    case 0x04:
    case 0x08:
      break;
    case 0x0c:
      if(not (ch_stat & CH_STAT_ACTIVE)) {
	cmd_ptr = v;
      }
      break;
    case 0x10: int_select = v & 0xff00ffu; break;
    case 0x14: branch_select = v & 0xff00ffu; break;
    case 0x18: wait_select = v & 0xff00ffu; break;
    default:
      fprintf(stderr, "MAC: DBDMA write of register %02x\n", off);
      break;
    }
}

/* DingusPPC's xfer_from_device / xfer_to_device: the device moves what it
 * can of the queued buffer; the guest's memory goes through a copy */
void mac_dbdma_t::xfer_from_device() {
  if(dev == nullptr) {
    return;
  }
  xfer_dir = 2;
  /* only what the device delivered goes back (DingusPPC copies the whole
   * buffer out and back: the same bytes, but under the RTL testbench the
   * untouched ones would land over the CPU's newer data) */
  const uint32_t n = std::min(queue_len, static_cast<uint32_t>(dev->dma_max()));
  std::vector<uint8_t> buf(n);
  const uint32_t addr = queue_addr;
  const int got = dev->xfer_from(buf.data(), static_cast<int>(n));
  for(uint32_t i = 0; i < static_cast<uint32_t>(got > 0 ? got : 0); i++) {
    board->dma_wr8(addr + i, buf[i]);
  }
  if(g_dbdma_dbg and irq_bit == 1u and got > 0) {
    uint32_t ck = 0;
    for(int i = 0; i < got; i++) {
      ck = ck * 31 + buf[i];
    }
    fprintf(stderr, "SCSI: DBDMA curio store %08x len %d ck %08x\n", addr, got, ck);
  }
  queue_addr += got;
  res_count = static_cast<uint16_t>(res_count - got);
  queue_len -= got;
  if(not queue_len) {
    finish_cmd();
  }
  else if(got and dev->dma_max() > 0xffff) {   /* (a FIFO gives what it has) */
    fprintf(stderr, "MAC: DBDMA got unexpected amount of data in xfer_from_device\n");
  }
  interpret_until_blocked();
}

void mac_dbdma_t::xfer_to_device() {
  if(dev == nullptr) {
    return;
  }
  xfer_dir = 1;
  if(snoop_wait(queue_addr, queue_len)) {
    return;
  }
  const uint32_t n = std::min(queue_len, static_cast<uint32_t>(dev->dma_max()));
  std::vector<uint8_t> buf(n);
  for(uint32_t i = 0; i < n; i++) {
    buf[i] = board->dma_rd8(queue_addr + i);
  }
  const int got = dev->xfer_to(buf.data(), static_cast<int>(n));
  queue_addr += got;
  res_count = static_cast<uint16_t>(res_count - got);
  queue_len -= got;
  if(not queue_len) {
    finish_cmd();
  }
  interpret_until_blocked();
}

void mac_dbdma_t::xfer_retry() {
  if(xfer_dir == 0) {
    return;
  }
  if(xfer_dir == 2) {
    xfer_from_device();
  }
  else {
    xfer_to_device();
  }
}
