// SPDX-License-Identifier: Apache-2.0

pub(super) const PORTS: [u16; 4] = [0xc8, 0xca, 0xcc, 0xce];

pub(super) struct ParallelInterface {
    mode: u8,
    output: [u8; 3],
    pending: [bool; 2],
    interrupt_enable: u8,
}

impl Default for ParallelInterface {
    fn default() -> Self {
        Self {
            mode: 0x9b,
            output: [0; 3],
            pending: [false; 2],
            interrupt_enable: 0,
        }
    }
}

impl ParallelInterface {
    fn input(&self, port: usize) -> bool {
        self.mode & [0x10, 0x02][port] != 0
    }

    fn group_a_mode(&self) -> u8 {
        ((self.mode >> 5) & 3).min(2)
    }

    fn strobed(&self, port: usize) -> bool {
        if port == 0 {
            self.group_a_mode() != 0
        } else {
            self.mode & 4 != 0
        }
    }

    fn handshake(&self) -> (u8, u8, u8) {
        // The J1 connector has no attached device. Strobe and acknowledge
        // inputs stay high, so neither receive nor interrupt becomes pending.
        let (mut reserved, mut enables, mut outputs) = match self.group_a_mode() {
            2 => (0xf8, 0x50, u8::from(!self.pending[0]) << 7),
            1 if self.input(0) => (0x38, 0x10, 0),
            1 => (0xc8, 0x40, u8::from(!self.pending[0]) << 7),
            _ => (0, 0, 0),
        };
        if self.strobed(1) {
            reserved |= 7;
            enables |= 4;
            if !self.input(1) && !self.pending[1] {
                outputs |= 2;
            }
        }
        (reserved, enables, outputs)
    }

    fn general_port_c(&self, reserved: u8) -> u8 {
        let input = (if self.mode & 8 != 0 { 0xf0 } else { 0 })
            | (if self.mode & 1 != 0 { 0x0f } else { 0 });
        ((self.output[2] & !input) | input) & !reserved
    }

    pub(super) fn port_c_pins(&self) -> u8 {
        let (reserved, enables, outputs) = self.handshake();
        self.general_port_c(reserved) | enables | outputs
    }

    pub(super) fn read(&self, port: usize) -> u8 {
        match port {
            0 | 1 => {
                if (port == 0 && self.group_a_mode() == 2) || self.input(port) {
                    if self.strobed(port) {
                        0
                    } else {
                        0xff
                    }
                } else {
                    self.output[port]
                }
            }
            2 => {
                let (reserved, enables, outputs) = self.handshake();
                self.general_port_c(reserved) | (self.interrupt_enable & enables) | outputs
            }
            _ => 0xff, // The 8255A control register is write-only.
        }
    }

    pub(super) fn write(&mut self, port: usize, value: u8) {
        match port {
            0 | 1 => {
                if (port == 0 && self.group_a_mode() == 2) || !self.input(port) {
                    self.output[port] = value;
                    self.pending[port] = self.strobed(port);
                }
            }
            2 => self.output[2] = value,
            _ if value & 0x80 != 0 => {
                *self = Self {
                    mode: value,
                    ..Self::default()
                };
            }
            _ => {
                let bit = 1 << ((value >> 1) & 7);
                let (reserved, enables, _) = self.handshake();
                if bit & enables != 0 {
                    self.interrupt_enable =
                        (self.interrupt_enable & !bit) | if value & 1 != 0 { bit } else { 0 };
                } else if bit & reserved == 0 {
                    self.output[2] = (self.output[2] & !bit) | if value & 1 != 0 { bit } else { 0 };
                }
            }
        }
    }
}
