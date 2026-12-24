//! Messages sent from outside the composer with their own files.

use futures::executor::block_on;
use serde_json::json;

use super::SessionError;
use super::test_support::{Reply, RouteTransport, body_json, cache_row, connected, live};
use crate::attachments::UploadFile;

const UPLOAD: &str = "/v1/sessions/conv_a/resources/files";
const EVENTS: &str = "/v1/sessions/conv_a/events";

fn transport() -> RouteTransport {
    let transport = RouteTransport::local();
    transport.ok(EVENTS, r#"{"queued":true}"#);
    transport.respond(
        Some("POST"),
        UPLOAD,
        None,
        Reply::json(201, r#"{"id":"file_1","session_id":"conv_a"}"#),
    );
    transport
}

fn screenshot() -> UploadFile {
    UploadFile::new(
        "design-element.png",
        Some("image/png"),
        b"\x89PNG-bytes".to_vec(),
    )
    .unwrap()
}

fn lines(core: &super::ClientCore<RouteTransport>) -> Vec<String> {
    core.transport().lines().split_off(2)
}

#[test]
fn send_external_uploads_files_and_leaves_composer_untouched() {
    let core = live(transport());
    core.update_composer("conv_a", "still typing").unwrap();
    let staged = core
        .add_attachment(
            "conv_a",
            UploadFile::new("mine.txt", None, b"x".to_vec()).unwrap(),
        )
        .unwrap();
    assert!(
        block_on(core.send_external_message("conv_a", "Make it red", &[screenshot()], "boundary"))
            .unwrap()
            .queued
    );
    assert_eq!(
        lines(&core),
        [format!("POST {UPLOAD}"), format!("POST {EVENTS}")]
    );
    assert_eq!(
        body_json(core.transport().writes().last().unwrap())["data"]["content"],
        json!([
            {"type": "input_image", "file_id": "file_1", "filename": "design-element.png"},
            {"type": "input_text", "text": "Make it red"},
        ])
    );
    assert_eq!(core.composer_text("conv_a").unwrap(), "still typing");
    assert_eq!(
        core.attachment_draft("conv_a").unwrap().items()[0].id(),
        staged
    );
    assert!(!core.is_send_blocked("conv_a").unwrap());

    let idle = connected(transport());
    block_on(idle.send_external_message("conv_a", "Words only", &[], "boundary")).unwrap();
    assert_eq!(lines(&idle), [format!("POST {EVENTS}")]);
}

#[test]
fn send_external_enforces_guards_and_stops_on_upload_or_host_failure() {
    let core = live(transport());
    assert_eq!(
        block_on(core.send_external_message("conv_a", "  ", &[], "boundary")),
        Err(SessionError::EmptyMessage)
    );
    cache_row(
        &core,
        r#"{"id":"conv_a","status":"idle","created_at":1,"permission_level":4,"archived":true}"#,
    );
    assert_eq!(
        block_on(core.send_external_message("conv_a", "Hi", &[screenshot()], "boundary")),
        Err(SessionError::Archived)
    );
    assert_eq!(lines(&core), Vec::<String>::new());

    let denied = transport();
    denied.respond(Some("POST"), UPLOAD, None, Reply::json(403, "{}"));
    let core = live(denied);
    assert_eq!(
        block_on(core.send_external_message("conv_a", "Hi", &[screenshot()], "boundary")),
        Err(SessionError::ReadOnly)
    );
    assert_eq!(lines(&core), [format!("POST {UPLOAD}")]);

    let offline = transport();
    offline.respond(
        Some("POST"),
        EVENTS,
        None,
        Reply::json(
            503,
            r#"{"error":{"code":"host_offline","message":"asleep"}}"#,
        ),
    );
    let core = live(offline);
    assert!(matches!(
        block_on(core.send_external_message("conv_a", "Hi", &[screenshot()], "boundary")),
        Err(SessionError::HostOffline { .. })
    ));
    assert!(!core.is_send_blocked("conv_a").unwrap());
}
