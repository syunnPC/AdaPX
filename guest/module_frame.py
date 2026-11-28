# SPDX-License-Identifier: Apache-2.0

import struct
import sys
from pathlib import Path

MAGIC = b"\0\0APX432"
MAX_SEGMENTS = 8
MAX_TARGETS = 4096
LEGACY_DATA_SIZE = 16384


def native_objects(image):
    if not image.startswith(MAGIC):
        return [image], b"", b"", LEGACY_DATA_SIZE

    flags, target_size = struct.unpack_from("<HH", image, len(MAGIC))
    count = flags & 0x0FFF
    if not 1 <= count <= MAX_SEGMENTS or flags & 0x3000:
        raise ValueError("expected an ordinary image with one to eight code segments")
    if (
        target_size > MAX_TARGETS
        or target_size % 4
        or (count == 1) != (target_size == 0)
    ):
        raise ValueError("invalid module branch table size")

    offset = len(MAGIC) + 4
    data_size = LEGACY_DATA_SIZE
    if flags & 0x4000:
        (size,) = struct.unpack_from("<H", image, offset)
        data_size = size + 1
        offset += 2

    lengths = struct.unpack_from(f"<{count}H", image, offset)
    offset += 2 * count
    segments = []
    for length in lengths:
        segments.append(image[offset : offset + length])
        offset += length
    if len(image) < offset + target_size:
        raise ValueError("truncated module code or branch table")
    targets = image[offset : offset + target_size]
    initial_data = image[offset + target_size :]
    if len(initial_data) > data_size or (initial_data and not flags & 0x4000):
        raise ValueError("initial module data exceeds its declared size")
    return segments, targets, initial_data, data_size


def encode(image):
    segments, targets, initial_data, data_size = native_objects(image)
    for code in segments:
        if not 9 <= len(code) <= 8192:
            raise ValueError("native instruction object size is outside 9..8192")
        if code[:8] != segments[0][:8]:
            raise ValueError("inconsistent module segment headers")
    context, access, stack, constants = struct.unpack_from("<HHHH", segments[0])
    if not (15 <= context < 1024 and 83 <= access < 104 and data_size >= 4):
        raise ValueError("unsupported module context layout")
    if not 16 <= stack <= context + 1 or stack % 2 or constants:
        raise ValueError("invalid module entry header")

    for selector, bit in struct.iter_unpack("<HH", targets):
        segment = selector // 4 - 12
        if selector % 4 or not 0 <= segment < len(segments):
            raise ValueError("invalid module branch-table segment")
        if not 64 <= bit < 8 * len(segments[segment]):
            raise ValueError("invalid module branch-table offset")

    if len(segments) == 1 and data_size == LEGACY_DATA_SIZE:
        header = f"{len(segments[0]):04x}{len(initial_data):04x}"
    else:
        header = (
            f"ffff{len(initial_data):08x}{len(segments):04x}"
            f"{data_size - 1:04x}{len(targets):04x}"
            + "".join(f"{len(code):04x}" for code in segments)
        )
    payload = b"".join(segments) + targets + initial_data
    return f"l{header}{payload.hex()}{sum(payload) & 0xFFFF:04x}\n"


def main():
    if len(sys.argv) != 3:
        sys.exit("Usage: module_frame.py image.bin frame.serial")
    source, destination = map(Path, sys.argv[1:])
    try:
        frame = encode(source.read_bytes())
        destination.write_text(frame, encoding="ascii")
    except (OSError, ValueError, struct.error) as error:
        sys.exit(f"module image: {error}")


if __name__ == "__main__":
    main()
