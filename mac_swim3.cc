/* mac_swim3.cc: SWIM3 and an empty SuperDrive (mac_swim3.hh), DingusPPC's
 * swim3.cpp / superdrive.cpp. */
#include <cstdio>
#include "mac_swim3.hh"

enum {
  SWIM3_INT_ENA = 0x01, SWIM3_DRIVE_1 = 0x02, SWIM3_GO = 0x08, SWIM3_WR_MODE = 0x10,
  SWIM3_HEAD_SELECT = 0x20, SWIM3_GO_STEP = 0x80
};
enum {
  INT_TIMER_DONE = 0x01, INT_STEP_DONE = 0x02
};
static const uint64_t NS_PER_USEC = 1000;

uint8_t mac_swim3_t::read(uint8_t reg) {
  switch(reg)
    {
    case 1:
      return calc_timer_val();
    case 2: {
      const uint8_t e = error;
      error = 0;
      return e;
    }
    case 4:
      return phase_lines;
    case 5:
      return setup_reg;
    case 6:
      return mode_reg;
    case 7:
      if(mode_reg & SWIM3_DRIVE_1) {
	const uint8_t a = static_cast<uint8_t>(((mode_reg & SWIM3_HEAD_SELECT) >> 2) | (phase_lines & 7));
	const uint8_t rd = drive_status(a) & 1;
	return static_cast<uint8_t>((rd << 2) | (rd << 3));
      }
      return 0xc;
    case 8: {
      const uint8_t f = int_flags;
      int_flags = 0;
      update_irq();
      return f;
    }
    case 9: return step_count;
    case 10: return cur_track;
    case 11: return cur_sector;
    case 12: return format;
    case 13: return first_sec;
    case 14: return xfer_cnt;
    case 15: return int_mask;
    default:
      return 0;
    }
}

void mac_swim3_t::write(uint8_t reg, uint8_t v) {
  switch(reg)
    {
    case 1:
      init_timer(v);
      break;
    case 3:
      pram = v;
      break;
    case 4:
      phase_lines = v & 0xf;
      if(phase_lines & 8) {
	if(mode_reg & SWIM3_DRIVE_1) {
	  drive_command(static_cast<uint8_t>(((mode_reg & SWIM3_HEAD_SELECT) >> 3) | (phase_lines & 3)),
			(v >> 2) & 1);
	}
      }
      else if(phase_lines == 4 and (mode_reg & SWIM3_DRIVE_1)) {
	rd_line = drive_status(static_cast<uint8_t>(((mode_reg & SWIM3_HEAD_SELECT) >> 2) | (phase_lines & 7))) & 1;
      }
      break;
    case 5:
      setup_reg = v;
      break;
    case 6:
      if((mode_reg & v) & (SWIM3_GO | SWIM3_GO_STEP)) {
	if(v & SWIM3_GO_STEP) {
	  stop_stepping();
	}
	/* stop_disk_access: no access timer ever runs (no disk) */
      }
      mode_reg &= ~v;
      break;
    case 7:
      if((mode_reg ^ v) & (SWIM3_GO | SWIM3_GO_STEP)) {
	if(v & SWIM3_GO_STEP) {
	  start_stepping();
	}
	else if(not (mode_reg & SWIM3_GO) and not (mode_reg & SWIM3_GO_STEP) and not (mode_reg & SWIM3_WR_MODE)) {
	  fprintf(stderr, "MAC: SWIM3 disk access with no disk not modeled\n");
	}
      }
      mode_reg |= v;
      break;
    case 9: step_count = v; break;
    case 12: gap_size = v; break;
    case 13: first_sec = v; break;
    case 14: xfer_cnt = v; break;
    case 15: int_mask = v; break;
    default:
      break;
    }
}

void mac_swim3_t::update_irq() {
  if(mode_reg & SWIM3_INT_ENA) {
    const uint8_t n = (int_flags & int_mask) ? 1 : 0;
    if(n != irq) {
      irq = n;
      board->gc_irq(irq_bit, n != 0);
    }
  }
}

void mac_swim3_t::do_step() {
  if((mode_reg & SWIM3_GO_STEP) and step_count) {
    drive_command(1, 0);
    if(--step_count == 0) {
      if(step_timer.active) {
	stop_stepping();
      }
      int_flags |= INT_STEP_DONE;
      update_irq();
    }
  }
}

void mac_swim3_t::start_stepping() {
  if(not step_count) {
    return;
  }
  if((mode_reg & SWIM3_GO_STEP) or step_timer.active) {
    return;
  }
  if(mode_reg & SWIM3_GO) {
    return;
  }
  if((((mode_reg & SWIM3_HEAD_SELECT) >> 3) | (phase_lines & 3)) != 1) {
    return;
  }
  mode_reg |= SWIM3_GO_STEP;
  if(step_count > 1) {
    board->add_timer(step_timer, board->now() + 80 * NS_PER_USEC, 80 * NS_PER_USEC, [this]() {
	do_step();
      });
  }
  do_step();
}

void mac_swim3_t::stop_stepping() {
  if(step_timer.active) {
    board->cancel_timer(step_timer);
  }
  step_count = 0;
}

void mac_swim3_t::init_timer(uint8_t v) {
  timer_val = v;
  if(not timer_val) {
    one_us_timer_start = 0;
    return;
  }
  one_us_timer_start = board->now();
  board->add_oneshot(one_us_timer, static_cast<uint64_t>(timer_val) * NS_PER_USEC, [this]() {
      timer_val = 0;
      int_flags |= INT_TIMER_DONE;
      update_irq();
    });
}

uint8_t mac_swim3_t::calc_timer_val() {
  if(not timer_val) {
    return 0;
  }
  const uint64_t us = (board->now() - one_us_timer_start) / NS_PER_USEC;
  if(us > timer_val) {
    return 0;
  }
  return static_cast<uint8_t>(timer_val - us);
}

/* ---- the drive ---- */
void mac_swim3_t::drive_command(uint8_t addr, uint8_t v) {
  switch(addr)
    {
    case 0:
      step_dir = v ? -1 : 1;
      break;
    case 1:
      if(not v) {
	drv_track += step_dir;
	if(drv_track < 0) {
	  drv_track = 0;
	}
	else if(drv_track >= num_tracks) {
	  drv_track = num_tracks - 1;
	}
      }
      break;
    case 2:
      /* set_motor_stat: is_ready follows has_disk (0) when it starts */
      if(motor_stat != (v ^ 1)) {
	motor_stat = v ^ 1;
	if(motor_stat) {
	  is_ready = 0;
	}
      }
      break;
    case 3:
      if(v) {
	eject_latch = 1;
	media_kind = 1;
	motor_stat = 0;
	drv_track = 0;
	is_ready = 0;
	drive_mode = 1;
      }
      break;
    case 4:
      if(v) {
	eject_latch = 0;
      }
      break;
    case 5:
      if(drive_mode != (v ^ 1)) {
	drive_mode = v ^ 1;
	is_ready = 1;
      }
      break;
    default:
      break;
    }
}

uint8_t mac_swim3_t::drive_status(uint8_t addr) {
  switch(addr)
    {
    case 0x1: return 1;
    case 0x2: return motor_stat ^ 1;
    case 0x3: return eject_latch;
    case 0x4: cur_head = 0; return 0;
    case 0x5: return 1;
    case 0x6: return 1;
    case 0x7: return 0;
    case 0x8: return 1;   /* no disk (active low) */
    case 0x9: return wr_protect ^ 1;
    case 0xa: return drv_track != 0;
    case 0xc: cur_head = 1; return 1;
    case 0xd: return drive_mode;
    case 0xe: return is_ready ^ 1;
    case 0xf: return media_kind ^ 1;
    default: return 0;
    }
}
