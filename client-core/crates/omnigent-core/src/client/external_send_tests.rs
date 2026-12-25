//! Messages sent from outside the composer with their own files.

use crate::attachments::UploadFile;
use crate::client::test_support::prelude::*;
use SessionError::{Archived, EmptyMessage, HostOffline, ReadOnly};
const UPLOAD: &str = "/v1/sessions/conv_a/resources/files";
const EVENTS: &str = "/v1/sessions/conv_a/events";
fn transport() -> RouteTransport {
    let http = RouteTransport::local();
    http.ok(EVENTS, r#"{"queued":true}"#).on(
        "POST",
        UPLOAD,
        201,
        r#"{"id":"file_1","session_id":"conv_a"}"#,
    );
    http
}
fn pic() -> [UploadFile; 1] {
    [UploadFile::new(
        "design-element.png",
        Some("image/png"),
        b"\x89PNG-bytes".to_vec(),
    )
    .unwrap()]
}
fn send(c: &ClientCore<RouteTransport>, t: &str, f: &[UploadFile]) -> Result<bool, SessionError> {
    run(c.send_external_message("conv_a", t, f, "boundary")).map(|r| r.queued)
}

#[test]
fn send_external_uploads_files_and_enforces_guards() {
    let core = live(transport());
    core.update_composer("conv_a", "still typing").unwrap();
    let staged = core
        .add_attachment(
            "conv_a",
            UploadFile::new("mine.txt", None, b"x".to_vec()).unwrap(),
        )
        .unwrap();
    let q1 = send(&core, "Make it red", &pic()).unwrap();
    let idle = connected(transport());
    send(&idle, "Words only", &[]).unwrap();
    let g = live(transport());
    let empty_err = send(&g, "  ", &[]);
    cache_row(
        &g,
        r#"{"id":"conv_a","status":"idle","created_at":1,"permission_level":4,"archived":true}"#,
    );
    let arch_err = send(&g, "Hi", &pic());
    let denied = live(transport());
    denied.transport().on("POST", UPLOAD, 403, "{}");
    let off = live(transport());
    off.transport().on(
        "POST",
        EVENTS,
        503,
        r#"{"error":{"code":"host_offline","message":"asleep"}}"#,
    );
    asserts! { q1; !core.is_send_blocked("conv_a").unwrap(); !off.is_send_blocked("conv_a").unwrap(); }
    chk! { send(&off, "Hi", &pic()) => Err(HostOffline { .. }); }
    eqs! {
        (lines_after_connect(&core), core.composer_text("conv_a").unwrap().as_str(), core.attachment_draft("conv_a").unwrap().items()[0].id()) => (vec![format!("POST {UPLOAD}"), format!("POST {EVENTS}")], "still typing", staged);
        core.transport().last_body()["data"]["content"] => json!([{"type":"input_image","file_id":"file_1","filename":"design-element.png"},{"type":"input_text","text":"Make it red"}]);
        (lines_after_connect(&idle), empty_err, arch_err, lines_after_connect(&g).len()) => (vec![format!("POST {EVENTS}")], Err(EmptyMessage), Err(Archived), 0);
        (send(&denied, "Hi", &pic()), lines_after_connect(&denied)) => (Err(ReadOnly), vec![format!("POST {UPLOAD}")]);
    }
}
