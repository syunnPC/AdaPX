// SPDX-License-Identifier: Apache-2.0

mod boot;
mod firmware;
mod machine;
mod pacing;
mod serial;
#[cfg(test)]
#[path = "../tests/support/mod.rs"]
mod test_support;

use libloading::Library;
use same_file::Handle;
use std::env;
use std::ffi::{c_void, OsStr};
use std::fs::File;
use std::io::{self, Read, Write};
use std::path::{Path, PathBuf};
use std::process::ExitCode;
use std::ptr::NonNull;

const MAX_BYTES: u64 = 8192;
const MAX_IP: u32 = 65536;
const USAGE: &str = "\
Usage: adapx-host [OPTIONS] FILE
Runs FILE as a raw GDP instruction stream unless a mode is selected.
  --machine         Boot the AP firmware with a GDP instruction object
  --serial-boot     Send a GDP program over the USART, then attach stdin/stdout
  --ap-rom          Boot FILE as the 8086 ROM and run its installed GDP object
  --encode-ap-rom OUTPUT        Write an 8086 ROM with a GDP object
  --encode-serial-boot OUTPUT   Write a GDP boot or retry stream for the AP console
  --disassemble     List GDP mnemonics sequentially from a raw instruction stream
  --ip BIT          Starting GDP bit address (64 on the board, otherwise 0)
  --steps COUNT     GDP step or disassembly limit (unlimited with serial I/O, otherwise 1)
  --gdp-mhz MHZ     Limit GDP execution to 4, 5, 7, or 8 MHz (default unlimited),
                    estimating 81 GDP clocks per step
  --storage-arrays N Install 1 to 10 central storage boards of 256 KiB each (default 1)
  --pit-clocks A,B,C  PIT sources in Hz (153600, 1228800, 2457600), or timer0 for B
  --pit-ppi-gates    Drive PIT gate 0 from PC5 and gate 1 from PC6
  --ap-steps COUNT  AP startup instruction limit (scales with boot media)
  --reset-at STEP   Reset the board before this zero-based GDP step
  --reset-kind KIND Choose init-system, cold, panel-reset, ac-power-fail, or dc-power-fail
  --pfin-nmi       Route front-panel PFI to the AP's NMI input
  --serial-in PATH  Read serial bytes from a file or - for stdin
  --serial-out PATH Write serial bytes to a file or - for stdout
  --entry-ad AD     Board instruction AD (default 0x00340021)
  --context-ad AD   Board context AD (default 0x003c0011)
  --library PATH    Path to the Ada GDP shared library
  -h, --help        Show this help
  --                End option parsing";

#[derive(Clone, Copy, PartialEq)]
enum Mode {
    Raw,
    Machine,
    SerialBoot,
    ApRom,
    Disassemble,
    EncodeApRom,
    EncodeSerialBoot,
}

struct Options {
    mode: Mode,
    encode_output: Option<PathBuf>,
    ap_steps: Option<u64>,
    storage: machine::StorageArrays,
    pit_clocks: machine::PitClocks,
    entry_ad: u32,
    context_ad: u32,
    startup_overrides: u32,
    ip: u32,
    steps: u64,
    restart: Option<(u64, machine::ResetKind)>,
    pfin_nmi: bool,
    gdp_rate: Option<pacing::ClockRate>,
    serial_in: Option<PathBuf>,
    serial_out: Option<PathBuf>,
    library: PathBuf,
    file: PathBuf,
}

fn parse_options() -> Result<Option<Options>, String> {
    let mut mode = Mode::Raw;
    let mut encode_output = None;
    let mut ap_steps = None;
    let mut pit_clocks = None;
    let mut pit_ppi_gates = false;
    let mut storage = None;
    let mut entry_ad = None;
    let mut context_ad = None;
    let mut initial_ip: Option<u32> = None;
    let mut steps = None;
    let mut reset_at = None;
    let mut reset_kind = None;
    let mut pfin_nmi = false;
    let mut gdp_rate = None;
    let mut serial_in = None;
    let mut serial_out = None;
    let mut library = Path::new("bridge")
        .join("lib")
        .join(format!("libadapx{}", env::consts::DLL_SUFFIX));
    let mut file = None;
    let mut options_enabled = true;
    let mut arguments = env::args_os().skip(1);
    while let Some(argument) = arguments.next() {
        let flag = argument.to_str().filter(|_| options_enabled);
        match flag {
            Some("-h" | "--help") => return Ok(None),
            Some("--") => options_enabled = false,
            Some(
                flag @ ("--machine"
                | "--ap-rom"
                | "--disassemble"
                | "--serial-boot"
                | "--encode-ap-rom"
                | "--encode-serial-boot"),
            ) => {
                if mode != Mode::Raw {
                    return Err("select one mode".into());
                }
                mode = match flag {
                    "--machine" => Mode::Machine,
                    "--ap-rom" => Mode::ApRom,
                    "--serial-boot" => Mode::SerialBoot,
                    "--encode-ap-rom" => Mode::EncodeApRom,
                    "--encode-serial-boot" => Mode::EncodeSerialBoot,
                    _ => Mode::Disassemble,
                };
                if matches!(mode, Mode::EncodeApRom | Mode::EncodeSerialBoot) {
                    let path = arguments
                        .next()
                        .filter(|value| !value.is_empty())
                        .ok_or_else(|| format!("{flag} requires an output file or -"))?;
                    encode_output = Some(PathBuf::from(path));
                }
            }
            Some("--reset-at") => {
                reset_at = Some(parse_number(arguments.next().as_deref(), "--reset-at")?);
            }
            Some("--reset-kind") => {
                reset_kind = Some(match arguments.next().as_deref().and_then(OsStr::to_str) {
                    Some("init-system") => machine::ResetKind::InitSystem,
                    Some("cold") => machine::ResetKind::Cold,
                    Some("panel-reset") => machine::ResetKind::PanelReset,
                    Some("ac-power-fail") => machine::ResetKind::AcPowerFail,
                    Some("dc-power-fail") => machine::ResetKind::DcPowerFail,
                    _ => {
                        return Err("--reset-kind requires init-system, cold, panel-reset, ac-power-fail, or dc-power-fail".into());
                    }
                });
            }
            Some("--pfin-nmi") => pfin_nmi = true,
            Some("--storage-arrays") => {
                let count = parse_number(arguments.next().as_deref(), "--storage-arrays")?;
                storage = Some(machine::StorageArrays::new(count)?);
            }
            Some("--pit-clocks") => {
                pit_clocks = Some(
                    arguments
                        .next()
                        .as_deref()
                        .and_then(OsStr::to_str)
                        .and_then(|value| value.parse().ok())
                        .ok_or("--pit-clocks requires A,B,C using board jumper frequencies")?,
                );
            }
            Some("--pit-ppi-gates") => pit_ppi_gates = true,
            Some("--ap-steps") => {
                ap_steps = Some(parse_number(arguments.next().as_deref(), "--ap-steps")?)
            }
            Some(flag @ ("--entry-ad" | "--context-ad")) => {
                let raw = arguments
                    .next()
                    .ok_or_else(|| format!("{flag} requires a 32-bit access descriptor"))?;
                let text = raw.to_str().ok_or_else(|| format!("invalid {flag}"))?;
                let value = match text.strip_prefix("0x") {
                    Some(hex) => u32::from_str_radix(hex, 16),
                    None => text.parse(),
                }
                .map_err(|_| format!("invalid {flag}"))?;
                if flag == "--entry-ad" {
                    entry_ad = Some(value);
                } else {
                    context_ad = Some(value);
                }
            }
            Some("--ip") => {
                let ip = parse_number(arguments.next().as_deref(), "--ip")?;
                initial_ip = Some(ip);
                if ip > MAX_IP {
                    return Err(format!("--ip must be between 0 and {MAX_IP}"));
                }
            }
            Some("--steps") => steps = Some(parse_number(arguments.next().as_deref(), "--steps")?),
            Some("--gdp-mhz") => {
                gdp_rate = Some(
                    arguments
                        .next()
                        .and_then(|value| pacing::ClockRate::parse(&value))
                        .ok_or("--gdp-mhz requires 4, 5, 7, or 8")?,
                );
            }
            Some(flag @ ("--serial-in" | "--serial-out")) => {
                let path = arguments
                    .next()
                    .filter(|value| !value.is_empty())
                    .ok_or_else(|| format!("{flag} requires a file or -"))?;
                if flag == "--serial-in" {
                    serial_in = Some(PathBuf::from(path));
                } else {
                    serial_out = Some(PathBuf::from(path));
                }
            }
            Some("--library") => {
                library = arguments
                    .next()
                    .filter(|value| !value.is_empty())
                    .map(PathBuf::from)
                    .ok_or("--library requires a path")?;
            }
            Some(flag) if flag.starts_with('-') && flag != "-" => {
                return Err(format!("unknown option {flag}"));
            }
            _ => {
                if file.replace(PathBuf::from(argument)).is_some() {
                    return Err("expected one input file".into());
                }
            }
        }
    }
    let board = matches!(mode, Mode::Machine | Mode::ApRom | Mode::SerialBoot);
    if pfin_nmi && !board {
        return Err("--pfin-nmi requires a machine mode".into());
    }
    if storage.is_some() && !board && encode_output.is_none() {
        return Err("--storage-arrays requires a machine or image encoding mode".into());
    }
    if !board && (pit_clocks.is_some() || pit_ppi_gates) {
        return Err("PIT jumper options require a machine mode".into());
    }
    if !board && (serial_in.is_some() || serial_out.is_some()) {
        return Err("serial I/O requires a machine mode".into());
    }
    if !board && (entry_ad.is_some() || context_ad.is_some() || ap_steps.is_some()) {
        return Err("descriptor options and --ap-steps require a machine mode".into());
    }
    if (reset_at.is_some() || reset_kind.is_some()) && !board {
        return Err("board reset requires a machine mode".into());
    }
    if reset_kind.is_some() && reset_at.is_none() {
        return Err("--reset-kind requires --reset-at".into());
    }
    if mode == Mode::Disassemble && gdp_rate.is_some() {
        return Err("--gdp-mhz requires GDP execution".into());
    }
    if encode_output.is_some() && (initial_ip.is_some() || steps.is_some() || gdp_rate.is_some()) {
        return Err("boot image encoding does not accept GDP execution options".into());
    }
    if mode == Mode::SerialBoot {
        serial_in.get_or_insert_with(|| PathBuf::from("-"));
        serial_out.get_or_insert_with(|| PathBuf::from("-"));
    }
    let interactive = serial_in.is_some() || serial_out.is_some();
    let steps = steps.unwrap_or(if interactive { u64::MAX } else { 1 });
    if reset_at.is_some_and(|at| at >= steps) {
        return Err("--reset-at must be less than the GDP step limit".into());
    }
    let mut pit_clocks: machine::PitClocks = pit_clocks.unwrap_or_default();
    pit_clocks.ppi_gates = pit_ppi_gates;
    Ok(Some(Options {
        mode,
        encode_output,
        startup_overrides: u32::from(entry_ad.is_some())
            | (u32::from(context_ad.is_some()) << 1)
            | (u32::from(initial_ip.is_some()) << 2),
        context_ad: context_ad.unwrap_or(boot::CONTEXT_AD),
        entry_ad: entry_ad.unwrap_or(boot::PROGRAM_AD),
        ap_steps,
        storage: storage.unwrap_or_default(),
        pit_clocks,
        ip: initial_ip.unwrap_or(if board { 64 } else { 0 }),
        steps,
        restart: reset_at.map(|at| (at, reset_kind.unwrap_or(machine::ResetKind::InitSystem))),
        pfin_nmi,
        gdp_rate,
        serial_in,
        serial_out,
        library,
        file: file.ok_or("missing input file")?,
    }))
}

fn parse_number<T: std::str::FromStr>(value: Option<&OsStr>, flag: &str) -> Result<T, String> {
    value
        .and_then(OsStr::to_str)
        .and_then(|value| value.parse().ok())
        .ok_or_else(|| format!("{flag} requires a nonnegative integer in range"))
}

type Create = unsafe extern "C" fn(u32) -> *mut c_void;
type Destroy = unsafe extern "C" fn(*mut c_void);
type ActiveProgram = unsafe extern "C" fn(*mut c_void) -> u32;
type Step = unsafe extern "C" fn(*mut c_void, *const u8, u32, *mut u32, *mut u32) -> u32;

struct State {
    pointer: NonNull<c_void>,
    destroy: Destroy,
}

impl Drop for State {
    fn drop(&mut self) {
        unsafe { (self.destroy)(self.pointer.as_ptr()) };
    }
}

fn report(redirected: bool, message: std::fmt::Arguments<'_>) {
    if redirected {
        eprintln!("{message}");
    } else {
        println!("{message}");
    }
}

fn locate_program(
    library: &Library,
    ram: &[u8],
    ad: u32,
) -> Result<std::ops::Range<usize>, String> {
    type Locate = unsafe extern "C" fn(*const u8, u32, u32, u32, *mut u32, *mut u32) -> u32;
    let locate = unsafe { library.get::<Locate>(b"adapx_locate_program\0") }
        .map_err(|error| error.to_string())?;
    let (mut base, mut size) = (0, 0);
    let result = unsafe {
        locate(
            ram.as_ptr(),
            ram.len() as u32,
            boot::GDP_ID,
            ad,
            &mut base,
            &mut size,
        )
    };
    if result != 0 {
        return Err(format!(
            "GDP could not qualify processor {} and instruction AD {ad:#010x} (status {result})",
            boot::GDP_ID
        ));
    }
    let end = base
        .checked_add(size)
        .ok_or("invalid instruction object bounds")?;
    let range = base as usize..end as usize;
    ram.get(range.clone())
        .ok_or("instruction object outside RAM")?;
    Ok(range)
}

fn inspect(library: &Library, data: &[u8], ip: u32) -> Result<(u32, String), String> {
    type Inspect = unsafe extern "C" fn(*const u8, u32, u32, *mut u32, *mut u8, u32) -> u32;
    let inspect =
        unsafe { library.get::<Inspect>(b"adapx_inspect\0") }.map_err(|error| error.to_string())?;
    let mut next = ip;
    let mut name = [0; 64];
    let result = unsafe {
        inspect(
            data.as_ptr(),
            data.len() as u32,
            ip,
            &mut next,
            name.as_mut_ptr(),
            name.len() as u32,
        )
    };
    match result {
        0 => {
            let end = name
                .iter()
                .position(|byte| *byte == 0)
                .ok_or("unterminated operator name")?;
            Ok((
                next,
                std::str::from_utf8(&name[..end])
                    .map_err(|error| error.to_string())?
                    .into(),
            ))
        }
        1 => Err(format!("truncated instruction at IP={ip}")),
        2 => Err(format!("reserved instruction encoding at IP={ip}")),
        _ => Err(format!(
            "instruction decode failed at IP={ip} (status {result})"
        )),
    }
}

fn accept_start(
    library: &Library,
    state: &State,
    machine: &mut machine::Machine,
    options: &mut Options,
    redirected: bool,
) -> Result<(), String> {
    let Some(destination) = machine.start_destination() else {
        return Ok(());
    };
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
    let start = unsafe { library.get::<Start>(b"adapx_start_processor\0") }
        .map_err(|error| error.to_string())?;
    let status = machine.with_gdp_ram(|ram| unsafe {
        start(
            state.pointer.as_ptr(),
            ram.as_mut_ptr(),
            ram.len() as u32,
            u32::from(destination),
            &mut options.entry_ad,
            &mut options.context_ad,
            &mut options.ip,
            options.startup_overrides,
        )
    });
    if status != 0 {
        return Err(format!(
            "GDP {destination} rejected START (status {status})"
        ));
    }
    report(
        redirected,
        format_args!("GDP {destination} accepted START, IP={}", options.ip),
    );
    Ok(())
}

fn write_boot_image(path: &Path, program: &File, bytes: &[u8]) -> io::Result<()> {
    if path == Path::new("-") {
        return io::stdout().lock().write_all(bytes);
    }
    let mut output = File::options()
        .write(true)
        .create(true)
        .truncate(false)
        .open(path)?;
    if output.metadata()?.is_file() {
        if Handle::from_file(output.try_clone()?)? == Handle::from_file(program.try_clone()?)? {
            return Err(io::Error::new(
                io::ErrorKind::InvalidInput,
                "boot image output would overwrite the input file",
            ));
        }
        output.set_len(0)?;
    }
    output.write_all(bytes)
}

fn execute(mut options: Options) -> Result<(), String> {
    let limit = match options.mode {
        Mode::ApRom => machine::AP_ROM_SIZE as u64,
        Mode::Machine | Mode::SerialBoot | Mode::EncodeApRom | Mode::EncodeSerialBoot => {
            options.storage.bytes() as u64
        }
        _ => MAX_BYTES,
    };
    let mut data = Vec::new();
    let program = File::open(&options.file)
        .map_err(|error| format!("could not open {}: {error}", options.file.display()))?;
    (&program)
        .take(limit + 1)
        .read_to_end(&mut data)
        .map_err(|error| format!("could not read {}: {error}", options.file.display()))?;
    if data.len() as u64 > limit {
        return Err(format!("input exceeds {limit} bytes"));
    }
    if let Some(output) = options.encode_output.as_deref() {
        let image = boot::encode_program(
            &data,
            options.mode == Mode::EncodeSerialBoot,
            options.storage,
        )?;
        return write_boot_image(output, &program, &image)
            .map_err(|error| format!("could not write {}: {error}", output.display()));
    }
    if options.steps == 0 && matches!(options.mode, Mode::Raw | Mode::Disassemble) {
        return Ok(());
    }

    let library = unsafe { Library::new(&options.library) }
        .map_err(|error| format!("could not load {}: {error}", options.library.display()))?;
    if options.mode == Mode::Disassemble {
        let mut ip = options.ip;
        for _ in 0..options.steps {
            let (next, name) = inspect(&library, &data, ip)?;
            println!("{ip}  {name}");
            ip = next;
        }
        return Ok(());
    }

    // The library supplies these C ABI functions and outlives the state.
    let (create, destroy, step) = unsafe {
        let create = library.get::<Create>(b"adapx_create\0");
        let destroy = library.get::<Destroy>(b"adapx_destroy\0");
        let step = library.get::<Step>(b"adapx_step\0");
        let symbol_error = |error| format!("could not load AdaPX API: {error}");
        (
            *create.map_err(symbol_error)?,
            *destroy.map_err(symbol_error)?,
            *step.map_err(symbol_error)?,
        )
    };
    let startup = (options.entry_ad, options.context_ad, options.ip);
    let mut state = State {
        pointer: NonNull::new(unsafe { create(options.ip) })
            .ok_or("could not create AdaPX state")?,
        destroy,
    };

    type BoardStep =
        unsafe extern "C" fn(*mut c_void, *mut u8, u32, u32, u32, u32, *mut u32, *mut u32) -> u32;
    let redirected = options.serial_out.is_some() || options.serial_in.is_some();
    let output = options
        .serial_out
        .as_deref()
        .or_else(|| redirected.then_some(Path::new("-")));
    let mut serial = serial::Serial::open(options.serial_in.as_deref(), output, &program)
        .map_err(|error| format!("opening serial connection: {error}"))?;
    type SetExternalRmw = unsafe extern "C" fn(*mut c_void, u32);
    let set_external_rmw =
        unsafe { library.get::<SetExternalRmw>(b"adapx_set_external_rmw\0") }.ok();
    type PortClock = unsafe extern "C" fn(*mut c_void) -> u32;
    let port_clock = unsafe { library.get::<PortClock>(b"adapx_port_clock\0") }.ok();
    type ExchangeIpc = unsafe extern "C" fn(*mut c_void, u32, u32, *mut u32) -> u32;
    let exchange_ipc = unsafe { library.get::<ExchangeIpc>(b"adapx_exchange_ipc\0") }.ok();
    let mut board = if matches!(options.mode, Mode::Machine | Mode::ApRom | Mode::SerialBoot) {
        let ip_port = unsafe { library.get::<machine::IpPort>(b"adapx_ip_port\0") }
            .ok()
            .map(|handler| *handler);
        let mut machine = boot::boot(
            &data,
            options.mode,
            options.ap_steps,
            &mut serial,
            redirected,
            ip_port,
            (options.storage, options.pit_clocks),
        )?;
        accept_start(&library, &state, &mut machine, &mut options, redirected)?;
        let range = locate_program(&library, machine.central_ram(), options.entry_ad)?;
        report(
            redirected,
            format_args!(
                "GDP instruction object at {:#08x}, {} bytes",
                range.start,
                range.len()
            ),
        );
        let board_step = unsafe { library.get::<BoardStep>(b"adapx_machine_step\0") }
            .map_err(|error| error.to_string())?;
        Some((machine, range, board_step))
    } else {
        None
    };
    let mut limiter = options.gdp_rate.map(pacing::RateLimiter::new);
    let mut index = 0;
    while index < options.steps {
        let mut ip = 0;
        let mut detail = 0;
        let status = if let Some((machine, initial, board_step)) = &mut board {
            let scheduled = options.restart.filter(|(at, _)| *at == index);
            let due = if machine.pfin_init_due() {
                Some((index, machine::ResetKind::AcPowerFail))
            } else if scheduled.is_some_and(|(_, kind)| kind == machine::ResetKind::AcPowerFail) {
                if !machine.pfin_asserted() {
                    machine.assert_pfin(options.pfin_nmi);
                    report(
                        redirected,
                        format_args!("PFIN asserted for 5 ms at GDP step {index}"),
                    );
                }
                None
            } else {
                scheduled
            };
            if let Some((at, kind)) = due {
                report(
                    redirected,
                    format_args!("{} before GDP step {at}", kind.name()),
                );
                boot::restart(
                    machine,
                    kind,
                    options.mode,
                    options.ap_steps,
                    &mut serial,
                    redirected,
                )?;
                (options.entry_ad, options.context_ad, options.ip) = startup;
                state = State {
                    pointer: NonNull::new(unsafe { create(options.ip) })
                        .ok_or("could not reset AdaPX state")?,
                    destroy,
                };
                accept_start(&library, &state, machine, &mut options, redirected)?;
                *initial = locate_program(&library, machine.central_ram(), options.entry_ad)?;
            }
            serial.exchange(machine)?;
            if let Some(clock) = &port_clock {
                machine.set_port_clock(unsafe { clock(state.pointer.as_ptr()) });
            }
            machine.advance_ap(16)?;
            if machine.pfin_init_due() {
                continue;
            }
            if let Some(exchange) = &exchange_ipc {
                let incoming = machine.pending_gdp_signal().map_or(65_536, u32::from);
                let mut outgoing = 65_536;
                let accepted = unsafe {
                    exchange(
                        state.pointer.as_ptr(),
                        u32::from(machine::IP_ID),
                        incoming,
                        &mut outgoing,
                    )
                };
                if accepted != 0 {
                    machine.acknowledge_gdp_signal();
                }
                machine.receive_ipc(outgoing);
            }
            serial.exchange(machine)?;
            serial.flush_running(machine)?;
            if let Some(set_busy) = &set_external_rmw {
                unsafe { set_busy(state.pointer.as_ptr(), u32::from(machine.memory_rmw_busy())) };
            }
            machine.with_gdp_ram(|ram| unsafe {
                board_step(
                    state.pointer.as_ptr(),
                    ram.as_mut_ptr(),
                    ram.len() as u32,
                    boot::GDP_ID,
                    options.entry_ad,
                    options.context_ad,
                    &mut ip,
                    &mut detail,
                )
            })
        } else {
            unsafe {
                step(
                    state.pointer.as_ptr(),
                    data.as_ptr(),
                    data.len() as u32,
                    &mut ip,
                    &mut detail,
                )
            }
        };
        if let Some(limiter) = &mut limiter {
            limiter.complete_step(index + 1 == options.steps || !matches!(status, 0 | 7));
        }
        let message = match status {
            0 => {
                if !redirected {
                    println!("Executed, IP={ip}");
                }
                index += 1;
                continue;
            }
            1 => "truncated instruction",
            2 => {
                let code = match &board {
                    Some((machine, initial, _)) => {
                        let ram = machine.central_ram();
                        let active =
                            unsafe { library.get::<ActiveProgram>(b"adapx_active_program\0") }
                                .map_err(|error| error.to_string())?;
                        let ad = unsafe { active(state.pointer.as_ptr()) };
                        let range = if ad == 0 || ad == options.entry_ad {
                            initial.clone()
                        } else {
                            locate_program(&library, ram, ad)?
                        };
                        &ram[range]
                    }
                    None => &data,
                };
                if let Ok((_, name)) = inspect(&library, code, ip) {
                    return Err(format!(
                        "unsupported instruction {name} or operand format at IP={ip}"
                    ));
                }
                "unsupported instruction"
            }
            3 => "invalid core arguments",
            4 => match detail {
                1 => "fault: branch out of range",
                2 => "fault: stack underflow",
                3 => "fault: stack overflow",
                4 => "fault: ordinal overflow",
                5 => "fault: IP overflow",
                6 => "fault: integer overflow",
                7 => "fault: division by zero",
                8 => "fault: character overflow",
                9 => "fault: floating-point domain error",
                10 => "fault: object reference",
                11 => "fault: integer underflow",
                12 => "fault: floating-point overflow",
                13 => "fault: floating-point underflow",
                14 => "fault: inexact floating-point result",
                _ => return Err(format!("fault at IP={ip}, detail={detail}")),
            },
            5 => {
                if let Some((machine, _, _)) = &mut board {
                    if machine.pfin_asserted() {
                        // A debugger breakpoint stops the GDP. The front
                        // panel and attached processor still run to INIT.
                        while machine.pfin_asserted() {
                            serial.exchange(machine)?;
                            machine.advance_ap(16)?;
                        }
                        continue;
                    }
                    machine.drain_console()?;
                    serial.flush_running(machine)?;
                }
                if options.restart.is_some_and(|(at, _)| at > index) {
                    return Err(format!(
                        "GDP reached breakpoint at IP={ip} before the scheduled reset"
                    ));
                }
                report(redirected, format_args!("Breakpoint at IP={ip}"));
                return Ok(());
            }
            6 => "internal core error",
            7 => {
                if !redirected {
                    println!("Processor idle, IP={ip}");
                }
                index += 1;
                continue;
            }
            _ => {
                return Err(format!(
                    "unknown AdaPX status {status} at IP={ip}, detail={detail}"
                ))
            }
        };
        return Err(format!("{message} at IP={ip}"));
    }
    if board
        .as_ref()
        .is_some_and(|(machine, _, _)| machine.pfin_asserted())
    {
        return Err("GDP step limit reached before AC power-fail INIT".into());
    }
    Ok(())
}

fn main() -> ExitCode {
    let result = match parse_options() {
        Ok(Some(options)) => execute(options),
        Ok(None) => {
            println!("{USAGE}");
            return ExitCode::SUCCESS;
        }
        Err(error) => Err(format!("{error}\n{USAGE}")),
    };
    match result {
        Ok(()) => ExitCode::SUCCESS,
        Err(error) => {
            eprintln!("{error}");
            ExitCode::FAILURE
        }
    }
}
