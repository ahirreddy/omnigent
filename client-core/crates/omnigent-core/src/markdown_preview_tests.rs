use super::markdown_preview_text as preview;

#[test]
fn flattens_blocks_fences_links_tables_and_escapes() {
    let blocks =
        "**Inputs:** PR checks.\n\n- Reads logs\n  and fixes\n> Quoted\n> line\n## Next\nStop";
    assert_eq!(
        preview(blocks),
        "Inputs: PR checks. Reads logs and fixes · Quoted line · Next · Stop"
    );
    assert_eq!(preview("One\r\ntwo\r\rThree"), "One two · Three");
    assert_eq!(
        preview("Match `**/*.ts` and \\`raw\\` in **`src`**"),
        "Match **/*.ts and `raw` in src"
    );
    assert_eq!(preview("~~~~\n```\nx\n~~~~\nDone."), "``` · x · Done.");
    assert_eq!(
        preview("1. [x] See [docs](https://example.com) and ![chart](c.png), <https://a.test>"),
        "See docs and chart, https://a.test"
    );
    assert_eq!(
        preview("| Flag | Use |\n| --- | :-: |\n| `--json` | `a\\|b` |\n\n---\n\nDone."),
        "Flag · Use · --json · a|b · Done."
    );
    assert_eq!(
        preview("2 * 3 in my_file.py, \\*lit\\*, _em_, ~~del~~, <date>, \u{E000}1\u{E000} `x`"),
        "2 * 3 in my_file.py, *lit*, em, del, <date>, 1 x"
    );
}

#[test]
fn truncates_long_input_and_drops_empty_sources() {
    let text = format!("{}\n\n**Details:** sentinel", "word ".repeat(400));
    let shown = preview(&text);
    assert!(shown.starts_with("word word") && !shown.contains("sentinel"));
    assert_eq!(preview(""), "");
    assert_eq!(preview("---\n\n```\n```"), "");
}
