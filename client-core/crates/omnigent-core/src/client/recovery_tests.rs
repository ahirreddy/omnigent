//! Failed-turn recovery requests.

use crate::client::test_support::prelude::*;
use crate::recovery::FailureRecovery::{Continue, Resume};

#[test]
fn recovery_events_decode_results_and_respect_read_only_guard() {
    let c = core_queue_ok(
        "POST",
        "/v1/sessions/conv_a/events",
        [
            r#"{"queued":true,"item_id":"i"}"#,
            r#"{"queued":false,"recovered":false}"#,
            r#"{"queued":true,"denied":true,"reason":"policy"}"#,
            "5",
        ],
    );
    let go = |mode| run(c.recover_turn("conv_a", mode));
    let (r1, r2, r3, r4) = (go(Continue), go(Resume), go(Continue), go(Resume));
    let sent = c.transport().taken().len();
    cache_row(
        &c,
        r#"{"id":"conv_a","status":"failed","created_at":1,"permission_level":1}"#,
    );
    let (ro1, ro2) = (go(Continue), go(Resume));
    chk! { r4 => Err(SessionError::DeliveryUncertain { detail }) if detail.contains("acknowledgement"); }
    eqs! {
        (r1, r2, r3) => (Ok(true), Ok(false), Err(SessionError::MessageDenied { reason: Some("policy".into()) }));
        (ro1, ro2, c.transport().taken().len()) => (Err(SessionError::ReadOnly), Err(SessionError::ReadOnly), sent);
        c.transport().write_bodies()[..2] => [json!({"type":"message","data":{"role":"user","content":[{"type":"input_text","text":"Please continue from where you left off."}]}}), json!({"type":"retry_session","data":{}})];
    }
}
