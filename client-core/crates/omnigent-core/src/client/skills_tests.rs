//! Skill discovery and composer command/mention/clear/message sends.

use serde_json::json;

use super::events::SendPayload;
use super::test_support::{
    RouteTransport, body_json, cache_row, connected, header, json_str, live, query_value, record,
    run,
};
use super::{ClientEvent, SessionError as E};

const EVENTS: &str = "/v1/sessions/conv_a/events";

#[test]
fn skill_catalogs_commands_and_mentions() {
    let transport = RouteTransport::local();
    let s1 = r#"{"skills":[{"name":"review","description":"Review diff"}],"warnings":["x"]}"#;
    let s2 = r#"{"skills":[{"name":"triage","description":"Triage"}]}"#;
    transport.queue(
        "GET",
        "/v1/skills",
        [
            (200, s1),
            (200, s2),
            (409, r#"{"detail":"not ready"}"#),
            (200, r#"{"warnings":[]}"#),
        ],
    );
    let core = connected(transport);
    let sk = run(core.session_skills("conv_a")).unwrap();
    assert!(sk.skills[0].name == "review" && sk.warnings == ["x"]);
    let last = core.transport().taken().pop().unwrap();
    assert_eq!(query_value(&last, "session_id").as_deref(), Some("conv_a"));
    let hsk = run(core.host_skills("host_a", "claude-native", "/work/repo", Some("ag_1"))).unwrap();
    assert_eq!(hsk.skills[0].name, "triage");
    let req = core.transport().taken().pop().unwrap();
    assert_eq!(query_value(&req, "host_id").as_deref(), Some("host_a"));
    assert_eq!(query_value(&req, "agent_id").as_deref(), Some("ag_1"));
    assert!(matches!(
        run(core.session_skills("conv_a")),
        Err(E::HttpStatus { status: 409 })
    ));
    assert!(matches!(
        run(core.host_skills("host_a", "claude", "/w", None)),
        Err(E::MalformedResponse { .. })
    ));

    let transport = RouteTransport::local();
    transport.queue_ok(
        "POST",
        EVENTS,
        [
            r#"{"queued":true,"item_id":"item_9"}"#,
            r#"{"queued":false}"#,
            r#"{"queued":true}"#,
        ],
    );
    let core = live(transport);
    let rec = record(&core);
    let skill = SendPayload::Skill {
        name: "review".into(),
        arguments: "the diff".into(),
    };
    let sent = run(core.send_command("conv_a", "/review the diff", skill)).unwrap();
    assert!(sent.submission.item_id.as_deref() == Some("item_9") && sent.draft.is_empty());
    assert!(
        !run(core.send_command("conv_a", "/compact", SendPayload::Compact))
            .unwrap()
            .submission
            .queued
    );
    assert!(
        rec.take()
            .iter()
            .any(|e| matches!(e, ClientEvent::TurnExpected { expectation: 1, .. }))
    );
    core.update_composer("conv_a", "explain it").unwrap();
    let paths = ["src/lib.rs".to_owned()];
    let reply =
        run(core.send_message_mentioning("conv_a", "explain it", Some("claude-native"), &paths))
            .unwrap();
    assert_eq!(reply.draft, "");
    let writes = core.transport().writes();
    let sk_j = r#"{"type":"slash_command","data":{"kind":"skill","name":"review","arguments":"the diff"}}"#;
    assert_eq!(body_json(&writes[0]), json_str(sk_j));
    assert_eq!(
        body_json(&writes[1]),
        json!({"type": "compact", "data": {}})
    );
    assert_eq!(
        body_json(&writes[2])["data"]["content"][0]["text"],
        "[Attached: src/lib.rs]\n\nexplain it"
    );
}

#[test]
fn clear_context_offline_hold_and_background_titles() {
    let transport = RouteTransport::local();
    let info = r#"{"single_user":true,"accounts_enabled":false,"session_event_types":["message","clear"]}"#;
    transport.ok("/v1/info", info);
    transport.queue_ok(
        "POST",
        EVENTS,
        [
            r#"{"queued":false}"#,
            r#"{"queued":false,"session_id":"conv_b"}"#,
        ],
    );
    let core = live(transport);
    assert!(run(core.slash_options()).unwrap().server_clears);
    assert_eq!(run(core.clear_context("conv_a")), Ok(None));
    assert_eq!(
        core.transport().last_body(),
        json!({"type": "clear", "data": {}})
    );
    assert_eq!(run(core.clear_context("conv_a")), Ok(Some("conv_b".into())));
    cache_row(
        &core,
        r#"{"id":"conv_a","status":"idle","created_at":1,"permission_level":1}"#,
    );
    assert_eq!(run(core.clear_context("conv_a")), Err(E::ReadOnly));

    let transport = RouteTransport::local();
    let off = r#"{"error":{"code":"host_offline","message":"The host is offline."}}"#;
    let down = r#"{"error":{"code":"runner_unavailable","message":"x"}}"#;
    let ok = r#"{"queued":true}"#;
    transport.queue(
        "POST",
        EVENTS,
        [(503, off), (503, off), (503, down), (200, ok), (200, ok)],
    );
    let core = live(transport);
    let err = run(core.send_message("conv_a", "hello")).unwrap_err();
    assert!(matches!(err, E::HostOffline { message } if message == "The host is offline."));
    assert!(!core.is_send_blocked("conv_a").unwrap());
    let last = core.transport().writes().pop().unwrap();
    assert_eq!(
        header(&last, "x-omnigent-hold-when-host-offline"),
        Some("on")
    );
    assert!(matches!(
        run(core.send_reply("conv_a", "hi")),
        Err(E::HostOffline { .. })
    ));
    assert!(matches!(
        run(core.send_message("conv_a", "hi")),
        Err(E::DeliveryUncertain { .. })
    ));
    run(core.send_message("conv_a", "first")).unwrap();
    core.set_background_session_titles(false);
    run(core.send_message("conv_a", "second")).unwrap();
    let writes = core.transport().writes();
    let hdr = "X-Omnigent-Background-Session-Titles";
    assert!(header(&writes[3], hdr).is_none() && header(&writes[4], hdr) == Some("off"));
}
