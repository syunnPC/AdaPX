// SPDX-License-Identifier: Apache-2.0

use super::{descriptor, dword, slot, word, DIRECTORY, PROCESSOR_TABLE};
use crate::machine::IP_ID;

const DIRECTORY_INDEX: usize = 5;
const ENTRY_BYTES: usize = 16;
const TABLE_BYTES: usize = 6 * ENTRY_BYTES;
const PROCESSOR_DP: usize = 264;
const PROCESSOR_AP: usize = 88;
const PROCESS_DP: usize = 192;
const PROCESS_AP: usize = 112;
const CONTEXT_OFFSET: usize = 48;
const CONTEXT_AP: usize = 64;

pub(super) struct BootIp {
    table: usize,
    processor: usize,
    pco: usize,
    process: usize,
}

fn ad(index: u32) -> u32 {
    (DIRECTORY_INDEX as u32) << 20 | 0x000c_0001 | index << 4
}

impl BootIp {
    pub(super) fn allocate(allocate: &mut impl FnMut(usize, usize) -> usize) -> Self {
        Self {
            table: allocate(TABLE_BYTES, 0),
            processor: allocate(PROCESSOR_DP, PROCESSOR_AP),
            pco: allocate(10, 0),
            process: allocate(PROCESS_DP, PROCESS_AP),
        }
    }

    pub(super) fn initialize(self, ram: &mut [u8], mailbox: usize) {
        let Self {
            table,
            processor,
            pco,
            process,
        } = self;
        let processor_ad = 0x001c_0001 | u32::from(IP_ID) << 4;
        let gdp_start_ad = 0x001c_0015;
        let context = process - CONTEXT_OFFSET;
        let control = processor + 8;

        ram[table] = 4;
        ram[table + 9] = 1;
        descriptor(
            ram,
            DIRECTORY + ENTRY_BYTES * DIRECTORY_INDEX,
            table,
            TABLE_BYTES,
            0,
            1,
        );
        descriptor(
            ram,
            PROCESSOR_TABLE + ENTRY_BYTES * usize::from(IP_ID),
            processor,
            PROCESSOR_DP,
            PROCESSOR_AP,
            0x46,
        );
        descriptor(ram, table + ENTRY_BYTES, pco, 10, 0, 16);
        descriptor(
            ram,
            table + 3 * ENTRY_BYTES,
            process,
            PROCESS_DP,
            PROCESS_AP,
            0x45,
        );
        descriptor(ram, table + 5 * ENTRY_BYTES, mailbox, 4, 0, 0);

        let control_ote = table + 2 * ENTRY_BYTES;
        dword(ram, control_ote, (processor_ad & 0xfff0_fff0) | 0x0e);
        word(ram, control_ote + 4, 255);
        word(ram, control_ote + 6, 8);
        ram[control_ote + 8] = 0x40;
        ram[control_ote + 9] = 1;
        let context_ote = table + 4 * ENTRY_BYTES;
        dword(ram, context_ote, (ad(3) & 0xfff0_fff0) | 6);
        ram[context_ote + 8] = 0x44;
        ram[context_ote + 9] = 1;
        word(ram, context_ote + 12, CONTEXT_OFFSET as u16);
        word(ram, context_ote + 14, CONTEXT_AP as u16 - 1);

        for (index, descriptor) in [
            (0, processor_ad),
            (2, ad(1)),
            (3, 0x003e_00bf),
            (4, 0x002c_0021),
            (6, ad(2)),
            (21, ad(3)),
        ] {
            slot(ram, processor, index, descriptor);
        }
        for (index, descriptor) in [(0, ad(3)), (1, ad(4))] {
            slot(ram, process, index, descriptor);
        }
        slot(ram, context, 9, ad(5));
        slot(ram, context, 10, gdp_start_ad);
        word(ram, process + 2, 8);
        word(ram, process + 16, 4);

        word(ram, control + 0x60, 0x4d);
        word(ram, control + 0x62, 0x7f00);
        word(ram, control + 0x64, 0xff00);
        word(ram, pco + 6, 1);
        word(ram, pco + 8, IP_ID);
    }
}
