use super::markdown_preview_text as preview;

#[test]
fn flattens_markdown_truncates_long_input_and_drops_empty_sources() {
    for (raw, want) in [
        (
            "**Inputs:** PR checks.\n\n- Reads logs\n  and fixes\n> Quoted\n> line\n## Next\nStop",
            "Inputs: PR checks. Reads logs and fixes · Quoted line · Next · Stop",
        ),
        ("One\r\ntwo\r\rThree", "One two · Three"),
        (
            "Match `**/*.ts` and \\`raw\\` in **`src`**",
            "Match **/*.ts and `raw` in src",
        ),
        ("~~~~\n```\nx\n~~~~\nDone.", "``` · x · Done."),
        (
            "1. [x] See [docs](https://example.com) and ![chart](c.png), <https://a.test>",
            "See docs and chart, https://a.test",
        ),
        (
            "| Flag | Use |\n| --- | :-: |\n| `--json` | `a\\|b` |\n\n---\n\nDone.",
            "Flag · Use · --json · a|b · Done.",
        ),
        (
            "2 * 3 in my_file.py, \\*lit\\*, _em_, ~~del~~, <date>, \u{E000}1\u{E000} `x`",
            "2 * 3 in my_file.py, *lit*, em, del, <date>, 1 x",
        ),
        ("", ""),
        ("---\n\n```\n```", ""),
    ] {
        assert_eq!(preview(raw), want);
    }
    let text = format!("{}\n\n**Details:** sentinel", "word ".repeat(400));
    let shown = preview(&text);
    assert!(shown.starts_with("word word") && !shown.contains("sentinel"));
}
