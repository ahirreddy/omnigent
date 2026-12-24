//! Session browser target label and browser relay permission guard.

use super::{BROWSER_TARGET_LABEL, BrowserTarget as T};
use crate::client::test_support::{RouteTransport, connected, json_str, run};

const SESS: &str = "/v1/sessions/conv_a";

#[test]
fn browser_target_and_relay_permission_guard() {
    let c = connected(RouteTransport::local());
    let set = |k: &str, v: &str| {
        let lbl = if v.is_empty() {
            "{}".into()
        } else {
            format!(r#"{{"{k}":"{v}"}}"#)
        };
        c.transport()
            .ok(SESS, format!(r#"{{"id":"conv_a","labels":{lbl}}}"#));
    };
    for (v, want) in [("local", T::Local), ("phone", T::Auto), ("", T::Auto)] {
        set(BROWSER_TARGET_LABEL, v);
        assert_eq!(run(c.browser_target("conv_a")).unwrap(), want);
    }
    c.transport().on_ok("PATCH", SESS, "{}");
    run(c.set_browser_target("conv_a", T::Remote)).unwrap();
    run(c.set_browser_target("conv_a", T::Auto)).unwrap();
    let b = c.transport().write_bodies();
    assert_eq!(b[0]["labels"][BROWSER_TARGET_LABEL], "remote");
    assert_eq!(b[1]["labels"][BROWSER_TARGET_LABEL], "");
    let click = json_str(r#"{"button":"right"}"#);
    let check = |on| run(c.browser_relay_refusal("conv_a", "click", &click, on)).unwrap();
    assert!(check(false).is_some());
    for (v, ok) in [("", false), ("trusted", false), ("on", true)] {
        set("omnigent.browser_agent_tools", v);
        assert_eq!(check(true).is_none(), ok);
    }
    let plain = json_str(r#"{"ref":1}"#);
    let r = run(c.browser_relay_refusal("conv_a", "click", &plain, false));
    assert_eq!(r, Ok(None));
}
