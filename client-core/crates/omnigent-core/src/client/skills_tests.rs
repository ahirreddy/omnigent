//! Skill discovery and composer command/mention/clear/message sends.

use super::events::SendPayload;
use super::test_support::prelude::*;
use SessionError as E;
const EVENTS: &str = "/v1/sessions/conv_a/events";

#[test]
fn skill_catalogs_commands_and_mentions() {
    let core = core_queue(
        "GET",
        "/v1/skills",
        [
            (
                200,
                r#"{"skills":[{"name":"review","description":"Review diff"}],"warnings":["x"]}"#,
            ),
            (
                200,
                r#"{"skills":[{"name":"triage","description":"Triage"}]}"#,
            ),
            (409, r#"{"detail":"not ready"}"#),
            (200, r#"{"warnings":[]}"#),
        ],
    );
    let sk = run(core.session_skills("conv_a")).unwrap();
    let r1 = core.transport().taken().pop().unwrap();
    let hsk = run(core.host_skills("host_a", "claude-native", "/work/repo", Some("ag_1"))).unwrap();
    let r2 = core.transport().taken().pop().unwrap();
    let (e409, e_mal) = (
        run(core.session_skills("conv_a")),
        run(core.host_skills("host_a", "claude", "/w", None)),
    );
    let t2 = RouteTransport::local();
    t2.queue_ok(
        "POST",
        EVENTS,
        [
            r#"{"queued":true,"item_id":"item_9"}"#,
            r#"{"queued":false}"#,
            r#"{"queued":true}"#,
        ],
    );
    let c2 = live(t2);
    let rec = record(&c2);
    let skill = SendPayload::Skill {
        name: "review".into(),
        arguments: "the diff".into(),
    };
    let sent = run(c2.send_command("conv_a", "/review the diff", skill)).unwrap();
    let cmp_q = run(c2.send_command("conv_a", "/compact", SendPayload::Compact))
        .unwrap()
        .submission
        .queued;
    c2.update_composer("conv_a", "explain it").unwrap();
    let reply = run(c2.send_message_mentioning(
        "conv_a",
        "explain it",
        Some("claude-native"),
        &["src/lib.rs".into()],
    ))
    .unwrap();
    let w = c2.transport().writes();
    asserts! {
        sk.skills[0].name == "review" && sk.warnings == ["x"];
        sent.submission.item_id.as_deref() == Some("item_9") && sent.draft.is_empty() && !cmp_q;
        rec.take().iter().any(|e| matches!(e, ClientEvent::TurnExpected { expectation: 1, .. }));
    }
    chk! { e409 => Err(E::HttpStatus { status: 409 }); e_mal => Err(E::MalformedResponse { .. }); }
    eqs! {
        (query_value(&r1, "session_id").as_deref(), hsk.skills[0].name.as_str(), query_value(&r2, "host_id").as_deref(), query_value(&r2, "agent_id").as_deref()) => (Some("conv_a"), "triage", Some("host_a"), Some("ag_1"));
        (reply.draft.as_str(), body_json(&w[0]), body_json(&w[1]), body_json(&w[2])["data"]["content"][0]["text"].clone()) => ("", json!({"type": "slash_command", "data": {"kind": "skill", "name": "review", "arguments": "the diff"}}), json!({"type": "compact", "data": {}}), json!("[Attached: src/lib.rs]\n\nexplain it"));
    }
}

#[test]
fn clear_context_offline_hold_and_background_titles() {
    let t = RouteTransport::local();
    t.ok("/v1/info", r#"{"single_user":true,"accounts_enabled":false,"session_event_types":["message","clear"]}"#)
        .queue_ok("POST", EVENTS, [r#"{"queued":false}"#, r#"{"queued":false,"session_id":"conv_b"}"#]);
    let core = live(t);
    let clears = run(core.slash_options()).unwrap().server_clears;
    let c1 = run(core.clear_context("conv_a"));
    let clear_body = core.transport().last_body();
    let c2 = run(core.clear_context("conv_a"));
    cache_row(
        &core,
        r#"{"id":"conv_a","status":"idle","created_at":1,"permission_level":1}"#,
    );
    let ro = run(core.clear_context("conv_a"));
    let t2 = RouteTransport::local();
    let (off, down, ok) = (
        r#"{"error":{"code":"host_offline","message":"The host is offline."}}"#,
        r#"{"error":{"code":"runner_unavailable","message":"x"}}"#,
        r#"{"queued":true}"#,
    );
    t2.queue(
        "POST",
        EVENTS,
        [(503, off), (503, off), (503, down), (200, ok), (200, ok)],
    );
    let c_off = live(t2);
    let err = run(c_off.send_message("conv_a", "hello")).unwrap_err();
    let blocked = c_off.is_send_blocked("conv_a").unwrap();
    let hold_hdr = header(
        &c_off.transport().writes().pop().unwrap(),
        "x-omnigent-hold-when-host-offline",
    )
    .map(str::to_owned);
    let (rep_off, unc) = (
        run(c_off.send_reply("conv_a", "hi")),
        run(c_off.send_message("conv_a", "hi")),
    );
    run(c_off.send_message("conv_a", "first")).unwrap();
    c_off.set_background_session_titles(false);
    run(c_off.send_message("conv_a", "second")).unwrap();
    let w = c_off.transport().writes();
    let hdr = "X-Omnigent-Background-Session-Titles";
    asserts! { clears; !blocked; header(&w[3], hdr).is_none() && header(&w[4], hdr) == Some("off"); }
    chk! { err => E::HostOffline { message } if message == "The host is offline."; rep_off => Err(E::HostOffline { .. }); unc => Err(E::DeliveryUncertain { .. }); }
    eqs! { (c1, clear_body, c2, ro, hold_hdr.as_deref()) => (Ok(None), json!({"type": "clear", "data": {}}), Ok(Some("conv_b".into())), Err(E::ReadOnly), Some("on")); }
}
