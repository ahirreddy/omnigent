//! Reasoning header preview extraction and ANSI stripping tests.

use super::*;

#[test]
fn preview_extracts_first_prose_line_and_skips_empty_thoughts() {
    let p = reasoning_preview;
    for case in [
        "\n  Checking the lockfile first.\nThen the build config.|Checking the lockfile first.",
        "## **Planning** the `retry` fix\n\nDetails.|Planning the retry fix",
        "Checking __init__.py and `__main__` first.|Checking __init__.py and __main__ first.",
        "---\n```python\nimport os\n```|import os",
        "* * *\n~~~\n> - 1. **Deep** quote|Deep quote",
        "####### seven hashes|####### seven hashes",
        "-not a list|-not a list",
        "2) Second step|Second step",
        "\u{1b}[1mBold\u{1b}[0m start|Bold start",
        "\u{1b}]0;title\u{7}Titled|Titled",
        "|",
        "   \n  |",
        "```\n```|",
    ] {
        let (text, want) = case.split_once('|').unwrap();
        assert_eq!(p(text), want, "{text:?}");
    }
    for (raw, want) in [
        ("a\u{1b}[31mred\u{1b}[m b", "ared b"),
        ("\u{9b}2Kcleared", "cleared"),
        ("x\u{1b}]8;;https://example.com\u{1b}\\link", "xlink"),
        ("stray \u{85}C1", "stray C1"),
        ("lone \u{1b}[", "lone ["),
    ] {
        assert_eq!(strip_ansi(raw), want, "{raw:?}");
    }
}
