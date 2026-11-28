// SPDX-License-Identifier: Apache-2.0

use super::{descriptor, dword, slot, system_ad, word, DIRECTORY, SHARED_DATA_SLOT, STACK_ENTRIES};

pub(super) const DEFAULT_WORKERS: usize = 2;
pub(super) const MAX_TASKS: usize = 8;
pub(super) const fn entry_count(workers: usize) -> usize {
    if workers == 0 {
        0
    } else {
        8 * workers + 6
    }
}
pub(super) const ACCESS_LENGTH: usize = 104;
pub(super) const TASK_CLOCK_SLOT: usize = 15;
pub(super) const TASK_PRIORITY_SLOT: usize = 76;
pub(super) const LEGACY_PRIORITY_SLOT: usize = 38;

const STACK_BYTES: usize = 16 * STACK_ENTRIES;
const PORT_HEADER: usize = 16;
const PORT_ENTRY: usize = 6;

pub(super) struct Layout {
    pub(super) context_length: usize,
    pub(super) access_length: usize,
    pub(super) child_dp: usize,
    pub(super) child_ap: usize,
    pub(super) data_size: usize,
    pub(super) domain_ap: usize,
}

pub(super) struct Primary {
    pub(super) table: usize,
    pub(super) context: usize,
    pub(super) domain: usize,
    pub(super) dispatch: usize,
    pub(super) dispatch_ad: u32,
    pub(super) pso_ad: u32,
    pub(super) generic_tdo_ad: u32,
    pub(super) shared_data: Option<u32>,
    pub(super) deferred_worker: bool,
    pub(super) task_objects: Option<(usize, usize)>,
}

struct Object {
    index: usize,
    fence: usize,
    dp: usize,
    ap: usize,
    kind: u8,
}

impl Object {
    fn describe(&self, ram: &mut [u8], table: usize) {
        descriptor(
            ram,
            table + 16 * self.index,
            self.fence,
            self.dp,
            self.ap,
            self.kind,
        );
    }

    fn system(&self) -> u32 {
        system_ad(self.index as u32)
    }

    fn scalar(&self) -> u32 {
        0x003c_0001 | (self.index as u32) << 4
    }

    fn open_port(&self, ram: &mut [u8]) {
        debug_assert_eq!(self.kind, 7);
        word(ram, self.fence + 4, PORT_HEADER as u16);
        for next in ((PORT_HEADER + PORT_ENTRY)..self.dp).step_by(PORT_ENTRY) {
            word(ram, self.fence + next - PORT_ENTRY, next as u16);
        }
    }
}

struct Worker {
    context: Object,
    child: Object,
    data: Object,
    domain: Object,
    process: Object,
    carrier: Object,
    stack: usize,
}

// Kernel images reserve slot 76 to request the default diagnostic task.
pub(super) const KERNEL_DIAGNOSTIC_ACCESS: usize = 4 * 77;
const DIAGNOSTIC_ACCESS: usize = 4 * 22;
pub(super) const DIAGNOSTIC_ENTRIES: usize = 9;

pub(super) struct Diagnostic<'a> {
    code: Object,
    context: Object,
    data: Object,
    domain: Object,
    process: Object,
    handler: Object,
    dispatch: Object,
    carrier: Object,
    report: Object,
    image: &'a [u8],
    initial_data: &'a [u8],
    initial_sp: u16,
}

impl<'a> Diagnostic<'a> {
    pub(super) fn allocate(
        first: usize,
        image: super::Program<'a>,
        report: usize,
        allocate: &mut impl FnMut(usize, usize) -> usize,
    ) -> Result<Self, String> {
        if image.segments.len() != 1 || image.bank_bytes != 0 {
            return Err("the GDP diagnostic must fit one instruction object".into());
        }
        let code = image.segments[0];
        let field = |i| u16::from_le_bytes([code[i], code[i + 1]]);
        let dp = usize::from(field(0)) + 1;
        let ap = usize::from(field(2)) + 1;
        if ap < DIAGNOSTIC_ACCESS || !(16..=dp).contains(&usize::from(field(4))) {
            return Err("invalid GDP diagnostic context".into());
        }
        let mut index = first;
        let mut place = |dp, ap, kind| {
            let object = Object {
                index,
                fence: allocate(dp, ap),
                dp,
                ap,
                kind,
            };
            index += 1;
            object
        };
        let diagnostic = Self {
            code: place(code.len(), 0, 0x23),
            context: place(dp, ap, 0x24),
            data: place(image.data_size, 0, 0),
            domain: place(1, 12, 2),
            process: place(96, 52, 5),
            handler: place(72, 36, 8),
            dispatch: place(PORT_HEADER + PORT_ENTRY, 12, 7),
            carrier: place(12, 36, 8),
            report: Object {
                index: first + DIAGNOSTIC_ENTRIES - 1,
                fence: report,
                dp: 16,
                ap: 0,
                kind: 0,
            },
            image: code,
            initial_data: image.initial_data,
            initial_sp: field(4),
        };
        debug_assert_eq!(index, diagnostic.report.index);
        Ok(diagnostic)
    }

    pub(super) fn initialize(
        &self,
        ram: &mut [u8],
        table: usize,
        tdo: u32,
        processor: usize,
        local_pco: u32,
    ) {
        for object in [
            &self.code,
            &self.context,
            &self.data,
            &self.domain,
            &self.process,
            &self.handler,
            &self.dispatch,
            &self.carrier,
            &self.report,
        ] {
            object.describe(ram, table);
        }
        for object in [&self.data, &self.report] {
            dword(ram, table + 16 * object.index + 12, tdo);
        }
        ram[self.code.fence..self.code.fence + self.image.len()].copy_from_slice(self.image);
        let data = self.data.fence;
        ram[data..data + self.initial_data.len()].copy_from_slice(self.initial_data);
        slot(ram, self.domain.fence, 2, self.code.system());
        let context = self.context.fence;
        for (index, ad) in [
            (0, self.context.scalar()),
            (1, self.data.scalar()),
            (3, self.domain.system()),
            (5, self.domain.system()),
            (16, self.data.scalar()),
            (17, 0x003c_0101),
            (20, self.report.scalar() & !(1 << 19)),
            (21, port_right(local_pco, 2)),
        ] {
            slot(ram, context, index, ad);
        }
        word(ram, context + 2, self.initial_sp);
        word(ram, context + 4, 8);
        word(ram, context + 6, 64);
        for (index, ad) in [
            (3, self.context.scalar()),
            (4, self.data.scalar()),
            (5, self.handler.system()),
            (6, self.dispatch.system()),
        ] {
            slot(ram, self.process.fence, index, ad);
        }
        word(ram, self.process.fence + 20, 1);
        word(ram, self.handler.fence + 2, 9);
        slot(ram, self.handler.fence, 7, self.process.system());
        word(ram, self.dispatch.fence + 6, PORT_HEADER as u16);
        word(ram, self.dispatch.fence + 8, PORT_HEADER as u16);
        slot(ram, self.dispatch.fence, 2, self.handler.system());
        slot(ram, processor, 18, self.carrier.system());
        slot(ram, processor, 19, self.dispatch.system());
    }
}

pub(super) struct NativeProcesses {
    workers: Vec<Worker>,
    roles: Vec<Object>,
    messages: Vec<Object>,
    request: Object,
    reply: Object,
    parked: Object,
    fault: Object,
}

impl NativeProcesses {
    pub(super) fn contexts(&self) -> impl Iterator<Item = usize> + '_ {
        self.workers.iter().map(|worker| worker.context.fence)
    }

    pub(super) fn allocate(
        first_entry: usize,
        count: usize,
        layout: Layout,
        allocate: &mut impl FnMut(usize, usize) -> usize,
    ) -> Self {
        let stacks: Vec<_> = (0..count).map(|_| allocate(STACK_BYTES, 0)).collect();
        let mut index = first_entry;
        let mut place = |dp, ap, kind| {
            let object = Object {
                index,
                fence: allocate(dp, ap),
                dp,
                ap,
                kind,
            };
            index += 1;
            object
        };
        let workers = stacks
            .into_iter()
            .map(|stack| Worker {
                context: place(layout.context_length, layout.access_length, 0x24),
                child: place(layout.child_dp, layout.child_ap, 0x24),
                data: place(layout.data_size, 0, 0),
                domain: place(1, layout.domain_ap, 2),
                process: place(96, 52, 5),
                carrier: place(72, 36, 8),
                stack,
            })
            .collect();
        let roles = (0..=count).map(|_| place(4, 0, 0)).collect();
        let messages = (0..=count).map(|_| place(4, 0, 0)).collect();
        let mut port = |entries| place(PORT_HEADER + PORT_ENTRY * entries, 8 + 4 * entries, 7);
        let request = port(1);
        let reply = port(1);
        let parked = port(count);
        let fault = port(count);
        debug_assert_eq!(index, first_entry + entry_count(count));

        Self {
            workers,
            roles,
            messages,
            request,
            reply,
            parked,
            fault,
        }
    }

    pub(super) fn initialize(&self, ram: &mut [u8], initial_data: &[u8], primary: Primary) {
        for port in [&self.request, &self.reply, &self.parked, &self.fault] {
            port.describe(ram, primary.table);
            port.open_port(ram);
        }
        for (i, (role, message)) in self.roles.iter().zip(&self.messages).enumerate() {
            role.describe(ram, primary.table);
            message.describe(ram, primary.table);
            dword(ram, role.fence, i as u32);
        }
        let fault = if primary
            .task_objects
            .is_some_and(|(_, slot)| slot == TASK_PRIORITY_SLOT)
        {
            self.parked.system()
        } else {
            self.fault.system()
        };
        for (index, worker) in self.workers.iter().enumerate() {
            ram[worker.data.fence..worker.data.fence + initial_data.len()]
                .copy_from_slice(initial_data);
            worker.initialize(ram, &primary, index, fault);
        }

        let queued = self.workers.len() - usize::from(primary.deferred_worker);
        let last = PORT_HEADER + PORT_ENTRY * (queued - 1);
        word(ram, primary.dispatch + 4, (last + PORT_ENTRY) as u16);
        word(ram, primary.dispatch + 6, PORT_HEADER as u16);
        word(ram, primary.dispatch + 8, last as u16);
        for (i, worker) in self.workers.iter().take(queued).enumerate() {
            let entry = PORT_HEADER + PORT_ENTRY * i;
            let next = if entry == last { 0 } else { entry + PORT_ENTRY };
            word(ram, primary.dispatch + entry, next as u16);
            slot(ram, primary.dispatch, 2 + i, worker.carrier.system());
            if let Some((first, priority_slot)) = primary.task_objects {
                // Each worker first requeues its carrier with its Ada priority.
                dword(ram, primary.dispatch + entry + 2, 0xffff_0000);
                let index = first + 1 + i;
                descriptor(
                    ram,
                    primary.table + 16 * index,
                    worker.carrier.fence + 8,
                    4,
                    0,
                    0,
                );
                dword(ram, primary.table + 16 * index + 12, primary.generic_tdo_ad);
                slot(
                    ram,
                    primary.context,
                    priority_slot + i,
                    0x003c_0001 | (index as u32) << 4,
                );
            }
        }

        for (i, context) in std::iter::once(primary.context)
            .chain(self.workers.iter().map(|worker| worker.context.fence))
            .enumerate()
        {
            slot(ram, context, 19, self.roles[i].scalar() & !(1 << 19));
            slot(
                ram,
                context,
                20,
                port_right(self.request.system(), if i == 0 { 2 } else { 4 }),
            );
            slot(
                ram,
                context,
                21,
                port_right(self.reply.system(), if i == 0 { 4 } else { 2 }),
            );
            slot(ram, context, 22, self.messages[i].scalar());
            slot(
                ram,
                context,
                23,
                port_right(self.parked.system(), if i == 0 { 4 } else { 8 }),
            );
            if i != 0 {
                if let Some(data) = primary.shared_data {
                    slot(ram, context, SHARED_DATA_SLOT, data & !(1 << 19));
                }
            }
            if i == 0 {
                slot(ram, context, 24, port_right(primary.dispatch_ad, 2));
                slot(ram, context, 25, port_right(self.fault.system(), 4));
            } else if primary.task_objects.is_some() {
                slot(ram, context, 24, port_right(primary.dispatch_ad, 8));
            }
        }
    }

    pub(super) fn grant_launch(&self, ram: &mut [u8], table: usize, context: usize) {
        let worker = self.workers.last().expect("deferred worker");
        slot(ram, worker.process.fence, 3, 0);
        word(ram, table + 16 * worker.process.index + 10, 1);
        slot(ram, context, 42, worker.context.scalar() & !(1 << 19));
        slot(ram, context, 43, worker.process.system());
        slot(ram, context, 44, worker.carrier.system());
    }
}

fn port_right(ad: u32, right: u32) -> u32 {
    (ad & !0xe) | right
}

impl Worker {
    fn initialize(&self, ram: &mut [u8], primary: &Primary, index: usize, fault_port: u32) {
        for object in [
            &self.context,
            &self.child,
            &self.data,
            &self.domain,
            &self.process,
            &self.carrier,
        ] {
            object.describe(ram, primary.table);
        }
        let context_ad = self.context.scalar();
        let child_ad = self.child.system();
        let data_ad = self.data.scalar();
        let domain_ad = self.domain.system();
        let process_ad = self.process.system();
        let carrier_ad = self.carrier.system();
        let stack_slot = if index < DEFAULT_WORKERS {
            6 + index
        } else {
            11 + index - DEFAULT_WORKERS
        };
        let stack_ad = (stack_slot as u32) << 20 | 0x000e_0001;

        descriptor(
            ram,
            DIRECTORY + 16 * stack_slot,
            self.stack,
            STACK_BYTES,
            0,
            1,
        );
        ram[self.stack] = 0x24;
        word(ram, self.stack + 4, (STACK_ENTRIES as u16 - 1) << 4);
        ram[self.stack + 9] = 1;
        dword(
            ram,
            primary.table + 16 * self.data.index + 12,
            primary.generic_tdo_ad,
        );

        let ap = self.domain.ap;
        ram.copy_within(
            primary.domain - ap..primary.domain + 1,
            self.domain.fence - ap,
        );
        for (index, ad) in [(4, domain_ad), (5, process_ad), (10, data_ad)] {
            slot(ram, self.domain.fence, index, ad);
        }
        let ap = self.context.ap;
        ram.copy_within(
            primary.context - ap..primary.context + 16,
            self.context.fence - ap,
        );
        for (index, ad) in [
            (0, context_ad),
            (1, data_ad),
            (3, domain_ad),
            (5, domain_ad),
            (9, child_ad),
            (16, data_ad),
        ] {
            slot(ram, self.context.fence, index, ad);
        }
        for (index, ad) in [(0, child_ad), (1, data_ad), (8, context_ad | 2)] {
            slot(ram, self.child.fence, index, ad);
        }

        let process = self.process.fence;
        for (index, ad) in [
            (0, primary.pso_ad),
            (1, stack_ad),
            (3, context_ad),
            (4, data_ad),
            (5, carrier_ad),
            (6, primary.dispatch_ad),
            (7, primary.dispatch_ad),
            (12, fault_port),
        ] {
            slot(ram, process, index, ad);
        }
        word(ram, process + 4, self.child.dp as u16 - 1);
        word(ram, process + 6, self.child.ap as u16 - 1);
        for offset in [16, 18, 28, 30] {
            word(ram, process + offset, u16::MAX);
        }
        word(ram, process + 20, 9); // Unbound, with process faults routed to a port.
        word(ram, process + 32, 4 * (index as u16 + 2));

        let carrier = self.carrier.fence;
        for (index, ad) in [(2, primary.dispatch_ad), (4, carrier_ad), (7, process_ad)] {
            slot(ram, carrier, index, ad);
        }
        word(ram, carrier + 2, 9);
    }
}
