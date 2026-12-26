//! Omni Advisor user settings and switch.

use crate::client::test_support::prelude::*;

#[test]
fn advisor_settings_and_user_switch() {
    let reply = r#"{"workspace_enabled":true,"user_enabled":false,"enabled":false}"#;
    let t = RouteTransport::local();
    t.queue_ok(
        "GET",
        "/v1/proactive-agent/settings",
        [
            r#"{"workspace_enabled":false,"user_enabled":true,"enabled":false}"#,
            "{}",
        ],
    )
    .queue(
        "PUT",
        "/v1/proactive-agent/settings/me",
        [(200, reply), (403, "{}")],
    );
    let core = connected(t);
    let (s, s2) = (
        run(core.advisor_settings()).unwrap(),
        run(core.advisor_settings()).unwrap(),
    );
    let me = run(core.set_advisor_enabled(false)).unwrap();
    let forb = run(core.set_advisor_enabled(true));
    asserts! { !s.shows_on(); s2.shows_on(); !me.user_enabled && !me.shows_on(); }
    eqs! {
        forb => Err(SessionError::Forbidden);
        Value::Array(core.transport().write_bodies()) => json!([{"enabled":false},{"enabled":true}]);
    }
}
