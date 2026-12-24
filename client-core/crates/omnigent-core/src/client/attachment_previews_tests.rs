//! Attachment previews: reference scoping, media checks, 401 disconnect and races.

use super::SessionError as E;
use super::test_support::{LOCAL, Reply, RouteTransport, connected, header, run, still_pending};
use crate::attachments::PreviewError as PE;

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
    let png = |s| typed(s, "image/png", &[0x89, b'P', b'N', b'G']);
    let svg = typed(200, "image/svg+xml", b"<svg/>");
    let t = RouteTransport::local();
    t.enqueue(
        "GET",
        CONTENT,
        vec![png(200), png(200), png(200), svg, png(401)],
    );
    let c = connected(t);
    let get = |r: &str| run(c.attachment_preview("conv_a", r));
    let full = format!("{LOCAL}{CONTENT}");
    for r in ["file_1", CONTENT, full.as_str()] {
        let p = get(r).unwrap();
        assert!(p.file_extension == "png" && p.data == [0x89, b'P', b'N', b'G']);
    }
    let f1 = "https://example.com/cat.png";
    let f2 = "/v1/sessions/conv_b/resources/files/file_1/content";
    for r in [f1, f2, "../file_1"] {
        assert_eq!(get(r), Err(E::Preview(PE::NotASessionFile)));
    }
    let media = get("file_1").unwrap_err();
    assert!(matches!(media, E::Preview(PE::UnsupportedMedia { .. })));
    assert!(get("file_1") == Err(E::Preview(PE::Unauthorized)) && !c.is_connected());
    let sent = c.transport().taken();
    let hits: Vec<_> = sent
        .iter()
        .filter(|r| r.url.contains("/resources/"))
        .collect();
    assert!(hits.len() == 5 && header(hits[0], "Accept") == Some("*/*"));

    let gated = RouteTransport::local();
    let gate = gated.gate("GET", CONTENT);
    gated.enqueue("GET", CONTENT, vec![png(200)]);
    let c = connected(gated);
    let mut fetching = std::pin::pin!(c.attachment_preview("conv_a", "file_1"));
    assert!(still_pending(fetching.as_mut()));
    c.disconnect();
    gate.open();
    assert_eq!(run(fetching).map(|_| ()), Err(E::NotConnected));
}
