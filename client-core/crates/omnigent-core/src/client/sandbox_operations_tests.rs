//! Sandbox session operations and launch-stage change notifications.

use super::ClientEvent;
use super::SessionError::{DeliveryUncertain, ReadOnly, Rejected};
use super::test_support::{
    RouteTransport, cache_row, connected, core_ok, json_str, lines_after_connect, record, run,
};
use crate::sandbox_state::LaunchStage::{self, Cloning, Provisioning};
use crate::sandbox_state::SandboxOperation::{Stop, Wake};
use crate::sandbox_state::SandboxOperationOutcome::{AlreadyRunning, Started, Stopped};

const EVENTS: &str = "/v1/sessions/conv_a/events";

#[test]
fn wake_stop_guards_and_error_classification() {
    let core = connected(RouteTransport::local());
    let op = |kind| run(core.sandbox_operation("conv_a", kind));
    let ro = r#"{"id":"conv_a","status":"idle","created_at":1,"permission_level":1}"#;
    cache_row(&core, ro);
    assert_eq!(op(Wake), Err(ReadOnly));
    assert_eq!(lines_after_connect(&core).len(), 0);
    let r1 = r#"{"queued":false,"recovered":true,"recovery":"runner_relaunched"}"#;
    let r2 = r#"{"queued":false,"recovered":false,"recovery":"already_connected"}"#;
    let r4 = r#"{"error":{"code":"runner_unavailable","message":"No runner available."}}"#;
    let r6 = r#"{"queued":false}"#;
    let q2 = [(503, r4), (503, "<html>busy</html>"), (200, r6)];
    let api = core.transport();
    api.queue("POST", EVENTS, [(202, r1), (202, r2), (204, "")]);
    api.queue("POST", EVENTS, q2);
    let rw = r#"{"id":"conv_a","status":"idle","created_at":1,"permission_level":2}"#;
    cache_row(&core, rw);
    assert!(op(Wake) == Ok(Started) && op(Wake) == Ok(AlreadyRunning) && op(Stop) == Ok(Stopped));
    let rej = Rejected {
        status: 503,
        message: "No runner available.".into(),
    };
    assert_eq!(op(Wake), Err(rej));
    for want in ["answered HTTP 503", "`recovered` is missing"] {
        assert!(matches!(op(Wake), Err(DeliveryUncertain { detail }) if detail.contains(want)));
    }
    let retry = json_str(r#"{"type":"retry_session","data":{}}"#);
    let stop = json_str(r#"{"type":"stop_session","data":{}}"#);
    assert_eq!(api.write_bodies()[..3], [retry.clone(), retry, stop]);
    assert_eq!(lines_after_connect(&core).len(), 6);
}

#[test]
fn conversation_snapshot_notifies_only_when_launch_stage_changes() {
    let items = "/v1/sessions/conv_a/items";
    let core = core_ok(items, r#"{"data":[],"has_more":false}"#);
    let rec = record(&core);
    let stage_of = |ev: ClientEvent| -> Option<Option<LaunchStage>> {
        let ClientEvent::SessionsChanged { sessions } = ev else {
            return None;
        };
        let cfg = sessions[0].configuration.as_ref();
        Some(cfg.and_then(|c| c.sandbox_launch.as_ref()).map(|l| l.stage))
    };
    let s1 = r#"{"stage":"provisioning","provider":"example"}"#;
    let steps: [(Option<&str>, &[Option<LaunchStage>]); 4] = [
        (Some(s1), &[Some(Provisioning)]),
        (None, &[]),
        (Some(r#"{"stage":"cloning"}"#), &[Some(Cloning)]),
        (Some("null"), &[None]),
    ];
    for (st, want) in steps {
        if let Some(s) = st {
            let body = format!(
                r#"{{"id":"conv_a","status":"idle","created_at":1,"permission_level":4,"harness":"codex-native","runner_id":null,"runner_online":false,"host_id":null,"sandbox_status":{s}}}"#
            );
            core.transport().ok("/v1/sessions/conv_a", body);
        }
        run(core.conversation_snapshot("conv_a")).unwrap();
        let got: Vec<_> = rec.take().into_iter().filter_map(stage_of).collect();
        assert_eq!(got, want);
    }
}
