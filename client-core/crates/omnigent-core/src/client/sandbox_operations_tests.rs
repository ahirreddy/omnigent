//! Sandbox session operations and launch-stage change notifications.

use crate::client::test_support::prelude::*;
use crate::sandbox_state::LaunchStage::{self, Cloning, Provisioning};
use crate::sandbox_state::SandboxOperation::{Stop, Wake};
use crate::sandbox_state::SandboxOperationOutcome::{AlreadyRunning, Started, Stopped};
use SessionError::{DeliveryUncertain, ReadOnly, Rejected};
const EVENTS: &str = "/v1/sessions/conv_a/events";

#[test]
fn wake_stop_guards_and_launch_stage_notifications() {
    let core = core_local();
    let op = |kind| run(core.sandbox_operation("conv_a", kind));
    cache_row(
        &core,
        r#"{"id":"conv_a","status":"idle","created_at":1,"permission_level":1}"#,
    );
    let (ro_err, ro_lines) = (op(Wake), lines_after_connect(&core).len());
    core.transport().queue(
        "POST",
        EVENTS,
        [
            (
                202,
                r#"{"queued":false,"recovered":true,"recovery":"runner_relaunched"}"#,
            ),
            (
                202,
                r#"{"queued":false,"recovered":false,"recovery":"already_connected"}"#,
            ),
            (204, ""),
            (
                503,
                r#"{"error":{"code":"runner_unavailable","message":"No runner available."}}"#,
            ),
            (503, "<html>busy</html>"),
            (200, r#"{"queued":false}"#),
        ],
    );
    cache_row(
        &core,
        r#"{"id":"conv_a","status":"idle","created_at":1,"permission_level":2}"#,
    );
    let (w1, w2, st, rej) = (op(Wake), op(Wake), op(Stop), op(Wake));
    for want in ["answered HTTP 503", "`recovered` is missing"] {
        chk! { op(Wake) => Err(DeliveryUncertain { detail }) if detail.contains(want); }
    }
    let (retry, stop) = (
        json!({"type": "retry_session", "data": {}}),
        json!({"type": "stop_session", "data": {}}),
    );
    eqs! {
        (ro_err, ro_lines, w1, w2, st) => (Err(ReadOnly), 0, Ok(Started), Ok(AlreadyRunning), Ok(Stopped));
        (rej, lines_after_connect(&core).len()) => (Err(Rejected { status: 503, message: "No runner available.".into() }), 6);
        core.transport().write_bodies()[..3] => [retry.clone(), retry, stop];
    }
    let c2 = core_ok(
        "/v1/sessions/conv_a/items",
        r#"{"data":[],"has_more":false}"#,
    );
    let rec = record(&c2);
    let stage_of = |ev: ClientEvent| -> Option<Option<LaunchStage>> {
        let ClientEvent::SessionsChanged { sessions } = ev else {
            return None;
        };
        Some(
            sessions[0]
                .configuration
                .as_ref()
                .and_then(|c| c.sandbox_launch.as_ref())
                .map(|l| l.stage),
        )
    };
    for_cases! { (st, want) in {
        (Some(r#"{"stage":"provisioning","provider":"example"}"#), &[Some(Provisioning)][..]);
        (None, &[][..]); (Some(r#"{"stage":"cloning"}"#), &[Some(Cloning)][..]); (Some("null"), &[None][..]);
    } {
        if let Some(s) = st {
            c2.transport().ok("/v1/sessions/conv_a", format!(
                r#"{{"id":"conv_a","status":"idle","created_at":1,"permission_level":4,"harness":"codex-native","runner_id":null,"runner_online":false,"host_id":null,"sandbox_status":{s}}}"#
            ));
        }
        run(c2.conversation_snapshot("conv_a")).unwrap();
        assert_eq!(rec.take().into_iter().filter_map(stage_of).collect::<Vec<_>>(), want);
    }}
}
