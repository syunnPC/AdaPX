// SPDX-License-Identifier: Apache-2.0

pub(super) const PORTS: [u16; 3] = [0xd0, 0xd2, 0xd4];
pub(super) const CONTROL: u16 = 0xd6;
// A source encoded as 8 advances once on each model tick.
pub(super) const TICKS_PER_SECOND: u32 = 1_228_800;

#[derive(Clone, Copy)]
pub(crate) struct PitClocks {
    sources: [u8; 3],
    pub(crate) ppi_gates: bool,
}

impl Default for PitClocks {
    fn default() -> Self {
        Self {
            sources: [8, 1, 8],
            ppi_gates: false,
        }
    }
}

impl std::str::FromStr for PitClocks {
    type Err = ();

    fn from_str(input: &str) -> Result<Self, Self::Err> {
        let mut clocks = [0; 3];
        let mut values = input.split(',');
        for (index, clock) in clocks.iter_mut().enumerate() {
            *clock = match values.next() {
                Some("153600") => 1,
                Some("1228800") => 8,
                Some("2457600") => 16,
                Some("timer0") if index == 1 => 0,
                _ => return Err(()),
            };
        }
        if values.next().is_some() {
            return Err(());
        }
        Ok(Self {
            sources: clocks,
            ppi_gates: false,
        })
    }
}

#[derive(Default)]
pub(super) struct Timer {
    channels: [Channel; 3],
    clocks: PitClocks,
    prescalers: [u8; 3],
}

struct Channel {
    mode: u8,
    access: u8,
    bcd: bool,
    reload: u32,
    period: u32,
    count: u32,
    phase: u32,
    gate: bool,
    output: bool,
    running: bool,
    pending: bool,
    write_low: Option<u8>,
    read_high: bool,
    latch: Option<u16>,
}

impl Default for Channel {
    fn default() -> Self {
        Self {
            mode: 0,
            access: 3,
            bcd: false,
            reload: 0,
            period: 0,
            count: 0,
            phase: 0,
            gate: true,
            output: false,
            running: false,
            pending: false,
            write_low: None,
            read_high: false,
            latch: None,
        }
    }
}

impl Channel {
    fn set_gate(&mut self, high: bool) {
        if self.gate == high {
            return;
        }
        self.gate = high;
        if high && self.reload != 0 && matches!(self.mode, 1 | 2 | 3 | 5) {
            self.pending = true;
        } else if !high && matches!(self.mode, 2 | 3) {
            self.pending = false;
            self.running = false;
            self.output = true;
        }
    }

    fn control(&mut self, value: u8) {
        let access = (value >> 4) & 3;
        if access == 0 {
            if self.latch.is_none() {
                self.latch = Some(self.encoded_count());
                self.read_high = false;
            }
            return;
        }
        let mode = (value >> 1) & 7;
        *self = Self {
            access,
            mode: if mode >= 6 { mode - 4 } else { mode },
            bcd: value & 1 != 0,
            gate: self.gate,
            output: mode != 0,
            ..Self::default()
        };
    }

    fn encoded_count(&self) -> u16 {
        if !self.bcd {
            return self.count as u16;
        }
        let count = self.count % 10_000;
        ((count / 1000 * 4096) + (count / 100 % 10 * 256) + (count / 10 % 10 * 16) + count % 10)
            as u16
    }

    fn read(&mut self) -> u8 {
        let [lo, hi] = self
            .latch
            .unwrap_or_else(|| self.encoded_count())
            .to_le_bytes();
        let high = self.access == 2 || self.read_high;
        self.read_high = self.access == 3 && !self.read_high;
        if !self.read_high {
            self.latch = None;
        }
        if high {
            hi
        } else {
            lo
        }
    }

    fn write(&mut self, value: u8) {
        let raw = match self.access {
            1 => u16::from(value),
            2 => u16::from(value) << 8,
            _ => match self.write_low.take() {
                Some(lo) => u16::from_le_bytes([lo, value]),
                None => {
                    self.write_low = Some(value);
                    if self.mode == 0 {
                        self.running = false;
                        self.output = false;
                    }
                    return;
                }
            },
        };
        self.reload = if self.bcd {
            (0..4)
                .map(|i| u32::from((raw >> (4 * i)) & 15) * 10_u32.pow(i))
                .sum()
        } else {
            u32::from(raw)
        };
        if raw == 0 {
            self.reload = if self.bcd { 10_000 } else { 65_536 };
        }
        if self.mode == 0 {
            self.output = false;
        }
        if !matches!(self.mode, 1 | 5) && (!matches!(self.mode, 2 | 3) || !self.running) {
            self.pending = true;
        }
    }

    fn start(&mut self) {
        self.period = self.reload;
        self.count = self.reload;
        self.phase = 0;
        self.output = !matches!(self.mode, 0 | 1);
        self.running = true;
    }

    fn tick(&mut self) {
        if self.pending {
            self.pending = false;
            self.start();
            return;
        }
        if !self.running || (!self.gate && !matches!(self.mode, 1 | 5)) {
            return;
        }
        match self.mode {
            2 => {
                self.count -= 1;
                self.output = self.count != 1;
                if self.count == 0 {
                    self.count = self.reload;
                }
            }
            3 => {
                self.phase += 1;
                if self.phase >= self.period {
                    self.phase = 0;
                    self.period = self.reload;
                }
                let high = self.period.div_ceil(2);
                self.output = self.phase < high;
                let initial = if self.output {
                    self.period
                } else {
                    self.period & !1
                };
                let phase = if self.output {
                    self.phase
                } else {
                    self.phase - high
                };
                self.count =
                    initial - 2 * phase + u32::from(self.output && phase != 0) * (initial & 1);
            }
            4 | 5 if self.count == 0 => {
                self.output = true;
                self.running = false;
            }
            _ => {
                self.count -= 1;
                if self.count == 0 {
                    self.output = self.mode < 4;
                    self.running = self.mode >= 4;
                }
            }
        }
    }
}

impl Timer {
    pub(super) fn ppi_gates(&self) -> bool {
        self.clocks.ppi_gates
    }

    pub(super) fn set_port_c(&mut self, port_c: u8) {
        if self.ppi_gates() {
            self.channels[0].set_gate(port_c & 0x20 != 0);
            self.channels[1].set_gate(port_c & 0x40 != 0);
        }
    }
    pub(super) fn set_clocks(&mut self, clocks: PitClocks) {
        self.clocks = clocks;
    }

    pub(super) fn reset(&mut self) {
        *self = Self {
            clocks: self.clocks,
            ..Self::default()
        };
    }
    pub(super) fn control(&mut self, value: u8) {
        if let Some(channel) = self.channels.get_mut(usize::from(value >> 6)) {
            channel.control(value);
        }
    }

    pub(super) fn write(&mut self, channel: usize, value: u8) {
        self.channels[channel].write(value);
    }

    pub(super) fn read(&mut self, channel: usize) -> u8 {
        self.channels[channel].read()
    }

    pub(super) fn output(&self, channel: usize) -> bool {
        self.channels[channel].output
    }

    pub(super) fn clock_running(&self) -> bool {
        self.channels[2].running || self.channels[2].pending
    }

    pub(super) fn periodic_serial_clock(&self) -> bool {
        self.clock_running() && matches!(self.channels[2].mode, 2 | 3)
    }

    pub(super) fn serial_ticks(&self, edges: u16) -> u32 {
        let channel = &self.channels[2];
        let cycles = channel.period.max(channel.reload) * u32::from(edges) + 1;
        (cycles * 8).div_ceil(u32::from(self.clocks.sources[2]))
    }

    pub(super) fn can_interrupt(&self, index: usize) -> bool {
        let channel = &self.channels[index];
        (channel.pending || channel.running)
            && (channel.gate || matches!(channel.mode, 1 | 5))
            && (self.clocks.sources[index] != 0 || self.can_interrupt(0))
    }

    pub(super) fn tick(&mut self) -> [u8; 3] {
        let mut rising = [0; 3];
        for index in 0..3 {
            self.prescalers[index] += self.clocks.sources[index];
            let ticks = if self.clocks.sources[index] == 0 {
                rising[0]
            } else {
                self.prescalers[index] / 8
            };
            self.prescalers[index] %= 8;
            for _ in 0..ticks {
                let channel = &mut self.channels[index];
                let before = channel.output;
                channel.tick();
                rising[index] += u8::from(!before && channel.output);
            }
        }
        rising
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn latch_preserves_bcd_count_while_counter_keeps_running() {
        let mut timer = Timer::default();
        timer.control(0x31);
        timer.write(0, 0x12);
        timer.write(0, 0);
        timer.tick();
        timer.tick();
        timer.control(0);
        let low = timer.read(0);
        for _ in 0..11 {
            timer.tick();
        }
        let high = timer.read(0);
        assert_eq!(u16::from_le_bytes([low, high]), 0x0011);
        assert!(timer.output(0));
    }

    #[test]
    fn gated_one_shot_and_cascaded_clock_follow_board_jumpers() {
        let mut clocks: PitClocks = "1228800,timer0,2457600".parse().unwrap();
        clocks.ppi_gates = true;
        let mut timer = Timer::default();
        timer.set_clocks(clocks);
        timer.set_port_c(0x40);
        timer.control(0x12);
        timer.write(0, 4);
        timer.control(0x50);
        timer.write(1, 1);
        assert_eq!(timer.tick(), [0; 3]);
        assert!(timer.output(0));
        timer.set_port_c(0x60);
        timer.tick();
        assert!(!timer.output(0));
        for _ in 0..4 {
            timer.tick();
        }
        assert!(timer.output(0));
        assert_eq!(timer.read(1), 1);
        timer.set_port_c(0x40);
        timer.set_port_c(0x60);
        for _ in 0..5 {
            timer.tick();
        }
        assert!(timer.output(1));
    }
}
