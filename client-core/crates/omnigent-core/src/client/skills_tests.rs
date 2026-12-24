//! Skill discovery and composer command/mention/clear/message sends.

use serde_json::json;

use super::events::SendPayload;
use super::test_support::{
    RouteTransport, body_json, cache_row, connected, header, json_str, lines_after_connect, live,
    query_value, record, run,
};
use super::{ClientEvent, SessionError as E};

const EVENTS: &str = "/v1/sessions/conv_a/events";

fn err<T>(r: Result<T, E>) -> E {
    r.err().unwrap()
}

#[test]
fn skill_catalogs_query_session_or_host_and_surface_errors() {
    let transport = RouteTransport::local();
    let s1 = r#"{"skills":[{"name":"review","description":"Review diff"}],"warnings":["x"]}"#;
    let s2 = r#"{"skills":[{"name":"triage","description":"Triage"}]}"#;
    let r409 = r#"{"detail":"session host is not ready"}"#;
    let empty_warn = r#"{"warnings":[]}"#;
    transport.queue(
        "GET",
        "/v1/skills",
        [(200, s1), (200, s2), (409, r409), (200, empty_warn)],
    );
    let core = connected(transport);
    let sk = |id| run(core.session_skills(id));
    let session_skills = sk("conv_a").unwrap();
    assert!(session_skills.skills[0].name == "review" && session_skills.warnings == ["x"]);
    let last = core.transport().taken().pop().unwrap();
    assert_eq!(query_value(&last, "session_id").as_deref(), Some("conv_a"));
    let host_skills =
        run(core.host_skills("host_a", "claude-native", "/work/repo", Some("agent_1"))).unwrap();
    assert_eq!(host_skills.skills[0].name, "triage");
    let req = core.transport().taken().pop().unwrap();
    let spec = "host_id=host_a harness=claude-native path=/work/repo agent_id=agent_1";
    for pair in spec.split(' ') {
        let (key, val) = pair.split_once('=').unwrap();
        assert_eq!(query_value(&req, key).as_deref(), Some(val), "{key}");
    }
    assert!(matches!(err(sk("conv_a")), E::HttpStatus { status: 409 }));
    let bad = err(run(core.host_skills("host_a", "claude", "/work", None)));
    assert!(matches!(bad, E::MalformedResponse { detail } if detail.starts_with("/v1/skills: ")));
    assert!(matches!(err(sk("../x")), E::InvalidIdentifier { .. }));
}

#[test]
fn commands_and_mentions_post_events_and_clear_draft() {
    let transport = RouteTransport::local();
    let (queued, immediate, q9) = (
        r#"{"queued":true}"#,
        r#"{"queued":false}"#,
        r#"{"queued":true,"item_id":"item_9"}"#,
    );
    transport.queue_ok("POST", EVENTS, [q9, immediate, queued, queued]);
    let core = live(transport);
    let rec = record(&core);
    let skill = SendPayload::Skill {
        name: "review".into(),
        arguments: "the diff".into(),
    };
    let sent = run(core.send_command("conv_a", "/review the diff", skill)).unwrap();
    assert_eq!(sent.submission.item_id.as_deref(), Some("item_9"));
    assert_eq!(sent.draft, "");
    let compact = run(core.send_command("conv_a", "/compact", SendPayload::Compact)).unwrap();
    assert!(!compact.submission.queued);
    let evs = rec.take();
    let expected: Vec<_> = evs
        .iter()
        .filter(|e| matches!(e, ClientEvent::TurnExpected { .. }))
        .collect();
    assert_eq!(expected.len(), 1);
    assert!(
        matches!(expected[0], ClientEvent::TurnExpected { session_id, expectation: 1 } if session_id == "conv_a")
    );

    core.update_composer("conv_a", "explain it").unwrap();
    let paths = ["src/lib.rs".to_owned()];
    let mention = |txt, h, ps: &[String]| run(core.send_message_mentioning("conv_a", txt, h, ps));
    let reply = mention("explain it", Some("claude-native"), &paths).unwrap();
    assert_eq!(reply.draft, "");
    mention("", None, &paths).unwrap();
    assert_eq!(mention(" ", None, &[]).unwrap_err(), E::EmptyMessage);
    let writes = core.transport().writes();
    let sk = r#"{"type":"slash_command","data":{"kind":"skill","name":"review","arguments":"the diff"}}"#;
    assert_eq!(body_json(&writes[0]), json_str(sk));
    assert_eq!(
        body_json(&writes[1]),
        json!({"type": "compact", "data": {}})
    );
    let hdr = "x-omnigent-hold-when-host-offline";
    assert!(header(&writes[0], hdr).is_none() && header(&writes[1], hdr).is_none());
    assert_eq!(
        body_json(&writes[2])["data"]["content"][0]["text"],
        "[Attached: src/lib.rs]\n\nexplain it"
    );
}

#[test]
fn slash_options_and_clear_context_contracts() {
    let core = connected(RouteTransport::local());
    assert!(!run(core.slash_options()).unwrap().server_clears);
    let info = r#"{"single_user":true,"accounts_enabled":false,"session_event_types":["message","clear"]}"#;
    core.transport().ok("/v1/info", info);
    assert!(run(core.slash_options()).unwrap().server_clears);
    let transport = RouteTransport::local();
    let stay = r#"{"queued":false}"#;
    let other_session = r#"{"queued":false,"session_id":"conv_b"}"#;
    let same_session = r#"{"queued":false,"session_id":"conv_a"}"#;
    transport.queue_ok("POST", EVENTS, [stay, other_session, same_session]);
    let core = live(transport);
    let cl = || run(core.clear_context("conv_a"));
    assert_eq!(cl(), Ok(None));
    let want = json!({"type": "clear", "data": {}});
    assert_eq!(core.transport().last_body(), want);
    assert!(cl() == Ok(Some("conv_b".into())) && cl() == Ok(None));
}

#[test]
fn clear_context_enforces_read_only_and_maps_refusals() {
    let c = live(RouteTransport::local());
    let row = |lvl: u8| {
        format!(r#"{{"id":"conv_a","status":"idle","created_at":1,"permission_level":{lvl}}}"#)
    };
    cache_row(&c, &row(1));
    assert_eq!(run(c.clear_context("conv_a")), Err(E::ReadOnly));
    assert_eq!(lines_after_connect(&c), Vec::<String>::new());
    let ref_err = |st: u16| {
        let t = RouteTransport::local();
        t.on("POST", EVENTS, st, "{}");
        let c = live(t);
        cache_row(&c, &row(2));
        err(run(c.clear_context("conv_a")))
    };
    assert_eq!(ref_err(403), E::ReadOnly);
    assert!(matches!(ref_err(404), E::SessionNotFound { session_id } if session_id == "conv_a"));
}

#[test]
fn message_headers_handle_offline_hold_and_background_titles() {
    let transport = RouteTransport::local();
    let off1 = r#"{"error":{"code":"host_offline","message":"The host is offline."}}"#;
    let off2 = r#"{"error":{"code":"host_offline","message":"x"}}"#;
    let down = r#"{"error":{"code":"runner_unavailable","message":"x"}}"#;
    let ok = r#"{"queued":true}"#;
    transport.queue(
        "POST",
        EVENTS,
        [(503, off1), (503, off2), (503, down), (200, ok), (200, ok)],
    );
    let core = live(transport);
    let msg = |s: &str| run(core.send_message("conv_a", s));
    let offline_err = err(msg("hello"));
    assert!(matches!(offline_err, E::HostOffline { message } if message == "The host is offline."));
    assert!(!core.is_send_blocked("conv_a").unwrap());
    let last = core.transport().writes().pop().unwrap();
    let hold = "x-omnigent-hold-when-host-offline";
    assert_eq!(header(&last, hold), Some("on"));
    let rep = err(run(core.send_reply("conv_a", "hello")));
    assert!(matches!(rep, E::HostOffline { message } if message.contains("reply")));
    assert!(matches!(err(msg("hello")), E::DeliveryUncertain { .. }));
    msg("first").unwrap();
    core.set_background_session_titles(false);
    msg("second").unwrap();
    let writes = core.transport().writes();
    let title_hdr = "X-Omnigent-Background-Session-Titles";
    assert!(
        header(&writes[3], title_hdr).is_none() && header(&writes[4], title_hdr) == Some("off")
    );
}
