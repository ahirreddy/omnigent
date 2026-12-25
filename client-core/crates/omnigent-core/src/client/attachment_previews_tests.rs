//! Attachment previews: reference scoping, media checks, 401 disconnect and races.

use crate::attachments::PreviewError as PE;
use crate::client::test_support::prelude::*;
use SessionError as E;
const CONTENT: &str = "/v1/sessions/conv_a/resources/files/file_1/content";
fn typed(status: u16, ct: &str, body: &[u8]) -> Reply {
    Reply::Typed {
        status,
        content_type: ct.into(),
        body: body.to_vec(),
    }
}

#[test]
fn preview_scoping_media_check_and_401_disconnect() {
    let png = |s| typed(s, "image/png", b"\x89PNG");
    let t = RouteTransport::local();
    t.enqueue(
        "GET",
        CONTENT,
        vec![
            png(200),
            png(200),
            png(200),
            typed(200, "image/svg+xml", b"<svg/>"),
            png(401),
        ],
    );
    let c = connected(t);
    let get = |r: &str| run(c.attachment_preview("conv_a", r));
    let full = format!("{LOCAL}{CONTENT}");
    for r in ["file_1", CONTENT, full.as_str()] {
        let p = get(r).unwrap();
        assert!(p.file_extension == "png" && p.data == b"\x89PNG");
    }
    for r in [
        "https://example.com/cat.png",
        "/v1/sessions/conv_b/resources/files/file_1/content",
        "../file_1",
    ] {
        assert_eq!(get(r), Err(E::Preview(PE::NotASessionFile)));
    }
    let (media, r401) = (get("file_1").unwrap_err(), get("file_1"));
    let sent = c.transport().taken();
    let hits: Vec<_> = sent
        .iter()
        .filter(|r| r.url.contains("/resources/"))
        .collect();
    let gated = RouteTransport::local();
    let gate = gated.gate("GET", CONTENT);
    gated.enqueue("GET", CONTENT, vec![png(200)]);
    let c2 = connected(gated);
    let mut fetching = std::pin::pin!(c2.attachment_preview("conv_a", "file_1"));
    asserts! { !c.is_connected(); hits.len() == 5 && header(hits[0], "Accept") == Some("*/*"); still_pending(fetching.as_mut()); }
    c2.disconnect();
    gate.open();
    chk! { media => E::Preview(PE::UnsupportedMedia { .. }); }
    eqs! { (r401, run(fetching).map(|_| ())) => (Err(E::Preview(PE::Unauthorized)), Err(E::NotConnected)); }
}
