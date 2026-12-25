//! HTML preview comments anchored to source offsets.

use super::{comment_html_occurrence, html_anchor_occurrence, html_anchor_range, previews_as_html};
use crate::client::comments::FileComment;
use crate::client::test_support::prelude::*;
fn slice(source: &str, (start, end): (u64, u64)) -> String {
    source
        .chars()
        .skip(usize::try_from(start).unwrap_or_default())
        .take(usize::try_from(end - start).unwrap_or_default())
        .collect()
}

#[test]
fn anchor_range_extensions_and_comment_occurrence() {
    let w = "<p>Hello\n    <b>wide</b>   world</p>";
    for_cases! { (src, needle, want) in {
        (w, "wide", Some((16, 20))); (w, "Hello wide", None);
        ("<p>café — naïve</p>", "naïve", Some((10, 15))); ("<style>beta", "beta", Some((7, 11)));
        ("<p>text</p>", "  \n ", None); ("<p>text</p>", "absent", None);
    } { assert_eq!(html_anchor_range(src, needle, 0), want); }}
    let folded = "<p>Hello\n    world</p>";
    let doc = "<html><head><title>Aurora Sync</title><style>.a{content:'Aurora Sync'}</style></head><body><!-- Aurora Sync --><h1 title=\"Aurora Sync\">Aurora Sync</h1><p>Use Aurora Sync daily.</p><script>var n='Aurora Sync';</script></body></html>";
    let (r0, r1) = (
        html_anchor_range(doc, "Aurora Sync", 0).unwrap(),
        html_anchor_range(doc, "Aurora Sync", 1).unwrap(),
    );
    let h1 = u64::try_from(doc.find(">Aurora Sync</h1>").unwrap() + 1).ok();
    let scripts = "<SCRIPT type=x>alpha</Script ><scripts>alpha</scripts><p>alpha</p>";
    let alpha = html_anchor_range(scripts, "alpha", 0).unwrap();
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
    let src = "<p>go</p><p>go</p>";
    let occ_html = comment_html_occurrence(&c, src);
    c.path = "a.md".into();
    let occ_md = comment_html_occurrence(&c, src);
    (c.path, c.anchor) = ("a.html".into(), None);
    asserts! {
        r1.0 > r0.0; alpha.0 > 30; html_anchor_range(scripts, "alpha", 1).unwrap().0 > alpha.0;
        ["site/index.html", "page.HTM", "logo.svg"].into_iter().all(previews_as_html);
        ["notes.md", "dir.html/readme", ".html"].into_iter().all(|p| !previews_as_html(p));
    }
    eqs! {
        slice(folded, html_anchor_range(folded, "Hello world", 0).unwrap()) => "Hello\n    world";
        (slice(doc, r0).as_str(), h1, html_anchor_range(doc, "Aurora Sync", 2)) => ("Aurora Sync", Some(r0.0), None);
        (html_anchor_occurrence(doc, "Aurora Sync", r0.0), html_anchor_occurrence(doc, "Aurora Sync", r1.0)) => (0, 1);
        (html_anchor_range(scripts, "alpha", 2), html_anchor_occurrence("<p>text</p>", " ", 5), html_anchor_occurrence("<p>a a a</p>", "a", 100)) => (None, 0, 3);
        (occ_html, occ_md, comment_html_occurrence(&c, src)) => (Some(1), None, None);
    }
}
