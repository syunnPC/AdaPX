// SPDX-License-Identifier: Apache-2.0

#[path = "boot/ip.rs"]
mod ip;

// Object fences are physical byte addresses.
mod launch;
mod module;
mod process;
mod storage;

use crate::firmware;
use crate::machine::{Machine, StorageArrays};

pub const PROGRAM_AD: u32 = 0x0034_0021;
pub const CONTEXT_AD: u32 = 0x003c_0011;
pub const GDP_ID: u32 = 1;
const DIRECTORY: usize = 8;
const DIRECTORY_SIZE: usize = 16 * (11 + process::MAX_TASKS - process::DEFAULT_WORKERS);
const PROCESSOR_TABLE: usize = DIRECTORY + DIRECTORY_SIZE;
const PROCESSOR: usize = PROCESSOR_TABLE + 136;
const PROGRAM: usize = PROCESSOR + 80;
const STACK_ENTRIES: usize = 32;
const ATOMIC_LOCK_SLOT: usize = 40;
const SHARED_DATA_SLOT: usize = 41;
const SHARED_DATA_BYTES: usize = 16;
const BANK_SLOT: usize = 52;
const BANK_BYTES: usize = 65_536;

fn descriptor(ram: &mut [u8], slot: usize, fence: usize, dp: usize, ap: usize, kind: u8) {
    let ote = &mut ram[slot..slot + 16];
    let control = ((fence as u32) << 8) | if dp > 0 { 0xdf } else { 0xd7 };
    ote[..4].copy_from_slice(&control.to_le_bytes());
    ote[4..6].copy_from_slice(&(dp.saturating_sub(1) as u16).to_le_bytes());
    ote[6..8].copy_from_slice(&(ap.saturating_sub(1) as u16).to_le_bytes());
    ote[8] = kind;
    ote[9] = 1;
}

fn word(ram: &mut [u8], offset: usize, value: u16) {
    ram[offset..offset + 2].copy_from_slice(&value.to_le_bytes());
}

fn dword(ram: &mut [u8], offset: usize, value: u32) {
    ram[offset..offset + 4].copy_from_slice(&value.to_le_bytes());
}

fn slot(ram: &mut [u8], fence: usize, index: usize, ad: u32) {
    dword(ram, fence - 4 * (index + 1), ad);
}

fn system_ad(index: u32) -> u32 {
    0x003e_000f | index << 4
}

struct BootImage {
    ram: Vec<u8>,
    local_pco: u32,
}

struct Program<'a> {
    segments: Vec<&'a [u8]>,
    targets: &'a [u8],
    initial_data: &'a [u8],
    data_size: usize,
    bank_bytes: usize,
    shared_bytes: usize,
    task_count: usize,
    heap: Option<(usize, usize)>,
    bank_initial: &'a [u8],
    ordinary_access: Option<usize>,
    native_ipc: bool,
    native_storage: bool,
    shared_lock: bool,
}

impl<'a> Program<'a> {
    fn read(bytes: &'a [u8]) -> Result<Self, String> {
        let Some(mut input) = bytes.strip_prefix(b"\0\0APX432") else {
            return Ok(Self {
                segments: vec![bytes],
                targets: &[],
                initial_data: &[],
                data_size: 16 * 1024,
                bank_bytes: 0,
                shared_bytes: 0,
                task_count: 0,
                heap: None,
                bank_initial: &[],
                ordinary_access: None,
                native_ipc: false,
                native_storage: false,
                shared_lock: false,
            });
        };
        fn next_word(input: &mut &[u8]) -> Result<usize, String> {
            let field = input
                .split_off(..2)
                .ok_or("incomplete GDP program header")?;
            Ok(usize::from(u16::from_le_bytes([field[0], field[1]])))
        }
        let mut count_and_flags = next_word(&mut input)?;
        let mut heap = None;
        let mut bank_bytes = 0;
        let mut shared_bytes = 0;
        let mut task_count = 0;
        let mut local_initial_len = None;
        let mut ordinary_access = None;
        if count_and_flags == 0 {
            let version = next_word(&mut input)?;
            if !(1..=5).contains(&version) {
                return Err("unknown GDP program format version".into());
            }
            ordinary_access = Some(next_word(&mut input)?);
            bank_bytes = next_word(&mut input)? | (next_word(&mut input)? << 16);
            local_initial_len = Some(next_word(&mut input)? | (next_word(&mut input)? << 16));
            if !(1..=(64 - BANK_SLOT) * BANK_BYTES).contains(&bank_bytes) {
                return Err("invalid GDP data bank size".into());
            }
            if matches!(version, 2 | 4 | 5) {
                let start = next_word(&mut input)? | (next_word(&mut input)? << 16);
                let limit_field = next_word(&mut input)?;
                if start > bank_bytes || start % 16 != 0 {
                    return Err("invalid GDP heap start".into());
                }
                if version != 5 || limit_field != 0 {
                    heap = Some((start, limit_field));
                }
                if version >= 4 {
                    shared_bytes = next_word(&mut input)? | (next_word(&mut input)? << 16);
                    if !(1..=bank_bytes).contains(&shared_bytes)
                        || (heap.is_some()
                            && (start != shared_bytes.next_multiple_of(BANK_BYTES)
                                || start == bank_bytes))
                        || (heap.is_none() && (start != 0 || shared_bytes != bank_bytes))
                    {
                        return Err("invalid GDP shared static data size".into());
                    }
                }
                if version == 5 {
                    task_count = next_word(&mut input)?;
                    if !(1..=process::MAX_TASKS).contains(&task_count) {
                        return Err("invalid GDP task count".into());
                    }
                }
            } else if version == 3 {
                shared_bytes = bank_bytes;
            }
            count_and_flags = next_word(&mut input)?;
        }
        let native_ipc = count_and_flags & 0x8000 != 0;
        let has_data = count_and_flags & 0x4000 != 0;
        let native_storage = count_and_flags & 0x2000 != 0;
        let shared_lock = count_and_flags & 0x1000 != 0;
        if task_count != 0 && !native_ipc {
            return Err("GDP task images require native IPC".into());
        }
        let count = count_and_flags & 0x0fff;
        let table_size = next_word(&mut input)?;
        let data_size = if has_data {
            next_word(&mut input)? + 1
        } else {
            16 * 1024
        };
        if !(1..=4096 - 18).contains(&count)
            || (count == 1 && !native_ipc && !has_data && !native_storage && !shared_lock)
            || (table_size == 0) != (count == 1)
            || table_size % 4 != 0
        {
            return Err("invalid segmented GDP program header".into());
        }
        let mut sizes = Vec::with_capacity(count);
        for _ in 0..count {
            let size = next_word(&mut input)?;
            if !(9..=8192).contains(&size) {
                return Err("invalid GDP instruction object size".into());
            }
            sizes.push(size);
        }
        let mut segments = Vec::with_capacity(count);
        for size in sizes {
            segments.push(
                input
                    .split_off(..size)
                    .ok_or("truncated GDP instruction object")?,
            );
        }
        let targets = input
            .split_off(..table_size)
            .ok_or("truncated branch table")?;
        let initial_data = input
            .split_off(..local_initial_len.unwrap_or(input.len()))
            .ok_or("truncated GDP initial data")?;
        let bank_initial = input;
        let access_length = usize::from(u16::from_le_bytes([segments[0][2], segments[0][3]])) + 1;
        if (!has_data && (!initial_data.is_empty() || bank_bytes != 0))
            || initial_data.len() > data_size
            || bank_initial.len()
                > if shared_bytes != 0 {
                    shared_bytes
                } else {
                    heap.map_or(bank_bytes, |(start, _)| start)
                }
            || heap.is_some_and(|(_, limit_field)| limit_field + 4 > data_size)
            || ordinary_access.is_some_and(|n| {
                !(68..=16_384).contains(&n)
                    || n % 4 != 0
                    || (task_count != 0 && n < 4 * (process::TASK_PRIORITY_SLOT + task_count))
                    || access_length != n.max(4 * (BANK_SLOT + bank_bytes.div_ceil(BANK_BYTES)))
            })
            || (count > 1 && u16::from_le_bytes([segments[0][2], segments[0][3]]) < 75)
            || segments[0][6..8] != [0, 0]
            || segments.iter().skip(1).any(|s| s[..8] != segments[0][..8])
        {
            return Err("inconsistent GDP segment headers or branch table".into());
        }
        for target in targets.chunks_exact(4) {
            let selector = usize::from(u16::from_le_bytes([target[0], target[1]]));
            let bit = usize::from(u16::from_le_bytes([target[2], target[3]]));
            let segment = (selector / 4).checked_sub(12).and_then(|i| segments.get(i));
            if selector % 4 != 0 || bit < 64 || segment.is_none_or(|s| bit >= s.len() * 8) {
                return Err("invalid GDP intersegment branch target".into());
            }
        }
        Ok(Self {
            segments,
            targets,
            initial_data,
            data_size,
            bank_bytes,
            shared_bytes,
            task_count,
            heap,
            bank_initial,
            ordinary_access,
            native_ipc,
            native_storage,
            shared_lock,
        })
    }
}

fn diagnostic_image(bytes: &[u8], storage: StorageArrays) -> Result<BootImage, String> {
    let mailbox = storage.mailbox();
    let program = Program::read(bytes)?;
    let code = program.segments[0];
    if !(9..=8192).contains(&code.len()) {
        return Err(
            "GDP instruction object must contain 9 to 8192 bytes, including its header".into(),
        );
    }
    let field = |i| usize::from(u16::from_le_bytes([code[i], code[i + 1]]));
    let context_length = field(0) + 1;
    let access_length = field(2) + 1;
    let initial_sp = field(4);
    let minimum_access = if program.shared_lock {
        4 * (ATOMIC_LOCK_SLOT + 1)
    } else if program.native_storage {
        storage::ACCESS_LENGTH
    } else if program.native_ipc {
        process::ACCESS_LENGTH
    } else {
        64
    };
    if context_length < 16
        || access_length < minimum_access
        || initial_sp < 16
        || initial_sp % 2 != 0
        || initial_sp > context_length
    {
        return Err(
            "invalid context sizes or initial stack pointer in instruction-object header".into(),
        );
    }

    let primary_entries = if program.targets.is_empty() {
        17
    } else {
        17 + program.segments.len()
    };
    let workers = if program.native_ipc {
        if program.task_count != 0 {
            program.task_count
        } else {
            process::DEFAULT_WORKERS
        }
    } else {
        0
    };
    let worker_end = primary_entries + process::entry_count(workers);
    let storage_end = worker_end + usize::from(program.native_storage) * storage::ENTRY_COUNT;
    let atomic_end = storage_end + usize::from(program.shared_lock);
    let ordinary_access = program.ordinary_access.unwrap_or(access_length);
    let shared_data = program.native_ipc && ordinary_access >= 4 * (SHARED_DATA_SLOT + 1);
    let shared_end = atomic_end + usize::from(shared_data);
    let guest_launch =
        program.native_ipc && program.task_count == 0 && ordinary_access >= launch::ACCESS_LENGTH;
    let launch_end = shared_end + usize::from(guest_launch) * launch::ENTRY_COUNT;
    let guest_module =
        program.native_ipc && program.task_count == 0 && ordinary_access >= module::ACCESS_LENGTH;
    let task_start = launch_end + usize::from(guest_module) * module::ENTRY_COUNT;
    let tasking = program.shared_bytes != 0 && program.native_ipc;
    let diagnostic_start = task_start + usize::from(tasking) * (1 + workers);
    let default_diagnostic = guest_module && ordinary_access >= process::KERNEL_DIAGNOSTIC_ACCESS;
    let bank_start =
        diagnostic_start + usize::from(default_diagnostic) * process::DIAGNOSTIC_ENTRIES;
    let banks = program.bank_bytes.div_ceil(BANK_BYTES);
    let processes = 1 + workers;
    let shared_banks = program.shared_bytes.div_ceil(BANK_BYTES);
    let private_banks = banks - shared_banks;
    let bank_entries = shared_banks + private_banks * processes;
    let entries = bank_start + bank_entries;
    if entries > 4096 {
        return Err("GDP program contains too many instruction objects".into());
    }
    let data_size = program.data_size;
    let port_entries = (workers + 2).max(4);
    let port_dp = 16 + 6 * port_entries;
    let port_ap = 8 + 4 * port_entries;

    // CALL needs a separate child context.
    let child_dp = context_length.min(1024);
    let child_ap = access_length.min(1024);
    let constants_index = field(6) >> 2;
    let entry_index = if constants_index == 2 { 3 } else { 2 };
    let domain_ap = 4 * (constants_index + 1).max(12 + program.segments.len());
    let mut cursor = (PROGRAM + code.len()).next_multiple_of(8);
    let mut allocate = |dp: usize, ap: usize| {
        let fence = cursor + ap.next_multiple_of(8);
        cursor = fence + dp.next_multiple_of(8);
        fence
    };

    let extra_code: Vec<_> = program
        .segments
        .iter()
        .skip(1)
        .map(|s| allocate(s.len(), 0))
        .collect();
    let targets = allocate(program.targets.len(), 0);
    let table = allocate(16 * entries, 0);
    let stack_table = allocate(16 * STACK_ENTRIES, 0);
    let data = allocate(data_size, 0);
    let domain = allocate(1, domain_ap);
    let process = allocate(96, 52);
    let carrier = allocate(72, 36);
    let dispatch_carrier = allocate(12, 36);
    let delay_carrier = allocate(12, 36);
    let dispatch = allocate(port_dp, port_ap);
    let delay = allocate(port_dp, port_ap);
    let local_pco = allocate(10, 0);
    let global_pco = allocate(10, 0);
    let pso = allocate(32, 0);
    let generic_tdo = allocate(0, 4);
    let child = allocate(child_dp, child_ap);
    let boot_ip = ip::BootIp::allocate(&mut allocate);
    let context = allocate(context_length, access_length);

    let layout = process::Layout {
        context_length,
        access_length,
        child_dp,
        child_ap,
        data_size,
        domain_ap,
    };
    let worker = program.native_ipc.then(|| {
        process::NativeProcesses::allocate(primary_entries, workers, layout, &mut allocate)
    });
    let diagnostic = if default_diagnostic {
        let image = Program::read(include_bytes!("../../guest/diagnose.bin"))?;
        Some(process::Diagnostic::allocate(
            diagnostic_start,
            image,
            PROCESSOR + 24, // Read-only view of the processor fault record.
            &mut allocate,
        )?)
    } else {
        None
    };

    let guest_storage = program
        .native_storage
        .then(|| storage::Storage::allocate(&mut allocate));
    let atomic = program.shared_lock.then(|| allocate(2, 0));
    let data_share = shared_data.then(|| allocate(SHARED_DATA_BYTES, 0));
    let launch = guest_launch
        .then(|| launch::Launch::allocate(context_length, access_length, &mut allocate));
    let module = guest_module.then(|| module::Module::allocate(&mut allocate));
    let mut bank_objects = Vec::with_capacity(bank_entries);
    for bank in 0..shared_banks {
        let size = (program.shared_bytes - bank * BANK_BYTES).min(BANK_BYTES);
        bank_objects.push((cursor, size));
        cursor += size.next_multiple_of(8);
    }
    let virtual_shared = shared_banks * BANK_BYTES;
    let extent = match program.heap {
        Some((start, _)) => {
            let capacity = (mailbox.saturating_sub(cursor) / processes) & !15;
            if start > virtual_shared + capacity {
                return Err("static GDP data exceeds available central RAM".into());
            }
            program.bank_bytes.min(virtual_shared + capacity)
        }
        None => program.bank_bytes,
    };
    for _ in 0..processes {
        for bank in shared_banks..banks {
            let size = extent.saturating_sub(bank * BANK_BYTES).min(BANK_BYTES);
            bank_objects.push((cursor, size));
            cursor += size.next_multiple_of(8);
        }
    }
    if cursor > mailbox {
        return Err("boot objects overlap the serial mailbox".into());
    }
    let module_end = if module.is_some() {
        // Leave room in the board PSO for its stack objects.
        cursor + (mailbox.saturating_sub(cursor).saturating_sub(1024) & !7).min(module::MAX_ARENA)
    } else {
        cursor
    };

    // Central RAM already contains zeros beyond the initialized image.
    let image_end = if worker.is_some() || guest_storage.is_some() || atomic.is_some() || banks != 0
    {
        cursor
    } else {
        context + 16
    };
    let mut ram = vec![0; image_end];
    for heap_table in [DIRECTORY, PROCESSOR_TABLE, table] {
        ram[heap_table] = 4; // heap object table header
        ram[heap_table + 9] = 1;
    }
    ram[stack_table] = 0x24;
    word(&mut ram, stack_table + 4, (STACK_ENTRIES as u16 - 1) << 4);
    ram[stack_table + 9] = 1;

    descriptor(&mut ram, DIRECTORY + 16, PROCESSOR_TABLE, 48, 0, 1);
    descriptor(&mut ram, DIRECTORY + 32, DIRECTORY, DIRECTORY_SIZE, 0, 1);
    descriptor(&mut ram, DIRECTORY + 48, table, 16 * entries, 0, 1);
    descriptor(
        &mut ram,
        DIRECTORY + 64,
        stack_table,
        16 * STACK_ENTRIES,
        0,
        1,
    );
    descriptor(&mut ram, PROCESSOR_TABLE + 16, PROCESSOR, 64, 80, 0x26);
    for (index, fence, dp, ap, kind) in [
        (1, context, context_length, access_length, 0x24),
        (2, PROGRAM, code.len(), 0, 0x23),
        (3, data, data_size, 0, 0),
        (4, domain, 1, domain_ap, 2),
        (5, process, 96, 52, 5),
        (6, carrier, 72, 36, 8),
        (7, dispatch_carrier, 12, 36, 8),
        (8, dispatch, port_dp, port_ap, 7),
        (9, delay, port_dp, port_ap, 7),
        (10, local_pco, 10, 0, 16),
        (11, global_pco, 10, 0, 16),
        (12, child, child_dp, child_ap, 0x24),
        (13, pso, 32, 0, 10),
        (16, mailbox, 4, 0, 0),
    ] {
        descriptor(&mut ram, table + 16 * index, fence, dp, ap, kind);
    }
    descriptor(&mut ram, table + 16 * 14, generic_tdo, 0, 4, 13);
    descriptor(&mut ram, table + 16 * 15, delay_carrier, 12, 36, 8);

    if !program.targets.is_empty() {
        descriptor(
            &mut ram,
            table + 17 * 16,
            targets,
            program.targets.len(),
            0,
            0,
        );
        slot(&mut ram, context, 18, 0x0034_0111);
        ram[targets..targets + program.targets.len()].copy_from_slice(program.targets);
        slot(&mut ram, domain, 12, PROGRAM_AD | 2);
        for (i, (&base, &segment)) in extra_code.iter().zip(&program.segments[1..]).enumerate() {
            let index = 18 + i;
            descriptor(&mut ram, table + index * 16, base, segment.len(), 0, 0x23);
            slot(&mut ram, domain, 13 + i, 0x0034_0003 | (index as u32) << 4);
            ram[base..base + segment.len()].copy_from_slice(segment);
        }
    }

    let data_ad = 0x003c_0031;
    let entry_ad = PROGRAM_AD | 2;
    let processor_ad = 0x001e_0011;
    let stack_header_ad = 0x004e_0001;
    let domain_ad = system_ad(4);
    let process_ad = system_ad(5);
    let carrier_ad = system_ad(6);
    let dispatch_carrier_ad = system_ad(7);
    let dispatch_ad = system_ad(8);
    let delay_ad = system_ad(9);
    let local_pco_ad = system_ad(10);
    let global_pco_ad = system_ad(11);
    let child_ad = system_ad(12);
    let pso_ad = system_ad(13);
    let generic_tdo_ad = system_ad(14);
    let delay_carrier_ad = system_ad(15);

    dword(&mut ram, table + 16 * 3 + 12, generic_tdo_ad);
    for (index, ad) in [
        (0, carrier_ad),
        (1, local_pco_ad),
        (2, global_pco_ad),
        (3, 0x002e_0021),
        (4, dispatch_carrier_ad),
        (5, dispatch_ad),
        (6, delay_carrier_ad),
        (7, delay_ad),
        (10, generic_tdo_ad),
        (11, data_ad),
        (12, dispatch_carrier_ad),
        (13, dispatch_ad),
        (18, dispatch_carrier_ad),
        (19, dispatch_ad),
    ] {
        slot(&mut ram, PROCESSOR, index, ad);
    }
    word(&mut ram, PROCESSOR + 2, ((GDP_ID as u16) << 8) | 0xc1);
    word(&mut ram, PROCESSOR, ((GDP_ID as u16) << 8) | 1);
    for (index, ad) in [
        (0, pso_ad),
        (1, stack_header_ad),
        (3, CONTEXT_AD),
        (4, data_ad),
        (5, carrier_ad),
        (6, dispatch_ad),
        (7, dispatch_ad),
    ] {
        slot(&mut ram, process, index, ad);
    }
    word(&mut ram, process, ((GDP_ID as u16) << 8) | 1);
    word(&mut ram, process + 4, child_dp as u16 - 1);
    word(&mut ram, process + 6, child_ap as u16 - 1);
    word(&mut ram, process + 16, u16::MAX);
    word(&mut ram, process + 18, u16::MAX);
    word(&mut ram, process + 28, u16::MAX);
    word(&mut ram, process + 30, u16::MAX);
    word(&mut ram, process + 32, 4);
    for (index, ad) in [(2, dispatch_ad), (4, carrier_ad), (7, process_ad)] {
        slot(&mut ram, carrier, index, ad);
    }
    word(&mut ram, carrier + 2, 9);
    for (fence, ad) in [
        (dispatch_carrier, dispatch_carrier_ad),
        (delay_carrier, delay_carrier_ad),
    ] {
        slot(&mut ram, fence, 4, ad);
        slot(&mut ram, fence, 7, processor_ad);
        slot(&mut ram, fence, 8, local_pco_ad);
        word(&mut ram, fence + 2, (1 << 13) | 8);
    }
    for (fence, kind) in [(dispatch, 2), (delay, 3)] {
        word(&mut ram, fence + 2, kind);
        word(&mut ram, fence + 4, 16);
        for i in 1..port_entries {
            word(&mut ram, fence + 16 + 6 * (i - 1), (16 + 6 * i) as u16);
        }
    }
    word(&mut ram, local_pco + 6, 1);
    word(&mut ram, local_pco + 8, GDP_ID as u16);
    word(&mut ram, global_pco + 6, 1);

    word(&mut ram, pso + 2, 1);
    word(&mut ram, pso + 4, 1);
    dword(&mut ram, pso + 16, module_end as u32);
    dword(&mut ram, pso + 20, mailbox as u32);
    ram[pso + 24] = 1;

    if constants_index >= 2 && constants_index < domain_ap / 4 {
        slot(&mut ram, domain, constants_index, data_ad);
    }
    slot(&mut ram, domain, entry_index, entry_ad);
    for (index, ad) in [
        (4, domain_ad),
        (5, process_ad),
        (6, dispatch_ad),
        (7, delay_ad),
        (8, local_pco_ad),
        (9, global_pco_ad),
        (10, data_ad),
        (11, generic_tdo_ad),
    ] {
        if index != constants_index {
            slot(&mut ram, domain, index, ad);
        }
    }

    for (index, ad) in [
        (0, CONTEXT_AD),
        (1, data_ad),
        (3, domain_ad),
        (5, domain_ad),
        (9, child_ad),
    ] {
        slot(&mut ram, context, index, ad);
    }
    if constants_index >= 2 && constants_index < domain_ap / 4 {
        slot(&mut ram, context, 4, data_ad);
    }
    if access_length >= 68 {
        slot(&mut ram, context, 16, data_ad);
    }
    if access_length >= 72 {
        slot(&mut ram, context, 17, 0x003c_0101);
    }
    slot(&mut ram, child, 0, child_ad);
    slot(&mut ram, child, 1, data_ad);
    slot(&mut ram, child, 8, CONTEXT_AD | 2);
    word(&mut ram, context + 2, initial_sp as u16);
    word(&mut ram, context + 4, (entry_index * 4) as u16);
    word(&mut ram, context + 6, 64);
    if let Some(fence) = atomic {
        descriptor(&mut ram, table + 16 * storage_end, fence, 2, 0, 0);
        dword(&mut ram, table + 16 * storage_end + 12, generic_tdo_ad);
        let ad = 0x003c_0001 | (storage_end as u32) << 4;
        // Worker contexts inherit this capability when they copy the monitor AP.
        slot(&mut ram, context, ATOMIC_LOCK_SLOT, ad);
    }
    let data_share = data_share.map(|fence| {
        descriptor(
            &mut ram,
            table + 16 * atomic_end,
            fence,
            SHARED_DATA_BYTES,
            0,
            0,
        );
        dword(&mut ram, table + 16 * atomic_end + 12, generic_tdo_ad);
        let ad = 0x003c_0001 | (atomic_end as u32) << 4;
        slot(&mut ram, context, SHARED_DATA_SLOT, ad);
        ad
    });
    let mut initial_data = std::borrow::Cow::Borrowed(program.initial_data);
    if let Some((start, limit_field)) = program.heap {
        let bytes = initial_data.to_mut();
        bytes.resize(bytes.len().max(limit_field + 4), 0);
        let limit = if extent > start {
            0x10_0000 + extent as u32
        } else {
            0
        };
        dword(bytes, limit_field, limit);
    }
    if let Some(worker) = &worker {
        worker.initialize(
            &mut ram,
            &initial_data,
            process::Primary {
                table,
                context,
                domain,
                dispatch,
                dispatch_ad,
                pso_ad,
                generic_tdo_ad,
                shared_data: data_share,
                deferred_worker: guest_launch,
                task_objects: tasking.then_some((
                    task_start,
                    if program.task_count == 0 {
                        process::LEGACY_PRIORITY_SLOT
                    } else {
                        process::TASK_PRIORITY_SLOT
                    },
                )),
            },
        );
        if guest_launch {
            worker.grant_launch(&mut ram, table, context);
        }
    }
    if tasking {
        descriptor(&mut ram, table + 16 * task_start, mailbox + 8, 8, 0, 0);
        dword(&mut ram, table + 16 * task_start + 12, generic_tdo_ad);
        let read_clock = 0x0034_0001 | (task_start as u32) << 4;
        for context in std::iter::once(context)
            .chain(worker.iter().flat_map(process::NativeProcesses::contexts))
        {
            slot(&mut ram, context, process::TASK_CLOCK_SLOT, read_clock);
        }
    }
    if let Some(diagnostic) = &diagnostic {
        diagnostic.initialize(&mut ram, table, generic_tdo_ad, PROCESSOR, local_pco_ad);
    }
    let contexts =
        std::iter::once(context).chain(worker.iter().flat_map(process::NativeProcesses::contexts));
    for (owner, context) in contexts.enumerate() {
        for bank in 0..banks {
            let shared = bank < shared_banks;
            let object = bank + if shared { 0 } else { owner * private_banks };
            let (fence, size) = bank_objects[object];
            if size == 0 {
                continue;
            }
            let index = bank_start + object;
            slot(
                &mut ram,
                context,
                BANK_SLOT + bank,
                0x003c_0001 | (index as u32) << 4,
            );
            if !shared || owner == 0 {
                descriptor(&mut ram, table + 16 * index, fence, size, 0, 0);
                dword(&mut ram, table + 16 * index + 12, generic_tdo_ad);
                if let Some(bytes) = program.bank_initial.get(bank * BANK_BYTES..) {
                    let length = bytes.len().min(size);
                    ram[fence..fence + length].copy_from_slice(&bytes[..length]);
                }
            }
        }
    }
    if let Some(launch) = launch {
        launch.initialize(
            &mut ram,
            table,
            shared_end,
            context,
            generic_tdo_ad,
            launch::Layout {
                context_bytes: context_length,
                access_bytes: access_length,
                initial_sp,
                entry_index,
            },
        );
    }
    if let Some(module) = module {
        module.initialize(
            &mut ram,
            module::Monitor {
                table,
                first: launch_end,
                context,
                dispatch: dispatch_ad,
                tdo: generic_tdo_ad,
                arena: (cursor, module_end),
            },
        );
    }
    if let Some(storage) = guest_storage {
        storage.initialize(&mut ram, table, worker_end, context, generic_tdo_ad);
    }
    ram[data..data + initial_data.len()].copy_from_slice(&initial_data);
    ram[PROGRAM..PROGRAM + code.len()].copy_from_slice(code);
    boot_ip.initialize(&mut ram, mailbox);
    Ok(BootImage {
        ram,
        local_pco: local_pco as u32,
    })
}

pub const AP_BOOT_BUDGET: u64 = 80_000;

fn ap_boot_budget(source: crate::Mode, serial: &crate::serial::Serial, ram_size: usize) -> u64 {
    let mut budget = AP_BOOT_BUDGET;
    if source != crate::Mode::SerialBoot && serial.has_input() {
        // External media can supply a full board image and then retry it.
        budget += 128 * ram_size as u64;
    }
    budget
}

pub(crate) fn encode_program(
    input: &[u8],
    serial: bool,
    storage: StorageArrays,
) -> Result<Vec<u8>, String> {
    let image = diagnostic_image(input, storage)?;
    if serial {
        firmware::recovery_frame(&image.ram, image.local_pco)
    } else {
        firmware::rom(&image.ram, image.local_pco)
    }
}

pub fn boot(
    input: &[u8],
    source: crate::Mode,
    budget: Option<u64>,
    serial: &mut crate::serial::Serial,
    redirected: bool,
    ip_port: Option<crate::machine::IpPort>,
    hardware: (StorageArrays, crate::machine::PitClocks),
) -> Result<Machine, String> {
    let (storage, pit_clocks) = hardware;
    let mut default_budget = ap_boot_budget(source, serial, storage.bytes());
    let mut machine = if source == crate::Mode::ApRom {
        Machine::new(input)?
    } else {
        let image = diagnostic_image(input, storage)?;
        let embedded = if source == crate::Mode::Machine {
            firmware::try_rom(&image.ram, image.local_pco)?
        } else {
            None
        };
        if let Some(rom) = embedded {
            Machine::new(&rom)?
        } else {
            let (rom, frame) = firmware::serial(&image.ram, image.local_pco)?;
            let mut machine = Machine::new(rom)?;
            machine.attach_serial_media(frame);
            default_budget += 64 * machine.rewind_serial_media() as u64;
            machine
        }
    };
    machine.install_storage(storage);
    machine.configure_pit(pit_clocks);
    machine.set_ip_port(ip_port);
    start_firmware(
        &mut machine,
        budget.unwrap_or(default_budget),
        serial,
        redirected,
    )?;
    if !gdp_can_start(&machine, source) {
        return Err("AP halted without sending START to the GDP".into());
    }
    Ok(machine)
}

fn gdp_can_start(machine: &Machine, source: crate::Mode) -> bool {
    machine.start_destination() == Some(GDP_ID as u16)
        || (source == crate::Mode::ApRom
            && !machine.control_window_used()
            && machine.window0_bytes_written() != 0)
}

fn start_firmware(
    machine: &mut Machine,
    budget: u64,
    serial: &mut crate::serial::Serial,
    redirected: bool,
) -> Result<(), String> {
    let result = machine.start_ap(budget, |board| serial.boot_exchange(board));
    serial.exchange(machine)?;
    if !machine.console_output().is_empty() {
        use std::io::{self, Write};
        let mut output = io::stdout().lock();
        output
            .write_all(b"AP console: ")
            .and_then(|()| output.write_all(machine.console_output()))
            .and_then(|()| output.write_all(b"\n"))
            .map_err(|error| error.to_string())?;
    }
    machine.clear_output();
    let steps = result?;
    crate::report(
        redirected,
        format_args!(
            "AP startup took {steps} instructions, {} bytes posted to central RAM",
            machine.window0_bytes_written()
        ),
    );
    Ok(())
}

pub(crate) fn restart(
    machine: &mut Machine,
    kind: crate::machine::ResetKind,
    source: crate::Mode,
    budget: Option<u64>,
    serial: &mut crate::serial::Serial,
    redirected: bool,
) -> Result<(), String> {
    let mut default_budget = ap_boot_budget(source, serial, machine.central_ram().len());
    serial.exchange(machine)?;
    machine.reset_board(kind)?;
    if kind.clears_memory() {
        default_budget += 64 * machine.rewind_serial_media() as u64;
    }
    start_firmware(
        machine,
        budget.unwrap_or(default_budget),
        serial,
        redirected,
    )?;
    if !gdp_can_start(machine, source) {
        return Err(format!("{} did not send START to the GDP", kind.name()));
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    #[ignore = "requires the GDP shared library built by GPRbuild"]
    fn diagnostic_task_reports_and_recovers_a_process_lock_fault() {
        use std::ffi::c_void;
        use std::ptr::NonNull;

        type Start = unsafe extern "C" fn(
            *mut c_void,
            *mut u8,
            u32,
            u32,
            *mut u32,
            *mut u32,
            *mut u32,
            u32,
        ) -> u32;
        type Step = unsafe extern "C" fn(
            *mut c_void,
            *mut u8,
            u32,
            u32,
            u32,
            u32,
            *mut u32,
            *mut u32,
        ) -> u32;
        let path = crate::test_support::manifest_dir()
            .join("../bridge/lib")
            .join(format!("libadapx{}", std::env::consts::DLL_SUFFIX));
        let library = unsafe { libloading::Library::new(path) }.unwrap();
        let create = unsafe { library.get::<crate::Create>(b"adapx_create\0") }.unwrap();
        let destroy = unsafe { library.get::<crate::Destroy>(b"adapx_destroy\0") }.unwrap();
        let start = unsafe { library.get::<Start>(b"adapx_start_processor\0") }.unwrap();
        let step = unsafe { library.get::<Step>(b"adapx_machine_step\0") }.unwrap();
        let state = crate::State {
            pointer: NonNull::new(unsafe { create(0) }).unwrap(),
            destroy: *destroy,
        };
        let mut board = boot(
            include_bytes!("../../guest/adapx-rt.bin"),
            crate::Mode::SerialBoot,
            None,
            &mut Default::default(),
            true,
            None,
            (StorageArrays::default(), Default::default()),
        )
        .unwrap();
        let mut entry = 0;
        let mut context = 0;
        let mut ip = 0;
        let ram = board.central_ram_mut();
        assert_eq!(
            unsafe {
                start(
                    state.pointer.as_ptr(),
                    ram.as_mut_ptr(),
                    ram.len() as u32,
                    GDP_ID,
                    &mut entry,
                    &mut context,
                    &mut ip,
                    0,
                )
            },
            0
        );

        let read = |ram: &[u8], at: usize| u32::from_le_bytes(ram[at..at + 4].try_into().unwrap());
        let table = (read(ram, DIRECTORY + 3 * 16) >> 8) as usize;
        let fence = |ram: &[u8], ad: u32| (read(ram, table + (ad & 0xfff0) as usize) >> 8) as usize;
        let dispatch = fence(ram, read(ram, PROCESSOR - 24));
        let carrier = fence(ram, read(ram, dispatch - 12));
        let process = fence(ram, read(ram, carrier - 32));
        assert_eq!(&ram[process..process + 2], &[0, 0]);
        word(ram, process, 0x0201); // The candidate is held by another processor.

        let prompt = b"r to resume\n";
        let mut recovered = false;
        let mut halted = false;
        for _ in 0..1_200_000 {
            board.advance_ap(16).unwrap();
            if !recovered && board.console_output().ends_with(prompt) {
                assert_eq!(
                    board.console_output(),
                    b"AdaPX-RT\nworker context activated\nGDP 01 fault 0601\nr to resume\n"
                );
                assert_eq!(&board.central_ram()[process..process + 2], &[1, 2]);
                word(board.central_ram_mut(), process, 0);
                board.queue_input(b"r\nq\n");
                recovered = true;
            }
            let ram = board.central_ram_mut();
            let mut detail = 0;
            let status = unsafe {
                step(
                    state.pointer.as_ptr(),
                    ram.as_mut_ptr(),
                    ram.len() as u32,
                    GDP_ID,
                    entry,
                    context,
                    &mut ip,
                    &mut detail,
                )
            };
            if status == 5 {
                halted = true;
                break;
            }
            assert!(
                matches!(status, 0 | 7),
                "GDP status {status} at {ip}, detail {detail}"
            );
        }
        assert!(recovered && halted, "IP {ip}: {:?}", board.console_output());
        board.advance_ap(3000).unwrap();
        assert!(board.console_output().ends_with(b"done\n"));
    }

    #[test]
    fn supplied_rom_installs_its_own_program() {
        let code = include_bytes!("../../examples/scalar-object.bin");
        let image = diagnostic_image(code, StorageArrays::default()).unwrap();
        let rom = firmware::rom(&image.ram, image.local_pco).unwrap();
        let board = boot(
            &rom,
            crate::Mode::ApRom,
            None,
            &mut Default::default(),
            false,
            None,
            (StorageArrays::default(), Default::default()),
        )
        .unwrap();
        assert_eq!(&board.central_ram()[PROGRAM..PROGRAM + code.len()], code);
    }

    #[test]
    fn maximum_code_and_large_context_fit_the_ap_budget() {
        let mut code = vec![0xff; 8192];
        code[..8].copy_from_slice(&[0xff, 0xff, 0xff, 0x1d, 16, 0, 0, 0]);
        let board = boot(
            &code,
            crate::Mode::Machine,
            None,
            &mut Default::default(),
            false,
            None,
            (StorageArrays::default(), Default::default()),
        )
        .unwrap();
        assert_eq!(&board.central_ram()[PROGRAM..PROGRAM + code.len()], code);
    }

    #[test]
    fn boot_links_the_bound_process_and_its_free_context() {
        let code = include_bytes!("../../examples/scalar-object.bin");
        let image = diagnostic_image(code, StorageArrays::default()).unwrap();
        let at = |address| u32::from_le_bytes(image.ram[address..address + 4].try_into().unwrap());
        let ad_at = |fence, index: usize| at(fence - 4 * (index + 1));
        let table = at(DIRECTORY + 48) as usize >> 8;
        let fence = |ad: u32| at(table + 16 * ((ad as usize >> 4) & 0xfff)) as usize >> 8;
        let carrier = fence(ad_at(PROCESSOR, 0));
        let process = fence(ad_at(carrier, 7));
        assert_eq!(ad_at(process, 3), CONTEXT_AD);
        assert_eq!(ad_at(process, 5), ad_at(PROCESSOR, 0));
        assert_eq!(ad_at(process, 6), ad_at(PROCESSOR, 5));
        let context = fence(CONTEXT_AD);
        let child = fence(ad_at(context, 9));
        let domain = fence(ad_at(context, 3));
        assert_eq!(ad_at(child, 8), CONTEXT_AD | 2);
        assert_eq!(ad_at(domain, 2), PROGRAM_AD | 2);
    }

    #[test]
    fn native_image_features_provision_independent_resources() {
        let mut code = *include_bytes!("../../examples/scalar-object.bin");
        let max_access = (4 * (SHARED_DATA_SLOT + 1)) as u16;
        code[2..4].copy_from_slice(&(max_access - 1).to_le_bytes());
        let image_with = |feature: u16| {
            let mut bytes = b"\0\0APX432".to_vec();
            bytes.extend_from_slice(&(feature | 1).to_le_bytes());
            bytes.extend_from_slice(&0u16.to_le_bytes());
            bytes.extend_from_slice(&(code.len() as u16).to_le_bytes());
            bytes.extend_from_slice(&code);
            diagnostic_image(&bytes, StorageArrays::default()).unwrap()
        };
        let storage = image_with(0x2000);
        let native = image_with(0x8000);
        assert!(storage.ram[DIRECTORY + 16 * 6..DIRECTORY + 16 * 8]
            .iter()
            .all(|byte| *byte == 0));
        assert_ne!(storage.ram[DIRECTORY + 16 * 8], 0);
        assert_ne!(native.ram[DIRECTORY + 16 * 6], 0);
        assert_eq!(native.ram[DIRECTORY + 16 * 8], 0);

        let collaborative = image_with(0xb000);
        let ram = &collaborative.ram;
        let dword = |address| u32::from_le_bytes(ram[address..address + 4].try_into().unwrap());
        let ad_at = |fence, index: usize| dword(fence - 4 * (index + 1));
        let table = dword(DIRECTORY + 48) as usize >> 8;
        let fence = |ad: u32| dword(table + 16 * ((ad as usize >> 4) & 0xfff)) as usize >> 8;
        let context = fence(CONTEXT_AD);
        let shared = ad_at(context, ATOMIC_LOCK_SLOT);
        let lock = fence(shared);
        let data = ad_at(context, SHARED_DATA_SLOT);
        assert_ne!(data & (1 << 19), 0);
        assert_ne!(shared, 0);
        assert_eq!(ram[lock..lock + 2], [0, 0]);
        let dispatch = fence(ad_at(PROCESSOR, 5));
        for (queue_slot, identity) in [(2, 8u16), (3, 12u16)] {
            let worker_carrier = fence(ad_at(dispatch, queue_slot));
            let worker_process = fence(ad_at(worker_carrier, 7));
            let worker_context = fence(ad_at(worker_process, 3));
            assert_eq!(ad_at(worker_context, ATOMIC_LOCK_SLOT), shared);
            assert_eq!(ad_at(worker_context, SHARED_DATA_SLOT), data & !(1 << 19));
            assert_eq!(ad_at(worker_context, 26), 0);
            assert_eq!(
                ram[worker_process + 32..worker_process + 34],
                identity.to_le_bytes()
            );
        }
    }

    #[test]
    fn rejects_an_odd_initial_stack_pointer() {
        let mut code = *include_bytes!("../../examples/scalar-object.bin");
        code[4] = 17;
        assert!(diagnostic_image(&code, StorageArrays::default()).is_err());
    }
}
