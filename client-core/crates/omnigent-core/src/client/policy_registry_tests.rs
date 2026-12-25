//! The policy registry, adding a default policy from it, and member invites.

use super::{PolicyRegistryEntry, coerce_policy_params, invite_from, suggested_policy_name};
use crate::client::test_support::prelude::*;
use std::collections::BTreeMap;
const REGISTRY: &str = r#"{"object":"list","data":[{"handler":"p.loop","kind":"factory","name":"Detect Loop","description":"Stops loops","params_schema":{"type":"object","required":["window"],"properties":{"window":{"type":"integer","default":10},"strict":{"type":"boolean","default":true},"mode":{"type":"string","enum":["ask","deny"]},"pii":{"type":"array","items":{"type":"string","enum":["ssn","email"]},"default":["ssn"]},"repos":{"type":"array","items":{"type":"string"}},"points":{"type":"object"},"ratio":{"type":"number"},"note":{"type":"string","default":"hi"}}}},{"handler":"p.os","kind":"callable","name":"Ask On OS Tools","description":"","params_schema":null}]}"#;
fn vals(spec: &str) -> BTreeMap<String, String> {
    spec.split('|')
        .map(|p| p.split_once('=').unwrap())
        .map(|(k, v)| (k.into(), v.into()))
        .collect()
}

#[test]
fn registry_params_default_policy_and_member_invites() {
    let entries: Vec<PolicyRegistryEntry> =
        run(core_ok("/v1/policy-registry", REGISTRY).policy_registry()).unwrap();
    let f = &entries[0];
    let kinds: Vec<_> = f
        .params
        .iter()
        .map(|p| format!("{}:{:?}", p.key, p.kind))
        .collect();
    let p = |k: &str| f.params.iter().find(|p| p.key == k).unwrap();
    let coerced = coerce_policy_params(&f.params, &vals(r#"window= 20 |strict=false|mode=deny|pii=ssn, email,|points={"web": 2}|ratio=0.5|note="#)).unwrap();
    for bad in ["window=2.5", "ratio=inf", "points=[1]", "points={nope"] {
        assert!(
            coerce_policy_params(&f.params, &vals(bad)).is_err(),
            "{bad}"
        );
    }
    let c = core_local();
    c.transport()
        .on_ok("POST", "/v1/policies", r#"{"id":"pol-9","name":"loops","handler":"p.loop","enabled":true}"#)
        .on_ok("POST", "/auth/invite", r#"{"token":"a+b","register_url":"http://internal:1/register?invite=a+b","expires_at":1700000000,"is_admin":true}"#);
    let add = |i: usize, n: &str, v: &str| {
        run(c.add_default_policy(&entries[i], n, &vals(&format!("window={v}"))))
    };
    let (pol, _, bad, invite) = (
        add(0, " loops ", "5").unwrap(),
        add(1, "os", "5").unwrap(),
        add(0, "x", "a"),
        run(c.invite_member(true)).unwrap(),
    );
    let want_url = format!(
        "{}/register?invite=a%2Bb",
        c.connected_server().unwrap().base_url.trim_end_matches('/')
    );
    asserts! {
        f.is_factory && !entries[1].is_factory && entries[1].params.is_empty();
        p("window").required && p("window").default_value == "10" && p("mode").options == ["ask", "deny"] && suggested_policy_name(f) == "detect_loop";
        invite.url == want_url && invite.is_admin && invite.expires_at == Some(1_700_000_000);
        invite_from(&json!({"token": ""}), "https://x").is_err();
    }
    chk! { bad => Err(SessionError::Rejected { status: 400, .. }); }
    eqs! {
        kinds.join(",") => "mode:Choice,note:Text,pii:MultiChoice,points:Object,ratio:Number,repos:List,strict:Boolean,window:Integer";
        Value::Object(coerced) => json!({"window":20,"strict":false,"mode":"deny","pii":["ssn","email"],"points":{"web":2},"ratio":0.5});
        (pol.id.as_deref(), invite_from(&json!({"token": "t"}), "https://x/mount/").unwrap().url.as_str()) => (Some("pol-9"), "https://x/mount/register?invite=t");
        Value::Array(c.transport().write_bodies()) => json!([{"name":"loops","type":"python","handler":"p.loop","factory_params":{"window":5}},{"name":"os","type":"python","handler":"p.os"},{"is_admin":true}]);
    }
}
