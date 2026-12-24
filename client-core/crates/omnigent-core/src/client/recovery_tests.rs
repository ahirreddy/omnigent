//! Failed-turn recovery requests.

use futures::executor::block_on;
use serde_json::json;

use super::SessionError;
use super::test_support::{
    Reply, RouteTransport, body_json, cache_row, connected, lines_after_connect,
};
use crate::recovery::FailureRecovery;

const EVENTS: &str = "/v1/sessions/conv_a/events";

#[test]
fn continue_and_resume_post_expected_events_and_decode_results() {
    let transport = RouteTransport::local();
    transport.enqueue(
        "POST",
        EVENTS,
        vec![
            Reply::json(200, r#"{"queued":true,"item_id":"i"}"#),
            Reply::json(200, r#"{"queued":false,"recovered":false}"#),
            Reply::json(200, r#"{"queued":true,"denied":true,"reason":"policy"}"#),
            Reply::json(200, "5"),
        ],
    );
    let core = connected(transport);
    assert_eq!(
        block_on(core.recover_turn("conv_a", FailureRecovery::Continue)),
        Ok(true)
    );
    assert_eq!(
        block_on(core.recover_turn("conv_a", FailureRecovery::Resume)),
        Ok(false)
    );
    assert_eq!(
        block_on(core.recover_turn("conv_a", FailureRecovery::Continue)),
        Err(SessionError::MessageDenied {
            reason: Some("policy".into())
        })
    );
    assert!(matches!(
        block_on(core.recover_turn("conv_a", FailureRecovery::Resume)),
        Err(SessionError::DeliveryUncertain { detail }) if detail.contains("acknowledgement")
    ));
    let bodies: Vec<_> = core.transport().writes().iter().map(body_json).collect();
    assert_eq!(
        bodies[0],
        json!({"type": "message", "data": {"role": "user", "content": [
            {"type": "input_text", "text": "Please continue from where you left off."}]}})
    );
    assert_eq!(bodies[1], json!({"type": "retry_session", "data": {}}));
}

#[test]
fn recovery_is_blocked_for_read_only_cached_sessions() {
    let core = connected(RouteTransport::local());
    cache_row(
        &core,
        r#"{"id":"conv_a","status":"failed","created_at":1,"permission_level":1}"#,
    );
    for recovery in [FailureRecovery::Continue, FailureRecovery::Resume] {
        assert_eq!(
            block_on(core.recover_turn("conv_a", recovery)),
            Err(SessionError::ReadOnly)
        );
    }
    assert_eq!(lines_after_connect(&core), Vec::<String>::new());
}
