#!/usr/bin/env python3
"""Timed scenarios for the Mac app against the local API, for before/after numbers."""

from __future__ import annotations

import argparse
import hashlib
import json
import os
import re
import statistics
import subprocess
import tempfile
import time
import urllib.request
import uuid
from dataclasses import dataclass
from pathlib import Path
from typing import TypeVar

HERE = Path(__file__).resolve().parent
CACHE = Path(os.environ.get("TMPDIR", tempfile.gettempdir())) / "omnigent-perf"
LOG, FRAMES, DRIVE, BUSY = (
    CACHE / "hitches.log",
    CACHE / "frames.log",
    CACHE / "drive.txt",
    CACHE / "busy.log",
)
SERVER = "http://127.0.0.1:6767"
HITCH_MS, HANG_MS = 33.0, 100.0
LAUNCH_ARGS: list[str] = []
PRINT_PASSES = False
FRESH_STATE_ARGS = [
    "-desktop.defaultServerURL",
    SERVER,
    "-OmnigentNoNotificationPrompt",
    "YES",
    "-omnigent:default-workspace-panel",
    "collapsed",
    "-desktop.localServer.cliPath",
    "/var/empty/no-omnigent-cli",
    "-desktop.localServer.dataDirectory",
    "/var/empty/no-omnigent-data",
    "-NSWindow Frame OmnigentServerWindow",
    "0 0 1440 900 0 0 1440 900 ",
]
FRAME_120_MS, FRAME_60_MS = 1000 / 120, 1000 / 60


@dataclass
class Hitches:
    waits: list[float]

    @property
    def numbers(self) -> dict[str, float]:
        hitches = [w for w in self.waits if w >= HITCH_MS]
        return {
            "hitches": len(hitches),
            "hangs": sum(w >= HANG_MS for w in self.waits),
            "worst_ms": max(self.waits, default=0.0),
            "blocked_ms": sum(hitches),
        }

    @property
    def summary(self) -> str:
        n = self.numbers
        return (
            f"hitches(>={HITCH_MS:.0f}ms)={n['hitches']:.0f} "
            f"hangs(>={HANG_MS:.0f}ms)={n['hangs']:.0f} "
            f"worst={n['worst_ms']:.0f}ms blocked={n['blocked_ms']:.0f}ms"
        )


def current(text: str) -> list[str]:
    """Lines written by the latest app run (after the last '# start')."""
    lines = text.splitlines()
    starts = [i for i, line in enumerate(lines) if line.startswith("# start")]
    return [line for line in lines[starts[-1] if starts else 0 :] if line.strip()]


def _window_pairs(text: str, start_ms: float, end_ms: float) -> list[tuple[float, float]]:
    pairs = []
    for line in current(text):
        if line.startswith("#"):
            continue
        began, value = map(float, line.split())
        if start_ms <= began < end_ms:
            pairs.append((began, value))
    return pairs


def _tagged_triples(
    text: str, prefix: str, start_ms: float, end_ms: float
) -> list[tuple[float, float, float]]:
    found = []
    for line in current(text):
        if line.startswith(prefix):
            stamp, a, b, c = map(float, line.split()[2:6])
            if start_ms <= stamp < end_ms:
                found.append((a, b, c))
    return found


def parse_log(text: str, start_ms: float, end_ms: float) -> Hitches:
    return Hitches([wait for _, wait in _window_pairs(text, start_ms, end_ms)])


@dataclass
class Frames:
    seconds: float
    frames: int
    period_ms: float
    long: list[float]
    counted_seconds: float = 0.0

    @property
    def numbers(self) -> dict[str, float]:
        period = self.period_ms or FRAME_60_MS
        dropped = sum(max(0, round(iv / period) - 1) for iv in self.long)
        hitch = sum(iv - period for iv in self.long)
        return {
            "fps": self.frames / self.counted_seconds if self.counted_seconds else 0.0,
            "long_frames": len(self.long),
            "over_16ms": sum(iv > FRAME_60_MS for iv in self.long),
            "dropped": dropped,
            "hitch_ms_per_s": hitch / self.seconds if self.seconds else 0.0,
            "worst_frame_ms": max(self.long, default=period),
        }

    @property
    def summary(self) -> str:
        n = self.numbers
        return (
            f"{n['fps']:.0f} fps at {1000 / (self.period_ms or FRAME_60_MS):.0f} Hz, "
            f"long frames {n['long_frames']:.0f} (>16.7ms {n['over_16ms']:.0f}), "
            f"dropped {n['dropped']:.0f}, hitch {n['hitch_ms_per_s']:.0f} ms/s, "
            f"worst frame {n['worst_frame_ms']:.0f}ms"
        )


def parse_frames(text: str, start_ms: float, end_ms: float) -> Frames:
    frames, counted_ms, period, long, prev = 0, 0.0, 0.0, [], None
    for line in current(text):
        parts = line.split()
        if line.startswith("# frames"):
            stamp = float(parts[2])
            if prev is not None and start_ms <= prev < stamp <= end_ms:
                frames += int(parts[3])
                counted_ms += stamp - prev
                period = float(parts[4])
            prev = stamp
        elif not line.startswith("#"):
            stamp, interval = float(parts[0]), float(parts[1])
            if start_ms <= stamp < end_ms:
                long.append(interval)
    return Frames((end_ms - start_ms) / 1000, frames, period, long, counted_ms / 1000)


@dataclass
class Busy:
    passes: list[float]

    @property
    def numbers(self) -> dict[str, float]:
        ordered = sorted(self.passes)

        def pct(s: float) -> float:
            return ordered[min(len(ordered) - 1, int(s * len(ordered)))] if ordered else 0.0

        over8 = [b for b in ordered if b > FRAME_120_MS]
        return {
            "busy_ms": sum(ordered),
            "passes": len(ordered),
            "over_8ms": len(over8),
            "over_8ms_pct": 100 * len(over8) / max(len(ordered), 1),
            "over_8ms_ms": sum(over8),
            "over_16ms": sum(b > FRAME_60_MS for b in ordered),
            "p50_ms": pct(0.5),
            "p90_ms": pct(0.9),
            "p99_ms": pct(0.99),
            "max_ms": ordered[-1] if ordered else 0.0,
        }

    @property
    def summary(self) -> str:
        n = self.numbers
        return (
            f"run-loop passes >=1ms {n['passes']:.0f} ({n['busy_ms']:.0f}ms), "
            f">8.3ms {n['over_8ms']:.0f} ({n['over_8ms_ms']:.0f}ms), "
            f">16.7ms {n['over_16ms']:.0f}, "
            f"p50 {n['p50_ms']:.1f} p90 {n['p90_ms']:.1f} p99 {n['p99_ms']:.1f} "
            f"max {n['max_ms']:.1f}ms"
        )


def busy_passes(text: str, start_ms: float, end_ms: float) -> list[tuple[float, float]]:
    return _window_pairs(text, start_ms, end_ms)


def parse_busy(text: str, start_ms: float, end_ms: float) -> Busy:
    return Busy([busy for _, busy in busy_passes(text, start_ms, end_ms)])


def pass_timeline(passes: list[tuple[float, float]], start_ms: float) -> str:
    return " ".join(f"+{b - start_ms:.0f}:{d:.1f}" for b, d in passes if d > FRAME_120_MS)


def scrolled(text: str, start_ms: float, end_ms: float) -> list[tuple[float, float, float]]:
    return _tagged_triples(text, "# scrolled", start_ms, end_ms)


def offsets(text: str, start_ms: float, end_ms: float) -> list[tuple[float, float, float]]:
    return _tagged_triples(text, "# offset", start_ms, end_ms)


def settle_time(text: str, start_ms: float, quiet_ms: float = 1000.0) -> float:
    ends = []
    for line in current(text):
        if line.startswith("#"):
            continue
        began, wait = map(float, line.split())
        if began >= start_ms and wait >= HITCH_MS:
            ends.append((began, began + wait))
    settled = start_ms
    for began, end in sorted(ends):
        if began - settled > quiet_ms:
            break
        settled = max(settled, end)
    return settled - start_ms


def main_thread_busy(sample_text: str) -> tuple[int, int]:
    lines = sample_text.split("\n")
    start = next(
        i
        for i, line in enumerate(lines)
        if re.match(r"^    \d+ Thread_\d+.*Main Thread", line) or "com.apple.main-thread" in line
    )
    end = next(
        (i for i in range(start + 1, len(lines)) if re.match(r"^    \d+ Thread_", lines[i])),
        len(lines),
    )
    pattern = re.compile(r"^([ +!:|]*)(\d+) (.+)")
    parsed = [(len(m[1]), int(m[2]), m[3]) for m in map(pattern.match, lines[start:end]) if m]
    total = parsed[0][1]
    waits = ("mach_msg2_trap", "__psynch_cvwait", "__ulock_wait", "__semwait")
    waiting = sum(
        count
        for i, (depth, count, name) in enumerate(parsed)
        if (i + 1 == len(parsed) or parsed[i + 1][0] <= depth) and any(w in name for w in waits)
    )
    return total - waiting, total


def build_tools() -> tuple[str, Path]:
    CACHE.mkdir(parents=True, exist_ok=True)
    dylib, probe, typist, driver = (
        CACHE / "hitch-monitor.dylib",
        CACHE / "window-probe",
        CACHE / "typist.dylib",
        CACHE / "driver.dylib",
    )
    builds = {
        dylib: ["clang", "-dynamiclib", "-O2", "-o", dylib, HERE / "hitch-monitor.c"],
        typist: [
            "clang",
            "-dynamiclib",
            "-fobjc-arc",
            "-O2",
            "-framework",
            "AppKit",
            "-o",
            typist,
            HERE / "typist.m",
        ],
        driver: [
            "clang",
            "-dynamiclib",
            "-fobjc-arc",
            "-O2",
            "-framework",
            "AppKit",
            "-framework",
            "QuartzCore",
            "-o",
            driver,
            HERE / "driver.m",
        ],
        probe: [
            "clang",
            "-O2",
            "-framework",
            "CoreGraphics",
            "-framework",
            "CoreFoundation",
            "-o",
            probe,
            HERE / "window-probe.c",
        ],
    }
    for out, cmd in builds.items():
        if not out.exists() or out.stat().st_mtime < cmd[-1].stat().st_mtime:
            subprocess.run(cmd, check=True)
    return f"{dylib}:{typist}:{driver}", probe


def app_pid(app: Path) -> int | None:
    out = subprocess.run(
        ["pgrep", "-f", f"{app}/Contents/MacOS/"], capture_output=True, text=True
    ).stdout
    pids = [int(p) for p in out.split()]
    return pids[0] if pids else None


def main_cpu_ms(pid: int) -> float:
    row = (
        subprocess.run(["ps", "-M", "-p", str(pid)], capture_output=True, text=True, check=True)
        .stdout.splitlines()[1]
        .split()
    )
    return sum(
        (int(m) * 60 + float(s)) * 1000 for f in (row[6], row[7]) for m, s in [f.split(":")]
    )


def now_ms() -> float:
    return time.time() * 1000


def quiet_since(text: str, start_ms: float) -> float:
    lines = current(text)
    alive = [float(line.split()[2]) for line in lines if line.startswith("# alive")]
    if not alive or lines[-1].startswith("# stalled"):
        return 0.0
    return alive[-1] - (start_ms + settle_time(text, start_ms))


def wait_settled(start_ms: float, limit_s: float = 60.0) -> float:
    deadline = time.time() + limit_s
    while time.time() < deadline:
        time.sleep(0.25)
        text = LOG.read_text()
        if quiet_since(text, start_ms) > 1000:
            return settle_time(text, start_ms)
    return settle_time(LOG.read_text(), start_ms)


def sample(pid: int, seconds: int, name: str) -> str:
    path = CACHE / f"{name}.sample.txt"
    subprocess.run(
        ["sample", str(pid), str(seconds), "-file", path], capture_output=True, check=True
    )
    busy, total = main_thread_busy(path.read_text())
    pct = 100 * busy / max(total, 1)
    print(f"  main thread on CPU: {pct:.0f}% ({busy}/{total} samples), report {path}")
    return str(path)


def saved_tabs() -> dict:
    tab_id, window_id = str(uuid.uuid4()).upper(), str(uuid.uuid4()).upper()
    record = {
        "closed": [],
        "selectedID": tab_id,
        "tabs": [{"content": {"newTab": {}}, "id": tab_id, "isPinned": False}],
        "launch": str(uuid.uuid4()).upper(),
        "window": window_id,
        "savedAt": time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime()),
    }
    return {"server": SERVER, "version": 1, "windows": [record]}


def tabs_file(bundle_id: str) -> Path:
    key = hashlib.sha256(f"{SERVER}\nlocal".encode()).digest()[:12].hex()
    return CACHE / "tabs" / bundle_id / f"{key}.json"


def launch(app: Path, session_id: str | None, extra: list[str] | None = None) -> dict[str, float]:
    libraries, probe = build_tools()
    quit_app(app)
    bundle_id = subprocess.run(
        [
            "/usr/libexec/PlistBuddy",
            "-c",
            "Print :CFBundleIdentifier",
            app / "Contents/Info.plist",
        ],
        capture_output=True,
        text=True,
        check=True,
    ).stdout.strip()
    tabs = tabs_file(bundle_id)
    tabs.parent.mkdir(parents=True, exist_ok=True)
    seed = json.dumps(saved_tabs())
    tabs.write_text(seed)
    legacy_key = hashlib.sha256(SERVER.lower().encode()).digest()[:12].hex()
    tabs.with_name(f"{legacy_key}.json").write_text(seed)
    for path in (LOG, FRAMES, BUSY):
        path.write_text("")
    start = now_ms()
    target = (
        f"omnigent://127.0.0.1:6767/c/{session_id}" if session_id else "omnigent://127.0.0.1:6767"
    )
    subprocess.run(
        [
            "open",
            "-a",
            app,
            "-o",
            CACHE / "stdout.log",
            "--env",
            f"DYLD_INSERT_LIBRARIES={libraries}",
            "--env",
            f"OMNIGENT_HITCH_LOG={LOG}",
            "--env",
            f"OMNIGENT_FRAME_LOG={FRAMES}",
            "--env",
            f"OMNIGENT_DRIVE_FILE={DRIVE}",
            "--env",
            f"OMNIGENT_BUSY_LOG={BUSY}",
            "--args",
            "-ApplePersistenceIgnoreState",
            "YES",
            "-OmnigentTabsDirectory",
            str(tabs.parent),
            *LAUNCH_ARGS,
            *(extra or []),
        ],
        check=True,
    )
    while (pid := app_pid(app)) is None:
        time.sleep(0.005)
    shown = float(
        subprocess.run([probe, str(pid)], capture_output=True, text=True, check=True).stdout
    )
    subprocess.run(["open", "-a", app, target], check=True)
    settled = wait_settled(start)
    cpu = main_cpu_ms(pid)
    hitches = parse_log(LOG.read_text(), start, start + settled + 1)
    print(
        f"launch: first window {shown - start:.0f}ms, settled {settled:.0f}ms, "
        f"main thread CPU {cpu:.0f}ms; {hitches.summary}"
    )
    return {
        "window_ms": shown - start,
        "settled_ms": settled,
        "main_cpu_ms": cpu,
        **hitches.numbers,
    }


def quit_app(app: Path) -> None:
    deadline = time.time() + 10
    while (pid := app_pid(app)) is not None:
        subprocess.run(
            ["kill", "-TERM" if time.time() < deadline else "-KILL", str(pid)], capture_output=True
        )
        time.sleep(0.5)


def long_session(index: int) -> str:
    return hashlib.sha256(f"perf-long/{index}".encode()).hexdigest()[:32]


def first_answer_link(session: str) -> str:
    response = "resp_" + hashlib.sha256(f"{session}/resp/1".encode()).hexdigest()[:32]
    return f"omnigent://127.0.0.1:6767/c/{session}?message={response}"


def require_monitored(app: Path) -> int:
    pid = app_pid(app)
    if pid is None or not LOG.exists():
        raise SystemExit("Start the app with `perf.py launch` first.")
    return pid


def open_session(app: Path, session_id: str, sample_seconds: int = 0) -> dict[str, float]:
    pid = require_monitored(app)
    wait_settled(now_ms())
    cpu, start = main_cpu_ms(pid), now_ms()
    subprocess.run(["open", "-a", app, f"omnigent://127.0.0.1:6767/c/{session_id}"], check=True)
    if sample_seconds:
        sample(pid, sample_seconds, f"open-{session_id[:8]}")
    settled = wait_settled(start)
    cpu = main_cpu_ms(pid) - cpu
    hitches = parse_log(LOG.read_text(), start, start + settled + 1)
    frames = parse_frames(FRAMES.read_text(), start, start + settled + 1)
    print(
        f"open {session_id[:8]}: settled {settled:.0f}ms, "
        f"main thread CPU {cpu:.0f}ms; {hitches.summary}; {frames.summary}"
    )
    return {"settled_ms": settled, "main_cpu_ms": cpu, **hitches.numbers, **frames.numbers}


def stream(app: Path, session_id: str, seconds: int, sampled: bool = False) -> dict[str, float]:
    pid = require_monitored(app)
    body = {
        "type": "message",
        "data": {
            "role": "user",
            "content": [{"type": "input_text", "text": "Stream a long reply for the perf check."}],
        },
    }
    request = urllib.request.Request(
        f"{SERVER}/v1/sessions/{session_id}/events",
        method="POST",
        data=json.dumps(body).encode(),
        headers={"Content-Type": "application/json"},
    )
    wait_settled(now_ms())
    cpu, start = main_cpu_ms(pid), now_ms()
    urllib.request.urlopen(request, timeout=30).read()
    sample(pid, seconds, f"stream-{session_id[:8]}") if sampled else time.sleep(seconds)
    end = now_ms()
    hitches, frames, cpu = (
        parse_log(LOG.read_text(), start, end),
        parse_frames(FRAMES.read_text(), start, end),
        main_cpu_ms(pid) - cpu,
    )
    print(
        f"stream {session_id[:8]} ({seconds}s): "
        f"main thread CPU {cpu:.0f}ms; {hitches.summary}; {frames.summary}"
    )
    wait_settled(now_ms())
    return {"main_cpu_ms": cpu, **hitches.numbers, **frames.numbers}


def type_burst(app: Path, sampled: bool = False, count: int = 20) -> dict[str, float]:
    pid = require_monitored(app)
    wait_settled(now_ms())
    cpu, start = main_cpu_ms(pid), now_ms()
    subprocess.run(["kill", "-USR1", str(pid)], check=True)
    seconds = 0.3 + 0.08 * 2 * count + 0.5
    sample(pid, max(1, round(seconds)), "type") if sampled else time.sleep(seconds)
    wait_settled(now_ms())
    end = now_ms()
    hitches, frames, cpu = (
        parse_log(LOG.read_text(), start, end),
        parse_frames(FRAMES.read_text(), start, end),
        main_cpu_ms(pid) - cpu,
    )
    print(
        f"type {count} characters, then delete: "
        f"main thread CPU {cpu:.0f}ms; {hitches.summary}; {frames.summary}"
    )
    return {"main_cpu_ms": cpu, **hitches.numbers, **frames.numbers}


SIDEBAR_TOGGLES = ["offset 0.6 0.5", *["key s ct", "wait 900"] * 6, "offset 0.6 0.5"]
SCENARIOS = {
    "scroll-transcript": ["scroll 0.6 0.5 -60 90", "scroll 0.6 0.5 60 90"],
    "scroll-transcript-up": ["scroll 0.6 0.5 60 90", "scroll 0.6 0.5 -60 90"],
    "scroll-transcript-fast": ["scroll 0.6 0.5 150 60", "scroll 0.6 0.5 -150 60"],
    "scroll-loaded": ["scroll 0.6 0.5 -60 90", "scroll 0.6 0.5 60 90"],
    "swipe-transcript": [*["swipe 0.6 0.5 60 8"] * 3, *["swipe 0.6 0.5 -60 8"] * 3],
    "jiggle-transcript": ["scroll 0.6 0.5 30 2", "scroll 0.6 0.5 -30 2"] * 60,
    "count-views": ["views 0.6 0.5"],
    "scroll-sidebar": ["scroll 0.08 0.6 -60 90", "scroll 0.08 0.6 60 90"],
    "toggle-sidebar": ["key s ct", "wait 700", "key s ct"],
    "sidebar-toggles": SIDEBAR_TOGGLES,
    "sidebar-toggles-mid": SIDEBAR_TOGGLES,
    "toggle-panel": ["key ] co", "wait 900", "key ] co"],
    "resize": ["resize -320 -160 30", "resize 320 160 30"],
    "palette": ["key k c", "wait 700", "key esc"],
    "new-session": ["key n c"],
    "settings": ["key , c", "wait 1500", "key w c"],
    "search": [
        "key s co",
        "wait 300",
        *[f"key {c}" for c in "perf"],
        "wait 150",
        *["key del"] * 4,
        "wait 300",
        "key esc",
    ],
}
SETUPS = {"scroll-loaded": first_answer_link}
PREPARE = {"sidebar-toggles-mid": ["scroll 0.6 0.5 60 60"]}


def prepare(app: Path, name: str) -> None:
    if name in SETUPS:
        open_link(app, SETUPS[name](long_session(0)))
    steps = PREPARE.get(name)
    if not steps:
        return
    pid = require_monitored(app)
    wait_settled(now_ms())
    DRIVE.write_text("\n".join(steps) + "\n")
    start = now_ms()
    subprocess.run(["kill", "-USR2", str(pid)], check=True)
    time.sleep(0.5 + sum(step_seconds(s) for s in steps))
    print(f"prepare {name}: settled {wait_settled(start):.0f}ms")


def drive(app: Path, name: str, steps: list[str], sampled: bool = False) -> dict[str, float]:
    pid = require_monitored(app)
    wait_settled(now_ms())
    DRIVE.write_text("\n".join(steps) + "\n")
    cpu, start = main_cpu_ms(pid), now_ms()
    subprocess.run(["kill", "-USR2", str(pid)], check=True)
    seconds = 0.5 + sum(step_seconds(s) for s in steps)
    sample(pid, max(1, round(seconds)), name) if sampled else time.sleep(seconds)
    end = max(now_ms(), start + wait_settled(start))
    hitches = parse_log(LOG.read_text(), start, end)
    frame_text = FRAMES.read_text()
    frames = parse_frames(frame_text, start, end)
    passes = busy_passes(BUSY.read_text(), start, end) if BUSY.exists() else []
    busy, cpu = Busy([length for _, length in passes]), main_cpu_ms(pid) - cpu
    moves = scrolled(frame_text, start, end)
    distance = sum(abs(to - frm) for frm, to, _ in moves)
    move_note = (
        f", {moves[0][0]:.0f} -> {moves[0][1]:.0f} first, "
        f"ends at {moves[-1][1]:.0f} of {moves[-1][2]:.0f}"
        if moves
        else ""
    )
    print(
        f"{name}: main thread CPU {cpu:.0f}ms; {hitches.summary}; {frames.summary}; "
        f"{busy.summary}; scrolled {distance:.0f}pt in {len(moves)} moves{move_note}"
    )
    for line in current(frame_text):
        if line.startswith("# views") and start <= float(line.split()[2]) < end:
            print(f"  views in the transcript: {' '.join(line.split()[3:])}")
    if PRINT_PASSES:
        print(f"  passes over 8.3ms: {pass_timeline(passes, start)}")
    places = offsets(frame_text, start, end)
    if places:
        print(
            "  reader at "
            + ", then ".join(
                f"{off:.0f} of {h:.0f} ({h - vp - off:.0f} above the end)" for off, h, vp in places
            )
        )
    return {
        "main_cpu_ms": cpu,
        **hitches.numbers,
        **frames.numbers,
        **busy.numbers,
        "scrolled_pt": distance,
    }


def step_seconds(step: str) -> float:
    parts, frame = step.split(), 1 / 60
    if parts[0] == "wait":
        return float(parts[1]) / 1000
    if parts[0] == "scroll":
        return frame * (int(parts[4]) + 1)
    if parts[0] == "swipe":
        speed, momentum = abs(float(parts[3])), 0
        while speed >= 0.5:
            speed, momentum = speed * 0.967, momentum + 1
        return frame * (int(parts[4]) + momentum + 2)
    if parts[0] == "resize":
        return frame * int(parts[3])
    return 0.05


def idle(app: Path, seconds: int, sampled: bool) -> None:
    pid = require_monitored(app)
    start = now_ms()
    sample(pid, seconds, "idle") if sampled else time.sleep(seconds)
    print(f"idle ({seconds}s): {parse_log(LOG.read_text(), start, now_ms()).summary}")


def suite(app: Path, runs: int, sessions: list[str]) -> None:
    results: dict[str, list[dict[str, float]]] = {}
    for _ in range(runs):
        results.setdefault("launch", []).append(launch(app, None))
        results.setdefault("open long", []).append(open_session(app, sessions[0]))
        results.setdefault("open second", []).append(open_session(app, sessions[1]))
        results.setdefault("switch tab", []).append(open_session(app, sessions[0]))
        results.setdefault("type", []).append(type_burst(app))
        results.setdefault("stream", []).append(stream(app, sessions[0], 12))
        for name in (
            "scroll-transcript",
            "scroll-sidebar",
            "toggle-sidebar",
            "toggle-panel",
            "resize",
            "palette",
            "search",
            "settings",
            "new-session",
        ):
            results.setdefault(name, []).append(drive(app, name, SCENARIOS[name]))
    print(f"\nmedians of {runs} runs ({app}):")
    for scenario, rows in results.items():
        medians = {k: statistics.median(r[k] for r in rows) for k in rows[0]}
        print(f"  {scenario:17s} " + "  ".join(f"{k}={v:.0f}" for k, v in medians.items()))


def open_link(app: Path, link: str) -> None:
    require_monitored(app)
    start = now_ms()
    subprocess.run(["open", "-a", app, link], check=True)
    print(f"open {link.split('/c/')[-1][:40]}: settled {wait_settled(start, 120):.0f}ms")


LIST_EXTRAS = {
    "full": ["-omnigent:message-text-viewport", "full"],
    "livecursor": ["-omnigent:transcript-cursor-rects", "live"],
    "chromeviews": ["-omnigent:message-text-chrome", "views"],
    "oneworker": ["-omnigent:message-text-prewarm-workers", "1"],
}


def list_args(name: str | None, style: str | None = None) -> list[str]:
    if name is None:
        return []
    kind, *extras = name.split("+")
    options = set(extras)
    if (
        not name
        or kind not in ("", "table")
        or (options - LIST_EXTRAS.keys() - {"raster", "textkit"})
    ):
        raise ValueError(
            f"unsupported transcript preset {name!r}: stack and hosted rows were removed. "
            "Use table+raster or table+textkit."
        )
    live, drawn = bool(options & {"textkit", "full"}), bool(options & {"raster", "chromeviews"})
    if live and drawn:
        raise ValueError(f"{name!r} combines incompatible raster and live TextKit options")
    if style == "cli" and (live or drawn):
        raise ValueError(f"{name!r} requires --style chat because CLI uses its own text cells")
    args = []
    if live or drawn:
        if style is None:
            args.extend(["-omnigent:transcript-style", "chat"])
        args.extend(
            [
                "-omnigent:chat-output-rendering",
                "rich",
                "-omnigent:message-text-surface",
                "textkit" if live else "raster",
            ]
        )
    return args + [w for e in extras if e in LIST_EXTRAS for w in LIST_EXTRAS[e]]


Launched = TypeVar("Launched")


def bench_order(
    scenarios: list[str], runs: int, variants: list[Launched]
) -> list[tuple[str, Launched]]:
    return [(name, v) for name in scenarios for _ in range(runs) for v in variants]


SCROLL_KEYS = (
    "main_cpu_ms",
    "busy_ms",
    "hitch_ms_per_s",
    "long_frames",
    "dropped",
    "worst_frame_ms",
    "over_8ms",
    "over_8ms_pct",
    "over_8ms_ms",
    "over_16ms",
    "p50_ms",
    "p90_ms",
    "p99_ms",
    "max_ms",
    "fps",
    "scrolled_pt",
)
COMPARED = (
    "over_16ms",
    "over_8ms_pct",
    "over_8ms",
    "p99_ms",
    "max_ms",
    "busy_ms",
    "hitch_ms_per_s",
    "scrolled_pt",
)


@dataclass
class Variant:
    name: str
    args: list[str]

    @staticmethod
    def parse(text: str) -> Variant:
        name, sep, args = text.partition("=")
        if not sep or not name:
            raise ValueError(f"a variant is NAME=ARGS, not {text!r}")
        return Variant(name, args.split())


def bench_variants(
    lists: list[str], variants: list[Variant], style: str | None = None
) -> list[Variant]:
    listed = [Variant(name, list_args(name, style)) for name in lists] or [Variant("", [])]
    extras = variants or [Variant("", [])]
    return [
        Variant("-".join(p for p in (k.name, e.name) if p), k.args + e.args)
        for k in listed
        for e in extras
    ]


def scroll_bench(
    app: Path,
    runs: int,
    scenarios: list[str],
    sample_seconds: int,
    variants: list[Variant] | None = None,
) -> None:
    variants = variants or [Variant("", [])]
    session = long_session(0)
    launch(app, session)
    results: dict[str, dict[str, list[dict[str, float]]]] = {}
    for name, v in bench_order(scenarios, runs, variants):
        launch(app, session, v.args)
        prepare(app, name)
        for label in ("cold", "warm"):
            tag = f"{name} ({label}{', ' + v.name if v.name else ''})"
            results.setdefault(v.name, {}).setdefault(f"{name} {label}", []).append(
                drive(app, tag, SCENARIOS[name])
            )
    for v in variants:
        title = f"{v.name}: " if v.name else ""
        print(f"\n{title}medians of {runs} runs ({app}, {' '.join(LAUNCH_ARGS[-2:] + v.args)}):")
        print_medians(results[v.name])
    if len(variants) > 1:
        print_comparison(variants, results)
    for name in scenarios if sample_seconds else []:
        for v in variants:
            launch(app, session, v.args)
            prepare(app, name)
            for label in ("cold", "warm"):
                drive(
                    app,
                    f"{name}-{label}{'-' + v.name if v.name else ''}-sampled",
                    SCENARIOS[name],
                    sampled=True,
                )


def print_comparison(
    variants: list[Variant], results: dict[str, dict[str, list[dict[str, float]]]]
) -> None:
    print("\ncomparison (medians):")
    for scenario in results[variants[0].name]:
        for v in variants:
            rows = results[v.name].get(scenario, [])
            if not rows:
                continue
            medians = {k: statistics.median(r[k] for r in rows) for k in COMPARED}
            print(
                f"  {scenario:28s} {v.name:18s} "
                + "  ".join(f"{k}={val:.1f}" for k, val in medians.items())
            )


def print_medians(results: dict[str, list[dict[str, float]]]) -> None:
    for scenario, rows in results.items():
        medians = {k: statistics.median(r[k] for r in rows) for k in SCROLL_KEYS}
        print(
            f"  {scenario:28s} "
            + "  ".join(
                f"{k}={v:.1f}" if k.startswith("p") else f"{k}={v:.0f}" for k, v in medians.items()
            )
        )


def screenshot(app: Path, path: Path) -> None:
    pid = require_monitored(app)
    _, probe = build_tools()
    window = subprocess.run(
        [probe, str(pid), "--list"], capture_output=True, text=True, check=True
    ).stdout.split()[0]
    subprocess.run(["screencapture", "-x", "-o", "-l", window, path], check=True)
    print(f"window {window} saved to {path}")


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument(
        "command",
        choices=["launch", "open", "stream", "idle", "type", "shot", "suite", "drive", "scroll"],
    )
    parser.add_argument("session", nargs="?")
    parser.add_argument("--app", type=Path, required=True, help="the Omnigent.app to measure")
    parser.add_argument("--seconds", type=int, default=10)
    parser.add_argument("--runs", type=int, default=3, help="suite: runs per scenario")
    parser.add_argument(
        "--sample", type=int, default=0, help="sample for N seconds (stream/idle: any N > 0)"
    )
    parser.add_argument(
        "--style", choices=["chat", "cli"], help="transcript style launch argument"
    )
    parser.add_argument(
        "--fresh-state", action="store_true", help="launch with UI test fresh-state arguments"
    )
    parser.add_argument(
        "--scenarios",
        default="scroll-transcript,scroll-transcript-fast,scroll-loaded,swipe-transcript,jiggle-transcript",
        help="scroll: comma-separated driven scenarios",
    )
    parser.add_argument("--lists", help="scroll: comma-separated native table presets")
    parser.add_argument(
        "--variant",
        action="append",
        default=[],
        metavar="NAME=ARGS",
        help="scroll: extra launch args variant",
    )
    parser.add_argument(
        "--scrollers", choices=["overlay", "legacy"], help="scroller style launch argument"
    )
    parser.add_argument(
        "--passes", action="store_true", help="drive/scroll: list run-loop passes over 8.3 ms"
    )
    args = parser.parse_args()
    app = args.app.resolve()
    global PRINT_PASSES
    PRINT_PASSES = args.passes
    if args.fresh_state:
        LAUNCH_ARGS.extend(FRESH_STATE_ARGS)
    if args.scrollers:
        LAUNCH_ARGS.extend(
            [
                "-AppleShowScrollBars",
                {"overlay": "WhenScrolling", "legacy": "Always"}[args.scrollers],
            ]
        )
    if args.style:
        LAUNCH_ARGS.extend(["-omnigent:transcript-style", args.style])
    if args.command == "launch":
        launch(app, args.session)
    elif args.command == "suite":
        suite(app, args.runs, [long_session(0), long_session(1)])
    elif args.command == "idle":
        idle(app, args.seconds, args.sample > 0)
    elif args.command == "type":
        type_burst(app, args.sample > 0)
    elif args.command == "drive":
        if args.session not in SCENARIOS:
            raise SystemExit(f"drive needs one of: {', '.join(SCENARIOS)}")
        drive(app, args.session, SCENARIOS[args.session], args.sample > 0)
    elif args.command == "scroll":
        names = args.scenarios.split(",")
        if unknown := [n for n in names if n not in SCENARIOS]:
            raise SystemExit(f"unknown scenarios: {', '.join(unknown)}")
        try:
            lists = args.lists.split(",") if args.lists else []
            variants = bench_variants(lists, [Variant.parse(t) for t in args.variant], args.style)
        except ValueError as error:
            raise SystemExit(str(error)) from error
        scroll_bench(app, args.runs, names, args.sample, variants)
    elif args.command == "shot":
        screenshot(app, Path(args.session or CACHE / "window.png"))
    elif args.session is None:
        raise SystemExit(f"{args.command} needs a session id")
    elif args.command == "open":
        open_session(app, args.session, args.sample)
    else:
        stream(app, args.session, args.seconds, args.sample > 0)


if __name__ == "__main__":
    main()
