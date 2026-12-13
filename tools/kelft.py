#!/usr/bin/env python3
"""零依赖的 kernel module ELF 解析：__versions(CRC) / vermagic / .modinfo。

结构体定义取自 include/linux/module.h：
    struct modversion_info { unsigned long crc; char name[MODULE_NAME_LEN]; };
MODULE_NAME_LEN = 64 - sizeof(unsigned long) = 56 (arm64/64bit)  -> 每条 64 字节。
"""
from __future__ import annotations

import struct
from dataclasses import dataclass, field

ELF_MAGIC = b"\x7fELF"


@dataclass
class Section:
    name: str
    type: int
    offset: int
    size: int
    addr: int


def _parse_sections(data: bytes) -> list[Section]:
    if data[:4] != ELF_MAGIC:
        raise ValueError("not an ELF file")
    is64 = data[4] == 2
    endian = "<" if data[5] == 1 else ">"
    if not is64:
        raise ValueError("only ELF64 supported (arm64 modules)")
    e_shoff = struct.unpack_from(endian + "Q", data, 0x28)[0]
    e_shentsize = struct.unpack_from(endian + "H", data, 0x3A)[0]
    e_shnum = struct.unpack_from(endian + "H", data, 0x3C)[0]
    e_shstrndx = struct.unpack_from(endian + "H", data, 0x3E)[0]

    raw = []
    for i in range(e_shnum):
        off = e_shoff + i * e_shentsize
        name_off, sh_type = struct.unpack_from(endian + "II", data, off)
        sh_flags, sh_addr, sh_offset, sh_size = struct.unpack_from(endian + "QQQQ", data, off + 8)
        raw.append((name_off, sh_type, sh_offset, sh_size, sh_addr))

    strtab_off = raw[e_shstrndx][2]
    out: list[Section] = []
    for name_off, sh_type, sh_offset, sh_size, sh_addr in raw:
        end = data.index(b"\x00", strtab_off + name_off)
        name = data[strtab_off + name_off:end].decode("utf-8", "replace")
        out.append(Section(name, sh_type, sh_offset, sh_size, sh_addr))
    return out


def versions(path: str) -> dict[str, int]:
    """返回 {symbol: crc}，即该 .ko 要求内核提供的符号 CRC 表。"""
    with open(path, "rb") as f:
        data = f.read()
    result: dict[str, int] = {}
    for sec in _parse_sections(data):
        if sec.name not in ("__versions", "___versions"):
            continue
        blob = data[sec.offset:sec.offset + sec.size]
        entry = 64  # 8 (crc) + 56 (name)
        for i in range(0, len(blob) - entry + 1, entry):
            crc = struct.unpack_from("<Q", blob, i)[0]
            name = blob[i + 8:i + entry].split(b"\x00", 1)[0].decode("utf-8", "replace")
            if name:
                result[name] = crc
    return result


def modinfo(path: str) -> dict[str, str]:
    with open(path, "rb") as f:
        data = f.read()
    info: dict[str, str] = {}
    for sec in _parse_sections(data):
        if not sec.name.startswith(".modinfo"):
            continue
        blob = data[sec.offset:sec.offset + sec.size]
        for rec in blob.split(b"\x00"):
            if b"=" in rec:
                k, v = rec.split(b"=", 1)
                info[k.decode()] = v.decode("utf-8", "replace")
    return info


def vermagic(path: str) -> str:
    return modinfo(path).get("vermagic", "")


def requires_modversions(path: str) -> bool:
    return "modversions" in vermagic(path).split()
