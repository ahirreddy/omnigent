//! Sandbox session operations and launch-stage change notifications.

use futures::executor::block_on;
use serde_json::json;

use super::test_support::{
    Reply, RouteTransport, body_json, cache_row, connected, lines_after_connect, record,
};
use super::{ClientEvent, SessionError};
use crate::sandbox_state::{LaunchStage, SandboxOperation, SandboxOperationOutcome};

const EVENTS: &str = "/v1/sessions/conv_a/events";

#[test]
fn wake_stop_guards_and_error_classification() {
    let guarded = connected(RouteTransport::local());
    cache_row(
        &guarded,
        r#"{"id":"conv_a","status":"idle","created_at":1,"permission_level":1}"#,
    );
    assert_eq!(
        block_on(guarded.sandbox_operation("conv_a", SandboxOperation::Wake)),
        Err(SessionError::ReadOnly)
    );
    assert_eq!(lines_after_connect(&guarded), Vec::<String>::new());

    let transport = RouteTransport::local();
    transport.enqueue(
        "POST",
        EVENTS,
        vec![
            Reply::json(
                202,
                r#"{"queued":false,"recovered":true,"recovery":"runner_relaunched"}"#,
            ),
            Reply::json(
                202,
                r#"{"queued":false,"recovered":false,"recovery":"already_connected"}"#,
            ),
            Reply::json(204, ""),
            Reply::json(
                503,
                r#"{"error":{"code":"runner_unavailable","message":"No runner available."}}"#,
            ),
            Reply::json(503, "<html>busy</html>"),
            Reply::json(200, r#"{"queued":false}"#),
        ],
    );
    let core = connected(transport);
    cache_row(
        &core,
        r#"{"id":"conv_a","status":"idle","created_at":1,"permission_level":2}"#,
    );
    assert_eq!(
        block_on(core.sandbox_operation("conv_a", SandboxOperation::Wake)),
        Ok(SandboxOperationOutcome::Started)
    );
    assert_eq!(
        block_on(core.sandbox_operation("conv_a", SandboxOperation::Wake)),
        Ok(SandboxOperationOutcome::AlreadyRunning)
    );
    assert_eq!(
        block_on(core.sandbox_operation("conv_a", SandboxOperation::Stop)),
        Ok(SandboxOperationOutcome::Stopped)
    );
    assert_eq!(
        block_on(core.sandbox_operation("conv_a", SandboxOperation::Wake)),
        Err(SessionError::Rejected {
            status: 503,
            message: "No runner available.".into()
        })
    );
    for expected in ["answered HTTP 503", "`recovered` is missing"] {
        assert!(matches!(
            block_on(core.sandbox_operation("conv_a", SandboxOperation::Wake)),
            Err(SessionError::DeliveryUncertain { detail }) if detail.contains(expected)
        ));
    }
    let bodies: Vec<_> = core
        .transport()
        .writes()
        .iter()
        .take(3)
        .map(body_json)
        .collect();
    assert_eq!(
        bodies,
        [
            json!({"type": "retry_session", "data": {}}),
            json!({"type": "retry_session", "data": {}}),
            json!({"type": "stop_session", "data": {}})
        ]
    );
    assert_eq!(lines_after_connect(&core).len(), 6);
}

#[test]
fn conversation_snapshot_notifies_only_when_launch_stage_changes() {
    let session = |status: &str| {
        format!(
            r#"{{"id":"conv_a","status":"idle","created_at":1,"permission_level":4,"harness":"codex-native","runner_id":null,"runner_online":false,"host_id":null,"sandbox_status":{status}}}"#
        )
    };
    let transport = RouteTransport::local();
    transport.ok(
        "/v1/sessions/conv_a/items",
        r#"{"data":[],"has_more":false}"#,
    );
    transport.ok(
        "/v1/sessions/conv_a",
        session(r#"{"stage":"provisioning","provider":"example"}"#),
    );
    let core = connected(transport);
    let recorder = record(&core);
    let stages = || -> Vec<Option<LaunchStage>> {
        recorder
            .take()
            .into_iter()
            .filter_map(|e| match e {
                ClientEvent::SessionsChanged { sessions } => Some(
                    sessions[0]
                        .configuration
                        .as_ref()
                        .and_then(|c| c.sandbox_launch.as_ref())
                        .map(|l| l.stage),
                ),
                _ => None,
            })
            .collect()
    };
    block_on(core.conversation_snapshot("conv_a")).unwrap();
    assert_eq!(stages(), [Some(LaunchStage::Provisioning)]);
    block_on(core.conversation_snapshot("conv_a")).unwrap();
    assert_eq!(stages(), []);
    core.transport()
        .ok("/v1/sessions/conv_a", session(r#"{"stage":"cloning"}"#));
    block_on(core.conversation_snapshot("conv_a")).unwrap();
    assert_eq!(stages(), [Some(LaunchStage::Cloning)]);
    core.transport().ok("/v1/sessions/conv_a", session("null"));
    block_on(core.conversation_snapshot("conv_a")).unwrap();
    assert_eq!(stages(), [None]);
}
