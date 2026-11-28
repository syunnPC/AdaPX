// SPDX-License-Identifier: Apache-2.0

use super::{descriptor, dword, slot, system_ad, word, DIRECTORY, STACK_ENTRIES};

pub(super) const ACCESS_LENGTH: usize = 304;
pub(super) const ENTRY_COUNT: usize = 9;
const MAX_SEGMENTS: usize = 8;
const HEAP_ENTRIES: usize = MAX_SEGMENTS + 4;
const STACK_BYTES: usize = STACK_ENTRIES * 16;
pub(super) const MAX_ARENA: usize = 140 * 1024;

pub(super) struct Module {
    heap: usize,
    stack: usize,
    objects: [usize; ENTRY_COUNT],
}

pub(super) struct Monitor {
    pub(super) table: usize,
    pub(super) first: usize,
    pub(super) context: usize,
    pub(super) dispatch: u32,
    pub(super) tdo: u32,
    pub(super) arena: (usize, usize),
}

const GEOMETRY: [(usize, usize, u8); ENTRY_COUNT] = [
    (4, 28, 9),
    (32, 0, 10),
    (4, 4, 14),
    (4, 4, 14),
    (0, 4 * (12 + MAX_SEGMENTS), 2),
    (96, 52, 5),
    (72, 36, 8),
    (22, 12, 7),
    (22, 12, 7),
];

impl Module {
    pub(super) fn allocate(allocate: &mut impl FnMut(usize, usize) -> usize) -> Self {
        Self {
            heap: allocate(16 * HEAP_ENTRIES, 0),
            stack: allocate(STACK_BYTES, 0),
            objects: GEOMETRY.map(|(dp, ap, _)| allocate(dp, ap)),
        }
    }

    pub(super) fn initialize(&self, ram: &mut [u8], monitor: Monitor) {
        let [resource, pso, code_type, context_type, domain, process, carrier, done, faults] =
            self.objects;
        for (i, (&fence, (dp, ap, kind))) in self.objects.iter().zip(GEOMETRY).enumerate() {
            descriptor(
                ram,
                monitor.table + 16 * (monitor.first + i),
                fence,
                dp,
                ap,
                kind,
            );
        }
        descriptor(ram, DIRECTORY + 16 * 9, self.heap, 16 * HEAP_ENTRIES, 0, 1);
        dword(ram, self.heap, 0x0010_0004);
        ram[self.heap + 9] = 1;
        for entry in 1..HEAP_ENTRIES - 1 {
            dword(ram, self.heap + 16 * entry, ((entry + 1) as u32) << 20);
        }
        descriptor(ram, DIRECTORY + 16 * 10, self.stack, STACK_BYTES, 0, 1);
        ram[self.stack] = 0x24;
        ram[self.stack + 9] = 1;
        word(ram, self.stack + 4, ((STACK_ENTRIES - 1) as u16) << 4);

        let ad = |i| system_ad((monitor.first + i) as u32);
        slot(ram, resource, 0, ad(1));
        slot(ram, resource, 1, 0x0090_0001);
        slot(ram, resource, 3, 0x002c_0091);
        slot(ram, resource, 4, ad(1));
        slot(ram, resource, 5, ad(4) & !(1 << 19));
        slot(ram, resource, 6, 0x002c_00a1);
        word(ram, resource + 2, 1);
        word(ram, pso + 2, 1);
        word(ram, pso + 4, 1);
        dword(ram, pso + 8, monitor.arena.0 as u32);
        dword(ram, pso + 12, monitor.arena.1 as u32);
        dword(ram, pso + 16, monitor.arena.0 as u32);
        dword(ram, pso + 20, monitor.arena.1 as u32);
        ram[pso + 24] = 1;
        for (object, kind) in [(code_type, 0x23), (context_type, 0x24)] {
            ram[object + 1] = kind;
            slot(ram, object, 0, monitor.tdo);
        }

        // The monitor, domain and process may hold descriptors at level 1.
        for i in [1, monitor.first + 4, monitor.first + 5] {
            word(ram, monitor.table + 16 * i + 10, 1);
        }
        slot(ram, domain, 0, ad(4) & !(1 << 19));
        for (i, image) in [
            (0, ad(1)),
            (1, 0x00ae_0001),
            (5, ad(6)),
            (6, monitor.dispatch | (1 << 16)),
            (7, monitor.dispatch | (1 << 16)),
            (12, ad(8)),
        ] {
            slot(ram, process, i, image);
        }
        word(ram, process + 4, 255);
        word(ram, process + 6, 103);
        for offset in [16, 18, 28, 30] {
            word(ram, process + offset, u16::MAX);
        }
        word(ram, process + 20, 9);
        word(ram, process + 32, 16);
        for (i, image) in [(2, monitor.dispatch | (1 << 16)), (4, ad(6)), (7, ad(5))] {
            slot(ram, carrier, i, image);
        }
        word(ram, carrier + 2, 9);
        word(ram, done + 4, 16);
        word(ram, faults + 4, 16);
        dword(
            ram,
            monitor.table + 16 * (monitor.first + 7) + 12,
            monitor.tdo,
        );

        for (i, image) in [
            (64, ad(0)),
            (65, ad(2)),
            (66, ad(3)),
            (67, ad(4)),
            (68, ad(5)),
            (69, ad(6)),
            (71, (ad(7) & !0xe) | 4),
            (72, (ad(8) & !0xe) | 4),
            (73, (ad(7) & !0xe) | 8),
        ] {
            slot(ram, monitor.context, i, image);
        }
    }
}
