//! Reasoning header preview extraction and ANSI stripping tests.

use super::*;

#[test]
fn preview_extracts_first_prose_line_and_skips_empty_thoughts() {
    for (text, expected) in [
        (
            "\n  Checking the lockfile first.\nThen the build config.",
            "Checking the lockfile first.",
        ),
        (
            "## **Planning** the `retry` fix\n\nDetails.",
            "Planning the retry fix",
        ),
        (
            "Checking __init__.py and `__main__` first.",
            "Checking __init__.py and __main__ first.",
        ),
        ("---\n```python\nimport os\n```", "import os"),
        ("* * *\n~~~\n> - 1. **Deep** quote", "Deep quote"),
        ("####### seven hashes", "####### seven hashes"),
        ("-not a list", "-not a list"),
        ("2) Second step", "Second step"),
        ("\u{1b}[1mBold\u{1b}[0m start", "Bold start"),
        ("\u{1b}]0;title\u{7}Titled", "Titled"),
        ("", ""),
        ("   \n  ", ""),
        ("```\n```", ""),
    ] {
        assert_eq!(reasoning_preview(text), expected, "{text:?}");
    }
}

#[test]
fn terminal_controls_are_stripped() {
    assert_eq!(strip_ansi("a\u{1b}[31mred\u{1b}[m b"), "ared b");
    assert_eq!(strip_ansi("\u{9b}2Kcleared"), "cleared");
    assert_eq!(
        strip_ansi("x\u{1b}]8;;https://example.com\u{1b}\\link"),
        "xlink"
    );
    assert_eq!(strip_ansi("stray \u{85}C1"), "stray C1");
    assert_eq!(strip_ansi("lone \u{1b}["), "lone [");
}
