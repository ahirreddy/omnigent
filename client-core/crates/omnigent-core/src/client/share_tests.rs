//! Session permissions pagination and workspace sharing toggle.

use super::super::test_support::{RouteTransport, connected, json_str, run};

const SESSION: &str = "fedcba9876543210fedcba9876543210";

#[test]
fn permissions_pagination_and_workspace_sharing() {
    let base = format!("/v1/sessions/{SESSION}");
    let row = |x| {
        format!(r#"{{"id":"{SESSION}","status":"idle","created_at":1,"workspace":"/work"{x}}}"#)
    };
    let t = RouteTransport::local();
    let pages = [
        r#"{"permissions":[{"user_id":"ada","level":4}],"managed_by_automation":{"id":"t1","name":"Nightly triage"},"next_cursor":"c1"}"#,
        r#"{"permissions":[{"user_id":"bob","level":1}],"next_cursor":null}"#,
        r#"{"permissions":[],"managed_by_automation":null}"#,
    ];
    t.queue_ok("GET", &format!("{base}/permissions"), pages);
    t.on_ok("GET", &base, row(""));
    t.on_ok("PATCH", &base, row(r#","share_workspace_files":true"#));
    let c = connected(t);
    let p = run(c.session_permissions(SESSION)).unwrap();
    let users: Vec<_> = p.grants.iter().map(|g| g.user_id.as_str()).collect();
    assert_eq!(users, ["ada", "bob"]);
    let auto = p.managed_by.unwrap();
    assert!(auto.id == "t1" && auto.name == "Nightly triage");
    assert_eq!(
        run(c.session_permissions(SESSION)).unwrap().managed_by,
        None
    );
    let read = run(c.workspace_sharing(SESSION)).unwrap();
    assert!(!read.enabled && read.workspace.as_deref() == Some("/work"));
    assert!(run(c.set_workspace_sharing(SESSION, true)).unwrap().enabled);
    assert_eq!(
        c.transport().last_body(),
        json_str(r#"{"share_workspace_files":true}"#)
    );
}
