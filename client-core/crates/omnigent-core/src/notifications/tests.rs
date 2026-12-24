//! Ported `NativeNotificationTests`, hosted auth / Databricks routing, and `useIdleNotifications`.

use omnigent_protocol::SessionListItem;
use serde_json::{Value, json};

use super::*;
use crate::auth::SecretString;
use crate::auth::endpoint::ServerEndpoint;
use crate::auth::testing::WORKSPACE_DOMAIN;
use crate::http::{HttpRequest, HttpResponse, TransportError};

type NErr = NotificationError;
type NKind = NotificationKind;
type PErr = PushError;
type Pres = PushPresentation;

const TOKEN: &str = "fixture-token-not-a-real-credential";
const BASE: &str = "https://example.invalid";

fn val(raw: &str) -> Value {
    serde_json::from_str(raw).unwrap()
}

fn payload(server: &str, user: &str, ws: &str, session: &str, event: &str) -> Value {
    json!({"omnigent": {"version": 1, "server_url": server, "user_id": user, "workspace_id": ws, "session_id": session, "event_id": event, "kind": "approval"}})
}

fn route(value: &Value) -> NotificationRoute {
    NotificationRoute::from_payload(value).unwrap()
}

#[allow(
    clippy::unnecessary_wraps,
    reason = "mappers take host transport Result"
)]
fn resp(status: u16, body: &str) -> Result<HttpResponse, TransportError> {
    let (headers, body) = (Vec::new(), body.as_bytes().to_vec());
    Ok(HttpResponse {
        status,
        headers,
        body,
    })
}

fn header<'a>(req: &'a HttpRequest, name: &str) -> Option<&'a str> {
    let found = req
        .headers
        .iter()
        .find(|hdr| hdr.name.eq_ignore_ascii_case(name));
    Some(found?.value.as_str())
}

fn view(active: Option<&str>, window_focused: bool) -> ViewContext {
    let active_session_id = active.map(str::to_owned);
    ViewContext {
        active_session_id,
        window_focused,
    }
}

fn row(spec: &str) -> SessionListItem {
    let mut parts = spec.split_whitespace();
    let (id, st) = (parts.next().unwrap(), parts.next().unwrap());
    let mut item = json!({"id": id, "status": st, "created_at": 1, "title": format!("Title {id}")});
    for flag in parts {
        match flag.split_once('=') {
            Some(("t", num)) => item["turns_started"] = json!(num.parse::<u64>().unwrap()),
            Some((_, num)) => {
                item["pending_elicitations_count"] = json!(num.parse::<u64>().unwrap());
            }
            None if flag == "offline" => item["runner_online"] = json!(false),
            None => item["archived"] = json!(true),
        }
    }
    serde_json::from_value(item).unwrap()
}

fn play(tr: &mut AttentionTracker, vw: &ViewContext, script: &str) -> Vec<AttentionNotification> {
    let mut last = Vec::new();
    for step in script.split(';').map(str::trim) {
        let (spec, at) = step.rsplit_once('@').unwrap();
        let rows: Vec<_> = (spec != "-").then(|| row(spec)).into_iter().collect();
        last = tr.observe(&rows, vw, at.parse().unwrap(), true);
    }
    last
}

#[test]
fn scoped_route_canonicalizes_validates_and_checks_loopback() {
    let pay = |srv: &str, sess: &str| payload(srv, "alice", "0", sess, "e");
    let canon = route(&pay("https://EXAMPLE.invalid:443/api/one/", "conv_a"));
    let url = canon.scope.server_url();
    assert_eq!(url, "https://example.invalid/api/one");
    let diff = "https://example.invalid/api/two alice 0|U bob 0|U alice 1";
    for item in diff.split('|') {
        let parts: Vec<_> = item.split(' ').collect();
        let srv = if parts[0] == "U" { url } else { parts[0] };
        assert_ne!(
            canon.scope,
            NotificationScope::new(srv, parts[1], parts[2]).unwrap()
        );
    }
    let missing = NotificationRoute::from_payload(&val(r#"{"navigatePath":"/s/a"}"#));
    assert_eq!(missing, Err(NErr::MissingPayload));
    let bad_id = Err(NErr::InvalidIdentifier {
        field: "session_id",
    });
    for bad in ["../other", "conv_a?x=1", "conv_a/other", ""] {
        assert_eq!(NotificationRoute::from_payload(&pay(BASE, bad)), bad_id);
    }
    let bad_urls = "file:///tmp https://u:p@example.invalid https://example.invalid?q=1";
    for bad in bad_urls.split(' ') {
        let res = NotificationRoute::from_payload(&pay(bad, "conv_a"));
        assert!(matches!(res, Err(NErr::InvalidServerUrl(_))));
    }
    let mut bad = pay(BASE, "conv_a");
    bad["omnigent"]["kind"] = json!("open_url");
    assert!(matches!(
        NotificationRoute::from_payload(&bad),
        Err(NErr::UnknownKind { .. })
    ));
    bad["omnigent"]["kind"] = json!("approval");
    bad["omnigent"]["version"] = json!(2);
    let ver_res = NotificationRoute::from_payload(&bad);
    assert!(matches!(ver_res, Err(NErr::UnsupportedVersion { .. })));
    for (srv, user, ws, field) in [
        ("http://127.0.0.1", "", "0", "user_id"),
        ("https://example.com", "u", "", "workspace_id"),
    ] {
        assert_eq!(
            NotificationScope::new(srv, user, ws),
            Err(NErr::EmptyIdentity { field })
        );
    }
    let loopbacks = "http://127.0.0.1:6767 local 0 1|http://[::1]:6767 local 0 1|http://127.0.0.1 alice 0 0|http://127.0.0.1 local 1 0";
    for item in loopbacks.split('|') {
        let parts: Vec<_> = item.split(' ').collect();
        let sc = NotificationScope::new(parts[0], parts[1], parts[2]).unwrap();
        assert_eq!(sc.is_loopback_development(), parts[3] == "1");
    }
    assert!(NotificationScope::in_default_workspace("http://localhost:6767", "local").is_err());
}

#[test]
fn ledger_dedups_persists_bounds_and_validates_saved_json() {
    let mut ledger = NotificationLedger::new();
    let first = route(&payload(BASE, "alice", "0", "conv_a", "event_a"));
    assert!(ledger.insert(&first) && !ledger.insert(&first));
    let mut ledger = NotificationLedger::from_json(&ledger.to_json()).unwrap();
    assert!(!ledger.insert(&first));
    let distinct = "https://other.invalid alice 0 conv_a event_a|B bob 0 conv_a event_a|B alice 1 conv_a event_a|B alice 0 conv_b event_a|B alice 0 conv_a event_b";
    for item in distinct.split('|') {
        let parts: Vec<_> = item.split(' ').collect();
        let srv = if parts[0] == "B" { BASE } else { parts[0] };
        assert!(ledger.insert(&route(&payload(
            srv, parts[1], parts[2], parts[3], parts[4]
        ))));
    }
    assert!(NotificationLedger::from_json(&val(r#"{"version":1,"keys":[1]}"#)).is_err());
    let ev = |idx: usize| route(&payload(BASE, "alice", "0", "conv_a", &format!("e_{idx}")));
    let mut bounded = NotificationLedger::new();
    for idx in 0..=MAX_LEDGER_ENTRIES {
        assert!(bounded.insert(&ev(idx)));
    }
    assert!(bounded.len() == MAX_LEDGER_ENTRIES && !bounded.insert(&ev(MAX_LEDGER_ENTRIES)));
    assert!(bounded.insert(&ev(0)));
    let keys: Vec<_> = (0..MAX_LEDGER_ENTRIES + 3)
        .map(|idx| format!("key{idx}"))
        .collect();
    let raw = json!({"version": 1, "keys": keys});
    let trimmed = NotificationLedger::from_json(&raw).unwrap().to_json();
    let arr = trimmed["keys"].as_array().unwrap();
    assert!(arr.len() == MAX_LEDGER_ENTRIES && arr[0] == json!("key3"));
}

#[test]
fn http_push_contract_databricks_routing_and_foreground_presentation() {
    let ep = ServerEndpoint::new(BASE).unwrap();
    let sessions = ["conv_b", "conv_a", "conv_a"].map(str::to_owned);
    let reg = PushRegistration::new("install_a", "ab", "sandbox", "ai.test", sessions).unwrap();
    let req = register_request(&ep, None, &reg).unwrap();
    let body: Value = serde_json::from_slice(req.body.as_deref().unwrap()).unwrap();
    assert!(req.method == "PUT" && body.get("user_id").is_none());
    assert_eq!(body["session_ids"], json!(["conv_a", "conv_b"]));
    for (install, tok) in [("install/a", "ab"), ("install_a", "")] {
        assert!(PushRegistration::new(install, tok, "sandbox", "ai.test", Vec::new()).is_err());
    }
    let cancelled = PErr::Transport(TransportError::Cancelled);
    for (res, want) in [
        (resp(204, ""), Ok(PushSupport::Supported(()))),
        (resp(404, ""), Ok(PushSupport::Unsupported)),
        (resp(401, ""), Err(PErr::Unauthorized)),
        (resp(403, ""), Err(PErr::Forbidden)),
        (Err(TransportError::Cancelled), Err(cancelled)),
    ] {
        assert_eq!(mutation_response(res), want);
    }
    let err500 = mutation_response(resp(500, "boom"));
    assert!(matches!(err500, Err(PErr::HttpStatus { status: 500, .. })));
    assert_eq!(
        capabilities_response(resp(302, "")),
        Err(PErr::Redirect { status: 302 })
    );
    let cap = r#"{"available":false,"missing_configuration":["APNS"],"workspace_id":"0","local_development":null}"#;
    assert!(capabilities_response(resp(200, cap)).is_ok());
    assert!(capabilities_response(resp(200, r#"{"available":"yes","workspace_id":"0"}"#)).is_err());
    let root = format!("https://fixture.cloud.{WORKSPACE_DOMAIN}/api/2.0/omnigent");
    let dbx = ServerEndpoint::new(&format!("{root}?o=123")).unwrap();
    let bearer = SecretString::new(TOKEN);
    let auth = format!("Bearer {TOKEN}");
    let pfx = format!("{root}/v1/notifications/");
    for req in [
        unregister_request(&dbx, Some(&bearer), "install_a").unwrap(),
        register_request(&dbx, Some(&bearer), &reg).unwrap(),
        capabilities_request(&dbx, Some(&bearer)).unwrap(),
    ] {
        assert_eq!(header(&req, "X-Databricks-Org-Id"), Some("123"));
        assert_eq!(header(&req, "Authorization"), Some(auth.as_str()));
        assert!(!req.url.contains('?') && req.url.starts_with(&pfx));
    }
    assert!(unregister_request(&dbx, Some(&bearer), "../install").is_err());
    let pushed = route(&payload(BASE, "alice", "0", "conv_a", "event_a"));
    let mut seen = NotificationLedger::new();
    let fg = |vw: &ViewContext, ledger: &mut NotificationLedger| {
        foreground_presentation(&pushed, Some(&pushed.scope), vw, ledger)
    };
    assert_eq!(
        fg(&view(Some("conv_a"), true), &mut seen),
        Pres::SuppressViewed
    );
    assert_eq!(fg(&ViewContext::default(), &mut seen), Pres::Duplicate);
    let mut fresh = NotificationLedger::new();
    assert_eq!(fg(&view(Some("conv_a"), false), &mut fresh), Pres::Present);
}

#[test]
fn attention_tracker_suppression_and_unread_badge_rules() {
    let (vw, vw_a) = (view(Some("viewed"), true), view(Some("a"), true));
    let mut tr = AttentionTracker::new();
    play(&mut tr, &vw, "a running@0; a idle@1000");
    assert_eq!(tr.due(&vw, 1_000 + IDLE_SETTLE_MS - 1), []);
    let fired = tr.due(&vw, 1_000 + IDLE_SETTLE_MS);
    assert!(fired.len() == 1 && fired[0].kind == NKind::Completed);
    assert_eq!(fired[0].default_body(), IDLE_BODY);
    play(&mut tr, &vw, "a running@20000; a failed@21000");
    assert_eq!(tr.next_deadline_ms(), None);
    play(&mut tr, &vw_a, "a failed@22000");
    play(&mut tr, &vw, "a running@23000; a failed@24000");
    assert_eq!(tr.due(&vw, 24_000 + IDLE_SETTLE_MS)[0].kind, NKind::Failed);
    let resume = "b running@40000; b idle@41000; b running@42000";
    play(&mut tr, &vw, resume);
    assert_eq!(tr.next_deadline_ms(), None);
    play(&mut tr, &vw, "b idle@43000; -@44000");
    assert_eq!(tr.due(&vw, 90_000), []);
    let mut unseen = AttentionTracker::new();
    play(&mut unseen, &vw, "a idle t=3@0; a idle t=4@4000");
    assert_eq!(unseen.due(&vw, 4_000 + IDLE_SETTLE_MS).len(), 1);
    play(&mut unseen, &vw_a, "a idle t=5@25000");
    play(&mut unseen, &vw, "a idle t=5@26000");
    assert_eq!(unseen.due(&vw, 80_000), []);
    let mut elicit = AttentionTracker::new();
    assert_eq!(play(&mut elicit, &vw, "e running e=1@0"), []);
    let seq = "e running e=0@1000; e idle e=0@2000; e idle e=1@3000";
    let alert = play(&mut elicit, &vw, seq);
    assert!(alert.len() == 1 && alert[0].kind == NKind::Approval);
    assert!(alert[0].default_body() == ELICITATION_BODY && elicit.next_deadline_ms().is_none());

    for (id, flag, notify) in [
        ("viewed", "", true),
        ("offline", "offline", true),
        ("archived", "archived", true),
        ("muted", "", false),
    ] {
        let mut tr = AttentionTracker::new();
        let obs =
            |tr: &mut AttentionTracker, spec: &str, at| tr.observe(&[row(spec)], &vw, at, notify);
        obs(&mut tr, &format!("{id} running {flag} e=0"), 0);
        obs(&mut tr, &format!("{id} idle {flag}"), 1_000);
        assert_eq!(tr.due(&vw, 60_000), [], "{id}");
        assert_eq!(
            obs(&mut tr, &format!("{id} idle {flag} e=1"), 61_000),
            [],
            "{id}"
        );
    }
    let spec = "viewed idle e=1;waiting idle e=2;unseen idle;seen idle;archived idle archived e=1";
    let rows: Vec<_> = spec.split(';').map(row).collect();
    let badge = unread_badge_ids(&rows, &vw, |item| item.id == "unseen");
    assert_eq!(badge.into_iter().collect::<Vec<_>>(), ["unseen", "waiting"]);
    assert_eq!(
        unread_badge_ids(&rows, &view(Some("viewed"), false), |_| false).len(),
        2
    );
}
