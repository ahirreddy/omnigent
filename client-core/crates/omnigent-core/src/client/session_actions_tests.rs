//! Stop, delete and leave: requests, permission guards and list updates.

use futures::executor::block_on;
use serde_json::json;

use super::super::test_support::{
    Reply, RouteTransport, cache_row, connected, lines_after_connect, query_value, record,
};
use super::super::{ClientEvent, SessionError};

const OWNED_HOST_SPAWNED: &str = r#"{"id":"conv_a","status":"running","created_at":1,"permission_level":4,"host_id":"host-1","runner_id":"runner-1"}"#;

#[test]
fn stop_and_leave_session_requests_and_guards() {
    let transport = RouteTransport::local();
    transport.respond(
        Some("POST"),
        "/v1/sessions/conv_a/events",
        None,
        Reply::json(202, "{}"),
    );
    transport.respond(
        Some("DELETE"),
        "/v1/sessions/conv_a/permissions/local",
        None,
        Reply::json(204, ""),
    );
    let core = connected(transport);
    let recorder = record(&core);
    block_on(core.stop_session("conv_a")).unwrap();
    assert_eq!(
        core.transport().write_bodies(),
        [json!({"type": "stop_session", "data": {}})]
    );
    block_on(core.leave_session("conv_a")).unwrap();
    assert!(
        recorder
            .take()
            .iter()
            .any(|e| matches!(e, ClientEvent::SessionsRemoved { .. }))
    );

    let read_only = connected(RouteTransport::local());
    cache_row(
        &read_only,
        r#"{"id":"conv_a","status":"running","created_at":1,"permission_level":1}"#,
    );
    assert_eq!(
        block_on(read_only.stop_session("conv_a")),
        Err(SessionError::ReadOnly)
    );
    assert_eq!(lines_after_connect(&read_only), Vec::<String>::new());
}

#[test]
fn delete_session_stops_host_runner_supports_branch_and_guards_owner() {
    let transport = RouteTransport::local();
    transport.respond(
        Some("POST"),
        "/v1/sessions/conv_a/events",
        None,
        Reply::json(409, r#"{"error":{"message":"runner offline"}}"#),
    );
    transport.enqueue(
        "DELETE",
        "/v1/sessions/conv_a",
        vec![
            Reply::json(204, "{}"),
            Reply::json(200, "{}"),
            Reply::json(200, "{}"),
        ],
    );
    let core = connected(transport);
    cache_row(&core, OWNED_HOST_SPAWNED);
    let recorder = record(&core);
    block_on(core.delete_session("conv_a")).unwrap();
    assert_eq!(
        lines_after_connect(&core),
        [
            "POST /v1/sessions/conv_a/events",
            "DELETE /v1/sessions/conv_a"
        ]
    );
    assert!(recorder.take().iter().any(|e| matches!(
        e,
        ClientEvent::SessionsRemoved { ids } if ids == &["conv_a".to_owned()]
    )));
    assert_eq!(core.cached_summary("conv_a"), None);

    // Uncached sessions skip the stop POST and forward delete_branch when requested.
    block_on(core.delete_session("conv_a")).unwrap();
    block_on(core.delete_session_with_branch("conv_a", true)).unwrap();
    let writes = core.transport().writes();
    assert_eq!(query_value(&writes[2], "delete_branch"), None);
    assert_eq!(
        query_value(&writes[3], "delete_branch").as_deref(),
        Some("true")
    );

    let editor = connected(RouteTransport::local());
    cache_row(
        &editor,
        r#"{"id":"conv_a","status":"idle","created_at":1,"permission_level":2}"#,
    );
    assert_eq!(
        block_on(editor.delete_session("conv_a")),
        Err(SessionError::ReadOnly)
    );
    assert_eq!(lines_after_connect(&editor), Vec::<String>::new());
}
