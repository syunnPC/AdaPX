// SPDX-License-Identifier: Apache-2.0

#[derive(Default)]
enum Initialization {
    #[default]
    Reset,
    Vector,
    Cascade,
    Mode,
    Ready,
}

#[derive(Default)]
pub(super) struct InterruptController {
    initialization: Initialization,
    mask: u8,
    vector: u8,
    pending: u8,
    asserted: u8,
    in_service: u8,
    priority: u8,
    single: bool,
    needs_mode: bool,
    level_triggered: bool,
    auto_eoi: bool,
    rotate_auto: bool,
    special_mask: bool,
    poll: bool,
    read_service: bool,
}

impl InterruptController {
    pub(super) fn request_ir0(&mut self) {
        self.pending |= 1;
    }

    pub(super) fn set_line(&mut self, line: u8, high: bool) {
        let bit = 1 << line;
        if high {
            if self.asserted & bit == 0 || self.level_triggered {
                self.pending |= bit;
            }
            self.asserted |= bit;
        } else {
            self.asserted &= !bit;
            if self.level_triggered {
                self.pending &= !bit;
            }
        }
    }

    fn highest(&self, bits: u8) -> Option<u8> {
        let relative = bits.rotate_right(u32::from(self.priority));
        (relative != 0).then(|| (self.priority + relative.trailing_zeros() as u8) & 7)
    }

    fn service_mask(&self) -> u8 {
        if self.special_mask {
            self.in_service & !self.mask
        } else {
            self.in_service
        }
    }

    fn request(&self) -> Option<u8> {
        if !matches!(self.initialization, Initialization::Ready) {
            return None;
        }
        let next = self.highest(self.pending & !self.mask)?;
        if let Some(active) = self.highest(self.service_mask()) {
            if (next.wrapping_sub(self.priority) & 7) >= (active.wrapping_sub(self.priority) & 7) {
                return None;
            }
        }
        Some(next)
    }

    fn end_service(&mut self, line: u8, rotate: bool) {
        self.in_service &= !(1 << line);
        if rotate {
            self.priority = (line + 1) & 7;
        }
    }

    pub(super) fn command(&mut self, value: u8) -> Result<(), String> {
        if value & 0x10 != 0 {
            let asserted = self.asserted;
            let level_triggered = value & 0x08 != 0;
            *self = Self {
                initialization: Initialization::Vector,
                single: value & 2 != 0,
                needs_mode: value & 1 != 0,
                level_triggered,
                asserted,
                pending: if level_triggered { asserted } else { 0 },
                ..Self::default()
            };
        } else if value & 0x08 != 0 {
            if value & 0x40 != 0 {
                self.special_mask = value & 0x20 != 0;
            }
            if value & 2 != 0 {
                self.read_service = value & 1 != 0;
            }
            self.poll = value & 4 != 0;
        } else {
            let line = value & 7;
            match value >> 5 {
                0 | 4 => self.rotate_auto = value & 0x80 != 0,
                1 | 5 => {
                    if let Some(active) = self.highest(self.service_mask()) {
                        self.end_service(active, value & 0x80 != 0);
                    }
                }
                3 | 7 => self.end_service(line, value & 0x80 != 0),
                6 => self.priority = (line + 1) & 7,
                _ => {}
            }
        }
        Ok(())
    }

    fn after_cascade(&self) -> Initialization {
        if self.needs_mode {
            Initialization::Mode
        } else {
            Initialization::Ready
        }
    }

    pub(super) fn data(&mut self, value: u8) -> Result<(), String> {
        match self.initialization {
            Initialization::Vector => {
                self.vector = value & 0xf8;
                self.initialization = if self.single {
                    self.after_cascade()
                } else {
                    Initialization::Cascade
                };
            }
            Initialization::Cascade => self.initialization = self.after_cascade(),
            Initialization::Mode => {
                self.auto_eoi = value & 2 != 0;
                self.initialization = Initialization::Ready;
            }
            Initialization::Ready => self.mask = value,
            Initialization::Reset => return Err("8259A data before initialization".into()),
        }
        Ok(())
    }

    pub(super) fn mask(&self) -> u8 {
        self.mask
    }

    pub(super) fn interrupt_ready(&self) -> bool {
        self.request().is_some()
    }

    pub(super) fn ir0_enabled(&self) -> bool {
        self.line_enabled(0)
    }

    pub(super) fn line_enabled(&self, line: u8) -> bool {
        matches!(self.initialization, Initialization::Ready)
            && self.mask & (1 << line) == 0
            && self.highest(self.service_mask()).is_none_or(|active| {
                (line.wrapping_sub(self.priority) & 7) < (active.wrapping_sub(self.priority) & 7)
            })
    }

    pub(super) fn acknowledge(&mut self) -> Option<u8> {
        let line = self.request()?;
        let bit = 1 << line;
        if !self.level_triggered || self.asserted & bit == 0 {
            self.pending &= !bit;
        }
        if self.auto_eoi {
            if self.rotate_auto {
                self.priority = (line + 1) & 7;
            }
        } else {
            self.in_service |= bit;
        }
        Some(self.vector | line)
    }

    pub(super) fn read_command(&mut self) -> u8 {
        if self.poll {
            self.poll = false;
            return self.acknowledge().map_or(0, |vector| 0x80 | (vector & 7));
        }
        if self.read_service {
            self.in_service
        } else {
            self.pending
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn nested_interrupts_follow_rotated_priority_through_eoi() {
        let mut pic = InterruptController::default();
        pic.command(0x13).unwrap();
        pic.data(0x38).unwrap();
        pic.data(1).unwrap();
        pic.set_line(3, true);
        assert_eq!(pic.acknowledge(), Some(0x3b));
        pic.set_line(5, true);
        pic.set_line(1, true);
        pic.command(0x0c).unwrap();
        assert_eq!(pic.read_command(), 0x81);
        assert_eq!(pic.acknowledge(), None);
        pic.command(0xe1).unwrap();
        pic.command(0x63).unwrap();
        assert_eq!(pic.acknowledge(), Some(0x3d));
        pic.command(0x20).unwrap();
        assert_eq!(pic.acknowledge(), None);
    }
}
