// SPDX-License-Identifier: Apache-2.0

use super::*;

#[test]
fn firmware_moves_binary_data_between_the_usart_and_the_gdp() {
    let mut image = [0; 64];
    image[38] = 1;
    image[40] = 1;
    let rom = crate::firmware::rom(&image, 32).unwrap();
    let mut machine = Machine::new(&rom).unwrap();
    machine.configure_pit("1228800,153600,153600".parse().unwrap());
    machine.run_ap(50_000).unwrap();
    machine.queue_input(&[0xff, 0x00]);
    for incoming in [0xff, 0x00] {
        let mailbox = &mut machine.central_ram_mut()[SERIAL_MAILBOX..][..4];
        mailbox[0] = 1;
        mailbox[1] = !incoming;
        mailbox[2] = 0;
        machine.drain_console().unwrap();
        machine.advance_ap(32).unwrap();
        assert_eq!(
            &machine.central_ram()[SERIAL_MAILBOX..][..4],
            &[0, !incoming, 1, incoming]
        );
    }
    assert_eq!(machine.console_output(), b">\x00\xff");
}

#[test]
fn reset_vector_runs_rom_and_uploads_through_window_zero() {
    let mut payload: Vec<_> = (0..=255).cycle().take(761).collect();
    let pco = 512;
    payload[pco..pco + 10].copy_from_slice(&[0, 0, 0, 0, 0, 0, 1, 0, 1, 0]);
    let rom = crate::firmware::rom(&payload, pco as u32).unwrap();
    let mut machine = Machine::new(&rom).unwrap();

    assert_eq!(machine.ap.segments[CS], 0xffff);
    assert_eq!(machine.ap.ip, 0);
    let mut echoed = false;
    let mut looped = false;
    for _ in 0..2_000 {
        machine.advance_ap(1).unwrap();
        if machine.bus.ip.link_status() & 0x80 == 0 {
            echoed |= machine.bus.ip.diagnostics.control() == 7;
            looped |= machine.bus.ip.diagnostics.control() == 3
                && machine.bus.ip.control & IP_LOOPBACK != 0;
        }
        if echoed && looped {
            break;
        }
    }
    assert!(
        echoed && looped,
        "the reset ROM must check both ProcLink turnarounds"
    );
    machine.run_ap(crate::boot::AP_BOOT_BUDGET).unwrap();

    assert_eq!(machine.bus.ip.diagnostics.control(), 0);
    assert_eq!(machine.console_output(), b">");
    assert_eq!(machine.start_destination(), Some(1));
    payload[pco + 2] = 1;
    payload[pco + 4] = 1;
    assert_eq!(&machine.central_ram()[..payload.len()], payload);
    assert_eq!(machine.window0_bytes_written(), 768);
    assert!(machine.central_ram()[payload.len()..768]
        .iter()
        .all(|&byte| byte == 0));
}

#[test]
fn offset_in_window_does_not_set_central_address() {
    // The first word goes to the end of the aperture, then four to its start.
    let rom = [
        0xb8, 0xc2, 0xc2, 0xe7, 0xf6, // Initialize the two 8255A chips.
        0xb8, 0x04, 0x00, 0xe6, 0xf5, // Enable normal IP operation.
        0xb8, 0x00, 0x80, // MOV AX,8000h
        0x8e, 0xd8, // MOV DS,AX
        0xb8, 0x34, 0x12, // MOV AX,1234h
        0xa3, 0xfe, 0x7e, // MOV [7EFEh],AX
        0xa3, 0x00, 0x7e, // MOV [7E00h],AX
        0xa3, 0x00, 0x7e, 0xa3, 0x00, 0x7e, 0xa3, 0x00, 0x7e, 0xf4,
    ];
    // Far jump from the reset vector to the test code.
    let mut image = vec![0; 64];
    image[..rom.len()].copy_from_slice(&rom);
    image[48..53].copy_from_slice(&[0xea, 0xc0, 0xff, 0x00, 0xf0]);
    let mut machine = Machine::new(&image).unwrap();

    machine.run_ap(14).unwrap();

    assert_eq!(machine.window0_bytes_written(), 8);
    assert_eq!(
        &machine.central_ram()[..10],
        &[0x34, 0x12, 0x34, 0x12, 0x34, 0x12, 0x34, 0x12, 0, 0]
    );
}

#[test]
fn reset_window_zero_is_disabled_until_the_ap_enables_the_board() {
    let mut image = [0; 16];
    image[..9].copy_from_slice(&[
        0xb8, 0x00, 0x80, // MOV AX,8000h
        0x8e, 0xd8, // MOV DS,AX
        0xa3, 0x00, 0x7e, // MOV [7E00h],AX
        0xf4,
    ]);
    let mut machine = Machine::new(&image).unwrap();
    assert!(machine.run_ap(5).unwrap_err().contains("disabled"));
    assert_eq!(machine.window0_bytes_written(), 0);
}

#[test]
fn enabled_window_zero_rejects_reads() {
    let mut machine = Machine::new(&[0; 16]).unwrap();
    machine.bus.write_io(0xf7, 0xc2).unwrap();
    machine.bus.write_io(0xf5, 0x04).unwrap();
    assert!(machine
        .bus
        .read(0x87e00)
        .unwrap_err()
        .contains("write-only"));
}

#[test]
fn initialization_restarts_the_transfer_without_clearing_central_ram() {
    let mut machine = Machine::new(&[0; 16]).unwrap();
    assert!(machine.bus.write_io(0xf5, 0x05).is_err());
    machine.bus.write_io(0xf7, 0xc2).unwrap();
    machine.bus.write_io(0xf5, 0x04).unwrap();
    for _ in 0..9 {
        machine.bus.write(0x87e00, 0xa5).unwrap();
    }
    assert_eq!(machine.window0_bytes_written(), 8);
    machine.bus.write_io(0xf5, 0x05).unwrap();
    assert!(machine.bus.write(0x87e00, 0x00).is_err());
    assert_eq!(machine.bus.read_io(IP_LINK_STATUS).unwrap() & 0x20, 0);
    assert_eq!(machine.window0_bytes_written(), 0);
    assert_eq!(&machine.central_ram()[..8], &[0xa5; 8]);
    machine.bus.write_io(0xf5, 0x04).unwrap();
    assert_ne!(machine.bus.read_io(IP_LINK_STATUS).unwrap() & 0x20, 0);
    for _ in 0..9 {
        machine.bus.write(0x87e00, 0x5a).unwrap();
    }
    assert_eq!(&machine.central_ram()[..8], &[0x5a; 8]);
    machine.bus.write_io(0xf5, 0).unwrap();
    assert!(machine.bus.write(0x87e00, 0x00).is_err());
}

#[test]
fn init_release_latches_ir0_until_the_pic_acknowledges_it() {
    let mut machine = Machine::new(&[0; 16]).unwrap();
    let bus = &mut machine.bus;
    bus.write_io(PIC_COMMAND, 0x13).unwrap();
    bus.write_io(PIC_DATA, 0x20).unwrap();
    bus.write_io(PIC_DATA, 1).unwrap();
    bus.write_io(PIC_DATA, 0xff).unwrap();
    bus.write_io(IP_UPPER_PPI_PORT, 0xc2).unwrap();
    bus.write_io(IP_CONTROL_PORT, IP_ENABLE | IP_INITIALIZE)
        .unwrap();
    assert_eq!(bus.read_io(PIC_COMMAND).unwrap(), 0);
    bus.write_io(IP_CONTROL_PORT, IP_ENABLE).unwrap();
    assert_eq!(bus.read_io(PIC_COMMAND).unwrap(), 1);
    bus.write_io(PIC_COMMAND, 0x0c).unwrap();
    assert_eq!(bus.read_io(PIC_COMMAND).unwrap(), 0);
    bus.write_io(PIC_DATA, 0xfe).unwrap();
    bus.write_io(PIC_COMMAND, 0x0c).unwrap();
    assert_eq!(bus.read_io(PIC_COMMAND).unwrap(), 0x80);
    bus.write_io(PIC_COMMAND, 0x0b).unwrap();
    assert_eq!(bus.read_io(PIC_COMMAND).unwrap(), 1);
    bus.write_io(PIC_COMMAND, 0x20).unwrap();
    assert_eq!(bus.read_io(PIC_COMMAND).unwrap(), 0);
}

#[test]
fn ap_run_stops_at_step_limit() {
    let mut image = [0; 16];
    image[..2].copy_from_slice(&[0xeb, 0xfe]);
    assert!(Machine::new(&image)
        .unwrap()
        .run_ap(5)
        .unwrap_err()
        .contains("5 steps"));
}

#[test]
fn busy_start_mailbox_keeps_the_gdp_in_reset() {
    let mut image = [0; 64];
    image[36] = 1;
    image[38] = 1;
    image[40] = 1;
    let rom = crate::firmware::rom(&image, 32).unwrap();
    let mut machine = Machine::new(&rom).unwrap();
    machine.run_ap(crate::boot::AP_BOOT_BUDGET).unwrap();
    assert_eq!(machine.console_output(), b">!S");
    assert_eq!(machine.start_destination(), None);
    assert_eq!(machine.central_ram()[36], 1);
}

#[test]
fn ap_can_read_the_control_bits_through_dx() {
    let mut image = [0; 32];
    image[16..32].copy_from_slice(&[
        0xb8, 0xc2, 0x00, // MOV AX,00C2h
        0xe6, 0xf7, // OUT F7h,AL
        0xba, 0xf5, 0x00, // MOV DX,00F5h
        0xb8, 0x04, 0xab, // MOV AX,AB04h
        0xee, // OUT DX,AL
        0xb8, 0xff, 0xab, // MOV AX,ABFFh
        0xec, // IN AL,DX
    ]);
    let mut machine = Machine::new(&image).unwrap();
    machine.advance_ap(7).unwrap();
    assert_eq!(machine.ap.registers[AX], 0xab04);
}

#[test]
fn usart_requires_mode_command_and_baud_clock_before_transmit() {
    let mut machine = Machine::new(&[0; 16]).unwrap();
    assert_eq!(machine.bus.read_io(0x00da).unwrap() & 1, 0);
    assert!(machine.bus.write_io(0x00d8, b'A').is_err());

    machine.bus.write_io(0x00da, 0x4e).unwrap();
    assert_eq!(machine.bus.read_io(0x00de).unwrap() & 1, 0);
    machine.bus.write_io(0x00de, 0x37).unwrap();
    assert!(machine.bus.write_io(0x00d8, b'A').is_err());
    machine.bus.write_io(0x00d6, 0xb6).unwrap();
    machine.bus.write_io(0x00d4, 8).unwrap();
    assert_eq!(machine.bus.read_io(0x00da).unwrap() & 1, 0);
    machine.bus.write_io(0x00d4, 0).unwrap();

    assert_eq!(machine.bus.read_io(0x00da).unwrap() & 5, 5);
    machine.bus.write_io(0x00d8, b'A').unwrap();
    machine.bus.write_io(0x00dc, b'B').unwrap();
    assert_eq!(machine.bus.read_io(0x00da).unwrap() & 5, 0);
    assert!(machine.console_output().is_empty());
    for _ in 0..(8 * 160 + 16) {
        machine.bus.tick();
    }
    assert_eq!(machine.console_output(), b"A");
    for _ in 0..(8 * 160) {
        machine.bus.tick();
    }
    assert_eq!(machine.console_output(), b"AB");
    machine.bus.write_io(0x00da, 0x40).unwrap();
    assert_eq!(machine.bus.read_io(0x00de).unwrap() & 1, 0);
    assert_eq!(machine.console_output(), b"AB");
}

fn physical_command(bus: &mut Multibus, control: usize, command: u8, operands: &[u16]) {
    for (index, value) in operands.iter().enumerate() {
        let address = control + 0x12 + index * 2;
        let [low, high] = value.to_le_bytes();
        bus.write(address, low).unwrap();
        bus.write(address + 1, high).unwrap();
    }
    bus.write(control + 0x10, command).unwrap();
}

fn enabled_board() -> Machine {
    let mut machine = Machine::new(&[0; 16]).unwrap();
    machine.bus.write_io(IP_UPPER_PPI_PORT, 0xc2).unwrap();
    machine.bus.write_io(IP_CONTROL_PORT, IP_ENABLE).unwrap();
    machine
}

#[test]
fn physical_windows_remap_with_alignment_and_overlap_checks() {
    let mut machine = enabled_board();
    let bus = &mut machine.bus;
    assert_eq!(bus.read(0x8800e).unwrap(), 1);

    physical_command(bus, 0x87f00, 0, &[4, 0x4d, 0x4000, 0xff00, 0xff00, 3]);
    assert_eq!(bus.read(0x8400e).unwrap(), 0);
    assert!(bus.read(0x87f0e).is_err());

    physical_command(bus, 0x84000, 0, &[2, 0x4d, 0x8000, 0xff00, 0x1200, 2]);
    assert_eq!(bus.read(0x8400e).unwrap(), 0x40);
    assert_eq!(bus.read(0x8408c).unwrap(), 8);
    assert_eq!(bus.read(0x8800e).unwrap(), 1);

    physical_command(bus, 0x84000, 0, &[1, 0x4d, 0x8000, 0x8000, 0, 2]);
    assert_eq!(bus.read(0x8400e).unwrap(), 0);
    bus.write(0x88102, 0xa5).unwrap();
    assert_eq!(bus.read(0x88102).unwrap(), 0xa5);
    assert_eq!(bus.ip.central_ram[0x20102], 0xa5);
    physical_command(bus, 0x84000, 0, &[1, 0x4f, 0x8000, 0x8000, 0, 0]);

    // Both directions of an otherwise valid physical mapping reach the MC.
    for writing in [false, true] {
        physical_command(bus, 0x84000, 0, &[2, 0x4d, 0x6000, 0xff00, 0, 0x0d]);
        assert_eq!(bus.read(0x8400e).unwrap(), 0);
        if writing {
            bus.write(0x86000, 0xa5).unwrap();
        } else {
            assert_eq!(bus.read(0x86000).unwrap(), 0xff);
        }
        assert_eq!(bus.read(0x88004).unwrap(), 0x3b);
        assert_eq!(bus.read(0x88007).unwrap(), 0x34);
        physical_command(bus, 0x84000, 0, &[2, 0]);
        bus.write(0x88004, 0).unwrap();
    }
}

#[test]
fn force_termination_flushes_partial_block_and_allows_reopening() {
    let mut machine = enabled_board();
    let bus = &mut machine.bus;
    physical_command(bus, 0x87f00, 0, &[4, 0x4d, 0x7f00, 0xff00, 0xff00, 3]);
    for byte in [0x11, 0x22, 0x33] {
        bus.write(0x87e80, byte).unwrap();
    }
    assert_eq!(&bus.ip.central_ram[..4], &[0; 4]);
    physical_command(bus, 0x87f00, 0, &[0, 0]);
    assert_eq!(bus.read(0x87f8c).unwrap(), 9);

    physical_command(bus, 0x87f00, 0, &[0, 0x20]);
    assert_eq!(bus.read(0x87f0e).unwrap(), 0);
    assert_eq!(&bus.ip.central_ram[..4], &[0x11, 0x22, 0x33, 0]);
    assert_eq!(bus.ip.posted, 3);

    physical_command(bus, 0x87f00, 0, &[0, 0]);
    physical_command(bus, 0x87f00, 0, &[0, 0x4b, 0x7e00, 0xff00, 0x0040, 1, 1]);
    bus.write(0x87eff, 0x44).unwrap();
    bus.write(0x87e00, 0x55).unwrap();
    assert_eq!(&bus.ip.central_ram[0x10040..0x10042], &[0x44, 0x55]);
    assert!(bus.write(0x87e00, 0x66).is_err());

    physical_command(bus, 0x87f00, 0, &[0, 0]);
    physical_command(bus, 0x87f00, 0, &[0, 0x47, 0x7e00, 0xff00, 0x0040, 1, 1]);
    assert_eq!(bus.read(0x87eff).unwrap(), 0x44);
    assert_eq!(bus.read(0x87e00).unwrap(), 0x55);
    assert!(bus.read(0x87e00).is_err());
}

#[test]
fn firmware_starts_through_a_pco_on_the_second_storage_array() {
    let boards = StorageArrays::new(2).unwrap();
    let pco = STORAGE_ARRAY_BYTES + 0x100;
    let mut image = vec![0; boards.mailbox()];
    for address in [0x7fff, 0x8000, 0x3ffff, 0x40000, boards.mailbox() - 1] {
        image[address] = 0xa5;
    }
    image[pco + 6] = 1;
    image[pco + 8] = 1;
    let rom = crate::firmware::rom(&image, pco as u32).unwrap();
    let mut machine = Machine::new(&rom).unwrap();
    machine.install_storage(boards);
    machine.run_ap(crate::boot::AP_BOOT_BUDGET).unwrap();

    assert_eq!(machine.start_destination(), Some(1));
    image[pco + 2] = 1;
    image[pco + 4] = 1;
    assert_eq!(&machine.central_ram()[..image.len()], image);
}

#[test]
fn serial_boot_validates_large_image_frames_before_starting() {
    let pco = 0x30100;
    let mut image: Vec<u8> = (0..=255).cycle().take(0x32001).collect();
    image[pco..pco + 10].copy_from_slice(&[0, 0, 0, 0, 0, 0, 1, 0, 1, 0]);
    let (rom, mut frame) = crate::firmware::serial(&image, pco as u32).unwrap();
    let budget = 50_000 + frame.len() as u64 * 64;

    let mut good = Machine::new(rom).unwrap();
    good.queue_input(&frame);
    good.run_ap(budget).unwrap();
    assert_eq!(good.console_output(), b">?");
    assert_eq!(good.start_destination(), Some(1));
    image[pco + 2] = 1;
    image[pco + 4] = 1;
    assert_eq!(&good.central_ram()[..image.len()], image);

    *frame.last_mut().unwrap() ^= 1;
    let mut corrupt = Machine::new(rom).unwrap();
    corrupt.queue_input(&frame);
    corrupt.run_ap(budget).unwrap();
    assert_eq!(corrupt.console_output(), b">?!L");
    assert_eq!(corrupt.start_destination(), None);
    assert_eq!(corrupt.window0_bytes_written(), 0x32000);
}

#[test]
fn ap_enters_logical_ip_mode_and_opens_a_window_through_process_selector() {
    fn word(ram: &mut [u8], address: usize, value: u16) {
        ram[address..address + 2].copy_from_slice(&value.to_le_bytes());
    }

    fn dword(ram: &mut [u8], address: usize, value: u32) {
        ram[address..address + 4].copy_from_slice(&value.to_le_bytes());
    }

    fn descriptor(ram: &mut [u8], address: usize, fence: usize, dp: u16, ap: u16, kind: u8) {
        dword(ram, address, ((fence as u32) << 8) | 0xdf);
        word(ram, address + 4, dp - 1);
        word(ram, address + 6, ap.saturating_sub(1));
        ram[address + 8] = kind;
    }

    fn store_word(code: &mut Vec<u8>, offset: u16, value: u16) {
        let [low, high] = offset.to_le_bytes();
        let [a, b] = value.to_le_bytes();
        code.extend_from_slice(&[0xb8, a, b, 0xa3, low, high]); // MOV AX, value / MOV [offset], AX.
    }

    fn request(code: &mut Vec<u8>, aperture: u16, opcode: u8, operands: &[u16]) {
        for (index, value) in operands.iter().enumerate() {
            store_word(code, aperture + 0x12 + (index as u16) * 2, *value);
        }
        let [low, high] = (aperture + 0x10).to_le_bytes();
        code.extend_from_slice(&[0xb0, opcode, 0xa2, low, high]); // MOV AL, opcode / MOV [offset], AL.
    }

    const OTD: usize = 8;
    const PROCESSORS: usize = 0x100;
    const OBJECTS: usize = 0x200;
    const PROCESSOR: usize = 0x800;
    const CONTROL: usize = PROCESSOR + 8;
    const PCO: usize = 0xa00;
    const PROCESS: usize = 0xb00;
    const CONTEXT: usize = PROCESS - 48;
    const BUFFER: usize = 0xc00;

    let mut code = vec![0xb8, 0, 0x80, 0x8e, 0xd8]; // MOV DS,8000h.
    request(&mut code, 0x7f00, 1, &[1, PCO as u16, 0]);
    store_word(&mut code, 0x6f0c, 4);
    request(&mut code, 0x6f00, 0, &[2, 0x4d, 0x7d00, 0xff00, 36, 2]);
    store_word(&mut code, 0x7d02, 0x1234);
    request(&mut code, 0x6f00, 3, &[]);
    code.push(0xf4);
    let mut rom = vec![0; 256];
    rom[..code.len()].copy_from_slice(&code);
    rom[240..245].copy_from_slice(&[0xea, 0x00, 0xff, 0x00, 0xf0]);
    let mut machine = Machine::new(&rom).unwrap();
    machine.bus.write_io(IP_UPPER_PPI_PORT, 0xc2).unwrap();
    machine.bus.write_io(IP_CONTROL_PORT, IP_ENABLE).unwrap();
    physical_command(
        &mut machine.bus,
        0x87f00,
        0,
        &[4, 0x4d, 0x7f00, 0xff00, 0xff00, 3],
    );

    let ram = machine.central_ram_mut();
    descriptor(ram, OTD + 16, PROCESSORS, 48, 0, 1);
    descriptor(ram, OTD + 32, OTD, 64, 0, 1);
    descriptor(ram, OTD + 48, OBJECTS, 128, 0, 1);
    descriptor(ram, PROCESSORS + 32, PROCESSOR, 264, 88, 0x46);
    descriptor(ram, OBJECTS + 32, PCO, 10, 0, 16);
    descriptor(ram, OBJECTS + 48, PROCESS, 192, 112, 0x45);
    descriptor(ram, OBJECTS + 80, BUFFER, 8, 0, 0);
    descriptor(ram, OBJECTS + 96, BUFFER + 16, 8, 4, 13);
    ram[OBJECTS + 112] = 5;
    dword(ram, OBJECTS + 116, 0x0030_0061);
    dword(ram, OBJECTS + 124, 0x003c_0051);

    // Window 4 and the process context are refinements of their owning objects.
    dword(ram, OBJECTS + 16, 0x0010_002e);
    word(ram, OBJECTS + 20, 255);
    word(ram, OBJECTS + 22, 8);
    ram[OBJECTS + 24] = 0x40;
    dword(ram, OBJECTS + 64, 0x0030_0036);
    word(ram, OBJECTS + 76, 48);
    word(ram, OBJECTS + 78, 63);
    ram[OBJECTS + 72] = 0x44;

    dword(ram, PROCESSOR - 4, 0x001c_0021);
    dword(ram, PROCESSOR - 12, 0x003c_0021);
    dword(ram, PROCESSOR - 28, 0x003c_0011);
    dword(ram, PROCESSOR - 88, 0x003c_0031);
    dword(ram, PROCESS - 4, 0x003c_0031);
    dword(ram, PROCESS - 8, 0x003c_0041);
    word(ram, PROCESS + 2, 8);
    dword(ram, CONTEXT - 40, 0x003c_0051);
    dword(ram, CONTEXT - 48, 0x0034_0071);
    dword(ram, CONTEXT - 52, 0x0030_0065);
    word(ram, CONTROL + 0x60, 0x4d);
    word(ram, CONTROL + 0x62, 0x6f00);
    word(ram, CONTROL + 0x64, 0xff00);
    word(ram, PCO + 6, 1);
    word(ram, PCO + 8, 2);

    machine.run_ap(1024).unwrap();
    assert_eq!(machine.start_destination(), None);
    let ram = machine.central_ram();
    assert_eq!(&ram[PROCESSOR + 2..PROCESSOR + 4], &[0x20, 2]);
    assert_eq!(&ram[CONTROL + 0x20..CONTROL + 0x22], &[0x20, 2]);
    assert_eq!(ram[PCO + 4], 0);
    assert_eq!(ram[CONTROL + 2] & 1, 1);
    assert_eq!(&ram[BUFFER + 4..BUFFER + 6], &[0x34, 0x12]);
    assert_eq!(ram[OBJECTS + 80] & 0x20, 0x20);
    assert_eq!(
        &ram[PROCESSOR - 76..PROCESSOR - 72],
        &0x003d_0051u32.to_le_bytes()
    );

    // Duplicate mapping and reserved opcode faults.
    physical_command(
        &mut machine.bus,
        0x86f00,
        0,
        &[3, 0x4d, 0x6000, 0xff00, 36, 0],
    );
    assert_eq!(machine.bus.read(0x86f0e).unwrap(), 0x40);
    assert_eq!(machine.bus.read(0x86f8c).unwrap(), 5);
    physical_command(&mut machine.bus, 0x86f00, 0xff, &[]);
    assert_eq!(machine.bus.read(0x86f0e).unwrap(), 0x40);
    assert_eq!(machine.bus.read(0x86f8c).unwrap(), 12);
    assert_eq!(machine.bus.read_io(PIC_COMMAND).unwrap(), 1);

    physical_command(&mut machine.bus, 0x86f00, 0, &[2, 0]);
    assert_eq!(machine.central_ram()[OBJECTS + 80] & 0x20, 0);
    assert!(machine.bus.read(0x87d00).is_err());

    physical_command(&mut machine.bus, 0x86f00, 0x0b, &[52, 44]);
    assert_eq!(
        &machine.central_ram()[CONTEXT - 56..CONTEXT - 52],
        &0x003c_0051u32.to_le_bytes()
    );
    machine.central_ram_mut()[OBJECTS + 112] = 13;
    physical_command(&mut machine.bus, 0x86f00, 0x0b, &[52, 44]);
    assert_eq!(machine.bus.read(0x86f8c).unwrap(), 0x15);
    machine.central_ram_mut()[CONTEXT - 52] &= !4;
    physical_command(&mut machine.bus, 0x86f00, 0x0a, &[52, 44, 48]);
    assert_eq!(machine.bus.read(0x86f8c).unwrap(), 0x17);
    machine.central_ram_mut()[CONTEXT - 52] |= 4;
    physical_command(&mut machine.bus, 0x86f00, 0x0a, &[52, 44, 48]);
    assert_eq!(machine.bus.read(0x86f0e).unwrap(), 0);
    physical_command(&mut machine.bus, 0x86f00, 0x0c, &[52, 44]);
    assert_eq!(
        &machine.central_ram()[CONTEXT - 56..CONTEXT - 52],
        &0x0030_0061u32.to_le_bytes()
    );

    word(machine.central_ram_mut(), PCO + 2, 7);
    word(machine.central_ram_mut(), PCO + 4, 1);
    machine.receive_ipc(2);
    assert_eq!(machine.bus.read(0x86f0c).unwrap(), 0);
    assert_eq!(machine.bus.read(0x86f0e).unwrap(), 0);

    word(machine.central_ram_mut(), PCO + 2, 16);
    word(machine.central_ram_mut(), PCO + 4, 1);
    machine.receive_ipc(2);
    machine.advance_ap(1).unwrap();
    assert_eq!(machine.ap.segments[CS], 0xffff);
    assert_eq!(machine.ap.ip, 0);
    assert_eq!(machine.central_ram()[PROCESSOR + 2], 0x20);
}

#[test]
fn firmware_post_reports_missing_high_storage_array_memory() {
    let mut image = [0; 64];
    image[38] = 1;
    image[40] = 1;
    let rom = crate::firmware::rom(&image, 32).unwrap();
    let mut machine = Machine::new(&rom).unwrap();
    machine.bus.ip.central_ram.truncate(192 * 1024);
    machine.run_ap(10_000).unwrap();
    assert_eq!(machine.console_output(), b">!M");
    assert_eq!(machine.start_destination(), None);
    assert_eq!(machine.window0_bytes_written(), 0);
    assert_eq!(machine.bus.read(0x88004).unwrap() & 7, 3);
}

#[test]
fn malformed_embedded_image_recovers_from_serial_media() {
    let mut image = [0; 64];
    image[0] = 0x3d;
    image[38] = 1;
    image[40] = 1;
    let mut rom = crate::firmware::rom(&image, 32).unwrap();
    let vector = AP_ROM_SIZE - 16;
    let source = usize::from(u16::from_le_bytes([rom[vector + 5], rom[vector + 6]]));
    // The advertised volume extends beyond the end of ROM.
    rom[source + 32..source + 34].fill(0xff);
    let (_, serial_frame) = crate::firmware::serial(&image, 32).unwrap();
    let mut machine = Machine::new(&rom).unwrap();
    machine.queue_input(&serial_frame);
    machine.run_ap(50_000).unwrap();
    assert_eq!(machine.console_output(), b">!L?");
    assert_eq!(machine.start_destination(), Some(1));
    assert_eq!(machine.central_ram()[0], 0x3d);
}

#[test]
fn ac_power_fail_uses_model_time_and_the_optional_nmi_jumper() {
    let mut rom = [0; 64];
    rom[..7].copy_from_slice(&[0xbc, 0, 0x80, 0xfa, 0xf4, 0xeb, 0xfd]);
    // The NMI ISR writes a marker and returns to the halted program.
    rom[16..22].copy_from_slice(&[0xc6, 0x06, 0x00, 0x02, 0x5a, 0xcf]);
    rom[48..53].copy_from_slice(&[0xea, 0xc0, 0xff, 0, 0xf0]);
    for jumper in [false, true] {
        let mut machine = Machine::new(&rom).unwrap();
        machine.bus.ram[8..12].copy_from_slice(&[0xd0, 0xff, 0, 0xf0]);
        machine.central_ram_mut()[0x200] = 0x83;
        machine.run_ap(16).unwrap();
        machine.assert_pfin(jumper);
        // Five milliseconds at 1.2288 MHz.
        machine.advance_ap(6_144 - 1).unwrap();
        assert!(machine.pfin_asserted());
        assert!(!machine.pfin_init_due());
        assert_eq!(machine.bus.ram[0x200], if jumper { 0x5a } else { 0 });
        machine.advance_ap(1).unwrap();
        assert!(machine.pfin_init_due());
        machine.bus.ip.gdp_signals.push_back(1);
        machine.reset_board(ResetKind::AcPowerFail).unwrap();
        assert_eq!(machine.central_ram()[0x200], 0x83);
        assert_eq!(machine.pending_gdp_signal(), Some(1));
        assert!(!machine.pfin_asserted());
        assert!(!machine.pfin_init_due());
        assert_eq!(machine.ap.segments[CS], 0xffff);
    }
}

#[test]
fn pic_ir0_vectors_the_halted_ap_and_iret_restores_execution() {
    let mut rom = [0; 128];
    rom[..8].copy_from_slice(&[0xbc, 0x00, 0x80, 0xfb, 0xf4, 0xfa, 0xf4, 0x90]);
    rom[0x20..0x29].copy_from_slice(&[0xb0, 0x5a, 0xa2, 0x00, 0x02, 0xb0, 0x20, 0xe6, 0xf8]);
    rom[0x29] = 0xcf;
    rom[112..117].copy_from_slice(&[0xea, 0x80, 0xff, 0x00, 0xf0]);
    let mut machine = Machine::new(&rom).unwrap();
    for (offset, byte) in [0xa0, 0xff, 0x00, 0xf0].into_iter().enumerate() {
        machine.bus.write(0x80 + offset, byte).unwrap();
    }
    let bus = &mut machine.bus;
    bus.write_io(PIC_COMMAND, 0x13).unwrap();
    bus.write_io(PIC_DATA, 0x20).unwrap();
    bus.write_io(PIC_DATA, 0x01).unwrap();
    bus.write_io(PIC_DATA, 0xfe).unwrap();
    machine.run_ap(16).unwrap();
    assert!(machine.ap.halted);

    machine.bus.write_io(IP_UPPER_PPI_PORT, 0xc2).unwrap();
    machine
        .bus
        .write_io(IP_CONTROL_PORT, IP_ENABLE | IP_INITIALIZE)
        .unwrap();
    machine.bus.write_io(IP_CONTROL_PORT, IP_ENABLE).unwrap();
    machine.advance_ap(16).unwrap();
    assert_eq!(machine.bus.read(0x200).unwrap(), 0x5a);
    assert_eq!(machine.ap.ip, 0xff87);
    assert!(machine.ap.halted);
}

#[test]
fn proclink_maintenance_turnaround_isolates_central_memory() {
    let mut machine = enabled_board();
    let bus = &mut machine.bus;
    bus.write_io(IP_DIAGNOSTIC_CONTROL, 7).unwrap();
    assert_eq!(bus.read_io(IP_LINK_STATUS).unwrap(), 0xf6);
    bus.write_io(IP_IO_BASE, 0x55).unwrap();
    bus.write_io(IP_LINK_HIGH, 0xaa).unwrap();
    assert_eq!(bus.read_io(IP_LINK_STATUS).unwrap() & 0x80, 0);
    assert_eq!(bus.read_io(IP_IO_BASE).unwrap(), 0x55);
    assert_eq!(bus.read_io(IP_LINK_HIGH).unwrap(), 0xaa);
    assert_ne!(bus.read_io(IP_LINK_STATUS).unwrap() & 0x80, 0);
    assert!(bus.write(0x87e00, 0xff).is_err());

    bus.write_io(IP_DIAGNOSTIC_CONTROL, 3).unwrap();
    bus.write_io(IP_CONTROL_PORT, IP_ENABLE | IP_LOOPBACK)
        .unwrap();
    bus.write_io(IP_IO_BASE, 0x12).unwrap();
    bus.write_io(IP_LINK_HIGH, 0x34).unwrap();
    assert_eq!(bus.read_io(IP_IO_BASE).unwrap(), 0x12);
    assert_eq!(bus.read_io(IP_LINK_HIGH).unwrap(), 0x34);
    bus.write_io(IP_DIAGNOSTIC_CONTROL, 7).unwrap();
    assert_eq!(bus.read_io(IP_IO_BASE).unwrap(), 0x55);
    assert_eq!(bus.read_io(IP_LINK_HIGH).unwrap(), 0xaa);
    assert_eq!(bus.ip.posted, 0);
    assert_eq!(machine.central_ram()[0], 0);
}

#[test]
fn ap_uses_raw_proclink_pass_for_central_memory_and_interconnect() {
    fn output(code: &mut Vec<u8>, port: u8, value: u8) {
        code.extend_from_slice(&[0xb0, value, 0xe6, port]);
    }
    fn output_word(code: &mut Vec<u8>, value: u16) {
        let [low, high] = value.to_le_bytes();
        code.extend_from_slice(&[0xb8, low, high, 0xe7, IP_IO_BASE as u8]);
    }
    fn start_packet(code: &mut Vec<u8>, request: u16, upper_address: u16) {
        output(code, IP_DIAGNOSTIC_CONTROL as u8, 3);
        output_word(code, request);
        output(code, IP_DIAGNOSTIC_CONTROL as u8, 2);
        output_word(code, upper_address);
    }
    fn input_word(code: &mut Vec<u8>, offset: u16) {
        let [low, high] = offset.to_le_bytes();
        code.extend_from_slice(&[0xe5, IP_IO_BASE as u8, 0xa3, low, high]);
    }

    let mut code = Vec::new();
    output(&mut code, IP_UPPER_PPI_PORT as u8, 0xc2);
    output(&mut code, IP_UPPER_PPI_PORT as u8, 5); // Set PC2/IP ENABLE.
    output(&mut code, IP_UPPER_PPI_PORT as u8, 1); // Set PC0/INITIALIZE.
    output(&mut code, IP_UPPER_PPI_PORT as u8, 0); // Release initialization.
    start_packet(&mut code, 0x481a, 0x0300);
    output_word(&mut code, 0x1234);
    output_word(&mut code, 0x5678);
    start_packet(&mut code, 0x081a, 0x0300);
    input_word(&mut code, 0x0200);
    input_word(&mut code, 0x0202);
    start_packet(&mut code, 0x8700, 0);
    input_word(&mut code, 0x0204);
    start_packet(&mut code, 0x241a, 0x0300);
    input_word(&mut code, 0x0206);
    start_packet(&mut code, 0x641a, 0x0300);
    output_word(&mut code, 0xcafe);
    start_packet(&mut code, 0x241a, 0x0300);
    input_word(&mut code, 0x0208);
    code.push(0xf4);

    let mut rom = [0; 256];
    rom[..code.len()].copy_from_slice(&code);
    rom[240..245].copy_from_slice(&[0xea, 0x00, 0xff, 0, 0xf0]);
    let mut machine = Machine::new(&rom).unwrap();
    machine.run_ap(100).unwrap();
    assert_eq!(
        &machine.central_ram()[0x3001a..0x3001e],
        &[0xfe, 0xca, 0x78, 0x56]
    );
    assert_eq!(
        &machine.bus.ram[0x200..0x20a],
        &[0x34, 0x12, 0x78, 0x56, 2, 0xff, 0x34, 0x12, 0xfe, 0xca]
    );
    fn register(bus: &mut Multibus, address: usize) -> u16 {
        u16::from_le_bytes([bus.read(address).unwrap(), bus.read(address + 1).unwrap()])
    }

    fn packet(bus: &mut Multibus, spec: u8, address: u32) {
        let [low, middle, high, _] = address.to_le_bytes();
        bus.write_io(IP_DIAGNOSTIC_CONTROL, 3).unwrap();
        bus.write_io(IP_IO_BASE, low).unwrap();
        bus.write_io(IP_LINK_HIGH, spec).unwrap();
        bus.write_io(IP_DIAGNOSTIC_CONTROL, 2).unwrap();
        bus.write_io(IP_IO_BASE, middle).unwrap();
        bus.write_io(IP_LINK_HIGH, high).unwrap();
    }

    let bus = &mut machine.bus;
    // An absent-array read asserts BUS.ERR- without asserting DATA.RDY-.
    packet(bus, 4, 0x5_0000);
    assert_eq!(bus.read_io(IP_LINK_STATUS).unwrap(), 0xe4);
    // The status for the next ProcLink request is independent of the MC log.
    bus.write_io(IP_DIAGNOSTIC_CONTROL, 3).unwrap();
    bus.write_io(IP_IO_BASE, 0).unwrap();
    bus.write_io(IP_LINK_HIGH, 4).unwrap();
    assert_eq!(bus.read_io(IP_LINK_STATUS).unwrap(), 0xf6);
    bus.write_io(IP_DIAGNOSTIC_CONTROL, 0).unwrap();
    assert_eq!(register(bus, 0x88004), 0xfa3b);
    assert_eq!(register(bus, 0x88006), 0x1400);

    assert_eq!(machine.bus.read_io(IP_CONTROL_PORT).unwrap(), IP_ENABLE);
    assert!(machine.memory_rmw_busy());
    machine.advance_ap(1000).unwrap();
    assert!(!machine.memory_rmw_busy());
    let bus = &mut machine.bus;
    packet(bus, 0x44, 0xa_0000);
    assert_eq!(bus.read_io(IP_LINK_STATUS).unwrap(), 0xe4);
    bus.write_io(IP_DIAGNOSTIC_CONTROL, 0).unwrap();
    assert_eq!(register(bus, 0x88004), 0xfe7b);
    assert_eq!(register(bus, 0x88006), 0x1400);

    bus.write(0x88004, 0xff).unwrap();
    assert_eq!(register(bus, 0x88004), 0xf83f);
    assert_eq!(register(bus, 0x88006), 0);
    packet(bus, 0x44, 0xa_0000);
    assert_eq!(bus.read_io(IP_LINK_STATUS).unwrap(), 0xe4);
    bus.write_io(IP_DIAGNOSTIC_CONTROL, 0).unwrap();
    assert_eq!(register(bus, 0x88004), 0xfa3b);
    assert_eq!(register(bus, 0x88006), 0x2800);
}

#[test]
fn ap_copies_and_scans_a_rom_string() {
    let mut rom = [0; 128];
    let code = [
        0xbc, 0x00, 0x08, // MOV SP,0800h
        0x0e, 0x1f, // PUSH CS / POP DS
        0xbe, 0xc0, 0xff, 0xbf, 0x00, 0x03, // SI = source, DI = scratch
        0xb9, 0x05, 0x00, 0xf3, 0xa4, // REP MOVSB
        0xbf, 0x00, 0x03, 0xb0, b'C', 0xb9, 0x05, 0x00, 0xf2, 0xae, // REPNE SCASB
        0x89, 0xc8, 0xf4, // MOV AX,CX / HLT
    ];
    rom[..code.len()].copy_from_slice(&code);
    rom[64..69].copy_from_slice(b"D:CMD");
    rom[112..117].copy_from_slice(&[0xea, 0x80, 0xff, 0x00, 0xf0]);
    let mut machine = Machine::new(&rom).unwrap();
    machine.run_ap(64).unwrap();
    assert_eq!(&machine.bus.ram[0x300..0x305], b"D:CMD");
    assert_eq!(machine.ap.registers[AX], 2);
}

#[test]
fn pit_interrupt_restarts_halted_ap_and_usart_delivers_seven_bits() {
    let mut rom = [0; 128];
    let program = [
        0xbc, 0x00, 0x80, // MOV SP,8000h
        0xb0, 0x13, 0xe6, 0xc0, // PIC ICW1
        0xb0, 0x20, 0xe6, 0xc2, // PIC vectors 20h..27h
        0xb0, 0x01, 0xe6, 0xc2, // PIC 8086 mode
        0xb0, 0xfd, 0xe6, 0xc2, // Unmask PIT OUT0 only
        0xb0, 0x10, 0xe6, 0xd6, // Counter 0, mode 0, LSB only
        0xb0, 0x20, 0xe6, 0xd0, // Count down from 32
        0xfb, 0xf4, // STI; HLT until PIT expires
        0xfa, 0xf4, // IRET resumes here
    ];
    rom[..program.len()].copy_from_slice(&program);
    let handler = [
        0xb0, 0xb6, 0xe6, 0xd6, // Counter 2, mode 3, LSB/MSB
        0xb0, 0x13, 0xe6, 0xd4, // Different baud divisor
        0x30, 0xc0, 0xe6, 0xd4, // MSB zero
        0xb0, 0x7b, 0xe6, 0xda, // 7E1 ×64
        0xb0, 0x05, 0xe6, 0xda, // Enable transmit and receive
        0xe4, 0xd8, 0xe6, 0xd8, // Echo byte with bit 7 masked
        0xb0, 0x20, 0xe6, 0xc0, // PIC end of interrupt
        0xcf, // IRET
    ];
    rom[0x30..0x30 + handler.len()].copy_from_slice(&handler);
    rom[112..117].copy_from_slice(&[0xea, 0x80, 0xff, 0x00, 0xf0]);
    let mut machine = Machine::new(&rom).unwrap();
    for (offset, byte) in [0xb0, 0xff, 0x00, 0xf0].into_iter().enumerate() {
        machine.bus.write(0x84 + offset, byte).unwrap();
    }
    machine.queue_input(&[0xc1]);
    machine.run_ap(crate::boot::AP_BOOT_BUDGET).unwrap();
    assert!(machine.ap.halted);
    assert_eq!(machine.console_output(), b"A");
}

#[test]
fn ap_parallel_interface_drives_opt_in_timer_gate() {
    let mut rom = [0; 128];
    let program = [
        0xe4, 0xc8, 0xa2, 0x00, 0x02, // Reset leaves port A input.
        0xb0, 0x80, 0xe6, 0xce, // Mode 0 outputs.
        0xb0, 0x5a, 0xe6, 0xc8, 0xe4, 0xc8, 0xa2, 0x01, 0x02, // A latch.
        0xb0, 0xa5, 0xe6, 0xca, 0xe4, 0xca, 0xa2, 0x02, 0x02, // B latch.
        0xb0, 0x10, 0xe6, 0xd6, // Counter 0 mode 0 LSB.
        0xb0, 0x20, 0xe6, 0xd0, // Load 32 with PC5 low.
        0xe4, 0xd0, 0xa2, 0x03, 0x02, // Record paused count.
        0xb0, 0x0b, 0xe6, 0xce, // BSR sets PC5, starting the counter.
        0xe4, 0xcc, 0xa2, 0x04, 0x02, // Check Port C output.
        0xe4, 0xd0, 0xa2, 0x05, 0x02, // Record running count.
        0xb0, 0xa0, 0xe6, 0xce, // Mode 1 output, no external ACK.
        0xe4, 0xcc, 0xa2, 0x06, 0x02, // Port A OBF- idle high.
        0xb0, 0x39, 0xe6, 0xc8, // Send one byte to the unattached port.
        0xb0, 0x0d, 0xe6, 0xce, // BSR sets Port A output interrupt enable.
        0xe4, 0xcc, 0xa2, 0x07, 0x02, // OBF- low, INTE high, no INTR.
        0xf4,
    ];
    rom[..program.len()].copy_from_slice(&program);
    rom[112..117].copy_from_slice(&[0xea, 0x80, 0xff, 0x00, 0xf0]);
    let mut machine = Machine::new(&rom).unwrap();
    let mut clocks = PitClocks::default();
    clocks.ppi_gates = true;
    machine.configure_pit(clocks);
    machine.run_ap(100).unwrap();

    let results = &machine.bus.ram[0x200..0x208];
    assert_eq!(&results[..5], &[0xff, 0x5a, 0xa5, 32, 0x20]);
    assert!(results[5] < 32);
    assert_eq!(&results[6..], &[0x80, 0x40]);
}

#[test]
fn ap_full_word_write_can_inject_an_uncorrectable_storage_error() {
    fn out_byte(code: &mut Vec<u8>, port: u8, data: u8) {
        code.extend_from_slice(&[0xb0, data, 0xe6, port]);
    }
    fn out_word(code: &mut Vec<u8>, data: u16) {
        let [low, high] = data.to_le_bytes();
        code.extend_from_slice(&[0xb8, low, high, 0xe7, IP_IO_BASE as u8]);
    }
    fn mc_write(code: &mut Vec<u8>, address: u8, value: u8) {
        code.extend_from_slice(&[0xb0, value, 0x26, 0xa2, address, 0x80]);
    }
    fn mc_save(code: &mut Vec<u8>, address: u8, scratch: u8) {
        code.extend_from_slice(&[0x26, 0xa1, address, 0x80, 0xa3, scratch, 2]);
    }
    fn memory_packet(code: &mut Vec<u8>, writing: bool) {
        out_byte(code, IP_DIAGNOSTIC_CONTROL as u8, 3);
        out_word(code, if writing { 0x4800 } else { 0x0800 });
        out_byte(code, IP_DIAGNOSTIC_CONTROL as u8, 2);
        out_word(code, 0x0040); // Storage module zero, local high nibble one.
    }
    fn save_pair(code: &mut Vec<u8>, scratch: u8) {
        code.extend_from_slice(&[0xe5, IP_IO_BASE as u8, 0xa3, scratch, 2]);
    }

    let mut code = vec![
        0xb8, 0x00, 0x80, 0x8e, 0xc0, // ES hosts the interconnect aperture.
    ];
    out_byte(&mut code, IP_UPPER_PPI_PORT as u8, 0xc2);
    out_byte(&mut code, IP_CONTROL_PORT as u8, IP_ENABLE);
    memory_packet(&mut code, true);
    out_word(&mut code, 3);
    out_word(&mut code, 0);
    out_byte(&mut code, IP_DIAGNOSTIC_CONTROL as u8, 0);
    mc_write(&mut code, 8, 2);
    memory_packet(&mut code, false);
    save_pair(&mut code, 0);
    save_pair(&mut code, 2);
    out_byte(&mut code, IP_DIAGNOSTIC_CONTROL as u8, 0);
    mc_save(&mut code, 6, 4); // Normal write generated both parity contributions.
    mc_write(&mut code, 10, 0);
    memory_packet(&mut code, true);
    out_word(&mut code, 3);
    out_word(&mut code, 0);
    memory_packet(&mut code, false);
    save_pair(&mut code, 6);
    save_pair(&mut code, 8);
    out_byte(&mut code, IP_DIAGNOSTIC_CONTROL as u8, 0);
    mc_save(&mut code, 6, 10); // Diagnostic check bits replace normal generation.
    mc_write(&mut code, 8, 0);
    memory_packet(&mut code, false);
    out_byte(&mut code, IP_DIAGNOSTIC_CONTROL as u8, 0);
    mc_save(&mut code, 4, 12);
    mc_save(&mut code, 6, 14);
    code.push(0xf4);

    let mut rom = [0; 256];
    rom[..code.len()].copy_from_slice(&code);
    rom[240..245].copy_from_slice(&[0xea, 0x00, 0xff, 0x00, 0xf0]);
    let mut machine = Machine::new(&rom).unwrap();
    machine.run_ap(200).unwrap();

    assert_eq!(
        machine.bus.ram[0x200..0x210]
            .chunks_exact(2)
            .map(|entry| u16::from_le_bytes(entry.try_into().unwrap()))
            .collect::<Vec<_>>(),
        [3, 0, 0x41, 3, 0, 0, 0xfa3e, 0x0100]
    );
}
