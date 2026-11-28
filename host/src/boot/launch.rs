// SPDX-License-Identifier: Apache-2.0

use super::{descriptor, dword, slot, system_ad, word};

pub(super) const ACCESS_LENGTH: usize = 204;
pub(super) const ENTRY_COUNT: usize = 5;

pub(super) struct Launch {
    resource: usize,
    pso: usize,
    config: usize,
    info: usize,
    arena: usize,
    bytes: usize,
}

pub(super) struct Layout {
    pub(super) context_bytes: usize,
    pub(super) access_bytes: usize,
    pub(super) initial_sp: usize,
    pub(super) entry_index: usize,
}

impl Launch {
    pub(super) fn allocate(
        context_bytes: usize,
        access_bytes: usize,
        allocate: &mut impl FnMut(usize, usize) -> usize,
    ) -> Self {
        let bytes = 8 + context_bytes.next_multiple_of(8) + access_bytes.next_multiple_of(8);
        Self {
            resource: allocate(4, 12),
            pso: allocate(32, 0),
            config: allocate(4, 4),
            info: allocate(16, 0),
            arena: allocate(bytes, 0),
            bytes,
        }
    }

    pub(super) fn initialize(
        &self,
        ram: &mut [u8],
        table: usize,
        first: usize,
        context: usize,
        tdo: u32,
        layout: Layout,
    ) {
        for (i, (fence, dp, ap, kind)) in [
            (self.resource, 4, 12, 9),
            (self.pso, 32, 0, 10),
            (self.config, 4, 4, 14),
            (self.info, 16, 0, 0),
        ]
        .into_iter()
        .enumerate()
        {
            descriptor(ram, table + 16 * (first + i), fence, dp, ap, kind);
        }
        dword(ram, table, (((first + 4) as u32) << 20) | 4);
        word(ram, table + 16 + 10, 1);
        slot(ram, self.resource, 0, system_ad((first + 1) as u32));
        slot(ram, self.resource, 1, 0x0030_0001);
        word(ram, self.resource + 2, 1);
        word(ram, self.pso + 2, 1);
        word(ram, self.pso + 4, 1);
        dword(ram, self.pso + 16, self.arena as u32);
        dword(ram, self.pso + 20, (self.arena + self.bytes) as u32);
        ram[self.pso + 24] = 1;
        slot(ram, self.config, 0, tdo);
        ram[self.config + 1] = 0x24;

        let description =
            ((layout.access_bytes as u32 - 1) << 16) | (layout.context_bytes as u32 - 1);
        dword(ram, self.info, description);
        dword(ram, self.info + 4, (layout.initial_sp as u32) << 16);
        dword(
            ram,
            self.info + 8,
            (64 << 16) | (layout.entry_index as u32 * 4),
        );
        slot(ram, context, 45, system_ad((first + 2) as u32));
        slot(ram, context, 46, system_ad(first as u32));
        dword(ram, self.info + 12, (first + 4) as u32);
        slot(ram, context, 48, 0x0034_0001 | ((first + 3) as u32) << 4);
        slot(ram, context, 49, 0x002c_0031);
        slot(ram, context, 50, system_ad((first + 1) as u32));
    }
}
