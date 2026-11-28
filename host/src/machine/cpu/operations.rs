// SPDX-License-Identifier: Apache-2.0

use super::{AttachedProcessor, Multibus, Operand, Width, AF, AX, CF, CX, DF, DI, DX, OF, SI, ZF};

impl AttachedProcessor {
    pub(super) fn string_op(
        &mut self,
        bus: &mut Multibus,
        opcode: u8,
        segment: usize,
        repeat: Option<bool>,
        start: u16,
    ) -> Result<(), String> {
        if repeat.is_some() && self.registers[CX] == 0 {
            return Ok(());
        }
        let width = Width::from_bit(opcode);
        let source = Operand::Memory(segment, self.registers[SI]);
        let destination = Operand::Memory(0, self.registers[DI]);
        let accumulator = Operand::Register(AX);
        let delta = if self.flag(DF) {
            width.bytes().wrapping_neg()
        } else {
            width.bytes()
        };
        let group = opcode & !1;
        match group {
            0xa4 | 0xac => {
                let value = self.read(bus, source, width)?;
                self.write(
                    bus,
                    if group == 0xa4 {
                        destination
                    } else {
                        accumulator
                    },
                    width,
                    value,
                )?;
            }
            0xaa => self.write(bus, destination, width, self.registers[AX])?,
            0xa6 | 0xae => {
                let left =
                    self.read(bus, if group == 0xa6 { source } else { accumulator }, width)?;
                let right = self.read(bus, destination, width)?;
                self.alu(7, width, left, right);
            }
            _ => unreachable!(),
        }
        if matches!(group, 0xa4 | 0xa6 | 0xac) {
            self.registers[SI] = self.registers[SI].wrapping_add(delta);
        }
        if group != 0xac {
            self.registers[DI] = self.registers[DI].wrapping_add(delta);
        }
        if let Some(equal) = repeat {
            self.registers[CX] -= 1;
            if self.registers[CX] != 0 && (!matches!(group, 0xa6 | 0xae) || self.flag(ZF) == equal)
            {
                self.ip = start;
            }
        }
        Ok(())
    }

    pub(super) fn adjust_decimal(&mut self, opcode: u8) {
        let [mut al, mut ah] = self.registers[AX].to_le_bytes();
        let auxiliary = al & 15 > 9 || self.flag(AF);
        let subtract = matches!(opcode, 0x2f | 0x3f);
        if opcode < 0x30 {
            let threshold = if self.flag(AF) { 0x9f } else { 0x99 };
            let carry = al > threshold || self.flag(CF);
            if auxiliary {
                al = if subtract {
                    al.wrapping_sub(6)
                } else {
                    al.wrapping_add(6)
                };
            }
            if carry {
                al = if subtract {
                    al.wrapping_sub(0x60)
                } else {
                    al.wrapping_add(0x60)
                };
            }
            self.set_flag(CF, carry);
            self.set_result_flags(Width::Byte, u16::from(al));
        } else {
            if auxiliary {
                al = if subtract {
                    al.wrapping_sub(6)
                } else {
                    al.wrapping_add(6)
                };
                ah = if subtract {
                    ah.wrapping_sub(1)
                } else {
                    ah.wrapping_add(1)
                };
            }
            al &= 15;
            self.set_flag(CF, auxiliary);
        }
        self.set_flag(AF, auxiliary);
        self.registers[AX] = u16::from_le_bytes([al, ah]);
    }

    pub(super) fn rotate_shift(
        &mut self,
        operation: usize,
        width: Width,
        original: u16,
        count: u8,
    ) -> u16 {
        let mut value = original;
        for _ in 0..count {
            let low = value & 1 != 0;
            let high = value & width.sign() != 0;
            let (shifted, carry) = match operation {
                0 => ((value << 1) | u16::from(high), high),
                1 => ((value >> 1) | if low { width.sign() } else { 0 }, low),
                2 => ((value << 1) | u16::from(self.flag(CF)), high),
                3 => (
                    (value >> 1) | if self.flag(CF) { width.sign() } else { 0 },
                    low,
                ),
                4 => (value << 1, high),
                5 => (value >> 1, low),
                7 => ((value >> 1) | (value & width.sign()), low),
                _ => unreachable!(),
            };
            value = shifted & width.mask();
            self.set_flag(CF, carry);
        }
        if count == 1 {
            let overflow = match operation {
                0 | 2 | 4 => (value & width.sign() != 0) != self.flag(CF),
                1 | 3 => (value ^ (value << 1)) & width.sign() != 0,
                5 => original & width.sign() != 0,
                _ => false,
            };
            self.set_flag(OF, overflow);
        }
        if count != 0 && operation >= 4 {
            self.set_result_flags(width, value);
        }
        value
    }

    pub(super) fn arithmetic_group(
        &mut self,
        bus: &mut Multibus,
        operation: usize,
        operand: Operand,
        width: Width,
        repeat: bool,
    ) -> Result<(), String> {
        let rhs = self.read(bus, operand, width)?;
        match operation {
            0 => {
                let mask = self.immediate(bus, width)?;
                self.alu(4, width, rhs, mask);
            }
            2 => self.write(bus, operand, width, !rhs)?,
            3 => {
                let value = self.alu(5, width, 0, rhs);
                self.write(bus, operand, width, value)?;
            }
            4 | 5 => {
                let signed = operation == 5;
                let product = match (width, signed) {
                    (Width::Byte, false) => i64::from(self.registers[AX] as u8) * i64::from(rhs),
                    (Width::Byte, true) => {
                        i64::from(self.registers[AX] as i8) * i64::from(rhs as i8)
                    }
                    (Width::Word, false) => i64::from(self.registers[AX]) * i64::from(rhs),
                    (Width::Word, true) => {
                        i64::from(self.registers[AX] as i16) * i64::from(rhs as i16)
                    }
                };
                self.registers[AX] = product as u16;
                if width == Width::Word {
                    self.registers[DX] = (product >> 16) as u16;
                }
                let high = if signed {
                    product < -i64::from(width.sign()) || product >= i64::from(width.sign())
                } else {
                    product > i64::from(width.mask())
                };
                self.set_flag(CF, high);
                self.set_flag(OF, high);
            }
            6 | 7 => {
                let dividend =
                    (u32::from(self.registers[DX]) << 16) | u32::from(self.registers[AX]);
                let (numerator, denominator) = match (width, operation) {
                    (Width::Byte, 6) => (i64::from(self.registers[AX]), i64::from(rhs)),
                    (Width::Byte, _) => {
                        (i64::from(self.registers[AX] as i16), i64::from(rhs as i8))
                    }
                    (Width::Word, 6) => (i64::from(dividend), i64::from(rhs)),
                    (Width::Word, _) => (i64::from(dividend as i32), i64::from(rhs as i16)),
                };
                let bound = if operation == 6 {
                    i64::from(width.mask())
                } else {
                    i64::from(width.sign()) - 1
                };
                let min = if operation == 6 { 0 } else { -bound };
                let Some(quotient) = numerator
                    .checked_div(denominator)
                    .filter(|q| (min..=bound).contains(q))
                else {
                    return self.interrupt(bus, 0);
                };
                // REP reverses the signed quotient on the original 8086.
                let quotient = if operation == 7 && repeat {
                    -quotient
                } else {
                    quotient
                };
                let remainder = numerator % denominator;
                match width {
                    Width::Byte => {
                        self.registers[AX] = u16::from_le_bytes([quotient as u8, remainder as u8])
                    }
                    Width::Word => {
                        self.registers[AX] = quotient as u16;
                        self.registers[DX] = remainder as u16;
                    }
                }
            }
            _ => return Err("invalid 8086 group 3 encoding".into()),
        }
        Ok(())
    }
}
