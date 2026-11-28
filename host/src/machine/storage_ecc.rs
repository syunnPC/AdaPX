// SPDX-License-Identifier: Apache-2.0

use std::collections::BTreeMap;

// Intel iSBC 432/205 drawing 112338, sheets 2, 4, 6 and 9.
// S.A.D.0 is the low data bit and RAM.ECC.0 is the low check bit.
const MASKS: [u32; 7] = [
    0xaaaa_aaaa,
    0xcccc_cccc,
    0xf0f0_f0f0,
    0xff00_ffff,
    0xffff_00ff,
    0xffff_ff00,
    0x9669_6969,
];

fn generate(data: u32) -> u8 {
    MASKS.iter().enumerate().fold(0, |code, (bit, mask)| {
        code | (((data & mask).count_ones() & 1) as u8) << bit
    })
}

#[derive(Default)]
pub(super) struct StorageEcc {
    // Ordinary writes implicitly store the generated check bits.
    exceptional: BTreeMap<usize, Exceptional>,
}

struct Exceptional {
    raw: u32,
    check: u8,
    visible: u32,
}

pub(super) enum Check {
    Clean(u32),
    Corrected(u32, u8),
    Uncorrectable,
}

impl StorageEcc {
    pub(super) fn store(&mut self, address: usize, raw: u32, supplied: u8) -> u32 {
        let check = supplied & 0x7f;
        let visible = match Self::decode(raw, check) {
            Check::Clean(data) => {
                self.exceptional.remove(&address);
                return data;
            }
            Check::Corrected(data, _) => data,
            Check::Uncorrectable => raw,
        };
        self.exceptional.insert(
            address,
            Exceptional {
                raw,
                check,
                visible,
            },
        );
        visible
    }

    pub(super) fn raw(&self, address: usize, data: u32) -> (u32, u8) {
        self.exceptional
            .get(&address)
            .map(|entry| (entry.raw, entry.check))
            .unwrap_or_else(|| (data, generate(data)))
    }

    pub(super) fn check(&self, address: usize, data: u32) -> Check {
        self.exceptional
            .get(&address)
            .map(|word| Self::decode(word.raw, word.check))
            .unwrap_or(Check::Clean(data))
    }

    fn decode(data: u32, check: u8) -> Check {
        let syndrome = check ^ generate(data);
        if syndrome == 0 {
            return Check::Clean(data);
        }
        if syndrome.is_power_of_two() {
            return Check::Corrected(data, syndrome);
        }
        if syndrome.count_ones() % 2 == 1 {
            for bit in 0..32 {
                if syndrome == generate(1 << bit) {
                    return Check::Corrected(data ^ (1 << bit), syndrome);
                }
            }
            // Sheet 9 reports odd, nonzero syndromes as correctable.
            // An unmapped syndrome supplies no single data bit to flip.
            return Check::Corrected(data, syndrome);
        }
        Check::Uncorrectable
    }

    pub(super) fn reconcile(&mut self, memory: &[u8]) {
        self.exceptional.retain(|&address, entry| {
            memory
                .get(address..address + 4)
                .is_some_and(|bytes| bytes == entry.visible.to_le_bytes())
        });
    }

    pub(super) fn invalidate(&mut self, address: usize, length: usize) {
        if !self.exceptional.is_empty() && length != 0 {
            let first = address & !3;
            let last = address.saturating_add(length - 1) & !3;
            if first == last {
                self.exceptional.remove(&first);
            } else {
                self.exceptional
                    .retain(|&word, _| word < first || word > last);
            }
        }
    }
}
