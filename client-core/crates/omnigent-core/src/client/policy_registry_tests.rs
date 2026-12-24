//! The policy registry, adding a default policy from it, and member invites.

use std::collections::BTreeMap;

use futures::executor::block_on;
use serde_json::{Value, json};

use super::super::SessionError;
use super::super::test_support::{Reply, RouteTransport, connected};
use super::{
    PolicyParamKind, PolicyRegistryEntry, coerce_policy_params, invite_from, suggested_policy_name,
};

const REGISTRY: &str = r#"{"object":"list","data":[
  {"handler":"p.loop","kind":"factory","name":"Detect Loop","description":"Stops loops",
   "params_schema":{"type":"object","required":["window"],"properties":{
     "window":{"type":"integer","default":10},"strict":{"type":"boolean","default":true},
     "mode":{"type":"string","enum":["ask","deny"]},
     "pii":{"type":"array","items":{"type":"string","enum":["ssn","email"]},"default":["ssn"]},
     "repos":{"type":"array","items":{"type":"string"}},"points":{"type":"object"},
     "ratio":{"type":"number"},"note":{"type":"string","default":"hi"}}}},
  {"handler":"p.os","kind":"callable","name":"Ask On OS Tools","description":"","params_schema":null}]}"#;

fn values(pairs: &[(&str, &str)]) -> BTreeMap<String, String> {
    pairs
        .iter()
        .map(|(k, v)| ((*k).to_owned(), (*v).to_owned()))
        .collect()
}

fn registry() -> Vec<PolicyRegistryEntry> {
    let transport = RouteTransport::local();
    transport.ok("/v1/policy-registry", REGISTRY);
    block_on(connected(transport).policy_registry()).unwrap()
}

#[test]
fn registry_parses_param_kinds_defaults_and_coerces_values() {
    let entries = registry();
    let factory = &entries[0];
    assert!(factory.is_factory && !entries[1].is_factory && entries[1].params.is_empty());
    let kinds: Vec<_> = factory
        .params
        .iter()
        .map(|p| (p.key.as_str(), p.kind))
        .collect();
    assert_eq!(
        kinds,
        [
            ("mode", PolicyParamKind::Choice),
            ("note", PolicyParamKind::Text),
            ("pii", PolicyParamKind::MultiChoice),
            ("points", PolicyParamKind::Object),
            ("ratio", PolicyParamKind::Number),
            ("repos", PolicyParamKind::List),
            ("strict", PolicyParamKind::Boolean),
            ("window", PolicyParamKind::Integer),
        ]
    );
    let param = |key: &str| factory.params.iter().find(|p| p.key == key).unwrap();
    assert!(param("window").required && param("window").default_value == "10");
    assert_eq!(param("mode").options, ["ask", "deny"]);
    assert_eq!(suggested_policy_name(factory), "detect_loop");

    let coerced = coerce_policy_params(
        &factory.params,
        &values(&[
            ("window", " 20 "),
            ("strict", "false"),
            ("mode", "deny"),
            ("pii", "ssn, email,"),
            ("points", r#"{"web": 2}"#),
            ("ratio", "0.5"),
            ("note", ""),
        ]),
    )
    .unwrap();
    assert_eq!(
        Value::Object(coerced),
        json!({"window": 20, "strict": false, "mode": "deny", "pii": ["ssn", "email"],
               "points": {"web": 2}, "ratio": 0.5})
    );
    for (k, v) in [
        ("window", "2.5"),
        ("ratio", "inf"),
        ("points", "[1]"),
        ("points", "{nope"),
    ] {
        assert!(
            coerce_policy_params(&factory.params, &values(&[(k, v)])).is_err(),
            "{k}={v}"
        );
    }
}

#[test]
fn add_default_policy_and_member_invites() {
    let entries = registry();
    let core = connected(RouteTransport::local());
    core.transport().respond(
        Some("POST"),
        "/v1/policies",
        None,
        Reply::json(
            200,
            r#"{"id":"pol-9","name":"loops","handler":"p.loop","enabled":true}"#,
        ),
    );
    core.transport().respond(
        Some("POST"),
        "/auth/invite",
        None,
        Reply::json(200, r#"{"token":"a+b","register_url":"http://internal:1/register?invite=a+b","expires_at":1700000000,"is_admin":true}"#),
    );
    assert_eq!(
        block_on(core.add_default_policy(&entries[0], " loops ", &values(&[("window", "5")])))
            .unwrap()
            .id
            .as_deref(),
        Some("pol-9")
    );
    block_on(core.add_default_policy(&entries[1], "os", &values(&[("window", "5")]))).unwrap();
    assert!(matches!(
        block_on(core.add_default_policy(&entries[0], "x", &values(&[("window", "a")]))),
        Err(SessionError::Rejected { status: 400, .. })
    ));

    let invite = block_on(core.invite_member(true)).unwrap();
    let base = core.connected_server().unwrap().base_url;
    assert_eq!(
        invite.url,
        format!("{}/register?invite=a%2Bb", base.trim_end_matches('/'))
    );
    assert!(invite.is_admin && invite.expires_at == Some(1_700_000_000));
    assert_eq!(
        core.transport().write_bodies(),
        [
            json!({"name": "loops", "type": "python", "handler": "p.loop", "factory_params": {"window": 5}}),
            json!({"name": "os", "type": "python", "handler": "p.os"}),
            json!({"is_admin": true}),
        ]
    );
    assert!(invite_from(&json!({"token": ""}), "https://x").is_err());
    assert_eq!(
        invite_from(&json!({"token": "t"}), "https://x/mount/")
            .unwrap()
            .url,
        "https://x/mount/register?invite=t"
    );
}
