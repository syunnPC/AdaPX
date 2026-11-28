// SPDX-License-Identifier: Apache-2.0

#[path = "ip_objects.rs"]
mod ip_objects;
#[path = "storage_ecc.rs"]
mod storage_ecc;

use super::diagnostics::{LinkDiagnostics, Packet};
use super::{
    pic::InterruptController, IpPort, IP_ENABLE, IP_ID, IP_INITIALIZE, IP_LOOPBACK,
    STORAGE_ARRAY_BYTES, WINDOW0_LIMIT,
};
use ip_objects::{Object, Objects, Processor};
use std::collections::VecDeque;
use storage_ecc::{Check, StorageEcc};

const PAGE: usize = 0x80000;
const FIFO_SIZE: usize = 8;
const VALID: u16 = 1;
const SPECIAL_MODE: u16 = 2;
const READ: u16 = 4;
const WRITE: u16 = 8;
const TRANSFER_STATE: u16 = 0x30;
const FORCE_TERMINATION: u16 = 0x20;
const INTERRUPT_INHIBIT: u16 = 8;
const FUNCTION_STATE: usize = 0x0e;
const FUNCTION_CODE: usize = 0x10;
const OPERANDS: usize = 0x12;
const RESULT: usize = 0x20;
const PROCESSOR_FAULT: usize = 0x80;
const WINDOW_FAULT_INFO: usize = 0x68;
const WINDOW_BUS_ERROR: u16 = 1 << 1;
const WINDOW_BOUNDS: u16 = 1 << 3;
const WINDOW_DIRECTION: u16 = 1 << 5;
const WINDOW_POST_TERMINATION: u16 = 1 << 6;
const IPC_STATE: usize = 2;
const DISPATCH_STATE: usize = 6;
const SELECTED_PROCESS: usize = 0x7c;
const SELECTED_STATE: usize = 0x7e;
const SEND_PENDING: u16 = 1 << 4;
const RECEIVE_PENDING: u16 = 1 << 5;
const SURROGATE_PENDING: u16 = 1 << 8;
const NO_SIGNAL: u32 = 1 << 16;

struct BlockedPort {
    carrier: Object,
    carrier_ad: u32,
    destination: usize,
    process_selector: u16,
    flag: u16,
}
const PROCESS_SELECTOR: usize = 0x0c;
const MAP_ENTRIES: usize = 0x40;
const BLOCK_COUNT: usize = 0x38;
const LOGICAL_MODE: u16 = 1 << 5;
const STOPPED: u16 = 1 << 6;
const BROADCAST: u16 = 1 << 7;
const WINDOWED: u8 = 1 << 5;
const ACCESS_FAULT: u16 = 0x8100;
const AD_RIGHTS: u32 = 0x000f_000e;
const BUS_FAULT: u16 = 0x8800;
const SYSTEM_ERROR_CLEAR: u16 = 0xf83f;
// System 432/600 MC nominal timeout is 200 μs at 5 MHz.
const RMW_TIMEOUT_CLOCKS: u16 = 1000;
const RMW_TIMEOUT_STATUS: u16 = 1 << 10;

struct ReadModifyWrite {
    address: usize,
    bytes: usize,
    clocks_left: u16,
}

const SYSTEM_ERROR_REGISTER: usize = 2;
const ARRAY_ERROR_REGISTER: usize = 3;
const MEMORY_ERROR: u16 = 1 << 9;
const MULTIPLE_ERRORS: u16 = 1 << 6;
const ERROR_A_MASK: u16 = 7;
const MEMORY_NOT_PRESENT: u16 = 3;
const UNCORRECTABLE_DATA: u16 = 6;
const CORRECTABLE_DATA: u16 = 1 << 7;
const DIAGNOSTIC_CONTROL: usize = 4;
const DIAGNOSTIC_DATA: usize = 5;
const FULL_WORD: u16 = 2;
const INITIAL_LOCAL_REGISTERS: [u16; 8] = [
    0xff00 | IP_ID,
    0xff00,
    SYSTEM_ERROR_CLEAR,
    0,
    0,
    0xff00,
    0,
    1,
];

#[derive(Clone, Copy)]
struct LogicalMapping {
    descriptor: usize,
    length: usize,
    displacement: u16,
    count: usize,
}

#[derive(Clone, Copy)]
enum Target {
    Memory,
    Block { remaining: usize },
    Interconnect,
}

#[derive(Clone, Copy)]
struct Window {
    aperture: usize,
    mask: u16,
    base: usize,
    permissions: u16,
    target: Target,
    logical: Option<LogicalMapping>,
    faulted: bool,
}

impl Window {
    fn size(self) -> usize {
        usize::from(!self.mask) + 1
    }
}

fn reset_windows() -> [Option<Window>; 5] {
    [
        Some(Window {
            aperture: 0x7e00,
            mask: 0xff00,
            base: 0,
            permissions: WRITE,
            target: Target::Block {
                remaining: WINDOW0_LIMIT,
            },
            logical: None,
            faulted: false,
        }),
        Some(Window {
            aperture: 0x8000,
            mask: 0x8000,
            base: 0,
            permissions: READ | WRITE,
            target: Target::Interconnect,
            logical: None,
            faulted: false,
        }),
        None,
        None,
        Some(Window {
            aperture: 0x7f00,
            mask: 0xff00,
            base: 0,
            permissions: READ | WRITE,
            target: Target::Memory,
            logical: None,
            faulted: false,
        }),
    ]
}

pub(super) fn boot_mailbox(image: &[u8]) -> Option<u32> {
    let objects = Objects(image);
    let processor = objects.processor(usize::from(IP_ID))?;
    let context = objects.process_context(processor.object, 4)?;
    let console = objects.select(context, 36)?;
    let gdp = objects.select(context, 40)?;
    if !Objects::permits(console, true, true) || gdp & 4 == 0 {
        return None;
    }
    objects.communication_mailbox(gdp, false)?;
    Some(processor.mailbox.fence as u32)
}

pub(super) struct InterfaceProcessor {
    pub(super) central_ram: Vec<u8>,
    pub(super) posted: usize,
    pub(super) control: u8,
    pub(super) upper_ppi_control_output: bool,
    pub(super) pic: InterruptController,
    pub(super) diagnostics: LinkDiagnostics,
    pub(super) port_handler: Option<IpPort>,
    pub(super) port_clock: u32,
    pub(super) ap_reset_requested: bool,
    rmw: Option<ReadModifyWrite>,
    pub(super) gdp_signals: VecDeque<u16>,
    broadcast_pending: bool,
    blocked_ports: Vec<BlockedPort>,
    pub(super) function_requested: bool,
    pub(super) start_destination: Option<u16>,
    windows: [Option<Window>; 5],
    fifo: [u8; FIFO_SIZE],
    pending: usize,
    ps_mode: u16,
    interconnect: [u16; 8],
    ecc: StorageEcc,
    diagnostic_read: Option<u8>,
    clock: u16,
    logical: Option<Processor>,
    self_ipc: Option<usize>,
}

impl Default for InterfaceProcessor {
    fn default() -> Self {
        Self {
            central_ram: vec![0; STORAGE_ARRAY_BYTES],
            posted: 0,
            control: 0,
            upper_ppi_control_output: false,
            pic: InterruptController::default(),
            diagnostics: LinkDiagnostics::default(),
            port_handler: None,
            port_clock: 0,
            ap_reset_requested: false,
            rmw: None,
            gdp_signals: VecDeque::new(),
            broadcast_pending: false,
            blocked_ports: Vec::new(),
            function_requested: false,
            start_destination: None,
            windows: reset_windows(),
            fifo: [0; FIFO_SIZE],
            pending: 0,
            ps_mode: 0,
            interconnect: INITIAL_LOCAL_REGISTERS,
            ecc: StorageEcc::default(),
            diagnostic_read: None,
            clock: 0,
            logical: None,
            self_ipc: None,
        }
    }
}

impl InterfaceProcessor {
    pub(super) fn console_mailbox(&self) -> Option<usize> {
        let window = self.windows[2]?;
        let base = window.base;
        (window.aperture == 0x7d00
            && base % STORAGE_ARRAY_BYTES == STORAGE_ARRAY_BYTES - 512
            && base + 16 <= self.central_ram.len())
        .then_some(base)
    }

    pub(super) fn tick(&mut self) {
        // An AP instruction supplies one emulated processor-clock pulse.
        self.clock = self.clock.wrapping_sub(1);
        if let Some(rmw) = &mut self.rmw {
            rmw.clocks_left -= 1;
            if rmw.clocks_left == 0 {
                self.rmw = None;
                self.interconnect[SYSTEM_ERROR_REGISTER] |= RMW_TIMEOUT_STATUS;
            }
        }
        if !self.blocked_ports.is_empty() && !self.rmw_busy() {
            self.complete_port();
        }
    }

    fn check_enabled(&self) -> Result<(), String> {
        if self.control & (IP_ENABLE | IP_INITIALIZE) == IP_ENABLE {
            Ok(())
        } else {
            Err("IP windows are disabled".into())
        }
    }

    pub(super) fn write_control(&mut self, value: u8) -> Result<(), String> {
        if !self.upper_ppi_control_output {
            return Err("IP 8255A Port C must be configured for output".into());
        }
        let initializing = self.control & IP_INITIALIZE != 0;
        self.control = value & (IP_ENABLE | IP_INITIALIZE | IP_LOOPBACK);
        if initializing && self.control & (IP_ENABLE | IP_INITIALIZE) == IP_ENABLE {
            self.pic.request_ir0();
        }
        if self.control & IP_INITIALIZE != 0 {
            self.initialize_system();
        }
        Ok(())
    }

    pub(super) fn initialize_system(&mut self) {
        self.close_data_windows();
        self.logical = None;
        self.self_ipc = None;
        self.gdp_signals.clear();
        self.broadcast_pending = false;
        self.blocked_ports.clear();
        self.windows = reset_windows();
        self.pending = 0;
        self.posted = 0;
        self.function_requested = false;
        self.start_destination = None;
        self.ps_mode = 0;
        self.clock = 0;
        self.rmw = None;
        self.interconnect = INITIAL_LOCAL_REGISTERS;
        self.diagnostic_read = None;
    }

    pub(super) fn rmw_busy(&self) -> bool {
        self.rmw.is_some()
    }

    pub(super) fn link_status(&self) -> u8 {
        self.diagnostics.status(self.control & IP_INITIALIZE != 0)
    }

    pub(super) fn read_link_port(&mut self, byte: usize) -> Result<u8, String> {
        let loopback = self.control & IP_LOOPBACK != 0;
        if self.diagnostics.turnaround(loopback) || !self.diagnostics.bypasses_ip() {
            return self.diagnostics.read_port(byte, loopback);
        }
        let Packet::Data {
            address,
            bytes,
            writing: false,
            interconnect,
            rmw,
        } = self.diagnostics.packet
        else {
            return Ok(0xff);
        };
        if rmw && self.rmw.is_none() {
            self.diagnostics.set_packet_error();
            return Ok(0xff);
        }
        let value = if byte >= bytes {
            0xff
        } else if interconnect {
            match self.read_interconnect(address + byte) {
                Ok(value) => value,
                Err(_) => {
                    self.diagnostics.set_packet_error();
                    return Ok(0xff);
                }
            }
        } else {
            self.diagnostics.read_memory(byte)
        };
        if byte == 1 {
            self.diagnostics
                .advance_packet(address, bytes, false, interconnect, rmw);
        }
        Ok(value)
    }

    pub(super) fn write_link_port(&mut self, byte: usize, value: u8) -> Result<(), String> {
        let loopback = self.control & IP_LOOPBACK != 0;
        if self.diagnostics.turnaround(loopback) || !self.diagnostics.bypasses_ip() {
            return self.diagnostics.write_port(byte, value, loopback);
        }
        let pair = self.diagnostics.stage_raw_byte(byte, value);
        if byte == 1 {
            self.clock_raw_packet(pair);
        }
        Ok(())
    }

    fn clock_raw_packet(&mut self, pair: [u8; 2]) {
        match self.diagnostics.packet {
            Packet::Idle => self.diagnostics.set_packet_address(pair[0], pair[1]),
            Packet::Address { low, specification } => {
                if self.diagnostics.requested() {
                    self.diagnostics.packet = Packet::Idle;
                    return;
                }
                let address = usize::from(low) | (usize::from(u16::from_le_bytes(pair)) << 8);
                let bytes = [1, 2, 4, 6, 8, 10, 0, 0][usize::from((specification >> 2) & 7)];
                let interconnect = specification & 0x80 != 0;
                let writing = specification & 0x40 != 0;
                let rmw = specification & 0x20 != 0;
                if bytes == 0
                    || (rmw && (interconnect || !matches!(bytes, 2 | 4)))
                    || (interconnect && specification & 3 != 3)
                {
                    self.diagnostics.set_packet_error();
                    return;
                }
                if !interconnect && address + bytes > self.central_ram.len() {
                    let absent = address.max(self.central_ram.len());
                    self.record_missing_memory(absent);
                    self.diagnostics.set_packet_error();
                    return;
                }
                if rmw {
                    if writing {
                        if self
                            .rmw
                            .as_ref()
                            .is_none_or(|held| held.address != address || held.bytes != bytes)
                        {
                            self.diagnostics.set_packet_error();
                            return;
                        }
                    } else if self.rmw.is_none() {
                        self.rmw = Some(ReadModifyWrite {
                            address,
                            bytes,
                            clocks_left: RMW_TIMEOUT_CLOCKS,
                        });
                    } else {
                        self.diagnostics.set_packet_error();
                        return;
                    }
                }
                if !interconnect {
                    if writing && self.full_word() && (address % 4 != 0 || bytes != 4) {
                        self.diagnostics.set_packet_error();
                        return;
                    }
                    let mut snapshot = [0; 10];
                    if writing {
                        snapshot[..bytes]
                            .copy_from_slice(&self.central_ram[address..address + bytes]);
                    } else {
                        let mut word_address = usize::MAX;
                        let mut word = [0; 4];
                        for (offset, value) in snapshot[..bytes].iter_mut().enumerate() {
                            let byte_address = address + offset;
                            let aligned = byte_address & !3;
                            if word_address != aligned {
                                let Some(read) = self.read_storage_word(aligned) else {
                                    self.diagnostics.set_packet_error();
                                    return;
                                };
                                word = read.to_le_bytes();
                                word_address = aligned;
                            }
                            *value = word[byte_address % 4];
                        }
                    }
                    self.diagnostics.snapshot_memory(&snapshot[..bytes]);
                }
                self.diagnostics.packet = Packet::Data {
                    address,
                    bytes,
                    writing,
                    interconnect,
                    rmw,
                };
            }
            Packet::Data {
                address,
                bytes,
                writing: true,
                interconnect,
                rmw,
            } => {
                if rmw && self.rmw.is_none() {
                    self.diagnostics.set_packet_error();
                    return;
                }
                let beat = bytes.min(pair.len());
                if interconnect {
                    for (index, value) in pair[..beat].iter().copied().enumerate() {
                        if self.write_interconnect(address + index, value).is_err() {
                            self.diagnostics.set_packet_error();
                            return;
                        }
                    }
                } else {
                    let full_word = self.full_word();
                    let (staged, preceding) = self.diagnostics.stage_memory(&pair[..beat]);
                    if bytes <= beat {
                        let first = address - preceding;
                        if full_word && (first % 4 != 0 || preceding + beat != 4) {
                            self.diagnostics.set_packet_error();
                            return;
                        }
                        self.central_ram[first..address + beat].copy_from_slice(staged);
                        if full_word {
                            let bytes = &mut self.central_ram[first..first + 4];
                            let raw = u32::from_le_bytes(bytes.try_into().unwrap());
                            let visible = self.ecc.store(
                                first,
                                raw,
                                self.interconnect[DIAGNOSTIC_DATA] as u8,
                            );
                            bytes.copy_from_slice(&visible.to_le_bytes());
                        } else {
                            self.invalidate_check_bits(first, preceding + beat);
                        }
                    }
                }
                self.diagnostics
                    .advance_packet(address, bytes, true, interconnect, rmw);
                if rmw && bytes <= beat {
                    self.rmw = None;
                }
            }
            Packet::Data { .. } => self.diagnostics.set_packet_error(),
        }
    }

    pub(super) fn address(&self, address: usize) -> Option<(usize, usize)> {
        let relative = address.checked_sub(PAGE)?;
        if relative >= 0x10000 {
            return None;
        }
        self.windows.iter().enumerate().find_map(|(index, entry)| {
            let window = (*entry)?;
            (relative & usize::from(window.mask) == window.aperture)
                .then(|| (index, relative - window.aperture))
        })
    }

    fn word(&self, address: usize) -> u16 {
        u16::from_le_bytes([self.central_ram[address], self.central_ram[address + 1]])
    }

    fn write_byte(&mut self, address: usize, byte: u8) {
        self.central_ram[address] = byte;
        self.invalidate_check_bits(address, 1);
    }

    fn write_bytes(&mut self, address: usize, bytes: &[u8]) {
        self.central_ram[address..address + bytes.len()].copy_from_slice(bytes);
        self.invalidate_check_bits(address, bytes.len());
    }

    fn write_word(&mut self, address: usize, word: u16) {
        self.write_bytes(address, &word.to_le_bytes());
    }

    fn map_window(
        &mut self,
        [entry, state, aperture, mask, address_low, address_high, count]: [u16; 7],
        logical: Option<LogicalMapping>,
    ) -> Result<(), u16> {
        let index = usize::from(entry);
        if index >= self.windows.len() {
            return Err(10);
        }
        let old = self.windows[index];
        if state & TRANSFER_STATE == FORCE_TERMINATION {
            let Some(
                window @ Window {
                    target: Target::Block { remaining },
                    faulted: false,
                    ..
                },
            ) = old
            else {
                return Err(11);
            };
            if remaining == 0 {
                return Err(11);
            }
            if self.pending != 0 {
                self.post_block(window.base);
            }
            self.complete_block(window, remaining, FORCE_TERMINATION);
            return Ok(());
        }
        if matches!(
            old,
            Some(Window {
                target: Target::Block { remaining: 1.. },
                faulted: false,
                ..
            })
        ) {
            return Err(9);
        }
        if state & VALID == 0 {
            if index == 4 {
                return Err(10);
            }
            self.release_window(index);
            return Ok(());
        }
        if old.is_some_and(|window| window.faulted) {
            return Err(5);
        }
        let permissions = state & (READ | WRITE);
        let target = match (index, state & SPECIAL_MODE != 0) {
            (_, false) => Target::Memory,
            (0, true) if permissions == READ || permissions == WRITE => Target::Block {
                remaining: usize::from(count) + 1,
            },
            (0, true) => return Err(6),
            (1, true) => Target::Interconnect,
            _ => return Err(10),
        };
        let window = Window {
            aperture: usize::from(aperture),
            mask,
            base: Self::physical_address(address_low, address_high),
            permissions,
            target,
            logical,
            faulted: false,
        };
        if !window.size().is_power_of_two() || aperture & mask != aperture {
            return Err(10);
        }
        if self.windows.iter().enumerate().any(|(other_index, other)| {
            other_index != index
                && other.is_some_and(|other| {
                    window.aperture < other.aperture + other.size()
                        && other.aperture < window.aperture + window.size()
                })
        }) {
            return Err(8);
        }
        if index == 4
            && (permissions != READ | WRITE
                || window.size() < 0x9a
                || window.base + window.size() > self.central_ram.len())
        {
            return Err(10);
        }
        self.release_window(index);
        if let Some(mapping) = logical {
            self.write_byte(
                mapping.descriptor,
                self.central_ram[mapping.descriptor] | WINDOWED,
            );
        }
        self.windows[index] = Some(window);
        Ok(())
    }

    fn release_window(&mut self, index: usize) {
        if let Some(old) = self.windows[index].take().and_then(|window| window.logical) {
            self.write_byte(old.descriptor, self.central_ram[old.descriptor] & !WINDOWED);
        }
    }

    fn close_data_windows(&mut self) {
        for index in 0..4 {
            self.release_window(index);
            if let Some(address) = self
                .logical
                .as_ref()
                .and_then(|processor| processor.object.slot(16 + index))
            {
                self.write_bytes(address, &[0; 4]);
            }
        }
        self.pending = 0;
    }

    fn map_logical(&mut self, base: usize, mut operands: [u16; 7]) -> Result<(), u16> {
        let [entry, state, aperture, mask, selector, displacement, count] = operands;
        let index = usize::from(entry);
        if index >= 4 {
            return Err(10);
        }
        let map_entry = base + MAP_ENTRIES + index * 8;
        if state & TRANSFER_STATE == FORCE_TERMINATION {
            return self.map_window(operands, None);
        }
        let processor = self.logical.as_ref().ok_or(10u16)?.object;
        let mapped_slot = processor.slot(16 + index).ok_or(10u16)?;
        if state & VALID == 0 {
            self.map_window(operands, None)?;
            self.write_bytes(mapped_slot, &[0; 4]);
            self.write_word(map_entry, 0);
            return Ok(());
        }

        let objects = Objects(&self.central_ram);
        let context = objects
            .process_context(processor, self.word(base + PROCESS_SELECTOR))
            .ok_or(0x36u16)?;
        let ad = objects.select(context, selector).ok_or(ACCESS_FAULT)?;
        if !Objects::permits(ad, state & READ != 0, state & WRITE != 0) {
            return Err(ACCESS_FAULT);
        }
        let target = if index == 1 && state & SPECIAL_MODE != 0 {
            objects.interconnect(ad).ok_or(4u16)?
        } else {
            objects.data(ad).ok_or(5u16)?
        };
        let old_mapping = self.windows[index].and_then(|window| window.logical);
        if self.central_ram[target.descriptor] & WINDOWED != 0
            && old_mapping.is_none_or(|old| old.descriptor != target.descriptor)
        {
            return Err(5);
        }

        let length = target
            .data_length
            .checked_sub(usize::from(displacement))
            .filter(|length| *length > 0)
            .ok_or(7u16)?;
        if index == 0 && state & SPECIAL_MODE != 0 && usize::from(count) >= length {
            return Err(7);
        }
        let address = target.fence + usize::from(displacement);
        if address >= 1 << 24 {
            return Err(7);
        }
        operands[4] = address as u16;
        operands[5] = (address >> 16) as u16;
        self.map_window(
            operands,
            Some(LogicalMapping {
                descriptor: target.descriptor,
                length,
                displacement,
                count: usize::from(count) + 1,
            }),
        )?;
        self.store_ad(mapped_slot, ad);
        self.write_word(map_entry, state);
        self.write_word(map_entry + 2, aperture);
        self.write_word(map_entry + 4, mask);
        self.write_word(map_entry + 6, displacement);
        if index == 0 && state & SPECIAL_MODE != 0 {
            self.write_word(base + BLOCK_COUNT, count.wrapping_add(1));
        }
        Ok(())
    }

    fn selected_ad(&self, base: usize, selector: u16) -> Result<u32, u16> {
        let objects = Objects(&self.central_ram);
        let processor = self.logical.as_ref().ok_or(10u16)?.object;
        let context = objects
            .process_context(processor, self.word(base + PROCESS_SELECTOR))
            .ok_or(0x36u16)?;
        objects.select(context, selector).ok_or(ACCESS_FAULT)
    }

    fn selected_context(&self, base: usize) -> Result<(Object, Object), u16> {
        let objects = Objects(&self.central_ram);
        let processor = self.logical.as_ref().ok_or(10u16)?.object;
        objects
            .process_environment(processor, self.word(base + PROCESS_SELECTOR))
            .ok_or(0x36)
    }

    fn store_ad(&mut self, address: usize, ad: u32) {
        let ad = if ad & 1 == 0 { ad } else { ad | 0x10000 };
        self.store_ad_with_rights(address, ad);
    }

    fn store_ad_with_rights(&mut self, address: usize, ad: u32) {
        if let Some(mark) = Objects(&self.central_ram).descriptor_to_mark(ad) {
            self.write_byte(mark, self.central_ram[mark] | 1);
        }
        self.write_bytes(address, &ad.to_le_bytes());
    }

    fn copy_ad(&mut self, base: usize, destination: u16, source: Option<u16>) -> Result<(), u16> {
        let (_, context) = self.selected_context(base)?;
        let objects = Objects(&self.central_ram);
        let destination = objects
            .select_slot(context, destination, true)
            .ok_or(ACCESS_FAULT)?;
        let ad = match source {
            Some(selector) => objects.select(context, selector).ok_or(ACCESS_FAULT)?,
            None => 0,
        };
        self.store_ad(destination, ad);
        Ok(())
    }

    fn enter_access(&mut self, base: usize, index: u16, selector: Option<u16>) -> Result<(), u16> {
        if !(1..=3).contains(&index) {
            return Err(0x15);
        }
        let (process, context) = self.selected_context(base)?;
        let objects = Objects(&self.central_ram);
        let ad = match selector {
            Some(selector) => objects.select(context, selector),
            None => objects.globals(process),
        }
        .ok_or(ACCESS_FAULT)?;
        if !objects.accessible_segment(ad) {
            return Err(ACCESS_FAULT);
        }
        let destination = context.slot(4 + usize::from(index)).ok_or(ACCESS_FAULT)?;
        self.store_ad(destination, ad);
        self.write_byte(destination + 2, self.central_ram[destination + 2] & !1);
        Ok(())
    }

    fn rights(
        &mut self,
        base: usize,
        command: u8,
        destination: u16,
        control: u16,
    ) -> Result<(), u16> {
        let (_, context) = self.selected_context(base)?;
        let objects = Objects(&self.central_ram);
        let address = objects
            .select_slot(context, destination, true)
            .ok_or(ACCESS_FAULT)?;
        let ad = objects.select(context, destination).ok_or(ACCESS_FAULT)?;
        if ad & 1 == 0 {
            return Ok(());
        }
        let tco = objects.select(context, control).ok_or(ACCESS_FAULT)?;
        if (command == 8 && tco & 4 == 0) || !Objects::permits(tco, true, false) {
            return Err(0x16);
        }
        let (rights, defining) = objects.type_control(tco).ok_or(0xc00eu16)?;
        if rights & 0x10 != 0 {
            let image = objects.entry_image(ad).ok_or(0x10u16)?;
            if image[8] != (rights >> 8) as u8 {
                return Err(0x15);
            }
            if rights & 1 != 0 {
                const IDENTITY: u32 = 0xfff0_fff1;
                let actual = objects.defining_type(ad).ok_or(0x15u16)?;
                if actual & IDENTITY != defining & IDENTITY {
                    return Err(0x15);
                }
            }
        }
        let revised = if command == 8 {
            ad | rights & AD_RIGHTS
        } else {
            ad & (rights | !AD_RIGHTS)
        };
        self.write_bytes(address, &revised.to_le_bytes());
        Ok(())
    }

    fn retrieve_representation(
        &mut self,
        base: usize,
        command: u8,
        [destination, source, key, ..]: [u16; 7],
    ) -> Result<(), u16> {
        let (_, context) = self.selected_context(base)?;
        let objects = Objects(&self.central_ram);
        let address = objects
            .select_slot(context, destination, true)
            .ok_or(ACCESS_FAULT)?;
        let source = objects.select(context, source).ok_or(ACCESS_FAULT)?;
        let extended = objects.extended_type(source).ok_or(0x15u16)?;
        if command == 0x0b {
            if extended.private {
                return Err(0x15);
            }
        } else {
            let supplied = objects.select(context, key).ok_or(ACCESS_FAULT)?;
            const IDENTITY: u32 = 0xfff0_fff1;
            if supplied & IDENTITY != extended.definition & IDENTITY {
                return Err(0x18);
            }
            if extended.private && supplied & 4 == 0 {
                return Err(0x17);
            }
        }
        self.store_ad_with_rights(address, extended.representation);
        Ok(())
    }

    fn retrieve_definition(
        &mut self,
        base: usize,
        destination: u16,
        source: u16,
    ) -> Result<(), u16> {
        let (_, context) = self.selected_context(base)?;
        let objects = Objects(&self.central_ram);
        let address = objects
            .select_slot(context, destination, true)
            .ok_or(ACCESS_FAULT)?;
        let ad = objects.select(context, source).ok_or(ACCESS_FAULT)?;
        let defining = objects.defining_type(ad).ok_or(0x15u16)?;
        self.store_ad_with_rights(address, defining & !AD_RIGHTS);
        Ok(())
    }

    fn inspect(&mut self, base: usize, selector: u16, entry: bool) -> Result<(), u16> {
        let ad = self.selected_ad(base, selector)?;
        if entry {
            let bytes = Objects(&self.central_ram).entry_image(ad).ok_or(0x10u16)?;
            self.write_bytes(base + RESULT + 4, &bytes);
        }
        self.write_bytes(base + RESULT, &ad.to_le_bytes());
        Ok(())
    }

    fn data_word(&self, base: usize, selector: u16, displacement: u16) -> Result<usize, u16> {
        let ad = self.selected_ad(base, selector)?;
        if !Objects::permits(ad, true, true) {
            return Err(ACCESS_FAULT);
        }
        let object = Objects(&self.central_ram).data(ad).ok_or(5u16)?;
        let displacement = usize::from(displacement);
        if displacement + 2 > object.data_length || displacement & 1 != 0 {
            return Err(7);
        }
        Ok(object.fence + displacement)
    }

    fn indivisible_word(
        &mut self,
        base: usize,
        command: u8,
        [selector, displacement, value, mask, ..]: [u16; 7],
    ) -> Result<(), u16> {
        let address = self.data_word(base, selector, displacement)?;
        let original = self.word(address);
        let updated = if command == 0x19 {
            original.wrapping_add(value)
        } else {
            original & !mask | value & mask
        };
        self.write_word(address, updated);
        self.write_word(base + RESULT, original);
        Ok(())
    }

    fn lock_object(
        &mut self,
        base: usize,
        command: u8,
        selector: u16,
        displacement: u16,
    ) -> Result<(), u16> {
        let address = self.data_word(base, selector, displacement)?;
        let owner = IP_ID << 8 | 1;
        let lock = self.word(address);
        if command == 0x10 {
            let acquired = lock & 3 == 0;
            if acquired {
                self.write_word(address, owner);
            }
            self.write_byte(base + RESULT, u8::from(acquired));
        } else if lock == owner {
            self.write_word(address, 0);
        } else {
            return Err(0x19);
        }
        Ok(())
    }

    fn port(
        &mut self,
        base: usize,
        command: u8,
        [port_selector, destination_selector, carrier_selector, message_selector, ..]: [u16; 7],
    ) -> Result<u16, u16> {
        let (process, context) = self.selected_context(base)?;
        let process_selector = self.word(base + PROCESS_SELECTOR);
        if self.blocked_ports.iter().any(|operation| {
            operation.flag != SURROGATE_PENDING && operation.process_selector == process_selector
        }) {
            return Err(0x32);
        }

        let objects = Objects(&self.central_ram);
        let port = objects.select(context, port_selector).ok_or(ACCESS_FAULT)?;
        let surrogate = command >= 0x16;
        let sending = matches!(command, 0x12 | 0x13 | 0x16);
        let conditional = matches!(command, 0x13 | 0x15);
        let destination_ad = if surrogate {
            objects
                .select(context, destination_selector)
                .ok_or(ACCESS_FAULT)?
        } else {
            0
        };
        let message = if sending {
            objects
                .select(context, message_selector)
                .ok_or(ACCESS_FAULT)?
        } else {
            0
        };
        let destination = context.slot(3).ok_or(ACCESS_FAULT)?;
        let (carrier_ad, carrier) = if conditional {
            (0, None)
        } else {
            let ad = if surrogate {
                objects
                    .select(context, carrier_selector)
                    .ok_or(ACCESS_FAULT)?
            } else {
                objects.process_carrier(process).ok_or(0x15u16)?
            };
            (ad, Some(objects.carrier(ad).ok_or(0x15u16)?))
        };

        let (result, received) = self.invoke_port(
            u32::from(command),
            [port, message, carrier_ad, destination_ad],
        )?;
        if conditional {
            self.write_byte(base + RESULT, result as u8);
        }
        if surrogate {
            if result == 0 {
                if let Some(carrier) = carrier {
                    self.blocked_ports.push(BlockedPort {
                        carrier,
                        carrier_ad,
                        destination,
                        process_selector,
                        flag: SURROGATE_PENDING,
                    });
                }
            }
            return Ok(0);
        }
        if result == 1 {
            if !sending {
                self.store_ad(destination, received);
            }
            return Ok(0);
        }
        if let Some(carrier) = carrier {
            let flag = if sending {
                SEND_PENDING
            } else {
                RECEIVE_PENDING
            };
            self.blocked_ports.push(BlockedPort {
                carrier,
                carrier_ad,
                destination,
                process_selector,
                flag,
            });
            return Ok(flag);
        }
        Ok(0)
    }

    fn invoke_port(
        &mut self,
        command: u32,
        [port, message, carrier_ad, destination_ad]: [u32; 4],
    ) -> Result<(u32, u32), u16> {
        let operation = self.port_handler.ok_or(12u16)?;
        let processor_base = self.logical.as_ref().ok_or(12u16)?.data.fence;
        let mut received = 0;
        let mut signal = NO_SIGNAL;
        // The C library that supplied this function remains loaded for the machine's lifetime.
        let result = unsafe {
            operation(
                self.central_ram.as_mut_ptr(),
                self.central_ram.len() as u32,
                processor_base as u32,
                command,
                port,
                message,
                carrier_ad,
                self.port_clock,
                destination_ad,
                &mut received,
                &mut signal,
            )
        };
        self.reconcile_ecc();
        if result >= 0x10000 {
            let code = match result as u16 {
                0x0201 => 0x0a,
                0x0204 => 7,
                0x0205 => 0x15,
                0x0206 => 0x16,
                0x0207 => 0x1e,
                0x0209 => 0x19,
                0x020a => 0x1a,
                0x020c => 0x36,
                code => code,
            };
            return Err(code);
        }
        if signal != NO_SIGNAL {
            self.signal(signal as u16);
        }
        Ok((result, received))
    }

    fn dispatch(&mut self, base: usize, selector: u16) -> Result<(), u16> {
        let ad = self.selected_ad(base, selector)?;
        let processor = self.logical.as_ref().ok_or(12u16)?.object;
        let objects = Objects(&self.central_ram);
        if ad & 8 == 0 || !objects.same_processor(ad, processor) {
            return Err(0x16);
        }
        if self.blocked_ports.iter().any(|pending| pending.flag == 0) {
            return Err(0x0e);
        }
        let (port_ad, carrier_ad) = objects.dispatch_objects(processor).ok_or(5u16)?;
        let carrier = objects.carrier(carrier_ad).ok_or(0x15u16)?;
        let (completed, received) = self.invoke_port(0x14, [port_ad, 0, carrier_ad, 0])?;
        self.write_word(base + DISPATCH_STATE, 0);
        if completed == 0 {
            self.blocked_ports.push(BlockedPort {
                carrier,
                carrier_ad,
                destination: 0,
                process_selector: 0,
                flag: 0,
            });
        } else {
            self.select_dispatched_process(base, received)?;
        }
        Ok(())
    }

    fn select_dispatched_process(&mut self, control: usize, received: u32) -> Result<(), u16> {
        let processor = self.logical.as_ref().ok_or(12u16)?;
        let objects = Objects(&self.central_ram);
        let carrier = objects.carrier(received).ok_or(0x15u16)?;
        if carrier.data_length < 20 {
            return Err(7);
        }
        let selector = self.word(carrier.fence + 16);
        let state = self.word(carrier.fence + 18);
        objects
            .process_context(processor.object, selector)
            .ok_or(0x36u16)?;
        let current = processor.object.slot(1).ok_or(7u16)?;
        let status = processor.data.fence + 2;
        self.store_ad(current, received);
        self.write_word(status, self.word(status) & !7 | 1);
        self.write_word(control + SELECTED_PROCESS, selector);
        self.write_word(control + SELECTED_STATE, state);
        self.write_word(control + DISPATCH_STATE, 1);
        Ok(())
    }

    pub(super) fn complete_port(&mut self) {
        let Some(index) = self.blocked_ports.iter().position(|pending| {
            let queue = pending.carrier.slot(1).expect("qualified carrier");
            self.central_ram[queue] & 1 == 0
        }) else {
            return;
        };
        let pending = self.blocked_ports.remove(index);
        if pending.flag == SURROGATE_PENDING {
            return;
        }
        let control = self.windows[4].expect("control window remains open").base;
        if pending.flag == RECEIVE_PENDING || pending.flag == 0 {
            let slot = pending.carrier.slot(6).expect("qualified carrier");
            let ad = u32::from_le_bytes(
                self.central_ram[slot..slot + 4]
                    .try_into()
                    .expect("carrier AD"),
            );
            self.write_bytes(slot, &[0; 4]);
            if pending.flag == 0 {
                if let Err(code) = self.select_dispatched_process(control, ad) {
                    self.write_word(control + FUNCTION_STATE, 0xc0);
                    self.record_fault(control, code, 30);
                }
                self.pic.request_ir0();
                return;
            }
            self.store_ad(pending.destination, ad);
        }
        if self.word(control + PROCESS_SELECTOR) == pending.process_selector {
            let state = self.word(control + FUNCTION_STATE) & !pending.flag;
            self.write_word(control + FUNCTION_STATE, state);
        }
        self.write_word(control + SELECTED_PROCESS, pending.process_selector);
        self.write_word(control + DISPATCH_STATE, 1);
        self.pic.request_ir0();
    }

    fn signal(&mut self, destination: u16) {
        if destination == IP_ID {
            self.receive_ipc(None);
        } else if destination <= 7 {
            if !self.gdp_signals.contains(&destination) {
                self.gdp_signals.push_back(destination);
            }
            self.broadcast_pending |= destination == 0;
        }
    }

    fn physical_address(low: u16, high: u16) -> usize {
        usize::from(low) | (usize::from(high & 0xff) << 16)
    }

    fn send_to_processor(
        &mut self,
        base: usize,
        [message, low, high, ..]: [u16; 7],
        broadcast: bool,
    ) -> Result<(), u16> {
        let address = if self.logical.is_none() {
            Self::physical_address(low, high)
        } else {
            let ad = self.selected_ad(base, low)?;
            let right = if broadcast { 2 } else { 4 };
            if ad & right == 0 {
                return Err(0x16);
            }
            Objects(&self.central_ram)
                .communication_mailbox(ad, broadcast)
                .ok_or(0xc00au16)?
                .fence
        };

        let pco = self
            .central_ram
            .get_mut(address..address + 10)
            .ok_or(BUS_FAULT)?;
        let available = pco[0] & 3 == 0 && pco[4..6] == [0, 0];
        if available {
            pco[2..4].copy_from_slice(&message.to_le_bytes());
            pco.copy_within(6..8, 4);
            let destination = if broadcast {
                0
            } else {
                u16::from_le_bytes([pco[8], pco[9]])
            };
            if destination == IP_ID {
                self.self_ipc = Some(address);
            } else if message == 1 && destination != 0 && self.start_destination.is_none() {
                self.start_destination = Some(destination);
            } else {
                self.signal(destination);
            }
        }
        self.write_byte(base + RESULT, u8::from(available));
        Ok(())
    }

    fn processor_status(&self) -> u16 {
        self.logical
            .as_ref()
            .map_or(IP_ID << 8, |processor| self.word(processor.data.fence + 2))
    }

    fn set_mode(&mut self, base: usize, mode: u16, selector: u16) -> Result<(), u16> {
        if let Some(processor) = &self.logical {
            let ad = self.selected_ad(base, selector)?;
            if ad & 8 == 0 || !Objects(&self.central_ram).same_processor(ad, processor.object) {
                return Err(13);
            }
        }
        let mode = mode & 0xf;
        if matches!(mode & 7, 3 | 4 | 6 | 7) {
            return Err(12);
        }
        self.ps_mode = mode;
        self.write_word(base, mode);
        Ok(())
    }

    fn execute(&mut self, base: usize, command: u8) {
        self.function_requested = true;
        let operands = std::array::from_fn(|index| self.word(base + OPERANDS + index * 2));
        let logical = self.logical.is_some();
        let mut completion = 0;
        let (operator, outcome) = match command {
            command if command != 3 && self.processor_status() & STOPPED != 0 => (0, Err(0x3d)),
            0 if logical => (3, self.map_logical(base, operands)),
            0 => (3, self.map_window(operands, None)),
            1 => (4, self.send_to_processor(base, operands, false)),
            2 => (5, self.set_mode(base, operands[0], operands[1])),
            3 => {
                self.write_word(base + RESULT, self.processor_status());
                self.write_word(base + RESULT + 2, self.clock);
                (6, Ok(()))
            }
            4 if logical => (7, self.copy_ad(base, operands[0], Some(operands[1]))),
            5 if logical => (8, self.copy_ad(base, operands[0], None)),
            6 if logical => (9, self.enter_access(base, operands[0], None)),
            7 if logical => (10, self.enter_access(base, operands[0], Some(operands[1]))),
            8 | 9 if logical => (
                u16::from(command) + 3,
                self.rights(base, command, operands[0], operands[1]),
            ),
            0x0a | 0x0b if logical => (
                u16::from(command) + 3,
                self.retrieve_representation(base, command, operands),
            ),
            0x0c if logical => (15, self.retrieve_definition(base, operands[0], operands[1])),
            0x0e | 0x0f if logical => (
                u16::from(command) + 3,
                self.inspect(base, operands[0], command == 0x0f),
            ),
            0x10 | 0x11 if logical => (
                command as u16 + 3,
                self.lock_object(base, command, operands[0], operands[1]),
            ),
            0x12..=0x17 if logical => {
                let outcome = self
                    .port(base, command, operands)
                    .map(|status| completion = status);
                (command as u16 + 3, outcome)
            }
            0x18 if logical => (27, self.send_to_processor(base, operands, true)),
            0x19 | 0x1a if logical => (
                u16::from(command) + 3,
                self.indivisible_word(base, command, operands),
            ),
            0x1b if logical => (30, self.dispatch(base, operands[0])),
            _ => (0, Err(12)),
        };
        // Physical ALTER MAP can move the control window before completion.
        let control = self.windows[4].expect("control window remains open");
        self.write_word(
            control.base + FUNCTION_STATE,
            if outcome.is_ok() { completion } else { 0x40 },
        );
        if let Err(code) = outcome {
            self.record_fault(control.base, code, operator);
        }
        if self.ps_mode & INTERRUPT_INHIBIT == 0 {
            self.pic.request_ir0();
        }
        if let Some(address) = self.self_ipc.take() {
            self.receive_ipc(Some(address));
        }
        self.accept_broadcast();
    }

    fn record_fault(&mut self, control: usize, code: u16, operator: u16) {
        let frame = control + PROCESSOR_FAULT;
        self.write_word(frame + 12, code);
        self.write_word(frame + 14, self.ps_mode);
        self.write_word(frame + 18, self.processor_status());
        self.write_word(frame + 20, self.clock);
        self.write_word(frame + 22, operator);
        self.write_word(frame + 24, 0);
    }

    fn qualify_ipc(&mut self, address: Option<usize>) -> Result<usize, u16> {
        let processor = Objects(&self.central_ram)
            .processor(usize::from(IP_ID))
            .ok_or(0xc006u16)?;
        let mailbox = processor.mailbox.fence;
        if address.is_some_and(|address| address != mailbox) || self.word(mailbox + 4) == 0 {
            return Err(0x32);
        }

        if self.logical.is_none() {
            let base = processor.control.fence;
            let map = base + MAP_ENTRIES + 4 * 8;
            let state = self.word(map);
            let aperture = self.word(map + 2);
            let mask = self.word(map + 4);
            let displacement = usize::from(self.word(map + 6));
            let window = Window {
                aperture: usize::from(aperture),
                mask,
                base: base + displacement,
                permissions: READ | WRITE,
                target: Target::Memory,
                logical: None,
                faulted: false,
            };
            if !window.size().is_power_of_two()
                || aperture & mask != aperture
                || window.size() < 0x9a
                || state & (VALID | SPECIAL_MODE | READ | WRITE) != VALID | READ | WRITE
                || displacement + window.size() > processor.control.data_length
            {
                return Err(0x38);
            }
            self.close_data_windows();
            self.windows[4] = Some(window);
            self.ps_mode = self.word(base) & 0xf;
            self.write_word(processor.data.fence + 2, IP_ID << 8 | LOGICAL_MODE);
            self.write_word(mailbox + 8, IP_ID);
            self.logical = Some(processor);
        }
        Ok(mailbox)
    }

    pub(super) fn receive_ipc(&mut self, address: Option<usize>) {
        let outcome = self
            .qualify_ipc(address)
            .and_then(|mailbox| self.respond_ipc(mailbox, false));
        let control = self.windows[4].expect("control window remains open").base;
        if let Err(code) = outcome {
            self.write_word(control + FUNCTION_STATE, 0xc0);
            self.record_fault(control, code, 0);
        }
        self.pic.request_ir0();
    }

    fn cancel_blocked_ports(&mut self) -> Result<(), u16> {
        if self.blocked_ports.is_empty() {
            return Ok(());
        }
        let saved = self.central_ram.clone();
        for index in 0..self.blocked_ports.len() {
            let ad = self.blocked_ports[index].carrier_ad;
            if let Err(code) = self.invoke_port(0x100, [0, 0, ad, 0]) {
                self.central_ram = saved;
                return Err(code);
            }
        }
        self.blocked_ports.clear();
        Ok(())
    }

    fn invalidate_selection(&mut self, control: usize) -> Result<(), u16> {
        let processor = self.logical.as_ref().ok_or(0xc006u16)?;
        let index = processor.data.fence + 4;
        let carrier_slot = processor.object.slot(1).ok_or(0xc006u16)?;
        self.write_bytes(carrier_slot, &[0; 4]);
        self.write_word(index, 0);
        self.write_word(control + SELECTED_PROCESS, 0);
        self.write_word(control + SELECTED_STATE, 0);
        self.write_word(control + DISPATCH_STATE, 0);
        self.write_word(control + PROCESS_SELECTOR, 0);
        Ok(())
    }

    fn respond_ipc(&mut self, mailbox: usize, broadcast: bool) -> Result<(), u16> {
        let processor = self.logical.as_ref().ok_or(0xc006u16)?;
        let status_address = processor.data.fence + 2;
        let mut status = self.word(status_address);
        let control = self.windows[4].expect("control window remains open").base;
        match self.word(mailbox + 2) {
            0 if !self.blocked_ports.is_empty() => self.complete_port(),
            0 if self.word(control + DISPATCH_STATE) != 0 => {}
            1 => status &= !STOPPED,
            2 => status |= STOPPED,
            3 => status |= BROADCAST,
            4 => status &= !BROADCAST,
            5 | 8 => {
                self.invalidate_selection(control)?;
                status &= !7;
            }
            6 | 7 => {
                let qualified = Objects(&self.central_ram)
                    .processor(usize::from(IP_ID))
                    .ok_or(0xc006u16)?;
                let previous = self.logical.as_ref().ok_or(0xc006u16)?;
                if qualified.data.fence != previous.data.fence
                    || qualified.control.fence != previous.control.fence
                {
                    return Err(0x38);
                }
                self.cancel_blocked_ports()?;
                if self.word(mailbox + 2) == 6 {
                    self.close_data_windows();
                    for index in 0..4 {
                        self.write_word(control + MAP_ENTRIES + index * 8, 0);
                    }
                }
                self.logical = Some(qualified);
                self.invalidate_selection(control)?;
                self.write_word(control + FUNCTION_STATE, 0);
                status &= !0x17;
            }

            16 => self.ap_reset_requested = true,
            15 | 17 => {
                if self.word(mailbox + 2) == 17 {
                    self.cancel_blocked_ports()?;
                }
                self.close_data_windows();
                for index in 0..4 {
                    self.write_word(control + MAP_ENTRIES + index * 8, 0);
                }
                if self.word(mailbox + 2) == 17 {
                    status &= !LOGICAL_MODE;
                    self.logical = None;
                }
            }
            _ => return Err(12),
        }
        self.write_word(status_address, status);
        self.write_word(mailbox + 4, self.word(mailbox + 4) - 1);
        let response = if broadcast { 2 } else { 1 };
        self.write_word(
            control + IPC_STATE,
            self.word(control + IPC_STATE) | response,
        );
        Ok(())
    }

    fn accept_broadcast(&mut self) {
        if std::mem::take(&mut self.broadcast_pending) {
            self.receive_broadcast();
        }
    }

    pub(super) fn receive_broadcast(&mut self) {
        let Some(processor) = &self.logical else {
            return;
        };
        if self.processor_status() & BROADCAST == 0 {
            return;
        }
        let Some(mailbox) = Objects(&self.central_ram).global_mailbox(processor.object) else {
            return;
        };
        if self.word(mailbox.fence + 4) == 0 {
            return;
        }
        if let Err(code) = self.respond_ipc(mailbox.fence, true) {
            let control = self.windows[4].expect("control window remains open").base;
            self.write_word(control + FUNCTION_STATE, 0xc0);
            self.record_fault(control, code, 0);
        }
        self.pic.request_ir0();
    }

    fn read_interconnect(&self, address: usize) -> Result<u8, String> {
        if address == ARRAY_ERROR_REGISTER * 2 && self.full_word() {
            if let Some(check) = self.diagnostic_read {
                return Ok(check);
            }
        }
        let register = self
            .interconnect
            .get(address / 2)
            .ok_or_else(|| format!("unmapped IP interconnect address {address:06X}h"))?;
        Ok(register.to_le_bytes()[address % 2])
    }

    fn write_interconnect(&mut self, address: usize, value: u8) -> Result<(), String> {
        let Some(register) = self.interconnect.get_mut(address / 2) else {
            return Err(format!("unmapped IP interconnect address {address:06X}h"));
        };
        match address / 2 {
            1 if address % 2 == 1 => {}
            1 if u16::from(value) == IP_ID => self.receive_ipc(None),
            1 if value <= 7 => {
                self.signal(u16::from(value));
                self.accept_broadcast();
            }
            1 => return Err("interconnect IPC destination is unavailable".into()),
            SYSTEM_ERROR_REGISTER => {
                *register = SYSTEM_ERROR_CLEAR;
                self.interconnect[ARRAY_ERROR_REGISTER] = 0;
                self.diagnostic_read = None;
            }
            DIAGNOSTIC_CONTROL if address.is_multiple_of(2) => {
                *register = u16::from(value & 3) | (*register & 4);
                self.diagnostic_read = None;
            }
            DIAGNOSTIC_DATA if address.is_multiple_of(2) => *register = 0xff00 | u16::from(value),
            DIAGNOSTIC_CONTROL | DIAGNOSTIC_DATA => {}
            _ => return Err(format!("read-only IP interconnect address {address:06X}h")),
        }
        Ok(())
    }

    fn access_window(
        &mut self,
        index: usize,
        offset: usize,
        writing: bool,
    ) -> Result<Window, String> {
        self.check_enabled()?;
        if self.diagnostics.bypasses_ip() {
            return Err("IP windows are disconnected during PASS mode".into());
        }
        let window = self.windows[index].expect("decoded window is open");
        if window.faulted {
            return Err(format!("IP Window {index} is faulted"));
        }
        let direction = if writing { WRITE } else { READ };
        if window.permissions & direction == 0 {
            self.fault_window(index, offset, writing, WINDOW_DIRECTION);
            let allowed = if writing { "read-only" } else { "write-only" };
            return Err(format!("IP Window {index} is {allowed}"));
        }
        if matches!(window.target, Target::Block { remaining: 0 }) {
            self.fault_window(index, offset, writing, WINDOW_POST_TERMINATION);
            return Err("IP Window 0 block transfer exhausted".into());
        }
        if window
            .logical
            .is_some_and(|mapping| offset >= mapping.length)
            && !matches!(window.target, Target::Block { .. })
        {
            self.fault_window(index, offset, writing, WINDOW_BOUNDS);
            return Err(format!("IP Window {index} segment bounds exceeded"));
        }
        Ok(window)
    }

    fn fault_window(&mut self, index: usize, offset: usize, writing: bool, code: u16) {
        let window = self.windows[index]
            .as_mut()
            .expect("decoded window is open");
        window.faulted = true;
        if index == 0 {
            self.pending = 0;
        }
        let control = self.windows[4].expect("control window remains open").base;
        let fault = control + WINDOW_FAULT_INFO + index * 4;
        self.write_word(fault, code | u16::from(writing));
        self.write_word(fault + 2, offset as u16);
        if self.logical.is_some() {
            let entry = control + MAP_ENTRIES + index * 8;
            let state = self.word(entry) | TRANSFER_STATE;
            self.write_word(entry, state);
        }
        self.pic.request_ir0();
    }

    pub(super) fn read(&mut self, index: usize, offset: usize) -> Result<u8, String> {
        let window = self.access_window(index, offset, false)?;
        let loopback = self.control & IP_LOOPBACK != 0;
        if self.diagnostics.turnaround(loopback) {
            return Ok(self.diagnostics.read_window(offset, loopback));
        }
        if self.unpopulated_physical_memory(window, offset) {
            self.record_missing_memory(window.base + offset);
            self.fault_window(index, offset, false, WINDOW_BUS_ERROR);
            return Ok(0xff);
        }
        let outcome = match window.target {
            Target::Memory => self.read_memory(window.base + offset),
            Target::Interconnect => self.read_interconnect(window.base + offset).map(Some),
            Target::Block { remaining } => self.read_memory(window.base).inspect(|value| {
                if value.is_some() {
                    self.advance_block(window, window.base + 1, remaining - 1);
                }
            }),
        };
        match outcome {
            Ok(Some(value)) => Ok(value),
            Ok(None) => {
                self.fault_window(index, offset, false, WINDOW_BUS_ERROR);
                Ok(0xff)
            }
            Err(error) => {
                self.fault_window(index, offset, false, WINDOW_BUS_ERROR);
                Err(error)
            }
        }
    }

    fn unpopulated_physical_memory(&self, window: Window, offset: usize) -> bool {
        self.logical.is_none()
            && matches!(window.target, Target::Memory)
            && window.base + offset >= self.central_ram.len()
    }

    fn full_word(&self) -> bool {
        self.interconnect[DIAGNOSTIC_CONTROL] & FULL_WORD != 0
    }

    pub(super) fn invalidate_check_bits(&mut self, address: usize, length: usize) {
        self.ecc.invalidate(address, length);
    }

    pub(super) fn clear_ecc(&mut self) {
        self.ecc = StorageEcc::default();
        self.diagnostic_read = None;
    }

    pub(super) fn reconcile_ecc(&mut self) {
        self.ecc.reconcile(&self.central_ram);
    }

    fn array_location(address: usize) -> u16 {
        // MC drawing 172287 sheet 14: system address bits 21:14 map
        // to register 6 bits 15:8, in the contiguous board configuration.
        ((address >> 14) as u16 & 0xff) << 8
    }

    fn record_missing_memory(&mut self, address: usize) {
        self.record_fatal_memory(address, MEMORY_NOT_PRESENT);
    }

    fn record_fatal_memory(&mut self, address: usize, code: u16) {
        let error = &mut self.interconnect[SYSTEM_ERROR_REGISTER];
        if *error & ERROR_A_MASK != ERROR_A_MASK {
            *error |= MULTIPLE_ERRORS;
            return;
        }
        let first = *error & MEMORY_ERROR == 0;
        *error = (*error & !ERROR_A_MASK) | MEMORY_ERROR | code;
        if first {
            self.interconnect[ARRAY_ERROR_REGISTER] = Self::array_location(address);
        }
    }

    fn read_storage_word(&mut self, address: usize) -> Option<u32> {
        let data = self.central_ram.get(address..address + 4)?;
        let data = u32::from_le_bytes(data.try_into().ok()?);
        if self.full_word() {
            let (raw, check) = self.ecc.raw(address, data);
            self.diagnostic_read = Some(check);
            return Some(raw);
        }
        match self.ecc.check(address, data) {
            Check::Clean(data) => Some(data),
            Check::Corrected(data, syndrome) => {
                if self.interconnect[SYSTEM_ERROR_REGISTER] & MEMORY_ERROR == 0 {
                    self.interconnect[ARRAY_ERROR_REGISTER] =
                        Self::array_location(address) | u16::from(syndrome);
                }
                self.interconnect[SYSTEM_ERROR_REGISTER] |= MEMORY_ERROR | CORRECTABLE_DATA;
                Some(data)
            }
            Check::Uncorrectable => {
                self.record_fatal_memory(address, UNCORRECTABLE_DATA);
                None
            }
        }
    }

    fn read_memory(&mut self, address: usize) -> Result<Option<u8>, String> {
        if address >= self.central_ram.len() {
            self.record_missing_memory(address);
            return Err(format!("unmapped central memory read at {address:06X}h"));
        }
        Ok(self
            .read_storage_word(address & !3)
            .map(|word| word.to_le_bytes()[address % 4]))
    }

    pub(super) fn write(&mut self, index: usize, offset: usize, byte: u8) -> Result<(), String> {
        let window = self.access_window(index, offset, true)?;
        let loopback = self.control & IP_LOOPBACK != 0;
        if self.diagnostics.turnaround(loopback) {
            self.diagnostics.write_window(offset, byte, loopback);
            return Ok(());
        }
        if self.full_word() && !matches!(window.target, Target::Interconnect) {
            return Err("full-word ECC writes require an aligned ProcLink packet".into());
        }
        if self.unpopulated_physical_memory(window, offset) {
            self.record_missing_memory(window.base + offset);
            self.fault_window(index, offset, true, WINDOW_BUS_ERROR);
            return Ok(());
        }
        let outcome = match window.target {
            Target::Memory => self.write_memory(index, offset, window.base, byte),
            Target::Interconnect => self.write_interconnect(window.base + offset, byte),
            Target::Block { remaining } => self.buffer_byte(window, remaining, byte),
        };
        if outcome.is_err() {
            self.fault_window(index, offset, true, WINDOW_BUS_ERROR);
        }
        outcome
    }

    fn write_memory(
        &mut self,
        index: usize,
        offset: usize,
        base: usize,
        byte: u8,
    ) -> Result<(), String> {
        let address = base + offset;
        let Some(destination) = self.central_ram.get_mut(address) else {
            self.record_missing_memory(address);
            return Err(format!("unmapped central memory write at {address:06X}h"));
        };
        *destination = byte;
        self.invalidate_check_bits(address, 1);
        if index == 4 && offset == FUNCTION_CODE {
            self.execute(base, byte);
        }
        Ok(())
    }

    fn buffer_byte(&mut self, window: Window, remaining: usize, byte: u8) -> Result<(), String> {
        let mut base = window.base;
        if self.pending == FIFO_SIZE {
            self.post_block(base);
            base += FIFO_SIZE;
        }
        let address = base + self.pending;
        if address >= self.central_ram.len() {
            self.record_missing_memory(address);
            return Err(format!("unmapped central memory write at {address:06X}h"));
        }
        self.fifo[self.pending] = byte;
        self.pending += 1;
        if remaining == 1 {
            self.post_block(base);
        }
        self.advance_block(window, base, remaining - 1);
        Ok(())
    }

    fn advance_block(&mut self, window: Window, base: usize, remaining: usize) {
        let next = Window {
            target: Target::Block { remaining },
            base,
            ..window
        };
        if remaining == 0 {
            self.complete_block(next, 0, 0x10);
        } else {
            self.windows[0] = Some(next);
        }
    }

    fn complete_block(&mut self, window: Window, remaining: usize, transfer_state: u16) {
        self.windows[0] = Some(Window {
            target: Target::Block { remaining: 0 },
            ..window
        });
        if let Some(mapping) = window.logical {
            let control = self.windows[4].expect("control window remains open").base;
            let state = self.word(control + MAP_ENTRIES) & !TRANSFER_STATE | transfer_state;
            let transferred = (mapping.count - remaining) as u16;
            self.write_word(control + MAP_ENTRIES, state);
            self.write_word(control + BLOCK_COUNT, remaining as u16);
            self.write_word(
                control + BLOCK_COUNT + 2,
                mapping.displacement.wrapping_add(transferred),
            );
            self.write_word(control + BLOCK_COUNT + 4, transferred);
        }
        self.pic.request_ir0();
    }

    fn post_block(&mut self, base: usize) {
        self.central_ram[base..base + self.pending].copy_from_slice(&self.fifo[..self.pending]);
        self.invalidate_check_bits(base, self.pending);
        self.posted += self.pending;
        self.pending = 0;
    }
}
