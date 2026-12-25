//! Session permissions pagination and workspace sharing toggle.

use crate::client::test_support::prelude::*;
const SESSION: &str = "fedcba9876543210fedcba9876543210";

#[test]
fn permissions_pagination_and_workspace_sharing() {
    let base = format!("/v1/sessions/{SESSION}");
    let row = |x| {
        format!(r#"{{"id":"{SESSION}","status":"idle","created_at":1,"workspace":"/work"{x}}}"#)
    };
    let c = core_queue_ok(
        "GET",
        &format!("{base}/permissions"),
        [
            r#"{"permissions":[{"user_id":"ada","level":4}],"managed_by_automation":{"id":"t1","name":"Nightly triage"},"next_cursor":"c1"}"#,
            r#"{"permissions":[{"user_id":"bob","level":1}],"next_cursor":null}"#,
            r#"{"permissions":[],"managed_by_automation":null}"#,
        ],
    );
    c.transport().on_ok("GET", &base, row("")).on_ok(
        "PATCH",
        &base,
        row(r#","share_workspace_files":true"#),
    );
    let p = run(c.session_permissions(SESSION)).unwrap();
    let auto = p.managed_by.unwrap();
    let (read, enabled) = (
        run(c.workspace_sharing(SESSION)).unwrap(),
        run(c.set_workspace_sharing(SESSION, true)).unwrap().enabled,
    );
    asserts! { !read.enabled && enabled; }
    eqs! {
        (p.grants.iter().map(|g| g.user_id.as_str()).collect::<Vec<_>>(), auto.id.as_str(), auto.name.as_str()) => (vec!["ada", "bob"], "t1", "Nightly triage");
        (run(c.session_permissions(SESSION)).unwrap().managed_by, read.workspace.as_deref(), c.transport().last_body()) => (None, Some("/work"), json!({"share_workspace_files": true}));
    }
}
