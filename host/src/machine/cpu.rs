// SPDX-License-Identifier: Apache-2.0

#[path = "cpu/operations.rs"]
mod operations;

use super::{Multibus, AP_ADDRESS_SPACE};

pub(super) const AX: usize = 0;
const CX: usize = 1;
const DX: usize = 2;
const BX: usize = 3;
const SP: usize = 4;
const BP: usize = 5;
const SI: usize = 6;
const DI: usize = 7;
pub(super) const CS: usize = 1;
const SS: usize = 2;
const DS: usize = 3;

const CF: u16 = 1 << 0;
const PF: u16 = 1 << 2;
const AF: u16 = 1 << 4;
const ZF: u16 = 1 << 6;
const SF: u16 = 1 << 7;
const TF: u16 = 1 << 8;
const IF: u16 = 1 << 9;
const DF: u16 = 1 << 10;
const OF: u16 = 1 << 11;

#[derive(Clone, Copy)]
enum Operand {
    Register(usize),
    Memory(usize, u16),
}

#[derive(Clone, Copy, PartialEq, Eq)]
enum Width {
    Byte,
    Word,
}

impl Width {
    fn from_bit(opcode: u8) -> Self {
        if opcode & 1 == 0 {
            Self::Byte
        } else {
            Self::Word
        }
    }

    fn mask(self) -> u16 {
        match self {
            Self::Byte => 0xff,
            Self::Word => 0xffff,
        }
    }

    fn sign(self) -> u16 {
        (self.mask() >> 1) + 1
    }

    fn bytes(self) -> u16 {
        match self {
            Self::Byte => 1,
            Self::Word => 2,
        }
    }
}

pub(super) struct AttachedProcessor {
    pub(super) registers: [u16; 8],
    pub(super) segments: [u16; 4],
    pub(super) ip: u16,
    flags: u16,
    interrupt_shadow: bool,
    nmi_shadow: bool,
    pub(super) halted: bool,
}

impl Default for AttachedProcessor {
    fn default() -> Self {
        Self {
            registers: [0; 8],
            segments: [0, 0xffff, 0, 0],
            ip: 0,
            flags: 0,
            interrupt_shadow: false,
            nmi_shadow: false,
            halted: false,
        }
    }
}

impl AttachedProcessor {
    fn address(&self, segment: usize, offset: u16) -> usize {
        (usize::from(self.segments[segment]) * 16 + usize::from(offset)) & (AP_ADDRESS_SPACE - 1)
    }

    fn fetch(&mut self, bus: &mut Multibus) -> Result<u8, String> {
        let byte = bus.read(self.address(CS, self.ip))?;
        self.ip = self.ip.wrapping_add(1);
        Ok(byte)
    }

    fn immediate(&mut self, bus: &mut Multibus, width: Width) -> Result<u16, String> {
        let low = self.fetch(bus)?;
        Ok(match width {
            Width::Byte => u16::from(low),
            Width::Word => u16::from_le_bytes([low, self.fetch(bus)?]),
        })
    }

    fn mod_rm(
        &mut self,
        bus: &mut Multibus,
        segment_override: Option<usize>,
    ) -> Result<(usize, Operand), String> {
        let byte = self.fetch(bus)?;
        let mode = byte >> 6;
        let reg = usize::from((byte >> 3) & 7);
        let rm = usize::from(byte & 7);
        if mode == 3 {
            return Ok((reg, Operand::Register(rm)));
        }
        let (base, default_segment) = match rm {
            0 => (self.registers[BX].wrapping_add(self.registers[SI]), DS),
            1 => (self.registers[BX].wrapping_add(self.registers[DI]), DS),
            2 => (self.registers[BP].wrapping_add(self.registers[SI]), SS),
            3 => (self.registers[BP].wrapping_add(self.registers[DI]), SS),
            4 => (self.registers[SI], DS),
            5 => (self.registers[DI], DS),
            6 if mode == 0 => (self.immediate(bus, Width::Word)?, DS),
            6 => (self.registers[BP], SS),
            _ => (self.registers[BX], DS),
        };
        let displacement = match mode {
            1 => i16::from(self.fetch(bus)? as i8) as u16,
            2 => self.immediate(bus, Width::Word)?,
            _ => 0,
        };
        Ok((
            reg,
            Operand::Memory(
                segment_override.unwrap_or(default_segment),
                base.wrapping_add(displacement),
            ),
        ))
    }

    fn read(&self, bus: &mut Multibus, operand: Operand, width: Width) -> Result<u16, String> {
        match operand {
            Operand::Register(reg) if width == Width::Word => Ok(self.registers[reg]),
            Operand::Register(reg) => Ok((self.registers[reg & 3] >> ((reg & 4) * 2)) & 0xff),
            Operand::Memory(segment, offset) => {
                let low = bus.read(self.address(segment, offset))?;
                let high = if width == Width::Word {
                    bus.read(self.address(segment, offset.wrapping_add(1)))?
                } else {
                    0
                };
                Ok(u16::from_le_bytes([low, high]))
            }
        }
    }

    fn write(
        &mut self,
        bus: &mut Multibus,
        operand: Operand,
        width: Width,
        value: u16,
    ) -> Result<(), String> {
        match operand {
            Operand::Register(reg) if width == Width::Word => self.registers[reg] = value,
            Operand::Register(reg) => {
                let shift = (reg & 4) * 2;
                self.registers[reg & 3] =
                    (self.registers[reg & 3] & !(0xff << shift)) | ((value & 0xff) << shift);
            }
            Operand::Memory(segment, offset) => {
                let [low, high] = value.to_le_bytes();
                bus.write(self.address(segment, offset), low)?;
                if width == Width::Word {
                    bus.write(self.address(segment, offset.wrapping_add(1)), high)?;
                }
            }
        }
        Ok(())
    }

    fn far_pointer(
        &self,
        bus: &mut Multibus,
        segment: usize,
        offset: u16,
    ) -> Result<(u16, u16), String> {
        let pointer = self.read(bus, Operand::Memory(segment, offset), Width::Word)?;
        let selector = self.read(
            bus,
            Operand::Memory(segment, offset.wrapping_add(2)),
            Width::Word,
        )?;
        Ok((pointer, selector))
    }

    fn push(&mut self, bus: &mut Multibus, value: u16) -> Result<(), String> {
        self.registers[SP] = self.registers[SP].wrapping_sub(2);
        self.write(
            bus,
            Operand::Memory(SS, self.registers[SP]),
            Width::Word,
            value,
        )
    }

    fn pop(&mut self, bus: &mut Multibus) -> Result<u16, String> {
        let value = self.read(bus, Operand::Memory(SS, self.registers[SP]), Width::Word)?;
        self.registers[SP] = self.registers[SP].wrapping_add(2);
        Ok(value)
    }

    fn flag(&self, flag: u16) -> bool {
        self.flags & flag != 0
    }

    fn set_flag(&mut self, flag: u16, set: bool) {
        if set {
            self.flags |= flag;
        } else {
            self.flags &= !flag;
        }
    }

    fn set_result_flags(&mut self, width: Width, result: u16) {
        self.set_flag(ZF, result == 0);
        self.set_flag(SF, result & width.sign() != 0);
        self.set_flag(PF, (result as u8).count_ones().is_multiple_of(2));
    }

    fn alu(&mut self, operation: usize, width: Width, lhs: u16, rhs: u16) -> u16 {
        let carry = u32::from(matches!(operation, 2 | 3) && self.flag(CF));
        let left = u32::from(lhs);
        let right = u32::from(rhs);
        let (result, cf, of, af) = match operation {
            // ADD, ADC
            0 | 2 => {
                let sum = left + right + carry;
                let result = sum as u16 & width.mask();
                (
                    result,
                    sum > u32::from(width.mask()),
                    !(lhs ^ rhs) & (lhs ^ result) & width.sign() != 0,
                    (lhs ^ rhs ^ result) & 0x10 != 0,
                )
            }
            // SBB, SUB, CMP
            3 | 5 | 7 => {
                let result = left.wrapping_sub(right + carry) as u16 & width.mask();
                (
                    result,
                    left < right + carry,
                    (lhs ^ rhs) & (lhs ^ result) & width.sign() != 0,
                    (lhs ^ rhs ^ result) & 0x10 != 0,
                )
            }
            // OR, AND, XOR
            1 => (lhs | rhs, false, false, false),
            4 => (lhs & rhs, false, false, false),
            6 => (lhs ^ rhs, false, false, false),
            _ => unreachable!(),
        };
        self.set_flag(CF, cf);
        self.set_flag(OF, of);
        self.set_flag(AF, af);
        self.set_result_flags(width, result);
        result
    }

    fn condition(&self, opcode: u8) -> bool {
        let condition = match (opcode >> 1) & 7 {
            0 => self.flag(OF),
            1 => self.flag(CF),
            2 => self.flag(ZF),
            3 => self.flag(CF) || self.flag(ZF),
            4 => self.flag(SF),
            5 => self.flag(PF),
            6 => self.flag(SF) != self.flag(OF),
            _ => self.flag(ZF) || self.flag(SF) != self.flag(OF),
        };
        condition ^ (opcode & 1 != 0)
    }

    fn increment(
        &mut self,
        bus: &mut Multibus,
        operand: Operand,
        width: Width,
        decrement: bool,
    ) -> Result<(), String> {
        let value = self.read(bus, operand, width)?;
        let carry = self.flag(CF);
        let result = self.alu(if decrement { 5 } else { 0 }, width, value, 1);
        self.set_flag(CF, carry);
        self.write(bus, operand, width, result)
    }

    fn can_interrupt(&self) -> bool {
        self.flag(IF) && !self.interrupt_shadow
    }

    pub(super) fn is_idle(&self, bus: &Multibus) -> bool {
        !bus.ip.ap_reset_requested
            && !bus.pfin_nmi_pending
            && self.halted
            && !(self.can_interrupt()
                && (bus.serial_pic.interrupt_ready() || bus.ip.pic.interrupt_ready()))
    }

    pub(super) fn waiting_for_timer(&self, bus: &Multibus) -> bool {
        self.halted
            && self.can_interrupt()
            && (0..2).any(|channel| {
                bus.serial_pic.line_enabled(1 + channel as u8) && bus.timer.can_interrupt(channel)
            })
    }

    pub(super) fn accepts_serial_interrupt(&self, bus: &Multibus) -> bool {
        self.can_interrupt() && bus.serial_pic.ir0_enabled()
    }

    fn interrupt(&mut self, bus: &mut Multibus, vector: u8) -> Result<(), String> {
        self.push(bus, self.flags | 0xf002)?;
        self.push(bus, self.segments[CS])?;
        self.push(bus, self.ip)?;
        self.flags &= !(IF | TF);
        self.halted = false;
        let address = usize::from(vector) * 4;
        self.ip = u16::from_le_bytes([bus.read(address)?, bus.read(address + 1)?]);
        self.segments[CS] = u16::from_le_bytes([bus.read(address + 2)?, bus.read(address + 3)?]);
        Ok(())
    }

    pub(super) fn step(&mut self, bus: &mut Multibus) -> Result<(), String> {
        if std::mem::take(&mut bus.ip.ap_reset_requested) {
            // Multibus INITIALIZE resets the AP and disables the IP board.
            *self = Self::default();
            bus.reset_peripherals();
            return Ok(());
        }
        bus.tick();
        if !self.nmi_shadow && std::mem::take(&mut bus.pfin_nmi_pending) {
            return self.interrupt(bus, 2);
        }
        if self.can_interrupt() {
            if let Some(vector) = bus
                .serial_pic
                .acknowledge()
                .or_else(|| bus.ip.pic.acknowledge())
            {
                return self.interrupt(bus, vector);
            }
        }
        self.interrupt_shadow = false;
        self.nmi_shadow = false;
        if self.halted {
            return Ok(());
        }
        let instruction_ip = self.ip;
        let address = self.address(CS, self.ip);
        let trace = self.flag(TF);
        let mut segment = None;
        let mut repeat = None;
        let opcode = loop {
            let prefix = self.fetch(bus)?;
            match prefix {
                0x26 | 0x2e | 0x36 | 0x3e => segment = Some(usize::from((prefix >> 3) & 3)),
                0xf2 | 0xf3 => repeat = Some(prefix == 0xf3),
                0xf0 => (),
                _ => break prefix,
            }
            if self.ip == instruction_ip {
                return Err("AP instruction contains only prefixes".into());
            }
        };
        let unsupported = || format!("unsupported AP opcode {opcode:02X}h at {address:05X}h");
        let width = Width::from_bit(opcode);
        let accumulator = Operand::Register(AX);
        let data_segment = segment.unwrap_or(DS);
        match opcode {
            0x00..=0x3d if opcode & 7 <= 5 => {
                let operation = usize::from(opcode >> 3);
                let (destination, rhs) = if opcode & 4 != 0 {
                    (accumulator, self.immediate(bus, width)?)
                } else {
                    let (reg, rm) = self.mod_rm(bus, segment)?;
                    let reg = Operand::Register(reg);
                    let (destination, source) = if opcode & 2 == 0 {
                        (rm, reg)
                    } else {
                        (reg, rm)
                    };
                    (destination, self.read(bus, source, width)?)
                };
                let lhs = self.read(bus, destination, width)?;
                let result = self.alu(operation, width, lhs, rhs);
                if operation != 7 {
                    self.write(bus, destination, width, result)?;
                }
            }
            0x06 | 0x0e | 0x16 | 0x1e => self.push(bus, self.segments[usize::from(opcode >> 3)])?,
            0x07 | 0x17 | 0x1f => {
                let reg = usize::from(opcode >> 3);
                self.segments[reg] = self.pop(bus)?;
                if reg == SS {
                    self.interrupt_shadow = true;
                    self.nmi_shadow = true;
                }
            }
            0x27 | 0x2f | 0x37 | 0x3f => self.adjust_decimal(opcode),
            0x40..=0x4f => self.increment(
                bus,
                Operand::Register(usize::from(opcode & 7)),
                Width::Word,
                opcode & 8 != 0,
            )?,
            0x50..=0x57 => {
                let reg = usize::from(opcode & 7);
                let value = if reg == SP {
                    // The 8086 pushes SP after the decrement.
                    self.registers[SP].wrapping_sub(2)
                } else {
                    self.registers[reg]
                };
                self.push(bus, value)?;
            }
            0x58..=0x5f => self.registers[usize::from(opcode & 7)] = self.pop(bus)?,
            0x70..=0x7f => {
                let displacement = i16::from(self.fetch(bus)? as i8);
                if self.condition(opcode) {
                    self.ip = self.ip.wrapping_add_signed(displacement);
                }
            }
            0x80..=0x83 => {
                let (operation, destination) = self.mod_rm(bus, segment)?;
                let width = if opcode & 1 == 0 {
                    Width::Byte
                } else {
                    Width::Word
                };
                let rhs = if opcode == 0x83 {
                    i16::from(self.fetch(bus)? as i8) as u16
                } else {
                    self.immediate(bus, width)?
                };
                let lhs = self.read(bus, destination, width)?;
                let result = self.alu(operation, width, lhs, rhs);
                if operation != 7 {
                    self.write(bus, destination, width, result)?;
                }
            }
            0x84 | 0x85 => {
                let (reg, rm) = self.mod_rm(bus, segment)?;
                let left = self.read(bus, Operand::Register(reg), width)?;
                let right = self.read(bus, rm, width)?;
                self.alu(4, width, left, right);
            }
            0x86 | 0x87 => {
                let (reg, rm) = self.mod_rm(bus, segment)?;
                let other = Operand::Register(reg);
                let left = self.read(bus, other, width)?;
                let right = self.read(bus, rm, width)?;
                self.write(bus, rm, width, left)?;
                self.write(bus, other, width, right)?;
            }
            0x88..=0x8b => {
                let (reg, rm) = self.mod_rm(bus, segment)?;
                let reg = Operand::Register(reg);
                let (destination, source) = if opcode & 2 == 0 {
                    (rm, reg)
                } else {
                    (reg, rm)
                };
                let value = self.read(bus, source, width)?;
                self.write(bus, destination, width, value)?;
            }
            0x8c | 0x8e => {
                let (reg, operand) = self.mod_rm(bus, segment)?;
                if reg >= 4 || (opcode == 0x8e && reg == CS) {
                    return Err(unsupported());
                }
                if opcode == 0x8c {
                    self.write(bus, operand, Width::Word, self.segments[reg])?;
                } else {
                    self.segments[reg] = self.read(bus, operand, Width::Word)?;
                    if reg == SS {
                        self.interrupt_shadow = true;
                        self.nmi_shadow = true;
                    }
                }
            }
            0x8d => {
                let (reg, Operand::Memory(_, offset)) = self.mod_rm(bus, segment)? else {
                    return Err(unsupported());
                };
                self.registers[reg] = offset;
            }
            0x8f => {
                let (reg, destination) = self.mod_rm(bus, segment)?;
                if reg != 0 {
                    return Err(unsupported());
                }
                let value = self.pop(bus)?;
                self.write(bus, destination, Width::Word, value)?;
            }
            0x90..=0x97 => self.registers.swap(AX, usize::from(opcode & 7)),
            0x98 => self.registers[AX] = i16::from(self.registers[AX] as i8) as u16,
            0x99 => {
                self.registers[DX] = if self.registers[AX] & 0x8000 != 0 {
                    u16::MAX
                } else {
                    0
                }
            }
            0x9b => {}
            0x9c => self.push(bus, self.flags | 0xf002)?,
            0x9d => self.flags = self.pop(bus)? & 0x0fd5,
            0x9e => self.flags = (self.flags & !0xd5) | ((self.registers[AX] >> 8) & 0xd5),
            0x9f => {
                self.registers[AX] = ((self.flags & 0xd5 | 2) << 8) | (self.registers[AX] & 255)
            }
            0xa0..=0xa3 => {
                let memory = Operand::Memory(data_segment, self.immediate(bus, Width::Word)?);
                let (destination, source) = if opcode & 2 == 0 {
                    (accumulator, memory)
                } else {
                    (memory, accumulator)
                };
                let value = self.read(bus, source, width)?;
                self.write(bus, destination, width, value)?;
            }
            0xa8 | 0xa9 => {
                let rhs = self.immediate(bus, width)?;
                self.alu(4, width, self.read(bus, accumulator, width)?, rhs);
            }
            0xa4..=0xa7 | 0xaa..=0xaf => {
                self.string_op(bus, opcode, data_segment, repeat, instruction_ip)?
            }
            0xb0..=0xbf => {
                let width = if opcode & 8 == 0 {
                    Width::Byte
                } else {
                    Width::Word
                };
                let value = self.immediate(bus, width)?;
                self.write(
                    bus,
                    Operand::Register(usize::from(opcode & 7)),
                    width,
                    value,
                )?;
            }
            0xc2 | 0xc3 | 0xca | 0xcb => {
                let extra = if opcode & 1 == 0 {
                    self.immediate(bus, Width::Word)?
                } else {
                    0
                };
                self.ip = self.pop(bus)?;
                if opcode & 8 != 0 {
                    self.segments[CS] = self.pop(bus)?;
                }
                self.registers[SP] = self.registers[SP].wrapping_add(extra);
            }
            0xc4 | 0xc5 => {
                let (reg, Operand::Memory(seg, offset)) = self.mod_rm(bus, segment)? else {
                    return Err(unsupported());
                };
                let (pointer, selector) = self.far_pointer(bus, seg, offset)?;
                self.registers[reg] = pointer;
                self.segments[if opcode == 0xc4 { 0 } else { DS }] = selector;
            }
            0xc6 | 0xc7 => {
                let (operation, destination) = self.mod_rm(bus, segment)?;
                if operation != 0 {
                    return Err(unsupported());
                }
                let value = self.immediate(bus, width)?;
                self.write(bus, destination, width, value)?;
            }
            0xcc => return self.interrupt(bus, 3),
            0xcd => {
                let vector = self.fetch(bus)?;
                return self.interrupt(bus, vector);
            }
            0xce if self.flag(OF) => return self.interrupt(bus, 4),
            0xce => {}
            0xd0..=0xd3 => {
                let (operation, destination) = self.mod_rm(bus, segment)?;
                if operation == 6 {
                    return Err(unsupported());
                }
                let count = if opcode & 2 == 0 {
                    1
                } else {
                    self.registers[CX] as u8
                };
                if count != 0 {
                    let original = self.read(bus, destination, width)?;
                    let value = self.rotate_shift(operation, width, original, count);
                    self.write(bus, destination, width, value)?;
                }
            }
            0xd4 | 0xd5 => {
                let base = self.fetch(bus)?;
                let [al, ah] = self.registers[AX].to_le_bytes();
                if opcode == 0xd4 && base == 0 {
                    self.alu(4, Width::Byte, 0, 0);
                    return self.interrupt(bus, 0);
                }
                let (al, ah) = if opcode == 0xd4 {
                    (al % base, al / base)
                } else {
                    (ah.wrapping_mul(base).wrapping_add(al), 0)
                };
                self.registers[AX] = u16::from_le_bytes([al, ah]);
                self.set_result_flags(Width::Byte, u16::from(al));
            }
            0xd7 => {
                let offset = self.registers[BX].wrapping_add(self.registers[AX] & 255);
                let value = self.read(bus, Operand::Memory(data_segment, offset), Width::Byte)?;
                self.write(bus, accumulator, Width::Byte, value)?;
            }
            0xd8..=0xdf => {
                let (_, operand) = self.mod_rm(bus, segment)?;
                if matches!(operand, Operand::Memory(..)) {
                    self.read(bus, operand, Width::Word)?;
                }
            }
            0xcf => {
                self.ip = self.pop(bus)?;
                self.segments[CS] = self.pop(bus)?;
                self.flags = self.pop(bus)? & 0x0fd5;
            }
            0xe0..=0xe3 | 0xeb => {
                let displacement = i16::from(self.fetch(bus)? as i8);
                if opcode <= 0xe2 {
                    self.registers[CX] = self.registers[CX].wrapping_sub(1);
                }
                let cx = self.registers[CX];
                let take = match opcode {
                    0xe0 => cx != 0 && !self.flag(ZF),
                    0xe1 => cx != 0 && self.flag(ZF),
                    0xe2 => cx != 0,
                    0xe3 => cx == 0,
                    _ => true,
                };
                if take {
                    self.ip = self.ip.wrapping_add_signed(displacement);
                }
            }
            0xe4..=0xe7 | 0xec..=0xef => {
                let port = if opcode < 0xec {
                    u16::from(self.fetch(bus)?)
                } else {
                    self.registers[DX]
                };
                if opcode & 2 == 0 {
                    let low = bus.read_io(port)?;
                    let high = if width == Width::Word {
                        bus.read_io(port.wrapping_add(1))?
                    } else {
                        0
                    };
                    self.write(bus, accumulator, width, u16::from_le_bytes([low, high]))?;
                } else {
                    let [low, high] = self.registers[AX].to_le_bytes();
                    bus.write_io(port, low)?;
                    if width == Width::Word {
                        bus.write_io(port.wrapping_add(1), high)?;
                    }
                }
            }
            0xe8 | 0xe9 => {
                let displacement = self.immediate(bus, Width::Word)?;
                if opcode == 0xe8 {
                    self.push(bus, self.ip)?;
                }
                self.ip = self.ip.wrapping_add(displacement);
            }
            0x9a | 0xea => {
                let offset = self.immediate(bus, Width::Word)?;
                let selector = self.immediate(bus, Width::Word)?;
                if opcode == 0x9a {
                    self.push(bus, self.segments[CS])?;
                    self.push(bus, self.ip)?;
                }
                self.segments[CS] = selector;
                self.ip = offset;
            }
            0xf4 => self.halted = true,
            0xf5 => self.set_flag(CF, !self.flag(CF)),
            0xf6 | 0xf7 => {
                let (operation, operand) = self.mod_rm(bus, segment)?;
                self.arithmetic_group(bus, operation, operand, width, repeat.is_some())?;
            }
            0xf8 | 0xf9 => self.set_flag(CF, opcode & 1 != 0),
            0xfa => self.set_flag(IF, false),
            0xfb => {
                self.set_flag(IF, true);
                self.interrupt_shadow = true;
            }
            0xfc | 0xfd => self.set_flag(DF, opcode & 1 != 0),
            0xfe | 0xff => {
                let (operation, operand) = self.mod_rm(bus, segment)?;
                match operation {
                    0 | 1 => self.increment(bus, operand, width, operation == 1)?,
                    3 | 5 if width == Width::Word => {
                        let Operand::Memory(seg, offset) = operand else {
                            return Err(unsupported());
                        };
                        let (pointer, selector) = self.far_pointer(bus, seg, offset)?;
                        if operation == 3 {
                            self.push(bus, self.segments[CS])?;
                            self.push(bus, self.ip)?;
                        }
                        self.ip = pointer;
                        self.segments[CS] = selector;
                    }
                    2 | 4 | 6 if width == Width::Word => {
                        let value = self.read(bus, operand, width)?;
                        match operation {
                            2 => {
                                self.push(bus, self.ip)?;
                                self.ip = value;
                            }
                            4 => self.ip = value,
                            _ => {
                                // PUSH SP stores the decremented value on the 8086.
                                let value = if matches!(operand, Operand::Register(SP)) {
                                    value.wrapping_sub(2)
                                } else {
                                    value
                                };
                                self.push(bus, value)?;
                            }
                        }
                    }
                    _ => return Err(unsupported()),
                }
            }
            _ => return Err(unsupported()),
        }
        if trace && self.flag(TF) && !self.interrupt_shadow {
            return self.interrupt(bus, 1);
        }
        Ok(())
    }
}
