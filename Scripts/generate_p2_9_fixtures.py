#!/usr/bin/env python3
"""Generate deterministic, structurally valid 64MiB P2.9 parser fixtures.

The generator runs before the timed XCTest invocations. It is not part of the
measured process and never consumes user files or device data.
"""
from __future__ import annotations

import os
import struct
import sys
import zlib
from pathlib import Path

SIZE = 64 * 1024 * 1024
ZERO = bytes(1024 * 1024)


def write_zeros(stream, count: int) -> None:
    while count:
        part = min(count, len(ZERO))
        stream.write(ZERO[:part])
        count -= part


def make_zip(path: Path) -> None:
    name = b"payload.bin"
    payload_size = SIZE - (30 + len(name) + 46 + len(name) + 22)
    crc = 0
    remaining = payload_size
    while remaining:
        part = min(remaining, len(ZERO))
        crc = zlib.crc32(ZERO[:part], crc)
        remaining -= part
    crc &= 0xFFFFFFFF
    local = struct.pack("<IHHHHHIIIHH", 0x04034B50, 20, 0, 0, 0, 0,
                        crc, payload_size, payload_size, len(name), 0)
    central = struct.pack("<IHHHHHHIIIHHHHHII", 0x02014B50, 20, 20, 0, 0,
                          0, 0, crc, payload_size, payload_size, len(name),
                          0, 0, 0, 0, 0, 0)
    eocd = struct.pack("<IHHHHIIH", 0x06054B50, 0, 0, 1, 1,
                       46 + len(name), 30 + len(name) + payload_size, 0)
    with path.open("wb") as out:
        out.write(local)
        out.write(name)
        write_zeros(out, payload_size)
        out.write(central)
        out.write(name)
        out.write(eocd)
    assert path.stat().st_size == SIZE


def tar_header(name: str, size: int) -> bytes:
    header = bytearray(512)

    def put(offset: int, width: int, value: bytes) -> None:
        header[offset:offset + width] = value[:width].ljust(width, b"\0")

    put(0, 100, name.encode())
    put(100, 8, b"0000644\0")
    put(108, 8, b"0000000\0")
    put(116, 8, b"0000000\0")
    put(124, 12, f"{size:011o}\0".encode())
    put(136, 12, b"00000000000\0")
    put(148, 8, b"        ")
    put(156, 1, b"0")
    put(257, 6, b"ustar\0")
    put(263, 2, b"00")
    put(265, 32, b"root")
    put(297, 32, b"root")
    checksum = sum(header)
    put(148, 8, f"{checksum:06o}\0 ".encode())
    return bytes(header)


def make_tar(path: Path, name: str, payload_size: int, trailing: int = 0) -> None:
    with path.open("wb") as out:
        out.write(tar_header(name, payload_size))
        write_zeros(out, payload_size)
        padding = (-payload_size) % 512
        write_zeros(out, padding)
        write_zeros(out, 1024 + trailing)


def ar_header(name: str, size: int) -> bytes:
    fields = [
        name.encode().ljust(16, b" "),
        b"0".ljust(12, b" "),
        b"0".ljust(6, b" "),
        b"0".ljust(6, b" "),
        b"100644".ljust(8, b" "),
        str(size).encode().ljust(10, b" "),
        b"`\n",
    ]
    header = b"".join(fields)
    assert len(header) == 60
    return header


def write_ar_member(out, name: str, data_path: Path) -> None:
    size = data_path.stat().st_size
    out.write(ar_header(name, size))
    with data_path.open("rb") as source:
        while True:
            chunk = source.read(1024 * 1024)
            if not chunk:
                break
            out.write(chunk)
    if size & 1:
        out.write(b"\n")


def make_deb(path: Path, work: Path) -> None:
    control = work / "control.tar"
    data = work / "data.tar"
    control_payload = b"Package: wqhd-synthetic\nVersion: 1.0\nArchitecture: arm64\nDescription: P2.9 parser fixture\n"
    control.write_bytes(tar_header("./control", len(control_payload)) +
                        control_payload.ljust(512, b"\0") + bytes(1024 + 320))
    # ar envelope = 8-byte magic + three 60-byte headers + 4-byte debian-binary
    # + 2368-byte control.tar = 2560 bytes, divisible by the tar block size.
    data_tar_size = SIZE - 2560
    payload_size = data_tar_size - 1536
    make_tar(data, "./usr/share/wqhd/payload.bin", payload_size)
    with path.open("wb") as out:
        out.write(b"!<arch>\n")
        out.write(ar_header("debian-binary/", 4))
        out.write(b"2.0\n")
        write_ar_member(out, "control.tar/", control)
        write_ar_member(out, "data.tar/", data)
    assert path.stat().st_size == SIZE


def make_macho(path: Path) -> None:
    cpu_arm64 = 0x0100000C
    header = struct.pack("<IiiIIIII", 0xFEEDFACF, cpu_arm64, 0, 6, 1, 152, 0, 0)
    segment = struct.pack("<II16sQQQQiiII", 0x19, 152, b"__TEXT",
                          0x100000000, SIZE, 0, SIZE, 7, 5, 1, 0)
    section = struct.pack("<16s16sQQIIIIIIII", b"__cstring", b"__TEXT",
                          0x100001000, 1024 * 1024, 4096, 0, 0, 0, 2, 0, 0, 0)
    with path.open("wb") as out:
        out.write(header)
        out.write(segment)
        out.write(section)
        write_zeros(out, 4096 - out.tell())
        out.write(b"wqhd.synthetic.feature\0")
        write_zeros(out, 1024 * 1024 - len(b"wqhd.synthetic.feature\0"))
        write_zeros(out, SIZE - out.tell())
    assert path.stat().st_size == SIZE


def main() -> None:
    if len(sys.argv) != 2:
        raise SystemExit("usage: generate_p2_9_fixtures.py OUTPUT_DIRECTORY")
    directory = Path(sys.argv[1])
    directory.mkdir(parents=True, exist_ok=True)
    make_zip(directory / "valid-64mib.zip")
    make_deb(directory / "valid-64mib.deb", directory)
    make_macho(directory / "valid-64mib.dylib")
    for path in sorted(directory.glob("valid-64mib.*")):
        print(f"WQHD_FIXTURE path={path.name} bytes={path.stat().st_size}")


if __name__ == "__main__":
    main()
