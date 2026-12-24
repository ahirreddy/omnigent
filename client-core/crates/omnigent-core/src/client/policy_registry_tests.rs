//! The policy registry, adding a default policy from it, and member invites.

use std::collections::BTreeMap;

use serde_json::Value;

use super::super::SessionError as E;
use super::super::test_support::{RouteTransport, connected, core_ok, json_str, run};
use super::{PolicyRegistryEntry, coerce_policy_params, invite_from, suggested_policy_name};

const REGISTRY: &str = r#"{"object":"list","data":[{"handler":"p.loop","kind":"factory","name":"Detect Loop","description":"Stops loops","params_schema":{"type":"object","required":["window"],"properties":{"window":{"type":"integer","default":10},"strict":{"type":"boolean","default":true},"mode":{"type":"string","enum":["ask","deny"]},"pii":{"type":"array","items":{"type":"string","enum":["ssn","email"]},"default":["ssn"]},"repos":{"type":"array","items":{"type":"string"}},"points":{"type":"object"},"ratio":{"type":"number"},"note":{"type":"string","default":"hi"}}}},{"handler":"p.os","kind":"callable","name":"Ask On OS Tools","description":"","params_schema":null}]}"#;

fn vals(spec: &str) -> BTreeMap<String, String> {
    spec.split('|')
        .map(|p| p.split_once('=').unwrap())
        .map(|(k, v)| (k.into(), v.into()))
        .collect()
}

fn registry() -> Vec<PolicyRegistryEntry> {
    run(core_ok("/v1/policy-registry", REGISTRY).policy_registry()).unwrap()
}

#[test]
fn registry_parses_param_kinds_defaults_and_coerces_values() {
    let entries = registry();
    let f = &entries[0];
    assert!(f.is_factory && !entries[1].is_factory);
    assert_eq!(entries[1].params.len(), 0);
    let kinds: Vec<_> = f
        .params
        .iter()
        .map(|p| format!("{}:{:?}", p.key, p.kind))
        .collect();
    let want = "mode:Choice,note:Text,pii:MultiChoice,points:Object,ratio:Number,repos:List,strict:Boolean,window:Integer";
    assert_eq!(kinds.join(","), want);
    let p = |k: &str| f.params.iter().find(|p| p.key == k).unwrap();
    assert!(p("window").required && p("window").default_value == "10");
    assert!(p("mode").options == ["ask", "deny"] && suggested_policy_name(f) == "detect_loop");

    let spec =
        r#"window= 20 |strict=false|mode=deny|pii=ssn, email,|points={"web": 2}|ratio=0.5|note="#;
    let coerced = coerce_policy_params(&f.params, &vals(spec)).unwrap();
    let want = r#"{"window":20,"strict":false,"mode":"deny","pii":["ssn","email"],"points":{"web":2},"ratio":0.5}"#;
    assert_eq!(Value::Object(coerced), json_str(want));
    for bad in ["window=2.5", "ratio=inf", "points=[1]", "points={nope"] {
        assert!(
            coerce_policy_params(&f.params, &vals(bad)).is_err(),
            "{bad}"
        );
    }
}

#[test]
fn add_default_policy_and_member_invites() {
    let entries = registry();
    let c = connected(RouteTransport::local());
    let pol = r#"{"id":"pol-9","name":"loops","handler":"p.loop","enabled":true}"#;
    let inv = r#"{"token":"a+b","register_url":"http://internal:1/register?invite=a+b","expires_at":1700000000,"is_admin":true}"#;
    c.transport().on_ok("POST", "/v1/policies", pol);
    c.transport().on_ok("POST", "/auth/invite", inv);
    let add = |i: usize, n: &str, v: &str| {
        run(c.add_default_policy(&entries[i], n, &vals(&format!("window={v}"))))
    };
    assert_eq!(add(0, " loops ", "5").unwrap().id.as_deref(), Some("pol-9"));
    add(1, "os", "5").unwrap();
    let bad = add(0, "x", "a");
    assert!(matches!(bad, Err(E::Rejected { status: 400, .. })));

    let invite = run(c.invite_member(true)).unwrap();
    let base = c.connected_server().unwrap().base_url;
    let want_url = format!("{}/register?invite=a%2Bb", base.trim_end_matches('/'));
    assert!(invite.url == want_url && invite.is_admin && invite.expires_at == Some(1_700_000_000));
    let b1 = r#"{"name":"loops","type":"python","handler":"p.loop","factory_params":{"window":5}}"#;
    let b2 = r#"{"name":"os","type":"python","handler":"p.os"}"#;
    let want_b = [b1, b2, r#"{"is_admin":true}"#].map(json_str);
    assert_eq!(c.transport().write_bodies(), want_b);
    assert!(invite_from(&json_str(r#"{"token":""}"#), "https://x").is_err());
    let mounted = invite_from(&json_str(r#"{"token":"t"}"#), "https://x/mount/").unwrap();
    assert_eq!(mounted.url, "https://x/mount/register?invite=t");
}
