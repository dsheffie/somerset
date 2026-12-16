#include <cstdio>
#include "mac_mace.hh"

/* DingusPPC devices/ethernet/mace.cpp (Am79C950 register numbers) */
enum {
  RCV_FIFO = 0, XMIT_FRAME_STAT = 3, XMIT_RETRY_CNT = 4, RCV_FRAME_CTRL = 5,
  RCV_FRAME_STAT = 6, FIFO_FRAME_CNT = 7, INTERRUPT = 8, INTERRUPT_MASK = 9, POLL = 10,
  BIU_CONFIG_CTRL = 11, FIFO_CONFIG = 12, MAC_CONFIG_CTRL = 13, PLS_CONFIG_CTRL = 14,
  PHY_CONFIG_CTRL = 15, CHIP_ID_LO = 16, CHIP_ID_HI = 17, INT_ADDR_CONFIG = 18,
  LOG_ADDR_FLT = 20, PHYS_ADDR = 21, MISSED_PKT_CNT = 24
};
static const uint8_t BIU_SWRST = 1u << 0;
static const uint8_t IAC_LOGADDR = 1u << 1, IAC_PHYADDR = 1u << 2;

uint8_t mac_mace_t::read(uint8_t reg) {
  switch(reg)
    {
    case RCV_FIFO:        return 0;   /* no FIFO */
    case RCV_FRAME_CTRL:  return rcv_fc;
    case XMIT_FRAME_STAT: return xmt_fs;
    case XMIT_RETRY_CNT:  return xmt_retry;
    case RCV_FRAME_STAT:  return rcv_fs;
    case FIFO_FRAME_CNT:  return fifo_fc;
    case INTERRUPT: {
      const uint8_t v = int_stat;
      int_stat = 0;
      return v;
    }
    case INTERRUPT_MASK:  return int_mask;
    case POLL:            return poll_reg;
    case BIU_CONFIG_CTRL: return biu_ctrl;
    case FIFO_CONFIG:     return fifo_ctrl;
    case MAC_CONFIG_CTRL: return mac_cfg;   /* DingusPPC returns a never-written mac_cc */
    case PLS_CONFIG_CTRL: return pls_cc;
    case PHY_CONFIG_CTRL: return phy_cc;
    case CHIP_ID_LO:      return CHIP_ID & 0xffu;
    case CHIP_ID_HI:      return CHIP_ID >> 8;
    case INT_ADDR_CONFIG: return addr_cfg;
    case MISSED_PKT_CNT:  return missed_pkts;
    default:
      fprintf(stderr, "MAC: MACE read of register %d\n", reg);
      return 0;
    }
}

void mac_mace_t::write(uint8_t reg, uint8_t v) {
  switch(reg)
    {
    case RCV_FRAME_CTRL:
      rcv_fc = v;
      break;
    case INTERRUPT_MASK:
      int_mask = v;
      break;
    case BIU_CONFIG_CTRL:
      biu_ctrl = static_cast<uint8_t>(v & ~BIU_SWRST);   /* the soft reset acknowledges at once */
      break;
    case FIFO_CONFIG:
      fifo_ctrl = v;
      break;
    case MAC_CONFIG_CTRL:
      mac_cfg = v;
      break;
    case PLS_CONFIG_CTRL:
      if(v != 7) {
        fprintf(stderr, "MAC: MACE unsupported transceiver interface 0x%x in PLSCC\n", v);
      }
      break;
    case INT_ADDR_CONFIG:
      if((v & IAC_LOGADDR) and (v & IAC_PHYADDR)) {
        v &= static_cast<uint8_t>(~IAC_PHYADDR);
      }
      if(v & (IAC_LOGADDR | IAC_PHYADDR)) {
        addr_ptr = 0;
      }
      addr_cfg = v;
      break;
    case LOG_ADDR_FLT:
      if(addr_cfg & IAC_LOGADDR) {
        const uint64_t mask = ~(0xffull << (addr_ptr * 8));
        log_addr = (log_addr & mask) | (static_cast<uint64_t>(v) << (addr_ptr * 8));
        if(++addr_ptr >= 8) {
          addr_cfg &= static_cast<uint8_t>(~IAC_LOGADDR);
          addr_ptr = 0;
        }
      }
      break;
    case PHYS_ADDR:
      if(addr_cfg & IAC_PHYADDR) {
        const uint64_t mask = ~(0xffull << (addr_ptr * 8));
        phys_addr = (phys_addr & mask) | (static_cast<uint64_t>(v) << (addr_ptr * 8));
        if(++addr_ptr >= 6) {
          addr_cfg &= static_cast<uint8_t>(~IAC_PHYADDR);
          addr_ptr = 0;
        }
      }
      break;
    default:
      fprintf(stderr, "MAC: MACE write of 0x%x to register %d\n", v, reg);
      break;
    }
}
