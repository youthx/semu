"""Exercise .include handling in SEMU's assembler.

Run from the repository root with ``python -m unittest discover -s semu/tests -v``.
Set SEMU_EXE to use a different build.
"""

from __future__ import annotations

import os
import re
import subprocess
import tempfile
import unittest
from pathlib import Path

PROJECT = Path(__file__).resolve().parents[1]
EXECUTABLE = Path(os.environ.get("SEMU_EXE", str(PROJECT / "bin" / "semu.exe"))).resolve()


class IncludeTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls) -> None:
        if not EXECUTABLE.is_file():
            raise RuntimeError(f"Build SEMU first; executable missing: {EXECUTABLE}")

    def run_semu(self, root: Path, main: str) -> subprocess.CompletedProcess[str]:
        return subprocess.run(
            [str(EXECUTABLE), str(root / main), "--compile"],
            cwd=root,
            stdout=subprocess.PIPE,
            stderr=subprocess.STDOUT,
            text=True,
            check=False,
        )

    def assemble(self, root: Path, main: str) -> bytes:
        result = self.run_semu(root, main)
        self.assertEqual(result.returncode, 0, result.stdout)
        match = re.search(r"\$[0-9A-Fa-f]{4} \d+ bytes ([0-9a-f]+)", result.stdout)
        self.assertIsNotNone(match, result.stdout)
        return bytes.fromhex(match.group(1))

    def write(self, root: Path, name: str, text: str) -> None:
        target = root / name
        target.parent.mkdir(parents=True, exist_ok=True)
        target.write_text(text, encoding="ascii")

    def test_relative_and_nested_includes(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            self.write(root, "main.s", """
.org $1000
.include "sub/consts.s"
start:
        lda #VALUE
        jsr helper
        hlt
.include "sub/helper.s"
""")
            self.write(root, "sub/consts.s", "VALUE = $42\n")
            self.write(root, "sub/helper.s", """
helper:
        .include "nested.s"
        rts
""")
            self.write(root, "sub/nested.s", "        nop\n")
            self.assertEqual(self.assemble(root, "main.s"), bytes.fromhex("a94220061002ea60"))

    def test_include_guard_works_in_both_passes(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            self.write(root, "main.s", """
.org $1000
.include "table.s"
.include "table.s"
start:
        lda #3
        hlt
""")
            self.write(root, "table.s", """
.ifndef TABLE_INCLUDED
TABLE_INCLUDED = 1
table:
        .byte 1, 2
.endif
""")
            self.assertEqual(self.assemble(root, "main.s"), bytes.fromhex("0102a90302"))

    def test_include_path_dot_dot_and_dot(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            self.write(root, "main.s", """
.org $1000
.include "sub/../sub/./part.s"
""")
            self.write(root, "sub/part.s", "        hlt\n")
            self.assertEqual(self.assemble(root, "main.s"), bytes.fromhex("02"))

    def test_missing_include_reports_file_and_line(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            self.write(root, "main.s", '.include "missing.s"\n')
            result = self.run_semu(root, "main.s")
            self.assertNotEqual(result.returncode, 0)
            self.assertIn("cannot read include file 'missing.s'", result.stdout)

    def test_error_in_included_file_reports_its_name(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            self.write(root, "main.s", '.include "broken.s"\n')
            self.write(root, "broken.s", "\n        lda missing_label\n")
            result = self.run_semu(root, "main.s")
            self.assertNotEqual(result.returncode, 0)
            self.assertIn("broken.s:2:", result.stdout)
            self.assertIn("undefined label 'missing_label'", result.stdout)

    def test_recursive_include_is_detected(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            self.write(root, "sub/bad.s", '.include "./bad.s"\n')
            result = self.run_semu(root, "sub/bad.s")
            self.assertNotEqual(result.returncode, 0)
            self.assertIn("recursive include of './bad.s'", result.stdout)

    def test_out_writes_flat_image_at_origin(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            self.write(root, "main.s", ".org $1000\n        .byte $A9, $42, $60\n")
            result = subprocess.run(
                [str(EXECUTABLE), str(root / "main.s"), f"--out={root / 'main.bin'}"],
                cwd=root,
                stdout=subprocess.PIPE,
                stderr=subprocess.STDOUT,
                text=True,
                check=False,
            )
            self.assertEqual(result.returncode, 0, result.stdout)
            self.assertEqual((root / "main.bin").read_bytes(), bytes.fromhex("a94260"))


if __name__ == "__main__":
    unittest.main()
