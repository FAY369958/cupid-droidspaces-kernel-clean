#!/usr/bin/env python3
"""Compare pinned vmlinux ABI XML CRCs with the built Module.symvers."""

from __future__ import annotations

import argparse
import hashlib
import sys
import xml.etree.ElementTree as ET
from pathlib import Path


def normalize_crc(value: str) -> str:
    raw = value.strip().lower()
    number = int(raw, 16)
    if not 0 <= number <= 0xFFFFFFFF:
        raise ValueError(f"CRC is outside the 32-bit range: {value}")
    return f"0x{number:08x}"


def load_abi_symbols(path: Path) -> dict[str, str]:
    root = ET.parse(path).getroot()
    corpora = [node for node in root.iter("abi-corpus") if node.get("path") == "vmlinux"]
    if len(corpora) != 1:
        raise ValueError(f"expected exactly one vmlinux ABI corpus, found {len(corpora)}")

    symbols: dict[str, str] = {}
    for node in corpora[0].iter("elf-symbol"):
        name = node.get("name")
        crc = node.get("crc")
        if not name or not crc or node.get("is-defined", "yes") != "yes":
            continue
        normalized = normalize_crc(crc)
        previous = symbols.get(name)
        if previous is not None and previous != normalized:
            raise ValueError(f"conflicting ABI XML CRCs for {name}: {previous} vs {normalized}")
        symbols[name] = normalized
    if not symbols:
        raise ValueError("no defined vmlinux elf-symbol CRC entries found")
    return symbols


def load_vmlinux_symvers(path: Path) -> dict[str, str]:
    symbols: dict[str, str] = {}
    for line_number, line in enumerate(path.read_text(errors="replace").splitlines(), 1):
        fields = line.split("\t")
        if len(fields) < 4:
            continue
        crc, name, module, export_type = fields[:4]
        if module != "vmlinux" or not export_type.startswith("EXPORT_SYMBOL"):
            continue
        normalized = normalize_crc(crc)
        previous = symbols.get(name)
        if previous is not None and previous != normalized:
            raise ValueError(
                f"conflicting vmlinux Module.symvers CRCs for {name} at line {line_number}: "
                f"{previous} vs {normalized}"
            )
        symbols[name] = normalized
    if not symbols:
        raise ValueError("no vmlinux exported symbols found in Module.symvers")
    return symbols


def build_report(abi: dict[str, str], built: dict[str, str]) -> tuple[str, bool]:
    abi_names = set(abi)
    built_names = set(built)
    missing = sorted(abi_names - built_names)
    extra = sorted(built_names - abi_names)
    mismatches = [
        (name, abi[name], built[name])
        for name in sorted(abi_names & built_names)
        if abi[name] != built[name]
    ]

    passed = not missing and not extra and not mismatches
    lines = [
        f"ABI_XML_VMLINUX_SYMBOLS={len(abi)}",
        f"MODULE_SYMVERS_VMLINUX_SYMBOLS={len(built)}",
        f"MISSING_FROM_MODULE_SYMVERS={len(missing)}",
        f"EXTRA_IN_MODULE_SYMVERS={len(extra)}",
        f"CRC_MISMATCHES={len(mismatches)}",
        "CHECK_SCOPE=VMLINUX_EXPORTED_SYMBOL_CRC",
        "CHECK_TYPE=EXACT_SYMBOL_SET_AND_32BIT_CRC_MATCH",
        "FULL_ABI_TYPE_LAYOUT_DIFF=NOT_PERFORMED",
        f"STATUS={'PASS' if passed else 'FAIL'}",
    ]

    for name in missing[:30]:
        lines.append(f"MISSING {name}")
    for name in extra[:30]:
        lines.append(f"EXTRA {name}")
    for name, expected, actual in mismatches[:30]:
        lines.append(f"CRC_MISMATCH {name} expected={expected} actual={actual}")
    if missing or extra or mismatches:
        lines.append("DETAIL_LIMIT=30_PER_CATEGORY")
    return "\n".join(lines) + "\n", passed


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--abi-xml", required=True, type=Path)
    parser.add_argument("--module-symvers", required=True, type=Path)
    parser.add_argument("--report", required=True, type=Path)
    args = parser.parse_args()

    try:
        if not args.abi_xml.is_file() or not args.module_symvers.is_file():
            raise FileNotFoundError("ABI XML or Module.symvers input is missing")
        abi = load_abi_symbols(args.abi_xml)
        built = load_vmlinux_symvers(args.module_symvers)
        report, passed = build_report(abi, built)
        report += f"ABI_XML_SHA256={hashlib.sha256(args.abi_xml.read_bytes()).hexdigest()}\n"
        report += f"MODULE_SYMVERS_SHA256={hashlib.sha256(args.module_symvers.read_bytes()).hexdigest()}\n"
    except (OSError, ET.ParseError, ValueError) as exc:
        report = f"STATUS=ERROR\nERROR={exc}\n"
        args.report.parent.mkdir(parents=True, exist_ok=True)
        args.report.write_text(report)
        print(report, end="")
        return 2

    args.report.parent.mkdir(parents=True, exist_ok=True)
    args.report.write_text(report)
    print(report, end="")
    return 0 if passed else 1


if __name__ == "__main__":
    sys.exit(main())
