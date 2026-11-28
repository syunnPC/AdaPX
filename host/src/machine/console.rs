// SPDX-License-Identifier: Apache-2.0

use std::collections::VecDeque;

pub(super) const USART_DATA: u16 = 0xd8;
pub(super) const USART_CONTROL: u16 = 0xda;
const TX_READY: u8 = 1;
const RX_READY: u8 = 2;
const TX_EMPTY: u8 = 4;
const SYNC_DETECT: u8 = 0x40;
const DATA_SET_READY: u8 = 0x80;

#[derive(Default)]
pub(super) struct Console {
    mode: Option<u8>,
    sync_remaining: u8,
    sync_bytes: [u8; 2],
    sync_index: usize,
    hunt: bool,
    sync_detected: bool,
    command: u8,
    clock_running: bool,
    tx_clocks: u16,
    tx_shift: Option<u8>,
    tx_hold: Option<u8>,
    pub(super) incoming: VecDeque<u8>,
    pub(super) transmitted: Vec<u8>,
}

impl Console {
    fn data_mask(&self) -> u8 {
        let data_bits = 5 + ((self.mode.unwrap_or(0) >> 2) & 3);
        u8::MAX >> (8 - data_bits)
    }

    pub(super) fn frame_clocks(&self) -> u16 {
        let mode = self.mode.unwrap_or(0);
        let bits = u16::from(5 + ((mode >> 2) & 3) + ((mode >> 4) & 1));
        let divisor = match mode & 3 {
            2 => 16,
            3 => 64,
            _ => 1,
        };
        if mode & 3 == 0 {
            return bits;
        }
        let stop_halves = match mode >> 6 {
            2 => 3,
            3 => 4,
            _ => 2,
        };
        ((2 * (bits + 1) + stop_halves) * divisor).div_ceil(2)
    }

    pub(super) fn clock_edge(&mut self) {
        self.tx_clocks = self.tx_clocks.saturating_sub(1);
        if self.tx_clocks == 0 {
            if let Some(byte) = self.tx_shift.take() {
                self.transmitted.push(byte);
            }
            if self.command & 9 == 1 {
                if let Some(byte) = self.tx_hold.take() {
                    self.start_transmit(byte);
                }
            }
        }
    }

    pub(super) fn transmitting(&self) -> bool {
        self.tx_shift.is_some() || (self.tx_hold.is_some() && self.command & 9 == 1)
    }

    fn start_transmit(&mut self, byte: u8) {
        self.tx_shift = Some(byte);
        self.tx_clocks = self.frame_clocks();
    }

    pub(super) fn set_clock(&mut self, running: bool) {
        self.clock_running = running;
        if !self.hunt || !running || self.command & 4 == 0 {
            return;
        }
        let Some(mode) = self.mode else { return };
        if mode & 0x40 != 0 {
            // The board has no external SYNDET source connected.
            return;
        }
        let required = if mode & 0x80 != 0 { 1 } else { 2 };
        while let Some(byte) = self.incoming.pop_front() {
            if byte & self.data_mask() == self.sync_bytes[self.sync_index] {
                self.sync_index += 1;
                if self.sync_index == required {
                    self.hunt = false;
                    self.sync_detected = true;
                    break;
                }
            } else {
                self.sync_index = usize::from(byte & self.data_mask() == self.sync_bytes[0]);
            }
        }
    }

    fn status(&self) -> u8 {
        let mut status = DATA_SET_READY;
        if self.tx_clocks == 0 && self.tx_hold.is_none() {
            status |= TX_EMPTY;
        }
        if self.clock_running
            && self.mode.is_some()
            && self.sync_remaining == 0
            && self.tx_hold.is_none()
        {
            status |= TX_READY;
        }
        if self.receive_ready() {
            status |= RX_READY;
        }
        if self.sync_detected {
            status |= SYNC_DETECT;
        }
        status
    }

    pub(super) fn read_status(&mut self) -> u8 {
        let status = self.status();
        self.sync_detected = false;
        status
    }

    pub(super) fn receive(&mut self) -> u8 {
        if self.receive_ready() {
            self.incoming.pop_front().unwrap_or(0) & self.data_mask()
        } else {
            0
        }
    }

    pub(super) fn receive_ready(&self) -> bool {
        self.clock_running
            && self.command & 4 != 0
            && self.sync_remaining == 0
            && !self.hunt
            && !self.incoming.is_empty()
    }

    pub(super) fn write_mode_or_command(&mut self, value: u8) {
        if self.mode.is_none() {
            self.mode = Some(value);
            if value & 0x43 == 0 {
                self.sync_remaining = if value & 0x80 != 0 { 1 } else { 2 };
                self.sync_index = 0;
            }
        } else if self.sync_remaining != 0 {
            self.sync_bytes[self.sync_index] = value & self.data_mask();
            self.sync_index += 1;
            self.sync_remaining -= 1;
        } else if value & 0x40 != 0 {
            self.mode = None;
            self.command = 0;
            self.hunt = false;
            self.sync_detected = false;
            self.tx_shift = None;
            self.tx_hold = None;
            self.tx_clocks = 0;
        } else {
            self.command = value;
            if value & 0x80 != 0 && self.mode.is_some_and(|mode| mode & 3 == 0) {
                self.hunt = true;
                self.sync_index = 0;
                self.sync_detected = false;
            }
        }
    }

    pub(super) fn transmit(&mut self, byte: u8) -> Result<(), String> {
        if self.status() & TX_READY == 0 || self.command & 1 == 0 {
            return Err("8251A transmitter is not ready".into());
        }
        if self.command & 8 == 0 {
            let byte = byte & self.data_mask();
            if self.tx_clocks == 0 {
                self.start_transmit(byte);
            } else {
                self.tx_hold = Some(byte);
            }
        }
        Ok(())
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn internal_sync_hunt_discards_bytes_until_the_sync_character() {
        let mut console = Console::default();
        console.write_mode_or_command(0x8c);
        console.write_mode_or_command(0x16);
        console.write_mode_or_command(0x85);
        console.incoming.extend([0x55, 0x16, 0xe1]);
        console.set_clock(true);
        assert_eq!(console.read_status() & (SYNC_DETECT | RX_READY), 0x42);
        assert_eq!(console.read_status() & SYNC_DETECT, 0);
        assert_eq!(console.receive(), 0xe1);
        assert!(!console.receive_ready());
    }
}
