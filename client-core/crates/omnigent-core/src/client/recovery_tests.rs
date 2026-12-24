//! Failed-turn recovery requests.

use super::SessionError;
use super::test_support::{RouteTransport, cache_row, connected, json_str, run};
use crate::recovery::FailureRecovery::{Continue, Resume};

const EVENTS: &str = "/v1/sessions/conv_a/events";

#[test]
fn recovery_events_decode_results_and_respect_read_only_guard() {
    let r1 = r#"{"queued":true,"item_id":"i"}"#;
    let r2 = r#"{"queued":false,"recovered":false}"#;
    let r3 = r#"{"queued":true,"denied":true,"reason":"policy"}"#;
    let core = connected(RouteTransport::local());
    core.transport().queue_ok("POST", EVENTS, [r1, r2, r3, "5"]);
    let go = |mode| run(core.recover_turn("conv_a", mode));

    assert_eq!((go(Continue), go(Resume)), (Ok(true), Ok(false)));
    let denied = SessionError::MessageDenied {
        reason: Some("policy".into()),
    };
    assert_eq!(go(Continue), Err(denied));
    let err = go(Resume);
    assert!(
        matches!(err, Err(SessionError::DeliveryUncertain { detail }) if detail.contains("acknowledgement"))
    );

    let msg = json_str(
        r#"{"type":"message","data":{"role":"user","content":[{"type":"input_text","text":"Please continue from where you left off."}]}}"#,
    );
    let retry = json_str(r#"{"type":"retry_session","data":{}}"#);
    assert_eq!(core.transport().write_bodies()[..2], [msg, retry]);

    let sent = core.transport().taken().len();
    let ro = r#"{"id":"conv_a","status":"failed","created_at":1,"permission_level":1}"#;
    cache_row(&core, ro);
    for mode in [Continue, Resume] {
        assert_eq!(go(mode), Err(SessionError::ReadOnly));
    }
    assert_eq!(core.transport().taken().len(), sent);
}
