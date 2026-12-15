"""perf.py reads the hitch monitor's log and sample reports into the numbers it reports."""

import importlib.util
import sys
import unittest
from pathlib import Path

spec = importlib.util.spec_from_file_location("perf", Path(__file__).with_name("perf.py"))
perf = importlib.util.module_from_spec(spec)
sys.modules["perf"] = perf
spec.loader.exec_module(perf)

seed_spec = importlib.util.spec_from_file_location(
    "seed_large_fixtures", Path(__file__).parents[1] / "seed-large-fixtures.py"
)
seed = importlib.util.module_from_spec(seed_spec)
seed_spec.loader.exec_module(seed)

breakdown_spec = importlib.util.spec_from_file_location(
    "sample_breakdown", Path(__file__).with_name("sample-breakdown.py")
)
breakdown = importlib.util.module_from_spec(breakdown_spec)
breakdown_spec.loader.exec_module(breakdown)

LOG = """# start 900
# alive 1000
1000 50.0
1100 20.0
1200 150.0
# alive 1400
3000 40.0
# alive 4200
"""


class LogTests(unittest.TestCase):
    def test_counts_waits_inside_the_window(self):
        numbers = perf.parse_log(LOG, 1000, 2000).numbers
        self.assertEqual(numbers["hitches"], 2)
        self.assertEqual(numbers["hangs"], 1)
        self.assertEqual(numbers["worst_ms"], 150.0)
        self.assertEqual(numbers["blocked_ms"], 200.0)

    def test_settles_at_the_last_hitch_before_a_quiet_second(self):
        self.assertEqual(perf.settle_time(LOG, 1000), 350.0)
        self.assertEqual(perf.quiet_since(LOG, 1000), 4200 - 1350)

    def test_an_open_stall_is_not_quiet(self):
        self.assertEqual(perf.quiet_since(LOG + "# stalled 4300\n", 1000), 0.0)

    def test_only_the_running_app_lines_count(self):
        earlier = "# start 1\n1000 500.0\n"
        self.assertEqual(perf.parse_log(earlier + LOG, 1000, 2000).numbers["worst_ms"], 150.0)


FRAMES = """# start 900
# frames 1000 0 16.67
# frames 1250 15 16.67
1300 50.0
# frames 1500 12 16.67
1600 25.0
# frames 1750 15 16.67
# frames 2000 15 16.67
"""


class FrameTests(unittest.TestCase):
    def test_counts_frames_and_long_ones_inside_the_window(self):
        numbers = perf.parse_frames(FRAMES, 1000, 2000).numbers
        # The windows ending at 1250 through 2000: 57 frames over a second.
        self.assertEqual(numbers["fps"], 57)
        self.assertEqual(numbers["long_frames"], 2)
        self.assertEqual(numbers["dropped"], 2)
        self.assertAlmostEqual(numbers["hitch_ms_per_s"], 50 + 25 - 2 * 16.67)
        self.assertEqual(numbers["worst_frame_ms"], 50.0)

    def test_fps_uses_elapsed_time_between_complete_reports(self):
        reports = """# start 900
# frames 920 0 8.33
# frames 1220 36 8.33
# frames 1520 36 8.33
# frames 1795 33 8.33
# frames 2095 36 8.33
"""
        frames = perf.parse_frames(reports, 1000, 2000)
        self.assertEqual(frames.frames, 69)
        self.assertAlmostEqual(frames.counted_seconds, 0.575)
        self.assertAlmostEqual(frames.numbers["fps"], 120)

    def test_driver_steps_take_their_frames(self):
        self.assertAlmostEqual(perf.step_seconds("scroll 0.5 0.5 -60 59"), 1.0)
        self.assertAlmostEqual(perf.step_seconds("wait 700"), 0.7)
        self.assertAlmostEqual(perf.step_seconds("resize 10 10 30"), 0.5)
        # 8 gesture frames, 143 tail frames from 60 pt down to half a point, the end, a report.
        self.assertAlmostEqual(perf.step_seconds("swipe 0.5 0.5 60 8"), 153 / 60)

    def test_reads_the_scrolls_inside_the_window(self):
        text = "# start 900\n# scrolled 1500 6196 880 11277\n# frames 1750 15 16.67\n"
        self.assertEqual(perf.scrolled(text, 1000, 2000), [(6196.0, 880.0, 11277.0)])
        self.assertEqual(perf.scrolled(text, 1600, 2000), [])

    def test_reads_where_the_reader_is_inside_the_window(self):
        text = (
            "# start 900\n# offset 1200 5000.0 9000.0 800.0\n# offset 2400 4990.5 9010.0 800.0\n"
        )
        self.assertEqual(perf.offsets(text, 1000, 2000), [(5000.0, 9000.0, 800.0)])
        self.assertEqual(len(perf.offsets(text, 1000, 3000)), 2)

    def test_the_mid_transcript_toggles_scroll_up_first(self):
        self.assertEqual(perf.SCENARIOS["sidebar-toggles-mid"], perf.SCENARIOS["sidebar-toggles"])
        self.assertIn("sidebar-toggles-mid", perf.PREPARE)
        self.assertNotIn("sidebar-toggles", perf.PREPARE)


BUSY = """# start 900
1000.0 2.00
1100.0 9.00
1200.5 20.00
1300.0 4.00
2500.0 30.00
"""


class BusyTests(unittest.TestCase):
    def test_counts_run_loop_passes_over_a_frame(self):
        numbers = perf.parse_busy(BUSY, 1000, 2000).numbers
        self.assertEqual(numbers["passes"], 4)
        self.assertEqual(numbers["busy_ms"], 35.0)
        self.assertEqual(numbers["over_8ms"], 2)
        self.assertEqual(numbers["over_8ms_pct"], 50.0)
        self.assertEqual(numbers["over_16ms"], 1)
        self.assertEqual(numbers["p50_ms"], 9.0)
        self.assertEqual(numbers["max_ms"], 20.0)

    def test_the_timeline_lists_the_passes_a_120hz_frame_misses(self):
        passes = perf.busy_passes(BUSY, 1000, 2000)
        self.assertEqual(passes[1], (1100.0, 9.0))
        self.assertEqual(perf.pass_timeline(passes, 1000), "+100:9.0 +200:20.0")

    def test_an_empty_window_has_no_passes(self):
        numbers = perf.parse_busy(BUSY, 3000, 4000).numbers
        self.assertEqual(numbers["max_ms"], 0.0)
        self.assertEqual(numbers["over_8ms_pct"], 0.0)


class VariantTests(unittest.TestCase):
    def test_a_variant_is_a_name_and_its_launch_arguments(self):
        variant = perf.Variant.parse("textkit=-omnigent:message-text-surface textkit")
        self.assertEqual(variant.name, "textkit")
        self.assertEqual(variant.args, ["-omnigent:message-text-surface", "textkit"])
        self.assertEqual(perf.Variant.parse("base=").args, [])

    def test_a_variant_needs_a_name_and_an_equals_sign(self):
        for text in ("textkit", "=-a b"):
            with self.assertRaises(ValueError):
                perf.Variant.parse(text)


class SampleTests(unittest.TestCase):
    REPORT = """Call graph:
    10 Thread_1   DispatchQueue_1: com.apple.main-thread  (serial)
    + 10 start  (in dyld) + 1  [0x1]
    +   6 mach_msg2_trap  (in libsystem_kernel.dylib) + 8  [0x2]
    +   4 Layout  (in SwiftUI) + 1  [0x3]
    +     4 measure  (in SwiftUI) + 1  [0x4]
    3 Thread_2
"""

    def test_busy_main_thread_samples_exclude_waits(self):
        self.assertEqual(perf.main_thread_busy(self.REPORT), (4, 10))

    BREAKDOWN = """Call graph:
    10 Thread_1   DispatchQueue_1: com.apple.main-thread  (serial)
    + 10 main  (in Omnigent) + 1  [0x1]
    +   3 mach_msg2_trap  (in libsystem_kernel.dylib) + 8  [0x2]
    +   4 CA::Layer::display_if_needed(CA::Transaction*)  (in QuartzCore) + 1  [0x3]
    +   ! 3 CTLineCreateWithAttributedString  (in CoreText) + 1  [0x4]
    +   3 NSHostingView.layout()  (in SwiftUI) + 1  [0x5]
    +     2 SelectionOverlay.updateNSView(_:context:)  (in SwiftUI) + 1  [0x6]
    +     1 CTLineCreateWithAttributedString  (in CoreText) + 1  [0x7]
    3 Thread_2
"""

    def test_breakdown_files_each_sample_under_the_first_category_its_stack_matches(self):
        found = {}
        for stack, count in breakdown.stacks(breakdown.main_thread(self.BREAKDOWN)).items():
            name, _ = breakdown.category(stack)
            found[name] = found.get(name, 0) + count
        self.assertEqual(
            found,
            {
                "waiting": 3,
                # Typesetting inside drawing is drawing; outside it, text layout.
                "drawing layer contents (text drawn and typeset again)": 4,
                "AppKit views per text (selection overlays, link areas)": 2,
                "text layout and typesetting": 1,
            },
        )


class ScrollBenchTests(unittest.TestCase):
    def test_each_run_launches_every_list_in_turn(self):
        self.assertEqual(
            perf.bench_order(["a", "b"], 2, ["table+raster", "table+textkit"]),
            [
                ("a", "table+raster"),
                ("a", "table+textkit"),
                ("a", "table+raster"),
                ("a", "table+textkit"),
                ("b", "table+raster"),
                ("b", "table+textkit"),
                ("b", "table+raster"),
                ("b", "table+textkit"),
            ],
        )

    def test_fresh_state_overrides_the_native_server_window_frame(self):
        args = perf.FRESH_STATE_ARGS
        frames = [arg for arg in args if arg.startswith("-NSWindow Frame ")]
        self.assertEqual(frames, ["-NSWindow Frame OmnigentServerWindow"])
        self.assertEqual(args[args.index(frames[0]) + 1], "0 0 1440 900 0 0 1440 900 ")

    def test_default_table_keeps_the_apps_settings(self):
        self.assertEqual(perf.list_args("table"), [])
        self.assertEqual(perf.list_args(None), [])

    def test_rich_chat_surfaces_override_stored_rendering(self):
        for surface in ("raster", "textkit"):
            self.assertEqual(
                perf.list_args(f"table+{surface}"),
                [
                    "-omnigent:transcript-style",
                    "chat",
                    "-omnigent:chat-output-rendering",
                    "rich",
                    "-omnigent:message-text-surface",
                    surface,
                ],
            )

    def test_table_extras_select_the_surface_they_apply_to(self):
        self.assertEqual(
            perf.list_args("table+full+oneworker", "chat"),
            [
                *perf.list_args("table+textkit", "chat"),
                "-omnigent:message-text-viewport",
                "full",
                "-omnigent:message-text-prewarm-workers",
                "1",
            ],
        )
        self.assertEqual(
            perf.list_args("table+chromeviews"),
            [*perf.list_args("table+raster"), "-omnigent:message-text-chrome", "views"],
        )

    def test_removed_and_incompatible_choices_fail_before_the_bench(self):
        for preset in (
            "stack",
            "table+hosted",
            "table+fitted",
            "table+clihosted",
            "table+unknown",
        ):
            with self.subTest(preset=preset), self.assertRaisesRegex(ValueError, "removed"):
                perf.list_args(preset)
        for preset in ("table+raster+textkit", "table+raster+full", "table+textkit+chromeviews"):
            with self.subTest(preset=preset), self.assertRaisesRegex(ValueError, "incompatible"):
                perf.list_args(preset)
        with self.assertRaisesRegex(ValueError, "--style chat"):
            perf.bench_variants(["table+textkit"], [], "cli")

    def test_every_list_runs_with_every_variant(self):
        launched = perf.bench_variants(
            ["table+raster", "table+textkit"],
            [perf.Variant("base", []), perf.Variant("big", ["-a", "b"])],
        )
        raster = perf.list_args("table+raster")
        textkit = perf.list_args("table+textkit")
        self.assertEqual(
            [(variant.name, variant.args) for variant in launched],
            [
                ("table+raster-base", raster),
                ("table+raster-big", [*raster, "-a", "b"]),
                ("table+textkit-base", textkit),
                ("table+textkit-big", [*textkit, "-a", "b"]),
            ],
        )
        self.assertEqual(perf.bench_variants([], []), [perf.Variant("", [])])
        self.assertEqual([v.name for v in perf.bench_variants(["table"], [])], ["table"])


class SessionTests(unittest.TestCase):
    def test_long_session_ids_match_the_seed(self):
        plans = seed.plan_sessions(0, 2, 500)
        self.assertEqual(
            [perf.long_session(0), perf.long_session(1)], [p.session_id for p in plans]
        )

    def test_the_first_answer_link_names_the_seeded_response(self):
        session = perf.long_session(0)
        self.assertTrue(
            perf.first_answer_link(session).endswith(
                f"/c/{session}?message=resp_{seed.fixed_id(session, 'resp', 1)}"
            )
        )


if __name__ == "__main__":
    unittest.main()
