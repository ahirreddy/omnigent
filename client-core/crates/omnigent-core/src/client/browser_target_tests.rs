//! Session browser target label and browser relay permission guard.

use futures::executor::block_on;
use serde_json::json;

use super::{BROWSER_TARGET_LABEL, BrowserTarget};
use crate::client::test_support::{Reply, RouteTransport, body_json, connected};

const SESSION: &str = "/v1/sessions/conv_a";

#[test]
fn browser_target_reads_and_writes_session_label() {
    let core = connected(RouteTransport::local());
    for (labels, expected) in [
        (
            r#"{"omnigent.browser_target":"local"}"#,
            BrowserTarget::Local,
        ),
        (
            r#"{"omnigent.browser_target":"phone"}"#,
            BrowserTarget::Auto,
        ),
        ("{}", BrowserTarget::Auto),
    ] {
        core.transport()
            .ok(SESSION, format!(r#"{{"id":"conv_a","labels":{labels}}}"#));
        assert_eq!(block_on(core.browser_target("conv_a")).unwrap(), expected);
    }
    core.transport()
        .respond(Some("PATCH"), SESSION, None, Reply::json(200, "{}"));
    block_on(core.set_browser_target("conv_a", BrowserTarget::Remote)).unwrap();
    block_on(core.set_browser_target("conv_a", BrowserTarget::Auto)).unwrap();
    let values: Vec<_> = core
        .transport()
        .writes()
        .iter()
        .map(|r| body_json(r)["labels"][BROWSER_TARGET_LABEL].clone())
        .collect();
    assert_eq!(values, ["remote", ""]);
}

#[test]
fn advanced_relay_inputs_require_local_switch_and_session_grant() {
    let core = connected(RouteTransport::local());
    let click = json!({"button": "right"});
    let verify =
        |enabled| block_on(core.browser_relay_refusal("conv_a", "click", &click, enabled)).unwrap();
    assert!(verify(false).is_some());
    for (labels, allowed) in [
        ("{}", false),
        (r#"{"omnigent.browser_agent_tools":"trusted"}"#, false),
        (r#"{"omnigent.browser_agent_tools":"on"}"#, true),
    ] {
        core.transport()
            .ok(SESSION, format!(r#"{{"id":"conv_a","labels":{labels}}}"#));
        assert_eq!(verify(true).is_none(), allowed);
    }
    assert_eq!(
        block_on(core.browser_relay_refusal("conv_a", "click", &json!({"ref": 1}), false)).unwrap(),
        None
    );
}
