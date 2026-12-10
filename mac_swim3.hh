#ifndef __MAC_SWIM3_HH__
#define __MAC_SWIM3_HH__

#include <cstdint>
#include "mac_board.hh"

/* ppc_iss --mac: SWIM3 (Grand Central subdevice 5) with an empty SuperDrive,
 * DingusPPC's Swim3Ctrl and MacSuperDrive.  No disk images yet: a disk
 * access (GO) is reported, not modeled. */
class mac_swim3_t {
public:
  mac_swim3_t(mac_board_t *b, uint32_t irq_bit) : board(b), irq_bit(irq_bit) {}
  uint8_t read(uint8_t reg);
  void write(uint8_t reg, uint8_t v);
private:
  mac_board_t *board;
  uint32_t irq_bit;
  uint8_t setup_reg = 0, mode_reg = 0, int_flags = 0, int_mask = 0, error = 0;
  uint8_t step_count = 0, xfer_cnt = 0, first_sec = 0xff;
  uint8_t cur_track = 0xff, cur_sector = 0x7f, format = 0, gap_size = 0, pram = 0;
  uint8_t timer_val = 0, phase_lines = 0, rd_line = 0, irq = 0;
  uint64_t one_us_timer_start = 0;
  mac_timer_t one_us_timer, step_timer;
  /* the drive (MacSuperDrive): empty, its uninitialized fields zero */
  uint8_t eject_latch = 0, motor_stat = 0, drive_mode = 1, is_ready = 0;
  uint8_t media_kind = 1, wr_protect = 0;
  int step_dir = 0, cur_head = 0, drv_track = 0, num_tracks = 0;
  void update_irq();
  void do_step();
  void start_stepping();
  void stop_stepping();
  void init_timer(uint8_t v);
  uint8_t calc_timer_val();
  void drive_command(uint8_t addr, uint8_t v);
  uint8_t drive_status(uint8_t addr);
};

#endif
