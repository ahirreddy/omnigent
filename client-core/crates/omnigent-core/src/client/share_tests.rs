//! Session permissions pagination and workspace sharing toggle.

use futures::executor::block_on;
use serde_json::json;

use super::super::test_support::{Reply, RouteTransport, connected};
use super::*;

const SESSION: &str = "fedcba9876543210fedcba9876543210";

#[test]
fn permissions_paginate_and_report_managing_automation() {
    let core = connected(RouteTransport::local());
    let path = format!("/v1/sessions/{SESSION}/permissions");
    core.transport().enqueue(
        "GET",
        &path,
        vec![
            Reply::json(200, r#"{"permissions":[{"user_id":"ada","level":4}],"managed_by_automation":{"id":"t1","name":"Nightly triage"},"next_cursor":"c1"}"#),
            Reply::json(200, r#"{"permissions":[{"user_id":"bob","level":1}],"next_cursor":null}"#),
            Reply::json(200, r#"{"permissions":[],"managed_by_automation":null}"#),
        ],
    );
    let permissions = block_on(core.session_permissions(SESSION)).unwrap();
    assert_eq!(
        permissions
            .grants
            .iter()
            .map(|g| g.user_id.as_str())
            .collect::<Vec<_>>(),
        ["ada", "bob"]
    );
    assert_eq!(
        permissions.managed_by,
        Some(ManagingAutomation {
            id: "t1".into(),
            name: "Nightly triage".into()
        })
    );
    assert_eq!(
        block_on(core.session_permissions(SESSION))
            .unwrap()
            .managed_by,
        None
    );
}

#[test]
fn workspace_sharing_reads_and_patches_session() {
    let core = connected(RouteTransport::local());
    let path = format!("/v1/sessions/{SESSION}");
    core.transport().enqueue(
        "GET",
        &path,
        vec![Reply::json(
            200,
            format!(r#"{{"id":"{SESSION}","status":"idle","created_at":1,"workspace":"/work"}}"#),
        )],
    );
    core.transport().enqueue(
        "PATCH",
        &path,
        vec![Reply::json(200, format!(r#"{{"id":"{SESSION}","status":"idle","created_at":1,"workspace":"/work","share_workspace_files":true}}"#))],
    );
    let read = block_on(core.workspace_sharing(SESSION)).unwrap();
    assert!(!read.enabled && read.workspace.as_deref() == Some("/work"));
    assert!(
        block_on(core.set_workspace_sharing(SESSION, true))
            .unwrap()
            .enabled
    );
    assert_eq!(
        core.transport().write_bodies().pop().unwrap(),
        json!({"share_workspace_files": true})
    );
}
