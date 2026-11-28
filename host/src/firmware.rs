// SPDX-License-Identifier: Apache-2.0

mod volume;

use crate::machine::{boot_ip_mailbox, AP_ROM_SIZE, MAX_STORAGE_ARRAYS, STORAGE_ARRAY_BYTES};

const TEMPLATE: &[u8; AP_ROM_SIZE] = include_bytes!("../../firmware/boot.rom");
const RESET_VECTOR: usize = AP_ROM_SIZE - 16;
// The far jump is followed by the ROM offset of the boot image.
const PAYLOAD: usize =
    u16::from_le_bytes([TEMPLATE[RESET_VECTOR + 5], TEMPLATE[RESET_VECTOR + 6]]) as usize;
const ZERO_RUN: u16 = 0x8000;
const BANK_SIZE: usize = 0x8000;
const SERIAL_CHUNK: usize = 4096;
const SERIAL_RETRY_PREFIX: &[u8; 4] = b"APX!";

pub(crate) fn has_console_service(rom: &[u8]) -> bool {
    rom.len() == TEMPLATE.len()
        && rom[..PAYLOAD] == TEMPLATE[..PAYLOAD]
        && rom[RESET_VECTOR..] == TEMPLATE[RESET_VECTOR..]
}

fn append_run(stream: &mut Vec<u8>, bytes: &[u8], zero: bool) {
    if bytes.is_empty() {
        return;
    }
    let words = (bytes.len() / 2) as u16;
    let tag = if zero { words | ZERO_RUN } else { words };
    stream.extend_from_slice(&tag.to_le_bytes());
    if !zero {
        stream.extend_from_slice(bytes);
    }
}

// Runs are split at long zero spans. The high banks start clear at power-on.
fn literal_runs(bytes: &[u8]) -> impl Iterator<Item = std::ops::Range<usize>> + '_ {
    let mut pos = 0;
    std::iter::from_fn(move || {
        while let Some(zeros) = bytes.get(pos..pos + 2) {
            if zeros != [0, 0] {
                break;
            }
            pos += 2;
        }
        let start = pos;
        while pos < bytes.len() {
            let nonzero = bytes[pos..pos + 2] != [0, 0];
            let run_end = pos + 32;
            if !nonzero && bytes.get(pos..run_end).is_some_and(|run| run == [0; 32]) {
                break;
            }
            pos += 2;
        }
        (pos != start).then_some(start..pos)
    })
}

fn payload(image: &[u8], local_pco: u32) -> Result<Vec<u8>, String> {
    if image.is_empty() || image.len() > usize::from(MAX_STORAGE_ARRAYS) * STORAGE_ARRAY_BYTES - 512
    {
        return Err("boot image must fit below the AP mailbox and control window".into());
    }
    let mut bytes = image.to_vec();
    bytes.resize(bytes.len().next_multiple_of(8), 0);
    let (low, high) = bytes.split_at(bytes.len().min(BANK_SIZE));

    let mut stream = local_pco.to_le_bytes().to_vec();
    stream.extend_from_slice(&boot_ip_mailbox(image).unwrap_or(0).to_le_bytes());
    let mut pos = 0;
    for run in literal_runs(low) {
        append_run(&mut stream, &low[pos..run.start], true);
        pos = run.end;
        append_run(&mut stream, &low[run], false);
    }
    let low_end = if high.is_empty() {
        low.len()
    } else {
        pos.max(8).next_multiple_of(8)
    };
    append_run(&mut stream, &low[pos..low_end], true);
    stream.extend_from_slice(&0u16.to_le_bytes());

    for (bank, data) in high.chunks(BANK_SIZE).enumerate() {
        for run in literal_runs(data) {
            stream.extend_from_slice(&((run.len() / 2) as u16).to_le_bytes());
            stream.extend_from_slice(&((bank + 1) as u16).to_le_bytes());
            stream.extend_from_slice(&((run.start / 2) as u16).to_le_bytes());
            stream.extend_from_slice(&data[run]);
        }
    }
    stream.extend_from_slice(&0u16.to_le_bytes());

    Ok(stream)
}

pub fn try_rom(image: &[u8], local_pco: u32) -> Result<Option<Vec<u8>>, String> {
    let stream = payload(image, local_pco)?;
    let mut rom = TEMPLATE.to_vec();
    Ok(volume::install(&mut rom[PAYLOAD..RESET_VECTOR], &stream).map(|()| rom))
}

pub fn rom(image: &[u8], local_pco: u32) -> Result<Vec<u8>, String> {
    try_rom(image, local_pco)?
        .ok_or_else(|| "boot image does not fit in the AP firmware volume".into())
}

fn append_serial_record(frame: &mut Vec<u8>, header: u32, data: &[u8]) {
    let header = header.to_le_bytes();
    // Every record carries its own little-endian length and CRC-16/CCITT-FALSE.
    let mut crc = 0xffffu16;
    for &byte in header.iter().chain(data) {
        crc ^= u16::from(byte) << 8;
        for _ in 0..8 {
            crc = if crc & 0x8000 != 0 {
                (crc << 1) ^ 0x1021
            } else {
                crc << 1
            };
        }
    }
    frame.extend_from_slice(&((header.len() + data.len()) as u16).to_le_bytes());
    frame.extend_from_slice(&crc.to_le_bytes());
    frame.extend_from_slice(&header);
    frame.extend_from_slice(data);
}

pub fn serial(image: &[u8], local_pco: u32) -> Result<(&'static [u8], Vec<u8>), String> {
    if image.is_empty() || image.len() > usize::from(MAX_STORAGE_ARRAYS) * STORAGE_ARRAY_BYTES - 512
    {
        return Err("serial image must fit below the AP mailbox and control window".into());
    }
    if (local_pco as usize)
        .checked_add(10)
        .is_none_or(|end| end > image.len())
    {
        return Err("serial image must contain its local PCO".into());
    }

    let mut data = image.to_vec();
    data.resize(image.len().next_multiple_of(2), 0);
    let mut frame = Vec::new();
    let mut mailboxes = [0; 8];
    mailboxes[..4].copy_from_slice(&local_pco.to_le_bytes());
    mailboxes[4..].copy_from_slice(&boot_ip_mailbox(image).unwrap_or(0).to_le_bytes());
    append_serial_record(&mut frame, data.len() as u32, &mailboxes);
    for (index, chunk) in data.chunks(SERIAL_CHUNK).enumerate() {
        append_serial_record(&mut frame, (index * SERIAL_CHUNK) as u32, chunk);
    }
    Ok((TEMPLATE, frame))
}

pub(crate) fn recovery_frame(image: &[u8], local_pco: u32) -> Result<Vec<u8>, String> {
    let (_, mut frame) = serial(image, local_pco)?;
    frame.splice(..0, SERIAL_RETRY_PREFIX.iter().copied());
    Ok(frame)
}
