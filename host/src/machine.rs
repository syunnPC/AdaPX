// SPDX-License-Identifier: Apache-2.0

#[cfg(test)]
#[path = "machine/tests.rs"]
mod tests;

#[path = "machine/console.rs"]
mod console;
#[path = "machine/cpu.rs"]
mod cpu;
#[path = "machine/diagnostics.rs"]
mod diagnostics;
#[path = "machine/interface.rs"]
mod interface;
#[path = "machine/pic.rs"]
mod pic;
#[path = "machine/ppi.rs"]
mod ppi;
#[path = "machine/timer.rs"]
mod timer;
use console::{Console, USART_CONTROL, USART_DATA};
use cpu::AttachedProcessor;
#[cfg(test)]
use cpu::{AX, CS};
use interface::InterfaceProcessor;
pub(crate) use timer::PitClocks;

const AP_ADDRESS_SPACE: usize = 1 << 20;
const AP_RAM_SIZE: usize = 32 * 1024;
pub(crate) const AP_ROM_SIZE: usize = 16 * 1024;
pub(crate) const STORAGE_ARRAY_BYTES: usize = 256 * 1024;
pub(crate) const MAX_STORAGE_ARRAYS: u8 = 10;

#[derive(Clone, Copy)]
pub(crate) struct StorageArrays(u8);

impl Default for StorageArrays {
    fn default() -> Self {
        Self(1)
    }
}

impl StorageArrays {
    pub(crate) fn new(count: u8) -> Result<Self, String> {
        if (1..=MAX_STORAGE_ARRAYS).contains(&count) {
            Ok(Self(count))
        } else {
            Err("--storage-arrays requires 1 to 10 boards".into())
        }
    }

    pub(crate) fn bytes(self) -> usize {
        usize::from(self.0) * STORAGE_ARRAY_BYTES
    }
    pub(crate) fn mailbox(self) -> usize {
        self.bytes() - 512
    }
}

pub(crate) const IP_ID: u16 = 2;

#[cfg(test)]
pub(crate) const SERIAL_MAILBOX: usize = STORAGE_ARRAY_BYTES - 512;

pub(crate) const WINDOW0_LIMIT: usize = 1 << 16;

// Board jumpers select the IP I/O base.
const IP_IO_BASE: u16 = 0xf0;
const IP_LINK_HIGH: u16 = IP_IO_BASE + 1;
const IP_LINK_STATUS: u16 = IP_IO_BASE + 3;
const IP_DIAGNOSTIC_CONTROL: u16 = IP_IO_BASE + 4;
const IP_CONTROL_PORT: u16 = IP_IO_BASE + 5;
const IP_LOWER_PPI_PORT: u16 = IP_IO_BASE + 6;
const IP_UPPER_PPI_PORT: u16 = IP_IO_BASE + 7;
const PIC_COMMAND: u16 = IP_IO_BASE + 8;
const PIC_DATA: u16 = IP_IO_BASE + 10;
const IP_ENABLE: u8 = 1 << 2;
const IP_LOOPBACK: u8 = 1 << 1;
const IP_INITIALIZE: u8 = 1;

pub(crate) type IpPort = unsafe extern "C" fn(
    *mut u8,
    u32,
    u32,
    u32,
    u32,
    u32,
    u32,
    u32,
    u32,
    *mut u32,
    *mut u32,
) -> u32;

pub(crate) fn boot_ip_mailbox(image: &[u8]) -> Option<u32> {
    interface::boot_mailbox(image)
}

#[derive(Clone, Copy, PartialEq, Eq)]
pub(crate) enum ResetKind {
    InitSystem,
    Cold,
    PanelReset,
    AcPowerFail,
    DcPowerFail,
}

impl ResetKind {
    pub(crate) fn name(self) -> &'static str {
        match self {
            Self::InitSystem => "INIT SYSTEM",
            Self::Cold => "cold reset",
            Self::PanelReset => "front-panel AP reset",
            Self::AcPowerFail => "AC power-fail AP reset",
            Self::DcPowerFail => "DC power-fail reset",
        }
    }

    pub(crate) fn clears_memory(self) -> bool {
        matches!(self, Self::Cold | Self::DcPowerFail)
    }
}

const RESTART_VALID: usize = 0x00e0;
const RESTART_REQUEST: usize = 0x00f0;
const RESTART_MAGIC: [u8; 2] = 0x4326u16.to_le_bytes();
const PFIN_TICKS: u32 = timer::TICKS_PER_SECOND / 200;

pub struct Machine {
    ap: AttachedProcessor,
    bus: Multibus,
    scheduler_ticks: u64,
    serial_media: Vec<u8>,
}

impl Machine {
    pub fn new(rom: &[u8]) -> Result<Self, String> {
        if !(16..=AP_ROM_SIZE).contains(&rom.len()) {
            return Err(format!("AP ROM must contain 16 to {AP_ROM_SIZE} bytes"));
        }
        Ok(Self {
            ap: AttachedProcessor::default(),
            scheduler_ticks: 0,
            serial_media: Vec::new(),
            bus: Multibus {
                ram: vec![0; AP_RAM_SIZE],
                rom: rom.to_vec(),
                console: Console::default(),
                timer: timer::Timer::default(),
                parallel: ppi::ParallelInterface::default(),
                serial_pic: pic::InterruptController::default(),
                pfin_ticks: None,
                pfin_nmi_pending: false,
                ip: InterfaceProcessor::default(),
            },
        })
    }

    pub(crate) fn install_storage(&mut self, boards: StorageArrays) {
        let bytes = boards.bytes();
        self.bus.ip.central_ram.resize(bytes, 0);
        self.bus.ip.invalidate_check_bits(bytes, usize::MAX);
    }

    pub(crate) fn reset_board(&mut self, kind: ResetKind) -> Result<(), String> {
        let resident = self.bus.ram[RESTART_VALID..RESTART_VALID + 2] == RESTART_MAGIC;
        if kind == ResetKind::InitSystem && !resident {
            return Err("this AP ROM has no resident-image restart information".into());
        }

        self.ap = AttachedProcessor::default();
        self.scheduler_ticks = 0;
        self.bus.ip.port_clock = 0;
        self.bus.reset_peripherals();
        if !matches!(kind, ResetKind::PanelReset | ResetKind::AcPowerFail) {
            self.bus.ip.initialize_system();
        }
        if kind.clears_memory() {
            self.bus.timer.reset();
            self.bus.ram.fill(0);
            self.bus.ip.central_ram.fill(0);
            self.bus.ip.clear_ecc();
        } else if resident {
            self.bus.ram[RESTART_REQUEST..RESTART_REQUEST + 2].copy_from_slice(&RESTART_MAGIC);
        }
        Ok(())
    }

    pub(crate) fn attach_serial_media(&mut self, frame: Vec<u8>) {
        self.serial_media = frame;
    }

    pub(crate) fn rewind_serial_media(&mut self) -> usize {
        for &byte in self.serial_media.iter().rev() {
            self.bus.console.incoming.push_front(byte);
        }
        self.bus.update_serial_interrupt();
        self.serial_media.len()
    }

    pub(crate) fn set_ip_port(&mut self, handler: Option<IpPort>) {
        self.bus.ip.port_handler = handler;
    }

    #[cfg(test)]
    pub fn run_ap(&mut self, max_steps: u64) -> Result<u64, String> {
        self.start_ap(max_steps, |_| Ok(()))
    }

    pub fn start_ap(
        &mut self,
        max_steps: u64,
        mut exchange: impl FnMut(&mut Self) -> Result<(), String>,
    ) -> Result<u64, String> {
        for steps in 0..max_steps {
            if steps % 64 == 0 || self.waiting_for_serial() {
                exchange(self)?;
            }
            if self.finished_ap() || self.start_destination().is_some() {
                return Ok(steps);
            }
            self.ap.step(&mut self.bus)?;
        }
        if self.finished_ap() || self.start_destination().is_some() {
            Ok(max_steps)
        } else {
            Err(format!(
                "AP did not halt or issue START within {max_steps} steps"
            ))
        }
    }

    fn finished_ap(&self) -> bool {
        self.ap.is_idle(&self.bus)
            && !self.ap.waiting_for_timer(&self.bus)
            && !(self.bus.console.transmitting() && self.bus.timer.periodic_serial_clock())
    }

    pub fn advance_ap(&mut self, count: usize) -> Result<(), String> {
        self.bus.ip.complete_port();
        for _ in 0..count {
            if self.pfin_init_due()
                || (self.bus.pfin_ticks.is_none() && self.finished_ap() && !self.bus.ip.rmw_busy())
            {
                break;
            }
            self.ap.step(&mut self.bus)?;
        }
        Ok(())
    }

    pub(crate) fn drain_console(&mut self) -> Result<(), String> {
        if !self.bus.timer.periodic_serial_clock() {
            return Ok(());
        }
        let mailbox = self
            .bus
            .ip
            .console_mailbox()
            .filter(|_| crate::firmware::has_console_service(&self.bus.rom));
        // Finish the shift register, holding register, and mailbox.
        let ticks = self
            .bus
            .timer
            .serial_ticks(3 * self.bus.console.frame_clocks())
            + 64;
        for _ in 0..ticks {
            if mailbox.is_some_and(|base| self.bus.ip.central_ram[base] == 1) {
                self.ap.step(&mut self.bus)?;
            } else if self.bus.console.transmitting() {
                self.bus.tick();
            } else {
                break;
            }
        }
        Ok(())
    }

    pub(crate) fn assert_pfin(&mut self, nmi_jumper: bool) {
        self.bus.pfin_ticks = Some(PFIN_TICKS);
        self.bus.pfin_nmi_pending = nmi_jumper;
    }

    pub(crate) fn pfin_init_due(&self) -> bool {
        self.bus.pfin_ticks == Some(0)
    }

    pub(crate) fn pfin_asserted(&self) -> bool {
        self.bus.pfin_ticks.is_some_and(|remaining| remaining != 0)
    }

    pub(crate) fn configure_pit(&mut self, clocks: PitClocks) {
        self.bus.timer.set_clocks(clocks);
        self.bus.timer.set_port_c(self.bus.parallel.port_c_pins());
    }

    pub(crate) fn memory_rmw_busy(&self) -> bool {
        self.bus.ip.rmw_busy()
    }

    pub(crate) fn set_port_clock(&mut self, clock: u32) {
        let delta = (clock as u16).wrapping_sub(self.bus.ip.port_clock as u16);
        self.bus.ip.port_clock = clock;
        self.scheduler_ticks = self.scheduler_ticks.wrapping_add(u64::from(delta));
        if let Some(base) = self.bus.ip.console_mailbox() {
            self.bus.ip.central_ram[base + 8..base + 16]
                .copy_from_slice(&self.scheduler_ticks.to_le_bytes());
            self.bus.ip.invalidate_check_bits(base + 8, 8);
        }
    }

    pub(crate) fn pending_gdp_signal(&self) -> Option<u16> {
        self.bus.ip.gdp_signals.front().copied()
    }

    pub(crate) fn acknowledge_gdp_signal(&mut self) {
        self.bus.ip.gdp_signals.pop_front();
    }

    pub(crate) fn receive_ipc(&mut self, destination: u32) {
        if destination == u32::from(IP_ID) {
            self.bus.ip.receive_ipc(None);
        } else if destination == 0 {
            self.bus.ip.receive_broadcast();
        }
    }

    pub fn queue_input(&mut self, bytes: &[u8]) {
        self.bus.console.incoming.extend(bytes);
        self.bus.update_serial_interrupt();
    }

    pub fn input_pending(&self) -> bool {
        !self.bus.console.incoming.is_empty()
    }

    pub(crate) fn waiting_for_serial(&self) -> bool {
        self.finished_ap() && self.ap.accepts_serial_interrupt(&self.bus)
    }

    pub fn clear_output(&mut self) {
        self.bus.console.transmitted.clear();
    }

    pub fn central_ram(&self) -> &[u8] {
        &self.bus.ip.central_ram
    }

    pub(crate) fn with_gdp_ram<R>(&mut self, execute: impl FnOnce(&mut [u8]) -> R) -> R {
        let result = execute(&mut self.bus.ip.central_ram);
        self.bus.ip.reconcile_ecc();
        result
    }

    #[cfg(test)]
    pub fn central_ram_mut(&mut self) -> &mut [u8] {
        &mut self.bus.ip.central_ram
    }

    pub fn window0_bytes_written(&self) -> usize {
        self.bus.ip.posted
    }

    pub fn start_destination(&self) -> Option<u16> {
        self.bus.ip.start_destination
    }

    pub fn control_window_used(&self) -> bool {
        self.bus.ip.function_requested
    }

    pub fn console_output(&self) -> &[u8] {
        &self.bus.console.transmitted
    }
}

struct Multibus {
    ram: Vec<u8>,
    rom: Vec<u8>,
    console: Console,
    timer: timer::Timer,
    parallel: ppi::ParallelInterface,
    serial_pic: pic::InterruptController,
    pfin_ticks: Option<u32>,
    pfin_nmi_pending: bool,
    ip: InterfaceProcessor,
}

impl Multibus {
    const AP_PIC_COMMAND: u16 = 0xc0;
    const AP_PIC_DATA: u16 = 0xc2;

    fn update_serial_interrupt(&mut self) {
        self.console.set_clock(self.timer.clock_running());
        self.serial_pic.set_line(0, self.console.receive_ready());
    }

    fn update_timer_interrupts(&mut self) {
        // Board jumper assumption: USART RX uses IR0, PIT OUT0/OUT1 IR1/IR2.
        self.serial_pic.set_line(1, self.timer.output(0));
        self.serial_pic.set_line(2, self.timer.output(1));
    }

    fn tick(&mut self) {
        if let Some(remaining) = &mut self.pfin_ticks {
            *remaining = remaining.saturating_sub(1);
        }
        self.ip.tick();
        let rising = self.timer.tick();
        for (edge, pulses) in rising[..2].iter().enumerate() {
            if *pulses != 0 {
                self.serial_pic.set_line(1 + edge as u8, false);
                self.serial_pic.set_line(1 + edge as u8, true);
            }
        }
        for _ in 0..rising[2] {
            self.console.clock_edge();
        }
        self.update_timer_interrupts();
        self.update_serial_interrupt();
    }

    fn reset_peripherals(&mut self) {
        let incoming = std::mem::take(&mut self.console.incoming);
        let transmitted = std::mem::take(&mut self.console.transmitted);
        self.console = Console::default();
        self.console.incoming = incoming;
        self.console.transmitted = transmitted;
        self.parallel = ppi::ParallelInterface::default();
        self.timer.set_port_c(self.parallel.port_c_pins());
        self.serial_pic = pic::InterruptController::default();
        self.pfin_ticks = None;
        self.pfin_nmi_pending = false;
        self.ip.control = 0;
        self.ip.upper_ppi_control_output = false;
        self.ip.pic = pic::InterruptController::default();
        self.ip.diagnostics = diagnostics::LinkDiagnostics::default();
        self.ip.ap_reset_requested = false;
        self.ip.posted = 0;
        self.ip.function_requested = false;
        self.ip.start_destination = None;
    }

    const USART_CONTROL_ALIAS: u16 = USART_CONTROL + 4;
    const USART_DATA_ALIAS: u16 = USART_DATA + 4;

    const PIC_COMMAND_ALIAS: u16 = PIC_COMMAND + 4;
    const PIC_DATA_ALIAS: u16 = PIC_DATA + 4;

    fn read_io(&mut self, port: u16) -> Result<u8, String> {
        match port {
            USART_CONTROL | Self::USART_CONTROL_ALIAS => Ok(self.console.read_status()),
            USART_DATA | Self::USART_DATA_ALIAS => {
                let byte = self.console.receive();
                self.update_serial_interrupt();
                Ok(byte)
            }
            IP_IO_BASE | IP_LINK_HIGH => self.ip.read_link_port(usize::from(port - IP_IO_BASE)),
            IP_LINK_STATUS => Ok(self.ip.link_status()),
            IP_DIAGNOSTIC_CONTROL => Ok(self.ip.diagnostics.control()),
            IP_CONTROL_PORT => Ok(self.ip.control),
            PIC_COMMAND | Self::PIC_COMMAND_ALIAS => Ok(self.ip.pic.read_command()),
            PIC_DATA | Self::PIC_DATA_ALIAS => Ok(self.ip.pic.mask()),
            Self::AP_PIC_COMMAND => Ok(self.serial_pic.read_command()),
            Self::AP_PIC_DATA => Ok(self.serial_pic.mask()),
            _ if ppi::PORTS.contains(&port) => {
                Ok(self.parallel.read(usize::from((port - ppi::PORTS[0]) / 2)))
            }
            _ => timer::PORTS
                .iter()
                .position(|&counter| counter == port)
                .map(|channel| self.timer.read(channel))
                .ok_or_else(|| format!("unmapped AP I/O read at {port:04X}h")),
        }
    }

    fn write_io(&mut self, port: u16, value: u8) -> Result<(), String> {
        match port {
            USART_CONTROL | Self::USART_CONTROL_ALIAS => {
                self.console.write_mode_or_command(value);
                self.update_serial_interrupt();
                Ok(())
            }
            USART_DATA | Self::USART_DATA_ALIAS => self.console.transmit(value),
            timer::CONTROL => {
                self.timer.control(value);
                self.update_timer_interrupts();
                self.update_serial_interrupt();
                Ok(())
            }
            _ if ppi::PORTS.contains(&port) => {
                self.parallel
                    .write(usize::from((port - ppi::PORTS[0]) / 2), value);
                // Gate 0: PC5 via E19. Gate 1: PC6 via E17.
                self.timer.set_port_c(self.parallel.port_c_pins());
                self.update_timer_interrupts();
                Ok(())
            }
            _ if timer::PORTS.contains(&port) => {
                self.timer
                    .write(usize::from((port - timer::PORTS[0]) / 2), value);
                self.update_timer_interrupts();
                self.update_serial_interrupt();
                Ok(())
            }
            IP_IO_BASE | IP_LINK_HIGH => self
                .ip
                .write_link_port(usize::from(port - IP_IO_BASE), value),
            IP_DIAGNOSTIC_CONTROL => {
                self.ip.diagnostics.select(value);
                Ok(())
            }
            IP_CONTROL_PORT => self.ip.write_control(value),
            PIC_COMMAND | Self::PIC_COMMAND_ALIAS => self.ip.pic.command(value),
            PIC_DATA | Self::PIC_DATA_ALIAS => self.ip.pic.data(value),
            Self::AP_PIC_COMMAND => self.serial_pic.command(value),
            Self::AP_PIC_DATA => self.serial_pic.data(value),
            IP_LOWER_PPI_PORT | IP_UPPER_PPI_PORT => {
                if value & 0x80 == 0 {
                    let bit = (value >> 1) & 7;
                    if port == IP_UPPER_PPI_PORT && bit <= 2 && self.ip.upper_ppi_control_output {
                        let mask = 1 << bit;
                        let levels = (self.ip.control & !mask) | ((value & 1) << bit);
                        self.ip.write_control(levels)?;
                    }
                    return Ok(());
                }
                if port == IP_UPPER_PPI_PORT {
                    // Group B mode 0 with PC0–2 assigned as outputs.
                    self.ip.upper_ppi_control_output = value & 0x05 == 0;
                    self.ip.control = 0;
                }
                Ok(())
            }
            _ => Err(format!("unmapped AP I/O write at {port:04X}h")),
        }
    }

    fn read(&mut self, address: usize) -> Result<u8, String> {
        if let Some((window, offset)) = self.ip.address(address) {
            return self.ip.read(window, offset);
        }
        match address {
            address if address < self.ram.len() => Ok(self.ram[address]),
            address if address >= AP_ADDRESS_SPACE - self.rom.len() => {
                Ok(self.rom[address - (AP_ADDRESS_SPACE - self.rom.len())])
            }
            _ => Err(format!("unmapped AP memory read at {address:05X}h")),
        }
    }

    fn write(&mut self, address: usize, value: u8) -> Result<(), String> {
        if let Some((window, offset)) = self.ip.address(address) {
            return self.ip.write(window, offset, value);
        }
        match address {
            address if address < self.ram.len() => {
                self.ram[address] = value;
                Ok(())
            }
            address if address >= AP_ADDRESS_SPACE - self.rom.len() => {
                Err(format!("AP ROM write at {address:05X}h"))
            }
            _ => Err(format!("unmapped AP memory write at {address:05X}h")),
        }
    }
}
