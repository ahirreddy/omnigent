//! HTML preview comments anchored to source offsets.

use super::{comment_html_occurrence, html_anchor_occurrence, html_anchor_range, previews_as_html};
use crate::client::comments::FileComment;

fn slice(source: &str, (start, end): (u64, u64)) -> String {
    source
        .chars()
        .skip(usize::try_from(start).unwrap_or_default())
        .take(usize::try_from(end - start).unwrap_or_default())
        .collect()
}

#[test]
fn anchor_range_maps_folded_whitespace_unicode_and_skips_hidden_markup() {
    assert_eq!(
        html_anchor_range("<p>Hello\n    <b>wide</b>   world</p>", "wide", 0),
        Some((16, 20))
    );
    assert_eq!(
        html_anchor_range("<p>Hello\n    <b>wide</b>   world</p>", "Hello wide", 0),
        None
    );
    let folded = "<p>Hello\n    world</p>";
    assert_eq!(
        slice(folded, html_anchor_range(folded, "Hello world", 0).unwrap()),
        "Hello\n    world"
    );

    let doc = concat!(
        "<html><head><title>Aurora Sync</title><style>.a{content:'Aurora Sync'}</style></head>",
        "<body><!-- Aurora Sync --><h1 title=\"Aurora Sync\">Aurora Sync</h1>",
        "<p>Use Aurora Sync daily.</p><script>var n='Aurora Sync';</script></body></html>"
    );
    let first = html_anchor_range(doc, "Aurora Sync", 0).unwrap();
    let second = html_anchor_range(doc, "Aurora Sync", 1).unwrap();
    assert_eq!(slice(doc, first), "Aurora Sync");
    assert_eq!(
        u64::try_from(doc.find(">Aurora Sync</h1>").unwrap() + 1).ok(),
        Some(first.0)
    );
    assert!(second.0 > first.0 && html_anchor_range(doc, "Aurora Sync", 2).is_none());
    assert_eq!(
        (
            html_anchor_occurrence(doc, "Aurora Sync", first.0),
            html_anchor_occurrence(doc, "Aurora Sync", second.0)
        ),
        (0, 1)
    );

    assert_eq!(
        html_anchor_range("<p>café — naïve</p>", "naïve", 0),
        Some((10, 15))
    );
    let scripts = "<SCRIPT type=x>alpha</Script ><scripts>alpha</scripts><p>alpha</p>";
    let alpha = html_anchor_range(scripts, "alpha", 0).unwrap();
    assert!(alpha.0 > 30 && html_anchor_range(scripts, "alpha", 1).unwrap().0 > alpha.0);
    assert_eq!(html_anchor_range(scripts, "alpha", 2), None);
    assert_eq!(html_anchor_range("<style>beta", "beta", 0), Some((7, 11)));
    assert_eq!(
        (
            html_anchor_range("<p>text</p>", "  \n ", 0),
            html_anchor_range("<p>text</p>", "absent", 0)
        ),
        (None, None)
    );
    assert_eq!(
        (
            html_anchor_occurrence("<p>text</p>", " ", 5),
            html_anchor_occurrence("<p>a a a</p>", "a", 100)
        ),
        (0, 3)
    );
}

#[test]
fn html_preview_extensions_and_comment_occurrence() {
    assert!(
        previews_as_html("site/index.html")
            && previews_as_html("page.HTM")
            && previews_as_html("logo.svg")
    );
    assert!(
        !previews_as_html("notes.md")
            && !previews_as_html("dir.html/readme")
            && !previews_as_html(".html")
    );
    let comment = |path: &str, anchor: Option<&str>| FileComment {
        id: "c1".into(),
        session_id: "s1".into(),
        path: path.into(),
        body: "Rename".into(),
        is_open: true,
        anchor: anchor.map(Into::into),
        start_index: Some(12),
        end_index: None,
        author: None,
        created_at: 0,
        updated_at_micros: 0,
    };
    let source = "<p>go</p><p>go</p>";
    assert_eq!(
        comment_html_occurrence(&comment("a.html", Some("go")), source),
        Some(1)
    );
    assert_eq!(
        comment_html_occurrence(&comment("a.md", Some("go")), source),
        None
    );
    assert_eq!(
        comment_html_occurrence(&comment("a.html", None), source),
        None
    );
}
