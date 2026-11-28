// SPDX-License-Identifier: Apache-2.0

const FILE_SYSTEM: [u8; 16] = [
    0x78, 0xe5, 0x8c, 0x8c, 0x3d, 0x8a, 0x1c, 0x4f, 0x99, 0x35, 0x89, 0x61, 0x85, 0xc3, 0x2d, 0xd3,
];
const BOOT_FILE: [u8; 16] = [
    0x1c, 0x1d, 0x99, 0x64, 0x15, 0xaf, 0xef, 0x4c, 0x84, 0x82, 0x96, 0xab, 0x91, 0x16, 0x2c, 0x0b,
];
const HEADER: usize = 72;
const FILE_HEADER: usize = 24;

fn checksum(bytes: &[u8]) -> u8 {
    bytes.iter().copied().fold(0, u8::wrapping_sub)
}

pub(super) fn install(rom: &mut [u8], data: &[u8]) -> Option<()> {
    let file_size = FILE_HEADER + data.len();
    let length = (HEADER + file_size).next_multiple_of(8);
    let volume = rom.get_mut(..length)?;
    volume.fill(0xff);
    let (header, files) = volume.split_at_mut(HEADER);
    header.fill(0);
    header[16..32].copy_from_slice(&FILE_SYSTEM);
    header[32..40].copy_from_slice(&(length as u64).to_le_bytes());
    header[40..44].copy_from_slice(b"_FVH");
    header[44..48].copy_from_slice(&0x0003_0c0eu32.to_le_bytes());
    header[48..50].copy_from_slice(&(HEADER as u16).to_le_bytes());
    header[55] = 2;
    header[56..60].copy_from_slice(&1u32.to_le_bytes());
    header[60..64].copy_from_slice(&(length as u32).to_le_bytes());
    let sum = header.chunks_exact(2).fold(0u16, |sum, pair| {
        sum.wrapping_sub(u16::from_le_bytes([pair[0], pair[1]]))
    });
    header[50..52].copy_from_slice(&sum.to_le_bytes());

    let (file, body) = files.split_at_mut(FILE_HEADER);
    file.fill(0);
    file[..16].copy_from_slice(&BOOT_FILE);
    file[18] = 1;
    file[19] = 0x40;
    file[20..23].copy_from_slice(&(file_size as u32).to_le_bytes()[..3]);
    file[16] = checksum(file);
    file[17] = checksum(data);
    file[23] = !0x07;
    body[..data.len()].copy_from_slice(data);
    Some(())
}
