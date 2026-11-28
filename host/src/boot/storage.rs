// SPDX-License-Identifier: Apache-2.0

use super::{descriptor, dword, slot, system_ad, word, DIRECTORY};

pub(super) const ACCESS_LENGTH: usize = 160;
pub(super) const ENTRY_COUNT: usize = 3;
const HEAP_COUNT: usize = 8;
const HEAP_TABLE_SIZE: usize = 16 * (HEAP_COUNT + 1);
const ARENA_BYTES: usize = 4096;

pub(super) struct Storage {
    table: usize,
    resource: usize,
    pso: usize,
    tco: usize,
    arena: usize,
}

impl Storage {
    pub(super) fn allocate(allocate: &mut impl FnMut(usize, usize) -> usize) -> Self {
        Self {
            table: allocate(HEAP_TABLE_SIZE, 0),
            resource: allocate(4, 12),
            pso: allocate(32, 0),
            tco: allocate(4, 4),
            arena: allocate(ARENA_BYTES, 0),
        }
    }

    pub(super) fn initialize(
        &self,
        ram: &mut [u8],
        table: usize,
        first: usize,
        context: usize,
        tdo: u32,
    ) {
        descriptor(ram, DIRECTORY + 128, self.table, HEAP_TABLE_SIZE, 0, 1);
        dword(ram, self.table, 0x0010_0004);
        ram[self.table + 9] = 1;
        for entry in 1..HEAP_COUNT {
            dword(ram, self.table + entry * 16, ((entry + 1) as u32) << 20);
        }

        for (i, (fence, dp, ap, kind)) in [
            (self.resource, 4, 12, 9),
            (self.pso, 32, 0, 10),
            (self.tco, 4, 4, 14),
        ]
        .into_iter()
        .enumerate()
        {
            descriptor(ram, table + 16 * (first + i), fence, dp, ap, kind);
        }

        let pso = system_ad((first + 1) as u32);
        slot(ram, self.resource, 0, pso);
        slot(ram, self.resource, 1, 0x0080_0001);
        word(ram, self.resource + 2, 1);
        word(ram, table + 16 + 10, 1);
        word(ram, self.pso + 2, 1);
        word(ram, self.pso + 4, 1);
        dword(ram, self.pso + 16, self.arena as u32);
        dword(ram, self.pso + 20, (self.arena + ARENA_BYTES) as u32);
        ram[self.pso + 24] = 1;
        slot(ram, self.tco, 0, tdo);

        // Only the monitor receives the resource and its writable management views.
        slot(ram, context, 26, system_ad(first as u32));
        slot(ram, context, 27, 0x002c_0081);
        slot(ram, context, 28, pso);
        slot(ram, context, 29, system_ad((first + 2) as u32));
    }
}
