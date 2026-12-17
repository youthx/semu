"""NMOS 6502 CPU behavior tests driven through the real SEMU executable."""

from __future__ import annotations

import os
import re
import subprocess
import tempfile
import unittest
from pathlib import Path

PROJECT = Path(__file__).resolve().parents[1]
EXECUTABLE = Path(os.environ.get("SEMU_EXE", str(PROJECT / "bin" / "semu.exe"))).resolve()


def signed8(value: int) -> int:
    value &= 0xFF
    return value - 0x100 if value >= 0x80 else value


def ref_adc(a: int, b: int, carry: int, decimal: bool) -> tuple[int, int]:
    """Return (A, packed N V Z C bits) using NMOS 6502 rules."""
    total = a + b + carry
    binary = total & 0xFF
    if decimal:
        low = (a & 0x0F) + (b & 0x0F) + carry
        if low >= 0x0A:
            low = ((low + 0x06) & 0x0F) + 0x10
        signed_sum = signed8(a & 0xF0) + signed8(b & 0xF0) + low
        result = (a & 0xF0) + (b & 0xF0) + low
        if result >= 0xA0:
            result += 0x60
        flags = 0
        if signed_sum & 0x80:
            flags |= 0x80
        if signed_sum < -128 or signed_sum > 127:
            flags |= 0x40
        if binary == 0:
            flags |= 0x02
        if result >= 0x100:
            flags |= 0x01
        return result & 0xFF, flags
    flags = (0x80 if binary & 0x80 else 0) | (0x02 if binary == 0 else 0)
    if total > 0xFF:
        flags |= 0x01
    if ((a ^ binary) & (b ^ binary) & 0x80) != 0:
        flags |= 0x40
    return binary, flags


def ref_sbc(a: int, b: int, carry: int, decimal: bool) -> tuple[int, int]:
    """Return (A, packed N V Z C bits) using NMOS 6502 rules."""
    borrow = 1 - carry
    total = a - b - borrow
    binary = total & 0xFF
    flags = (0x80 if binary & 0x80 else 0) | (0x02 if binary == 0 else 0)
    if total >= 0:
        flags |= 0x01
    if ((a ^ b) & (a ^ binary) & 0x80) != 0:
        flags |= 0x40
    if not decimal:
        return binary, flags
    low = (a & 0x0F) - (b & 0x0F) + carry - 1
    if low < 0:
        low = ((low - 0x06) & 0x0F) - 0x10
    result = (a & 0xF0) - (b & 0xF0) + low
    if result < 0:
        result -= 0x60
    return result & 0xFF, flags


class CpuTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls) -> None:
        if not EXECUTABLE.is_file():
            raise RuntimeError(f"Build SEMU first; executable missing: {EXECUTABLE}")

    def run_semu(self, source: str, *args: str) -> tuple[subprocess.CompletedProcess[str], dict[int, int]]:
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / "test.s"
            path.write_text(source, encoding="ascii")
            result = subprocess.run(
                [str(EXECUTABLE), str(path), *args],
                cwd=PROJECT,
                stdout=subprocess.PIPE,
                stderr=subprocess.STDOUT,
                text=True,
                check=False,
            )
        memory: dict[int, int] = {}
        for line in result.stdout.splitlines():
            match = re.match(r"^([0-9A-Fa-f]{4})\s+((?:[0-9A-Fa-f]{2}\s*)+)$", line.strip())
            if not match:
                continue
            base = int(match.group(1), 16)
            for index, value in enumerate(match.group(2).split()):
                memory[base + index] = int(value, 16)
        return result, memory

    def run_asm(self, source: str, peek: tuple[int, int] | None = None, run: int = 200000) -> tuple[subprocess.CompletedProcess[str], dict[int, int]]:
        args = [f"--run={run}"]
        if peek is not None:
            args.append(f"--peek={peek[0]}:{peek[1]}")
        result, memory = self.run_semu(source, *args)
        self.assertEqual(result.returncode, 0, result.stdout)
        self.assertNotIn("unknown opcode", result.stdout.lower())
        return result, memory

    def test_all_256_nmos_opcodes_are_implemented(self) -> None:
        result = subprocess.run(
            [str(EXECUTABLE), "--dump-cpu"],
            cwd=PROJECT,
            stdout=subprocess.PIPE,
            stderr=subprocess.STDOUT,
            text=True,
            check=True,
        )
        self.assertIn("table entries: 256", result.stdout)
        self.assertIn("256 opcodes implemented", result.stdout)
        self.assertNotIn("no entry for:", result.stdout)

    def test_decimal_adc_and_sbc_nmos_flags_and_values(self) -> None:
        values = [0x00, 0x01, 0x0F, 0x10, 0x79, 0x90, 0x99, 0x9A]
        cases = []
        for a in values:
            for b in values:
                cases.append((a, b, (a ^ b) & 1))
        self.assertEqual(len(cases), 64)
        lines = [".org $1000", "        sei", "        ldx #$FF", "        txs"]
        for index, (a, b, carry) in enumerate(cases):
            result_adc = 0x0300 + index * 2
            result_sbc = result_adc + 1
            flags_adc = 0x0380 + index * 2
            flags_sbc = flags_adc + 1
            lines.extend([
                "        sed",
                "        clc" if carry == 0 else "        sec",
                f"        lda #${a:02X}",
                f"        adc #${b:02X}",
                f"        sta ${result_adc:04X}",
                "        php",
                "        pla",
                f"        sta ${flags_adc:04X}",
                "        sed",
                "        clc" if carry == 0 else "        sec",
                f"        lda #${a:02X}",
                f"        sbc #${b:02X}",
                f"        sta ${result_sbc:04X}",
                "        php",
                "        pla",
                f"        sta ${flags_sbc:04X}",
            ])
        lines.extend(["        cld", "        hlt"])
        result, memory = self.run_asm("\n".join(lines) + "\n", (0x0300, 256), run=200000)
        self.assertNotIn("program ended", result.stdout)
        for index, (a, b, carry) in enumerate(cases):
            expected_a, expected_flags = ref_adc(a, b, carry, True)
            actual_flags = memory[0x0380 + index * 2]
            self.assertEqual(memory[0x0300 + index * 2], expected_a, f"ADC A={a:02X} B={b:02X} C={carry}")
            self.assertEqual(actual_flags & 0xC3, expected_flags, f"ADC flags A={a:02X} B={b:02X} C={carry}: ${actual_flags:02X}")
            self.assertEqual(actual_flags & 0x38, 0x38, "D/B/U bits in pushed decimal status")

            expected_a, expected_flags = ref_sbc(a, b, carry, True)
            actual_flags = memory[0x0380 + index * 2 + 1]
            self.assertEqual(memory[0x0300 + index * 2 + 1], expected_a, f"SBC A={a:02X} B={b:02X} C={carry}")
            self.assertEqual(actual_flags & 0xC3, expected_flags, f"SBC flags A={a:02X} B={b:02X} C={carry}: ${actual_flags:02X}")

    def test_binary_adc_and_sbc_overlap_cases(self) -> None:
        cases = [
            (0x50, 0x50, 0, "adc"),
            (0x50, 0x50, 1, "adc"),
            (0xFF, 0x01, 0, "adc"),
            (0x80, 0x80, 0, "adc"),
            (0x7F, 0x01, 0, "adc"),
            (0x00, 0x01, 1, "sbc"),
            (0x50, 0x50, 0, "sbc"),
            (0x80, 0x01, 1, "sbc"),
            (0x7F, 0xFF, 1, "sbc"),
        ]
        lines = [".org $1000"]
        for index, (a, b, carry, op) in enumerate(cases):
            result_addr = 0x0300 + index * 2
            flags_addr = 0x0320 + index * 2
            lines.extend([
                "        cld",
                "        clc" if carry == 0 else "        sec",
                f"        lda #${a:02X}",
                f"        {op} #${b:02X}",
                f"        sta ${result_addr:04X}",
                "        php",
                "        pla",
                f"        sta ${flags_addr:04X}",
            ])
        lines.append("        hlt")
        _, memory = self.run_asm("\n".join(lines) + "\n", (0x0300, 64))
        for index, (a, b, carry, op) in enumerate(cases):
            expected_a, expected_flags = (ref_adc if op == "adc" else ref_sbc)(a, b, carry, False)
            actual_flags = memory[0x0320 + index * 2]
            self.assertEqual(memory[0x0300 + index * 2], expected_a, f"{op} A={a:02X} B={b:02X} C={carry}")
            self.assertEqual(actual_flags & 0xC3, expected_flags, f"{op} flags A={a:02X} B={b:02X} C={carry}")

    def test_status_register_b_flag_and_brk_rti(self) -> None:
        source = """
.org $1000
start:
        sei
        ldx #$FF
        txs
        lda #$00
        pha
        plp
        php
        pla
        sta $0300          ; $30: bit 5 set, PHP adds B
        lda #$FF
        pha
        plp
        php
        pla
        sta $0301          ; $FF: pulled flags keep B ignored, pushed B/U set

        cli
        sec
        lda #$5A
        brk
        .byte $99          ; BRK signature byte skipped by return PC
        bcc brk_failed
        lda #$AA
        sta $0302
        hlt
brk_failed:
        lda #$EE
        sta $0302
        hlt
brk_handler:
        tsx
        lda $0101,X        ; pushed status
        sta $0303
        lda $0102,X
        sta $0304
        lda $0103,X
        sta $0305
        rti

.org $FFFE
        .word brk_handler
"""
        result, memory = self.run_asm(source, (0x0300, 8), run=10000)
        self.assertNotIn("program ended", result.stdout)
        self.assertEqual(memory[0x0300], 0x30)
        self.assertEqual(memory[0x0301], 0xFF)
        self.assertEqual(memory[0x0302], 0xAA)
        status = memory[0x0303]
        self.assertTrue(status & 0x10, "BRK pushed B set")
        self.assertTrue(status & 0x20, "pushed bit 5 set")
        self.assertFalse(status & 0x04, "CLI before BRK leaves I clear in pushed status")
        self.assertTrue(status & 0x01, "apparently C flag retained")
        # Return address pushed by BRK is PC+2, so RTI lands after the padding.
        self.assertEqual((memory[0x0304] | (memory[0x0305] << 8)) >> 8, 0x10)

    def test_jmp_indirect_page_wrap(self) -> None:
        source = """
.org $1000
start:
        lda #<target
        sta $03FF
        lda #>target
        sta $0300
        lda #$00
        sta $0400          ; fixed-CPU high byte; NMOS must wrap to $0300
        jmp ($03FF)
trap:
        lda #$EE
        sta $0302
        hlt
target:
        lda #$AA
        sta $0302
        hlt
"""
        _, memory = self.run_asm(source, (0x0302, 1), run=1000)
        self.assertEqual(memory[0x0302], 0xAA)

    def test_illegal_rmw_indirect_cycle_counts(self) -> None:
        # Build one tiny program per opcode and check total cycles.
        probes = [
            (0x03, 8, "slo (zp,X)"),
            (0x13, 8, "slo (zp),Y"),
            (0x23, 8, "rla (zp,X)"),
            (0x33, 8, "rla (zp),Y"),
            (0x43, 8, "sre (zp,X)"),
            (0x53, 8, "sre (zp),Y"),
            (0x63, 8, "rra (zp,X)"),
            (0x73, 8, "rra (zp),Y"),
            (0xC3, 8, "dcp (zp,X)"),
            (0xD3, 8, "dcp (zp),Y"),
            (0xE3, 8, "isc (zp,X)"),
            (0xF3, 8, "isc (zp),Y"),
        ]
        for opcode, expected_cycles, label in probes:
            source = f"""
.org $1000
        lda #$00
        sta $20
        lda #$03
        sta $21
        ldx #$00
        ldy #$00
        .byte ${opcode:02X}, $20
        hlt
"""
            result, _ = self.run_asm(source, run=1000)
            cycles = int(re.search(r"cycles\s+(\d+)", result.stdout).group(1))
            # Setup: lda imm 2, sta zp 3, lda imm 2, sta zp 3, ldx imm 2,
            # ldy imm 2 = 14; plus probe cycles and hlt 2 = 16 + probe.
            self.assertEqual(cycles - 16, expected_cycles, f"{label} cycles={cycles}")

    def test_illegal_immediates_and_unstable_stores(self) -> None:
        source = """
.org $1000
start:
        ; NOP immediate variants ($82/$89/$C2/$E2) consume one byte each.
        lda #$55
        .byte $82, $11
        .byte $89, $22
        .byte $C2, $33
        .byte $E2, $44
        sta $0300          ; A unchanged = $55

        ; $EB is an SBC immediate alias.
        sec
        lda #$10
        .byte $EB, $01
        sta $0301          ; $0F

        ; ANE ($8B): (A | $EE) & X & imm
        lda #$00
        ldx #$FF
        .byte $8B, $55
        sta $0302          ; $44

        ; LXA ($AB): (A | $EE) & imm -> A, X
        lda #$00
        .byte $AB, $FF
        sta $0303          ; $EE
        stx $0304          ; $EE

        ; SHX abs,Y: X & (high byte of address + 1).  $12?? -> high+1=$13.
        ldx #$FF
        ldy #$00
        .byte $9E, $00, $12
        lda $1200
        sta $0305          ; $13

        ; SHY abs,X: Y & (high byte of address + 1).  $23?? -> high+1=$24.
        ldy #$FF
        ldx #$00
        .byte $9C, $00, $23
        lda $2300
        sta $0306          ; $24

        ; SHA abs,Y: A & X & (high byte of address + 1). $34?? -> $35.
        lda #$FF
        ldx #$FF
        ldy #$00
        .byte $9F, $00, $34
        lda $3400
        sta $0307          ; $35

        ; TAS abs,Y: SP = A & X; stores SP & (high byte + 1). $45?? -> $46.
        ldx #$F0
        lda #$FF
        ldy #$00
        .byte $9B, $00, $45
        lda $4500
        sta $0308          ; $40
        tsx
        stx $0309          ; $F0
        hlt
"""
        _, memory = self.run_asm(source, (0x0300, 10), run=10000)
        expected = [0x55, 0x0F, 0x44, 0xEE, 0xEE, 0x13, 0x24, 0x35, 0x40, 0xF0]
        for index, value in enumerate(expected):
            self.assertEqual(memory[0x0300 + index], value, f"byte {index}")


if __name__ == "__main__":
    unittest.main()
