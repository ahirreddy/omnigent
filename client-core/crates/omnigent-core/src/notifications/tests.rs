//! Notification routing, ledger deduplication, push HTTP contract, and attention tracking.

#![allow(clippy::too_many_lines, reason = "consolidated test cases")]
use omnigent_protocol::SessionListItem;
use serde_json::{Value, json};

use super::*;
use crate::auth::SecretString;
use crate::auth::endpoint::ServerEndpoint;
use crate::auth::testing::WORKSPACE_DOMAIN;
use crate::http::{HttpRequest, HttpResponse};

type NErr = NotificationError;
type NKind = NotificationKind;
type PErr = PushError;
type Pres = PushPresentation;

const TOKEN: &str = "fixture-token-not-a-real-credential";
const BASE: &str = "https://example.invalid";

fn payload(server: &str, user: &str, ws: &str, session: &str, event: &str) -> Value {
    json!({"omnigent": {"version": 1, "server_url": server, "user_id": user, "workspace_id": ws, "session_id": session, "event_id": event, "kind": "approval"}})
}
fn route(value: &Value) -> NotificationRoute {
    NotificationRoute::from_payload(value).unwrap()
}
fn resp(status: u16, body: &str) -> HttpResponse {
    HttpResponse {
        status,
        headers: Vec::new(),
        body: body.as_bytes().to_vec(),
    }
}
fn header<'a>(req: &'a HttpRequest, name: &str) -> Option<&'a str> {
    req.headers
        .iter()
        .find(|h| h.name.eq_ignore_ascii_case(name))
        .map(|h| h.value.as_str())
}
fn view(active: Option<&str>, window_focused: bool) -> ViewContext {
    ViewContext {
        active_session_id: active.map(str::to_owned),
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
fn scoped_route_ledger_and_push_http_contract() {
    let pay = |srv: &str, sess: &str| payload(srv, "alice", "0", sess, "e");
    let canon = route(&pay("https://EXAMPLE.invalid:443/api/one/", "conv_a"));
    assert_eq!(canon.scope.server_url(), "https://example.invalid/api/one");
    assert_eq!(
        NotificationRoute::from_payload(&json!({"navigatePath":"/s/a"})),
        Err(NErr::MissingPayload)
    );
    assert_eq!(
        NotificationRoute::from_payload(&pay(BASE, "../other")),
        Err(NErr::InvalidIdentifier {
            field: "session_id"
        })
    );
    assert!(matches!(
        NotificationRoute::from_payload(&pay("file:///tmp", "conv_a")),
        Err(NErr::InvalidServerUrl(_))
    ));
    let mut bad = pay(BASE, "conv_a");
    bad["omnigent"]["version"] = json!(2);
    assert!(matches!(
        NotificationRoute::from_payload(&bad),
        Err(NErr::UnsupportedVersion { .. })
    ));
    assert!(
        NotificationScope::new("http://127.0.0.1:6767", "local", "0")
            .unwrap()
            .is_loopback_development()
    );
    assert!(
        !NotificationScope::new("http://127.0.0.1", "alice", "0")
            .unwrap()
            .is_loopback_development()
    );

    let mut ledger = NotificationLedger::new();
    let first = route(&payload(BASE, "alice", "0", "conv_a", "event_a"));
    assert!(ledger.insert(&first) && !ledger.insert(&first));
    let mut ledger = NotificationLedger::from_json(&ledger.to_json()).unwrap();
    assert!(!ledger.insert(&first));
    let ev = |i: usize| route(&payload(BASE, "alice", "0", "conv_a", &format!("e_{i}")));
    let mut bounded = NotificationLedger::new();
    for i in 0..=MAX_LEDGER_ENTRIES {
        assert!(bounded.insert(&ev(i)));
    }
    assert!(bounded.len() == MAX_LEDGER_ENTRIES && bounded.insert(&ev(0)));

    let ep = ServerEndpoint::new(BASE).unwrap();
    let reg = PushRegistration::new(
        "install_a",
        "ab",
        "sandbox",
        "ai.test",
        ["conv_b", "conv_a", "conv_a"].map(str::to_owned),
    )
    .unwrap();
    let req = register_request(&ep, None, &reg).unwrap();
    let body: Value = serde_json::from_slice(req.body.as_deref().unwrap()).unwrap();
    assert!(req.method == "PUT" && body["session_ids"] == json!(["conv_a", "conv_b"]));
    assert_eq!(
        mutation_response(Ok(resp(404, ""))),
        Ok(PushSupport::Unsupported)
    );
    assert_eq!(
        mutation_response(Ok(resp(401, ""))),
        Err(PErr::Unauthorized)
    );
    assert_eq!(
        capabilities_response(Ok(resp(302, ""))),
        Err(PErr::Redirect { status: 302 })
    );
    assert!(capabilities_response(Ok(resp(200, r#"{"available":false,"missing_configuration":["APNS"],"workspace_id":"0","local_development":null}"#))).is_ok());

    let root = format!("https://fixture.cloud.{WORKSPACE_DOMAIN}/api/2.0/omnigent");
    let dbx = ServerEndpoint::new(&format!("{root}?o=123")).unwrap();
    let req = register_request(&dbx, Some(&SecretString::new(TOKEN)), &reg).unwrap();
    assert_eq!(header(&req, "X-Databricks-Org-Id"), Some("123"));
    assert!(!req.url.contains('?') && req.url.starts_with(&format!("{root}/v1/notifications/")));

    let mut seen = NotificationLedger::new();
    assert_eq!(
        foreground_presentation(
            &first,
            Some(&first.scope),
            &view(Some("conv_a"), true),
            &mut seen
        ),
        Pres::SuppressViewed
    );
    assert_eq!(
        foreground_presentation(
            &first,
            Some(&first.scope),
            &ViewContext::default(),
            &mut seen
        ),
        Pres::Duplicate
    );
    assert_eq!(
        foreground_presentation(
            &first,
            Some(&first.scope),
            &view(Some("conv_a"), false),
            &mut NotificationLedger::new()
        ),
        Pres::Present
    );
}

#[test]
fn attention_tracker_suppression_and_unread_badge_rules() {
    let (vw, vw_a) = (view(Some("viewed"), true), view(Some("a"), true));
    let mut tr = AttentionTracker::new();
    play(&mut tr, &vw, "a running@0; a idle@1000");
    assert_eq!(tr.due(&vw, 1_000 + IDLE_SETTLE_MS - 1), []);
    assert_eq!(
        tr.due(&vw, 1_000 + IDLE_SETTLE_MS)[0].kind,
        NKind::Completed
    );
    play(&mut tr, &vw, "a running@20000; a failed@21000");
    assert_eq!(tr.next_deadline_ms(), None);
    play(&mut tr, &vw_a, "a failed@22000");
    play(&mut tr, &vw, "a running@23000; a failed@24000");
    assert_eq!(tr.due(&vw, 24_000 + IDLE_SETTLE_MS)[0].kind, NKind::Failed);
    play(
        &mut tr,
        &vw,
        "b running@40000; b idle@41000; b running@42000",
    );
    assert_eq!(tr.next_deadline_ms(), None);

    let mut unseen = AttentionTracker::new();
    play(&mut unseen, &vw, "a idle t=3@0; a idle t=4@4000");
    assert_eq!(unseen.due(&vw, 4_000 + IDLE_SETTLE_MS).len(), 1);
    let mut elicit = AttentionTracker::new();
    assert_eq!(play(&mut elicit, &vw, "e running e=1@0"), []);
    let alert = play(
        &mut elicit,
        &vw,
        "e running e=0@1000; e idle e=0@2000; e idle e=1@3000",
    );
    assert!(alert.len() == 1 && alert[0].kind == NKind::Approval);

    for (id, flag, notify) in [
        ("viewed", "", true),
        ("offline", "offline", true),
        ("archived", "archived", true),
        ("muted", "", false),
    ] {
        let mut tr = AttentionTracker::new();
        tr.observe(&[row(&format!("{id} running {flag} e=0"))], &vw, 0, notify);
        tr.observe(&[row(&format!("{id} idle {flag}"))], &vw, 1_000, notify);
        assert!(
            tr.due(&vw, 60_000).is_empty()
                && tr
                    .observe(
                        &[row(&format!("{id} idle {flag} e=1"))],
                        &vw,
                        61_000,
                        notify
                    )
                    .is_empty()
        );
    }
    let rows: Vec<_> =
        "viewed idle e=1;waiting idle e=2;unseen idle;seen idle;archived idle archived e=1"
            .split(';')
            .map(row)
            .collect();
    let badge = unread_badge_ids(&rows, &vw, |item| item.id == "unseen");
    assert_eq!(badge.into_iter().collect::<Vec<_>>(), ["unseen", "waiting"]);
    assert_eq!(
        unread_badge_ids(&rows, &view(Some("viewed"), false), |_| false).len(),
        2
    );
}
