"""Exercise platformer.s on SEMU's real assembler and 6502 CPU.

From the repository root run ``python -m unittest discover -s semu/tests -v``;
alternatively, run this file directly. Set SEMU_EXE to use a different build.
No Python packages are required.

Each scenario redirects the assembly entry point to a short test program;
the game routines, instruction implementation, and memory bus are unchanged.
"""

from __future__ import annotations

import os
from pathlib import Path
import re
import subprocess
import tempfile
import unittest


PROJECT = Path(__file__).resolve().parents[1]
SOURCE = PROJECT / "platformer.s"
EXECUTABLE = Path(os.environ.get("SEMU_EXE", str(PROJECT / "bin" / "semu.exe"))).resolve()


def store(**values: int | str) -> str:
    """Produce immediate stores, permitting symbolic assembly constants."""
    return "\n".join(
        f"        LDA #{value if isinstance(value, str) else value & 255}\n"
        f"        STA {name}"
        for name, value in values.items()
    )


def repeat(routine: str, count: int, label: str) -> str:
    # This counter is outside game scratch memory and survives nested calls.
    return f"""
        LDA #{count}
        STA $02F0
test_repeat_{label}:
        JSR {routine}
        DEC $02F0
        BNE test_repeat_{label}
"""


def snapshot(offset: int, *names: str) -> str:
    return "\n".join(
        f"        LDA {name}\n        STA ${0x0300 + offset + index:04X}"
        for index, name in enumerate(names)
    )


class PlatformerTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls) -> None:
        if not EXECUTABLE.is_file():
            raise RuntimeError(f"Build SEMU first; executable missing: {EXECUTABLE}")
        cls.source = SOURCE.read_text(encoding="utf-8-sig")
        cls.constants = {}
        for name, value in re.findall(
            r"^\s*([A-Z][A-Z_0-9]*)\s*=\s*(\$[0-9A-Fa-f]+|%[01]+|[0-9]+)\s*(?:;.*)?$",
            cls.source,
            re.MULTILINE,
        ):
            cls.constants[name] = (
                int(value[1:], 16) if value.startswith("$") else
                int(value[1:], 2) if value.startswith("%") else int(value)
            )

    def execute(
        self,
        body: str,
        *,
        data: str = "",
        peek: tuple[int, int] = (0, 1024),
        limit: int = 5_000_000,
    ) -> dict[int, int]:
        self.assertIn("start:", self.source)
        program = self.source.replace("start:", "start:\n        JMP test_entry", 1)
        program += f"\n\ntest_entry:\n{body}\n        LDA #$A5\n        HLT\n{data}\n"
        with tempfile.TemporaryDirectory(prefix="semu-platformer-") as directory:
            path = Path(directory) / "scenario.s"
            path.write_text(program, encoding="utf-8")
            result = subprocess.run(
                # Decimal addresses also work with older SEMU builds whose
                # hexadecimal peek parser did not stop at the ':' separator.
                [str(EXECUTABLE), str(path), f"--run={limit}",
                 f"--peek={peek[0]}:{peek[1]}"],
                cwd=directory, capture_output=True, text=True, timeout=45,
            )
        output = result.stdout + result.stderr
        self.assertEqual(result.returncode, 0, output[-5000:])
        self.assertNotRegex(
            output.lower(), r"assembly failed|unknown opcode|falling back|program ended|\[error\]",
            output[-5000:],
        )
        steps = re.search(r"^steps\s+(\d+)", output, re.MULTILINE)
        self.assertIsNotNone(steps, output[-5000:])
        self.assertLess(int(steps.group(1)), limit, "Scenario did not reach HLT")
        self.assertRegex(output, r"state\s+A=\$A5", "Scenario did not reach its completion marker")
        memory = {}
        for address, values in re.findall(
            r"^([0-9A-Fa-f]{4})((?: [0-9A-Fa-f]{2})+)\s*$", output, re.MULTILINE
        ):
            for index, value in enumerate(values.split()):
                memory[int(address, 16) + index] = int(value, 16)
        self.assertEqual(len(memory), peek[1], output[-5000:])
        return memory

    def value(self, memory: dict[int, int], name: str) -> int:
        return memory[self.constants[name]]

    def assert_state(self, memory: dict[int, int], **expected: int) -> None:
        for name, value in expected.items():
            with self.subTest(variable=name):
                self.assertEqual(self.value(memory, name), value, name)

    def start_level(self, **values: int | str) -> str:
        return "        JSR reset_game\n        JSR reset_level\n" + store(**values) + "\n"

    def test_reset_starts_on_ground_and_restart_restores_progress(self) -> None:
        memory = self.execute(
            self.start_level()
            + snapshot(0, "PLAYER_Y", "GROUNDED", "LIVES", "LEVEL", "COINS", "COIN_COUNT")
            + store(PLAYER_Y=60, PLAYER_VY=7, LIVES=1, LEVEL=2, COINS=7, COIN_COUNT=3)
            + "\n        JSR reset_game\n"
            + snapshot(6, "STATE", "LEVEL", "LIVES")
            + "\n        JSR reset_level\n"
        )
        self.assertEqual([memory[0x0300 + n] for n in range(6)], [108, 1, 3, 0, 0, 0])
        self.assertEqual([memory[0x0306 + n] for n in range(3)], [0, 0, 3])
        self.assert_state(memory, STATE=1, LIVES=3, LEVEL=0, COINS=0, COIN_COUNT=0)

    def test_ground_remains_stable_for_many_ticks(self) -> None:
        memory = self.execute(self.start_level(INPUT=0, PRESSED=0) + repeat("update_player", 80, "ground"))
        self.assert_state(memory, PLAYER_Y=108, PLAYER_VY=0, GROUNDED=1)

    def test_lands_flush_on_each_platform(self) -> None:
        for x, platform_y in [(24, 94), (58, 68), (90, 42)]:
            with self.subTest(platform=(x, platform_y)):
                memory = self.execute(
                    self.start_level(PLAYER_X=x, PLAYER_Y=platform_y - 15,
                                     PLAYER_VY=6, GROUNDED=0, INPUT=0, PRESSED=0)
                    + repeat("update_player", 10, f"land_{x}")
                )
                self.assert_state(memory, PLAYER_Y=platform_y - 12, PLAYER_VY=0, GROUNDED=1)

    def test_walking_off_platform_starts_falling(self) -> None:
        memory = self.execute(
            self.start_level(PLAYER_X=52, PLAYER_Y=82, PLAYER_VY=0,
                             GROUNDED=1, INPUT="BTN_RIGHT", PRESSED=0)
            + repeat("update_player", 3, "walk_off")
        )
        self.assert_state(memory, GROUNDED=0)
        self.assertGreater(self.value(memory, "PLAYER_Y"), 82)

    def test_platform_sides_are_solid_from_both_directions(self) -> None:
        for x, button in [(16, "BTN_RIGHT"), (54, "BTN_LEFT")]:
            with self.subTest(side=button):
                memory = self.execute(
                    self.start_level(PLAYER_X=x, PLAYER_Y=94, PLAYER_VY=0,
                                     GROUNDED=0, INPUT=button, PRESSED=0)
                    + "        JSR update_player\n"
                )
                self.assert_state(memory, PLAYER_X=x)

    def test_platform_underside_stops_upward_motion(self) -> None:
        memory = self.execute(
            self.start_level(PLAYER_X=30, PLAYER_Y=100, PLAYER_VY=-6,
                             GROUNDED=0, INPUT="BTN_A", PRESSED=0)
            + "        JSR update_player\n"
        )
        self.assert_state(memory, PLAYER_Y=100, GROUNDED=0)
        self.assertLess(self.value(memory, "PLAYER_VY"), 128)

    def test_horizontal_screen_bounds_and_opposing_keys(self) -> None:
        for x, button in [(0, "BTN_LEFT"), (120, "BTN_RIGHT"), (8, 192)]:
            with self.subTest(position=x, input=button):
                memory = self.execute(
                    self.start_level(PLAYER_X=x, INPUT=button, PRESSED=0)
                    + repeat("update_player", 3, f"bound_{x}")
                )
                self.assert_state(memory, PLAYER_X=x)

    def test_jump_is_grounded_and_holding_does_not_repeat(self) -> None:
        memory = self.execute(
            self.start_level(PLAYER_X=8, INPUT="BTN_A", PRESSED="BTN_A")
            + "        JSR update_player\n"
            + snapshot(0, "PLAYER_Y", "PLAYER_VY", "GROUNDED")
            + store(PRESSED=0)
            + repeat("update_player", 45, "held_jump")
        )
        self.assertEqual([memory[0x0300 + n] for n in range(3)], [99, 248, 0])
        self.assert_state(memory, PLAYER_Y=108, PLAYER_VY=0, GROUNDED=1)

    def test_input_edges_require_release_before_a_second_press(self) -> None:
        body = "        JSR reset_game\n"
        for index, held in enumerate([0, 1, 1, 0, 1, 9]):
            body += store(PAD=held) + "\n        JSR read_input\n" + snapshot(index * 2, "INPUT", "PRESSED") + "\n"
        memory = self.execute(body)
        self.assertEqual([memory[0x0300 + n] for n in range(12)], [0, 0, 1, 1, 1, 0, 0, 0, 1, 1, 9, 8])

    def test_main_tick_start_pause_and_resume_use_button_edges(self) -> None:
        body = "        JSR reset_game\n"
        for index, held in enumerate([0, 8, 8, 0, 8, 128, 0, 8]):
            body += store(PAD=held) + "\n        JSR main_tick\n"
            body += snapshot(index * 2, "STATE", "PLAYER_X") + "\n"
        memory = self.execute(body)
        self.assertEqual([memory[0x0300 + n * 2] for n in range(8)], [0, 1, 1, 1, 4, 4, 4, 1])
        self.assertEqual(memory[0x0309], memory[0x030B], "Player moved while paused")
        self.assertEqual(memory[0x0309], memory[0x030F], "Resuming consumed movement from an earlier key")

    def test_releasing_jump_reduces_height(self) -> None:
        heights = []
        for held in [0, "BTN_A"]:
            memory = self.execute(
                self.start_level(PLAYER_X=8, INPUT="BTN_A", PRESSED="BTN_A")
                + "        JSR update_player\n"
                + store(INPUT=held, PRESSED=0)
                + repeat("update_player", 4, f"release_{bool(held)}")
            )
            heights.append(self.value(memory, "PLAYER_Y"))
        self.assertGreater(heights[0], heights[1])

    def test_falling_quickly_cannot_tunnel_through_platform(self) -> None:
        memory = self.execute(
            self.start_level(PLAYER_X=28, PLAYER_Y=80, PLAYER_VY=12,
                             GROUNDED=0, INPUT=0, PRESSED=0)
            + "        JSR update_player\n"
        )
        self.assert_state(memory, PLAYER_Y=82, PLAYER_VY=0, GROUNDED=1)

    def test_coins_require_vertical_overlap_and_use_independent_bits(self) -> None:
        body = self.start_level(PLAYER_X=36, PLAYER_Y=108)
        body += "        JSR check_coins\n" + snapshot(0, "COINS", "COIN_COUNT") + "\n"
        for index, (x, y) in enumerate([(108, 32), (108, 32), (70, 58), (36, 84)]):
            body += store(PLAYER_X=x, PLAYER_Y=y) + "\n        JSR check_coins\n"
            body += snapshot(2 + index * 2, "COINS", "COIN_COUNT") + "\n"
        memory = self.execute(body)
        self.assertEqual([memory[0x0300 + n] for n in range(10)], [0, 0, 4, 1, 4, 1, 6, 2, 7, 3])

    def test_enemy_overlap_is_detected_on_both_sides(self) -> None:
        for player_x in [60, 69]:
            with self.subTest(player_x=player_x):
                memory = self.execute(
                    self.start_level(PLAYER_X=player_x, PLAYER_Y=108,
                                     OLD_Y=108, PLAYER_VY=0, ENEMY_X=64,
                                     ENEMY_Y=112, ENEMY_ALIVE=1)
                    + "        JSR check_enemy\n"
                )
                self.assert_state(memory, STATE=2, LIVES=2)

    def test_separated_enemy_does_not_hurt_player(self) -> None:
        memory = self.execute(
            self.start_level(PLAYER_X=60, PLAYER_Y=82, OLD_Y=82, PLAYER_VY=0,
                             ENEMY_X=64, ENEMY_Y=112, ENEMY_ALIVE=1)
            + "        JSR check_enemy\n"
        )
        self.assert_state(memory, STATE=1, LIVES=3)

    def test_stomp_removes_enemy_and_bounces_player(self) -> None:
        memory = self.execute(
            self.start_level(PLAYER_X=64, PLAYER_Y=101, OLD_Y=98, PLAYER_VY=4,
                             GROUNDED=0, ENEMY_X=64, ENEMY_Y=112, ENEMY_ALIVE=1)
            + "        JSR check_enemy\n"
        )
        self.assert_state(memory, STATE=1, LIVES=3, ENEMY_ALIVE=0, GROUNDED=0)
        self.assertGreaterEqual(self.value(memory, "PLAYER_VY"), 128)

    def test_main_tick_can_retry_after_death(self) -> None:
        memory = self.execute(
            self.start_level(PLAYER_X=60, PLAYER_Y=108, OLD_Y=108, PLAYER_VY=0,
                             ENEMY_X=64, ENEMY_Y=112, ENEMY_ALIVE=1)
            + "        JSR check_enemy\n"
            + snapshot(0, "STATE", "LIVES")
            + store(PAD=0)
            + "\n        JSR main_tick\n"
            + store(PAD="BTN_A")
            + "\n        JSR main_tick\n"
        )
        self.assertEqual([memory[0x0300], memory[0x0301]], [2, 2])
        self.assert_state(memory, STATE=1, LIVES=2, PLAYER_Y=108, GROUNDED=1,
                          COINS=0, COIN_COUNT=0)

    def test_all_three_stages_require_coins_and_ground_exit_then_restart(self) -> None:
        body = self.start_level()
        for stage in range(3):
            body += store(COINS=3, COIN_COUNT=2, PLAYER_X=108, PLAYER_Y=108)
            body += "\n        JSR check_exit\n" + snapshot(stage * 6, "STATE") + "\n"
            body += store(COINS=7, COIN_COUNT=3, PLAYER_Y=30)
            body += "\n        JSR check_exit\n" + snapshot(stage * 6 + 1, "STATE") + "\n"
            body += store(PLAYER_Y=108)
            body += "\n        JSR check_exit\n" + snapshot(stage * 6 + 2, "STATE", "LEVEL") + "\n"
            body += store(PAD=0) + "\n        JSR main_tick\n"
            body += store(PAD="BTN_A") + "\n        JSR main_tick\n"
            body += snapshot(stage * 6 + 4, "STATE", "LEVEL") + "\n"
        body += store(PAD=0) + "\n        JSR main_tick\n"
        body += store(PAD="BTN_A") + "\n        JSR main_tick\n"
        memory = self.execute(body)
        self.assertEqual([memory[0x0300 + n] for n in range(18)],
                         [1, 1, 5, 0, 1, 1, 1, 1, 5, 1, 1, 2, 1, 1, 3, 2, 0, 0])
        self.assert_state(memory, STATE=1, LEVEL=0, COINS=0, COIN_COUNT=0, LIVES=3,
                          PLAYER_Y=108, GROUNDED=1)

    def draw_string(self, x: int, y: int, label: str = "test_string") -> str:
        return store(TEXT_X=x, TEXT_Y=y, TEXT_COLOR="WHITE") + f"""
        LDX #<{label}
        LDY #>{label}
        JSR draw_text
"""

    def pixels(self, memory: dict[int, int], x: int, y: int) -> list[int]:
        white = self.constants["WHITE"]
        return [sum((memory[0x4000 + (y + row) * 128 + x + col] == white) << (2 - col)
                    for col in range(3)) for row in range(5)]

    def test_text_draws_known_glyphs_and_advances_across_characters(self) -> None:
        memory = self.execute(
            self.draw_string(8, 20), data='test_string: .byte "AA A",0', peek=(0x4000, 4096)
        )
        self.assertEqual(self.pixels(memory, 8, 20), [2, 5, 7, 5, 5])
        self.assertEqual(self.pixels(memory, 12, 20), [2, 5, 7, 5, 5])
        self.assertEqual(self.pixels(memory, 16, 20), [0, 0, 0, 0, 0])
        self.assertEqual(self.pixels(memory, 20, 20), [2, 5, 7, 5, 5])

    def test_text_pointer_carries_when_string_crosses_a_page(self) -> None:
        body = """
        LDA #65
        STA $02FE
        STA $02FF
        STA $0300
        LDA #0
        STA $0301
""" + store(TEXT_X=8, TEXT_Y=20, TEXT_COLOR="WHITE") + """
        LDX #$FE
        LDY #$02
        JSR draw_text
"""
        memory = self.execute(body, peek=(0x4000, 4096))
        for x in [8, 12, 16]:
            self.assertEqual(self.pixels(memory, x, 20), [2, 5, 7, 5, 5])
        self.assertEqual(self.pixels(memory, 20, 20), [0, 0, 0, 0, 0])

    def test_text_unsupported_byte_uses_question_mark(self) -> None:
        memory = self.execute(
            self.draw_string(8, 20), data='test_string: .byte 127,63,0', peek=(0x4000, 4096)
        )
        self.assertEqual(self.pixels(memory, 8, 20), self.pixels(memory, 12, 20))
        self.assertTrue(any(self.pixels(memory, 8, 20)))

    def test_text_renders_all_digits_as_distinct_visible_glyphs(self) -> None:
        memory = self.execute(
            self.draw_string(8, 20), data='test_string: .byte "0123456789",0', peek=(0x4000, 4096)
        )
        glyphs = [tuple(self.pixels(memory, 8 + 4 * index, 20)) for index in range(10)]
        self.assertEqual(len(set(glyphs)), 10)
        self.assertTrue(all(any(glyph) for glyph in glyphs))

    def test_text_stops_at_screen_edge_instead_of_wrapping(self) -> None:
        memory = self.execute(
            self.draw_string(125, 20), data='test_string: .byte "AAA",0', peek=(0x4000, 4096)
        )
        self.assertEqual(self.pixels(memory, 125, 20), [2, 5, 7, 5, 5])
        for row in range(20, 27):
            for col in range(12):
                self.assertEqual(memory[0x4000 + row * 128 + col], 0)

    def test_rendering_does_not_overwrite_controller_port(self) -> None:
        memory = self.execute(
            "        JSR reset_game\n"
            + store(PAD=64)
            + "\n        JSR draw_menu\n        JSR read_input\n"
        )
        self.assert_state(memory, INPUT=64, PRESSED=64)


if __name__ == "__main__":
    unittest.main(verbosity=2)
