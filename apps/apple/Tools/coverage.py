#!/usr/bin/env python3
"""Line coverage of the Apple packages from their own fast tests."""

import argparse
import json
import re
import shutil
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
PACKAGES = ROOT / "Packages"
EXCLUDED_PACKAGES = {"OmnigentCoreFFI", "OmnigentGhosttyKit", "OmnigentTestSupport"}
EXCLUDED_SOURCES = re.compile(r"/Gallery/|/Preview/|Playground[^/]*\.swift$|Previews\.swift$")
COVERAGE_OFF = re.compile(r"^\s*// coverage:off(?:\s+(.*\S))?\s*$")
COVERAGE_ON = re.compile(r"^\s*// coverage:on\s*$")
PREVIEW = re.compile(r"^(\s*)#Preview\b")
PROTOCOL = re.compile(r"^\s*(?:(?:public|private|fileprivate|nonisolated|@\w+)\s+)*protocol\s")
EXECUTABLE_CODE = re.compile(r"\b(func|init|get|set|didSet|willSet)\b|\bvar \w+[^=\n]*\{")
HOSTED_TARGET = "Omnigent.app"
HOSTED_EXCLUDED_FILES = re.compile(r"/(Chaos[^/]*|TuistBundle[^/]*)\.swift$")

TEST_ARGUMENTS = {
    "OmnigentTerminalUI": [
        "--filter",
        "HostileConfigTests|HostilePreferencesTests|HostileEchoShellTests|HostileRecordingTests"
        "|HostileDemoAndInputTests|OffscreenSurfaceTests|OffscreenCommandTests|HostileBytesTests"
        "|SurfaceKeyboardTests|SurfaceMouseTests|TerminalViewRenderTests|HostileConnectionTests"
        "|TerminalClipboardTests|TerminalStatusOverlayTests|TerminalFindBarTests|TerminalListTests"
        "|TerminalSettingsTests|AttachedTerminalOverlayTests|SurfaceContextMenuTests"
        "|TerminalPreferencesTests|ClipboardPolicyTests|ConfigAndInputTests|FakeConnectionTests"
        "|SurfacePixelSizeTests|TerminalKeyboardFocusTests|TerminalOutputPacerTests"
        "|PresentedFrameTests",
    ],
    "OmnigentRemoteBrowser": [
        "--skip",
        "RemoteBrowserE2ETests",
        "--skip",
        "RemoteBrowserViewE2ETests",
    ],
    "OmnigentBrowser": [
        "--skip",
        "KeychainCredentialStoreTests",
        "--skip",
        "AgentBrowserWebKitTests",
    ],
}

IOS_BUILD = ROOT / ".build" / "ios-coverage"
IOS_SIMULATOR = "iPhone 18 Pro"
IOS_TEST_ARGUMENTS = {
    "OmnigentRemoteBrowser": ["-skip-testing:OmnigentRemoteBrowserTests/RemoteBrowserE2ETests"],
    "OmnigentUI": [
        "-skip-testing:OmnigentUIComposerTests/ComposerRulesTests/blockedReasons()",
        "-skip-testing:OmnigentUIPagesTests/FocusedActionsRelayTests/sidebarToggle()",
        "-skip-testing:OmnigentUISettingsTests/SettingsPaneLogicTests/presenters()",
    ],
}


def line_ranges(lines):
    ranges, start, prev = [], None, None
    for line in lines:
        if start is None:
            start = prev = line
        elif line == prev + 1:
            prev = line
        else:
            ranges.append(f"{start}-{prev}" if start != prev else str(start))
            start = prev = line
    if start is not None:
        ranges.append(f"{start}-{prev}" if start != prev else str(start))
    return ranges


def line_coverage(segments):
    uncovered, covered = set(), set()
    for i, seg in enumerate(segments):
        line, _col, count, has_count, _entry, gap = seg
        if not has_count or gap:
            continue
        end = segments[i + 1][0] if i + 1 < len(segments) else line
        (covered if count else uncovered).update(range(line, end + 1))
    return covered, uncovered - covered


def uncovered_lines(segments):
    return sorted(line_coverage(segments)[1])


def excluded_lines(source):
    lines = source.splitlines()
    excluded, reasons = set(), []
    open_from = reason = None
    index = 0
    while index < len(lines):
        number = index + 1
        off, preview = COVERAGE_OFF.match(lines[index]), PREVIEW.match(lines[index])
        if off:
            if open_from is not None:
                raise ValueError(f"line {number}: coverage:off inside the one at {open_from}")
            if not off.group(1):
                raise ValueError(f"line {number}: coverage:off must say what reaches this code")
            open_from, reason = number, off.group(1)
        elif COVERAGE_ON.match(lines[index]):
            if open_from is None:
                raise ValueError(f"line {number}: coverage:on without coverage:off")
            excluded.update(range(open_from, number + 1))
            reasons.append((open_from, number, reason))
            open_from = None
        elif preview:
            closing = preview.group(1) + "}"
            end = next(
                (j for j in range(index + 1, len(lines)) if lines[j].rstrip() == closing), None
            )
            if end is None:
                raise ValueError(f"line {number}: no closing brace for this #Preview")
            excluded.update(range(number, end + 2))
            index = end
        index += 1
    if open_from is not None:
        raise ValueError(f"line {open_from}: coverage:off without coverage:on")
    return excluded, reasons


def _read_excluded(path, read_source):
    reader = read_source or (lambda p: Path(p).read_text(encoding="utf-8"))
    try:
        return excluded_lines(reader(path))
    except ValueError as error:
        raise SystemExit(f"{path}: {error}") from error


def _print_failures(label, result):
    output = result.stdout + result.stderr
    failures = [line for line in output.splitlines() if "\u2718" in line or "error:" in line]
    print(f"{label}\n" + ("\n".join(failures[:40]) or output[-2000:]), file=sys.stderr)


def summarize(document, sources, read_source=None):
    prefix, rows = str(sources) + "/", {}
    for export in document["data"]:
        for entry in export["files"]:
            path = entry["filename"]
            if not path.startswith(prefix) or EXCLUDED_SOURCES.search(path):
                continue
            excluded, reasons = _read_excluded(path, read_source)
            covered, uncovered = line_coverage(entry["segments"])
            c = len(covered - excluded)
            rows[path] = (path, c, c + len(uncovered - excluded), entry["segments"], reasons)
    return list(rows.values())


def hosted_files(listing):
    product = f"/{HOSTED_TARGET}/"
    paths = dict.fromkeys(
        f["path"] for target in listing if product in target["product"] for f in target["files"]
    )
    return [p for p in paths if not HOSTED_EXCLUDED_FILES.search(p)]


def summarize_hosted(paths, archive, read_source=None):
    rows = []
    for path in paths:
        excluded, reasons = _read_excluded(path, read_source)
        counted = [
            entry
            for entry in archive.get(path, [])
            if entry["isExecutable"] and entry["line"] not in excluded
        ]
        missing = sorted(entry["line"] for entry in counted if not entry["executionCount"])
        rows.append((path, len(counted) - len(missing), len(counted), missing, reasons))
    return rows


def view_result_bundle(result_bundle, *arguments):
    result = subprocess.run(
        ["xcrun", "xccov", "view", *arguments, "--json", str(result_bundle)],
        capture_output=True,
        text=True,
        check=False,
    )
    if result.returncode != 0:
        raise SystemExit(f"{result_bundle}: xccov failed: {result.stderr.strip()}")
    return json.loads(result.stdout)


def read_hosted(result_bundle):
    listing = view_result_bundle(result_bundle, "--report", "--files-for-target", HOSTED_TARGET)
    rows = summarize_hosted(hosted_files(listing), view_result_bundle(result_bundle, "--archive"))
    if not any(row[2] for row in rows):
        raise SystemExit(f"{result_bundle}: no coverage for {HOSTED_TARGET}.")
    return rows


def print_hosted(rows, options):
    print_archive_rows(HOSTED_TARGET, rows, options)


def print_archive_rows(title, rows, options):
    covered, lines = sum(r[1] for r in rows), sum(r[2] for r in rows)
    print(
        f"{(100 * covered / lines if lines else 100):6.1f}%  {covered:>6}/{lines:<6}  {title}",
        flush=True,
    )
    for path, fc, fl, missing, reasons in sorted(rows, key=lambda r: r[1] - r[2]):
        short = path.split("/Sources/", 1)[-1]
        if options.excluded:
            for start, end, reason in reasons:
                print(f"        {short}:{start}-{end}  {reason}")
        if options.files and missing:
            print(f"        {100 * fc / max(fl, 1):5.1f}%  {len(missing):>5} missing  {short}")
        if options.uncovered and options.uncovered in path and missing:
            print(f"        {path}: {' '.join(line_ranges(missing))}")


def unmeasured_files(document, sources):
    measured = {e["filename"] for export in document["data"] for e in export["files"]}
    rows = []
    for path in Path(sources).rglob("*.swift"):
        if str(path) in measured or EXCLUDED_SOURCES.search(str(path)):
            continue
        code = [
            line
            for line in path.read_text(encoding="utf-8").splitlines()
            if line.strip() and not line.lstrip().startswith("//")
        ]
        if EXECUTABLE_CODE.search("\n".join(without_protocols(code))):
            rows.append((str(path), len(code)))
    return sorted(rows, key=lambda row: -row[1])


def without_protocols(lines):
    kept, depth = [], None
    for line in lines:
        if depth is None and PROTOCOL.match(line):
            depth = 0
        if depth is None:
            kept.append(line)
            continue
        depth += line.count("{") - line.count("}")
        if depth <= 0 and "}" in line:
            depth = None
    return kept


def ios_scheme(name, schemes):
    for candidate in (f"{name}-Package", name):
        if candidate in schemes:
            return candidate
    raise SystemExit(f"{name}: no scheme for its tests among {', '.join(schemes) or 'none'}.")


def source_package_arguments(source_packages):
    if not source_packages:
        return []
    return [
        "-clonedSourcePackagesDirPath",
        str(source_packages),
        "-disableAutomaticPackageResolution",
        "-skipPackageUpdates",
    ]


def ios_test_command(name, scheme, simulator, result_bundle, source_packages=None):
    return [
        "xcodebuild",
        "test",
        "-scheme",
        scheme,
        "-destination",
        f"platform=iOS Simulator,name={simulator}",
        "-enableCodeCoverage",
        "YES",
        "-derivedDataPath",
        str(IOS_BUILD / "DerivedData"),
        "-resultBundlePath",
        str(result_bundle),
        *source_package_arguments(source_packages),
        *IOS_TEST_ARGUMENTS.get(name, []),
    ]


def summarize_ios(unmeasured, archive, read_source=None):
    built = [p for p, _ in unmeasured if any(e["isExecutable"] for e in archive.get(p, []))]
    return summarize_hosted(built, archive, read_source), [
        r for r in unmeasured if r[0] not in built
    ]


def run_ios_package(name, simulator, should_test, source_packages=None):
    path, result_bundle = PACKAGES / name, IOS_BUILD / f"{name}.xcresult"
    if should_test:
        listing = subprocess.run(
            ["xcodebuild", "-list", "-json", *source_package_arguments(source_packages)],
            cwd=path,
            capture_output=True,
            text=True,
            check=True,
        )
        scheme = ios_scheme(name, json.loads(listing.stdout)["workspace"]["schemes"])
        if result_bundle.exists():
            shutil.rmtree(result_bundle)
        result = subprocess.run(
            ios_test_command(name, scheme, simulator, result_bundle, source_packages),
            cwd=path,
            capture_output=True,
            text=True,
            check=False,
        )
        if result.returncode != 0:
            _print_failures(f"{name}: iOS tests failed", result)
            return None
    if not result_bundle.exists():
        raise SystemExit(f"{name}: no simulator run to report; run with --ios, without --no-test.")
    return view_result_bundle(result_bundle, "--archive")


def screen_is_locked(registry=None):
    if registry is None:
        registry = subprocess.run(
            ["ioreg", "-n", "Root", "-d1", "-a"], capture_output=True, text=True, check=True
        ).stdout
    return re.search(r"<key>CGSSessionScreenIsLocked</key>\s*<true/>", registry) is not None


def export_all_bundles(json_path):
    products = Path(json_path).parent.parent
    binaries = [b / "Contents" / "MacOS" / b.stem for b in sorted(products.glob("*.xctest"))]
    objects = [arg for binary in binaries[1:] for arg in ("-object", str(binary))]
    profile = Path(json_path).parent / "default.profdata"
    cmd = ["xcrun", "llvm-cov", "export", f"-instr-profile={profile}", str(binaries[0]), *objects]
    return json.loads(subprocess.run(cmd, capture_output=True, text=True, check=True).stdout)


def run_package(name, should_test):
    path = PACKAGES / name
    base = ["swift", "test", "--package-path", str(path), "--enable-code-coverage"]
    result = None
    if should_test:
        result = subprocess.run(
            [*base, "--no-parallel", *TEST_ARGUMENTS.get(name, [])],
            capture_output=True,
            text=True,
            check=False,
        )
        if result.returncode != 0:
            _print_failures(f"{name}: tests failed", result)
            return [], False, []
    codecov = subprocess.run(
        [*base, "--show-codecov-path"], capture_output=True, text=True, check=True
    ).stdout.strip()
    document = export_all_bundles(codecov)
    rows = summarize(document, path / "Sources")
    if not any(row[2] for row in rows):
        raise SystemExit(f"{name}: coverage data has no lines for this package's sources.")
    return (
        rows,
        (result is None or result.returncode == 0),
        unmeasured_files(document, path / "Sources"),
    )


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--package", action="append", help="Only this package; repeatable.")
    parser.add_argument("--no-test", action="store_true", help="Report the last run's data.")
    parser.add_argument("--uncovered", help="List uncovered lines of files matching this text.")
    parser.add_argument(
        "--files", action="store_true", help="List every file, least covered first."
    )
    parser.add_argument(
        "--excluded", action="store_true", help="List code marked coverage:off and why."
    )
    parser.add_argument(
        "--unmeasured", action="store_true", help="List code no test bundle builds on this Mac."
    )
    parser.add_argument(
        "--hosted", metavar="XCRESULT", help="Report the app target from this result bundle."
    )
    parser.add_argument(
        "--ios", action="store_true", help="Measure iOS-only files on an iOS simulator too."
    )
    parser.add_argument(
        "--simulator", default=IOS_SIMULATOR, help=f"The simulator's name ({IOS_SIMULATOR})."
    )
    parser.add_argument(
        "--source-packages", metavar="DIR", help="Remote packages' checkouts, to build offline."
    )
    parser.add_argument(
        "--no-mac-test", action="store_true", help="Reuse the Mac data; still run the simulator."
    )
    options = parser.parse_args()
    tests_mac = not options.no_test and not options.no_mac_test
    if tests_mac and not options.hosted and screen_is_locked():
        raise SystemExit("The screen is locked: view tests can't click. Unlock it and run again.")
    if options.hosted:
        print_hosted(read_hosted(options.hosted), options)
        return 0
    names = options.package or sorted(
        p.name
        for p in PACKAGES.iterdir()
        if (p / "Package.swift").exists() and p.name not in EXCLUDED_PACKAGES
    )
    total_covered = total_lines = 0
    failed, unmeasured, ios_rows = [], [], []
    for name in names:
        rows, passed, pkg_unmeasured = run_package(name, tests_mac)
        pkg_ios_rows = []
        if options.ios and pkg_unmeasured:
            archive = run_ios_package(
                name, options.simulator, not options.no_test, options.source_packages
            )
            if archive is None:
                failed.append(f"{name} (iOS)")
            else:
                pkg_ios_rows, pkg_unmeasured = summarize_ios(pkg_unmeasured, archive)
        unmeasured += pkg_unmeasured
        ios_rows += pkg_ios_rows
        if not passed:
            failed.append(name)
            print(f"    n/a  tests failed   {name}", flush=True)
            continue
        covered, lines = sum(r[1] for r in rows), sum(r[2] for r in rows)
        total_covered += covered
        total_lines += lines
        print(
            f"{(100 * covered / lines if lines else 100):6.1f}%  {covered:>6}/{lines:<6}  {name}",
            flush=True,
        )
        for path, fc, fl, segments, reasons in sorted(rows, key=lambda r: r[1] / max(r[2], 1)):
            short = path.split("/Sources/", 1)[1]
            if options.excluded:
                for start, end, reason in reasons:
                    print(f"        {short}:{start}-{end}  {reason}")
            if options.files and fc < fl:
                print(f"        {100 * fc / max(fl, 1):5.1f}%  {fl - fc:>5} missing  {short}")
            if options.uncovered and options.uncovered in path:
                excluded, _ = excluded_lines(Path(path).read_text(encoding="utf-8"))
                missing = [line for line in uncovered_lines(segments) if line not in excluded]
                print(f"        {path}: {' '.join(line_ranges(missing))}")
        if pkg_ios_rows:
            print_archive_rows(
                f"{name}, {len(pkg_ios_rows)} iOS-only files on the simulator",
                pkg_ios_rows,
                options,
            )
    if total_lines:
        pct = 100 * total_covered / total_lines
        print(f"{pct:6.1f}%  {total_covered:>6}/{total_lines:<6}  total")
    else:
        print("    n/a  no coverage measured")
    if ios_rows:
        print_archive_rows(
            "iOS-only files, on the simulator",
            ios_rows,
            argparse.Namespace(excluded=False, files=False, uncovered=None),
        )
    if unmeasured:
        print(
            f"Not in the total: {sum(r[1] for r in unmeasured)} lines "
            f"in {len(unmeasured)} files no test here builds."
        )
        if options.unmeasured:
            for path, code_lines in unmeasured:
                print(f"        {code_lines:>5} lines  {path.split('/Sources/', 1)[1]}")
    if failed:
        print(f"Tests failed in: {', '.join(failed)}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
