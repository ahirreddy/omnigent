//! Attachment previews: reference scoping, media checks, 401 disconnect and races.

use futures::executor::block_on;

use super::SessionError;
use super::test_support::{LOCAL, Reply, RouteTransport, connected, still_pending};
use crate::attachments::PreviewError;

const CONTENT: &str = "/v1/sessions/conv_a/resources/files/file_1/content";

fn png(status: u16) -> Reply {
    Reply::Typed {
        status,
        content_type: "image/png".to_owned(),
        body: vec![0x89, b'P', b'N', b'G'],
    }
}

#[test]
fn preview_scoping_media_check_and_401_disconnect() {
    let transport = RouteTransport::local();
    transport.enqueue(
        "GET",
        CONTENT,
        vec![
            png(200),
            png(200),
            png(200),
            Reply::Typed {
                status: 200,
                content_type: "image/svg+xml".into(),
                body: b"<svg/>".to_vec(),
            },
            png(401),
        ],
    );
    let core = connected(transport);
    for reference in ["file_1", CONTENT, &format!("{LOCAL}{CONTENT}")] {
        let preview = block_on(core.attachment_preview("conv_a", reference)).unwrap();
        assert_eq!(preview.file_extension, "png");
        assert_eq!(preview.data, [0x89, b'P', b'N', b'G']);
    }
    for foreign in [
        "https://example.com/cat.png",
        "/v1/sessions/conv_b/resources/files/file_1/content",
        "../file_1",
    ] {
        assert_eq!(
            block_on(core.attachment_preview("conv_a", foreign)),
            Err(SessionError::Preview(PreviewError::NotASessionFile))
        );
    }
    assert!(matches!(
        block_on(core.attachment_preview("conv_a", "file_1")),
        Err(SessionError::Preview(PreviewError::UnsupportedMedia { .. }))
    ));
    assert_eq!(
        block_on(core.attachment_preview("conv_a", "file_1")),
        Err(SessionError::Preview(PreviewError::Unauthorized))
    );
    assert!(!core.is_connected());
    let sent = core.transport().taken();
    let content: Vec<_> = sent
        .iter()
        .filter(|r| r.url.contains("/resources/"))
        .collect();
    assert_eq!(content.len(), 5);
    assert!(
        content[0]
            .headers
            .iter()
            .any(|h| h.name == "Accept" && h.value == "*/*")
    );
}

#[test]
fn preview_completed_after_disconnect_returns_not_connected() {
    let transport = RouteTransport::local();
    let gate = transport.gate("GET", CONTENT);
    transport.enqueue("GET", CONTENT, vec![png(200)]);
    let core = connected(transport);
    let mut fetching = std::pin::pin!(core.attachment_preview("conv_a", "file_1"));
    assert!(still_pending(fetching.as_mut()));
    core.disconnect();
    gate.open();
    assert_eq!(
        block_on(fetching).map(|_| ()),
        Err(SessionError::NotConnected)
    );
}
