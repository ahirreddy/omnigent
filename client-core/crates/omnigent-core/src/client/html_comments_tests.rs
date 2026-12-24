//! HTML preview comments anchored to source offsets.

use super::{comment_html_occurrence, html_anchor_occurrence, html_anchor_range, previews_as_html};
use crate::client::comments::FileComment;

fn slice(source: &str, (start, end): (u64, u64)) -> String {
    let skip = usize::try_from(start).unwrap_or_default();
    let take = usize::try_from(end - start).unwrap_or_default();
    source.chars().skip(skip).take(take).collect()
}

#[test]
fn anchor_range_maps_folded_whitespace_unicode_and_skips_hidden_markup() {
    let w = "<p>Hello\n    <b>wide</b>   world</p>";
    for (src, needle, want) in [
        (w, "wide", Some((16, 20))),
        (w, "Hello wide", None),
        ("<p>café — naïve</p>", "naïve", Some((10, 15))),
        ("<style>beta", "beta", Some((7, 11))),
        ("<p>text</p>", "  \n ", None),
        ("<p>text</p>", "absent", None),
    ] {
        assert_eq!(html_anchor_range(src, needle, 0), want);
    }
    let folded = "<p>Hello\n    world</p>";
    let range = html_anchor_range(folded, "Hello world", 0).unwrap();
    assert_eq!(slice(folded, range), "Hello\n    world");

    let doc = "<html><head><title>Aurora Sync</title><style>.a{content:'Aurora Sync'}</style></head><body><!-- Aurora Sync --><h1 title=\"Aurora Sync\">Aurora Sync</h1><p>Use Aurora Sync daily.</p><script>var n='Aurora Sync';</script></body></html>";
    let r0 = html_anchor_range(doc, "Aurora Sync", 0).unwrap();
    let r1 = html_anchor_range(doc, "Aurora Sync", 1).unwrap();
    let h1 = u64::try_from(doc.find(">Aurora Sync</h1>").unwrap() + 1).ok();
    assert!(slice(doc, r0) == "Aurora Sync" && h1 == Some(r0.0));
    assert!(r1.0 > r0.0 && html_anchor_range(doc, "Aurora Sync", 2).is_none());
    let o0 = html_anchor_occurrence(doc, "Aurora Sync", r0.0);
    let o1 = html_anchor_occurrence(doc, "Aurora Sync", r1.0);
    assert!(o0 == 0 && o1 == 1);

    let scripts = "<SCRIPT type=x>alpha</Script ><scripts>alpha</scripts><p>alpha</p>";
    let alpha = html_anchor_range(scripts, "alpha", 0).unwrap();
    assert!(alpha.0 > 30 && html_anchor_range(scripts, "alpha", 1).unwrap().0 > alpha.0);
    assert_eq!(html_anchor_range(scripts, "alpha", 2), None);
    let blank = html_anchor_occurrence("<p>text</p>", " ", 5);
    let past = html_anchor_occurrence("<p>a a a</p>", "a", 100);
    assert!(blank == 0 && past == 3);
}

#[test]
fn html_preview_extensions_and_comment_occurrence() {
    assert!(
        ["site/index.html", "page.HTM", "logo.svg"]
            .into_iter()
            .all(previews_as_html)
    );
    assert!(
        ["notes.md", "dir.html/readme", ".html"]
            .into_iter()
            .all(|p| !previews_as_html(p))
    );
    let src = "<p>go</p><p>go</p>";
    let mut c = FileComment {
        id: "c1".into(),
        session_id: "s1".into(),
        path: "a.html".into(),
        body: "Rename".into(),
        is_open: true,
        anchor: Some("go".into()),
        start_index: Some(12),
        end_index: None,
        author: None,
        created_at: 0,
        updated_at_micros: 0,
    };
    assert_eq!(comment_html_occurrence(&c, src), Some(1));
    c.path = "a.md".into();
    assert_eq!(comment_html_occurrence(&c, src), None);
    c.path = "a.html".into();
    c.anchor = None;
    assert_eq!(comment_html_occurrence(&c, src), None);
}
