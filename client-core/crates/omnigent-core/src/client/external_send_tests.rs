//! Messages sent from outside the composer with their own files.

use super::ClientCore;
use super::SessionError::{self, Archived, EmptyMessage, HostOffline, ReadOnly};
use super::test_support::{
    RouteTransport, cache_row, connected, json_str, lines_after_connect, live, run,
};
use crate::attachments::UploadFile;

const UPLOAD: &str = "/v1/sessions/conv_a/resources/files";
const EVENTS: &str = "/v1/sessions/conv_a/events";

fn transport() -> RouteTransport {
    let http = RouteTransport::local();
    let up = r#"{"id":"file_1","session_id":"conv_a"}"#;
    http.ok(EVENTS, r#"{"queued":true}"#)
        .on("POST", UPLOAD, 201, up);
    http
}

fn pic() -> [UploadFile; 1] {
    let b = b"\x89PNG-bytes".to_vec();
    [UploadFile::new("design-element.png", Some("image/png"), b).unwrap()]
}

fn send(c: &ClientCore<RouteTransport>, t: &str, f: &[UploadFile]) -> Result<bool, SessionError> {
    run(c.send_external_message("conv_a", t, f, "boundary")).map(|r| r.queued)
}

#[test]
fn send_external_uploads_files_and_enforces_guards() {
    let core = live(transport());
    core.update_composer("conv_a", "still typing").unwrap();
    let mine = UploadFile::new("mine.txt", None, b"x".to_vec()).unwrap();
    let staged = core.add_attachment("conv_a", mine).unwrap();
    assert!(send(&core, "Make it red", &pic()).unwrap());
    let posts = [format!("POST {UPLOAD}"), format!("POST {EVENTS}")];
    let want = json_str(
        r#"[{"type":"input_image","file_id":"file_1","filename":"design-element.png"},{"type":"input_text","text":"Make it red"}]"#,
    );
    assert_eq!(lines_after_connect(&core), posts);
    assert_eq!(core.transport().last_body()["data"]["content"], want);
    assert_eq!(core.composer_text("conv_a").unwrap(), "still typing");
    assert!(!core.is_send_blocked("conv_a").unwrap());
    assert_eq!(
        core.attachment_draft("conv_a").unwrap().items()[0].id(),
        staged
    );
    let idle = connected(transport());
    send(&idle, "Words only", &[]).unwrap();
    assert_eq!(lines_after_connect(&idle), [format!("POST {EVENTS}")]);
    let core = live(transport());
    assert_eq!(send(&core, "  ", &[]), Err(EmptyMessage));
    let row =
        r#"{"id":"conv_a","status":"idle","created_at":1,"permission_level":4,"archived":true}"#;
    cache_row(&core, row);
    assert_eq!(send(&core, "Hi", &pic()), Err(Archived));
    assert_eq!(lines_after_connect(&core).len(), 0);
    let denied = live(transport());
    denied.transport().on("POST", UPLOAD, 403, "{}");
    assert_eq!(send(&denied, "Hi", &pic()), Err(ReadOnly));
    assert_eq!(lines_after_connect(&denied), [format!("POST {UPLOAD}")]);
    let off = live(transport());
    let body = r#"{"error":{"code":"host_offline","message":"asleep"}}"#;
    off.transport().on("POST", EVENTS, 503, body);
    assert!(matches!(send(&off, "Hi", &pic()), Err(HostOffline { .. })));
    assert!(!off.is_send_blocked("conv_a").unwrap());
}
