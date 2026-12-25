//! Session browser target label and browser relay permission guard.

use super::{BROWSER_TARGET_LABEL, BrowserTarget as T};
use crate::client::test_support::prelude::*;
const SESS: &str = "/v1/sessions/conv_a";

#[test]
fn browser_target_and_relay_permission_guard() {
    let c = core_local();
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
    for tgt in [T::Remote, T::Auto] {
        run(c.set_browser_target("conv_a", tgt)).unwrap();
    }
    let b = c.transport().write_bodies();
    let click = json!({"button": "right"});
    let check = |on| run(c.browser_relay_refusal("conv_a", "click", &click, on)).unwrap();
    assert!(check(false).is_some());
    for (v, ok) in [("", false), ("trusted", false), ("on", true)] {
        set("omnigent.browser_agent_tools", v);
        assert_eq!(check(true).is_none(), ok);
    }
    eqs! {
        (b[0]["labels"][BROWSER_TARGET_LABEL].as_str(), b[1]["labels"][BROWSER_TARGET_LABEL].as_str()) => (Some("remote"), Some(""));
        run(c.browser_relay_refusal("conv_a", "click", &json!({"ref": 1}), false)) => Ok(None);
    }
}
