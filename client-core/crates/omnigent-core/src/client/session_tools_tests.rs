//! Side chats, plan mode and the session goal.

#![allow(clippy::too_many_lines, reason = "consolidated test cases")]
use std::collections::BTreeMap;

use serde_json::{Value, json};

use super::*;
use crate::client::test_support::{
    RouteTransport, body_json, connected, core_ok, header, json_str, live, merge, path_of, record,
    run,
};
use crate::client::{ClientEvent, SessionError as E};

const SESSION: &str = "/v1/sessions/conv_a";
const EVENTS: &str = "/v1/sessions/conv_a/events";
const SIDE: &str = "/v1/sessions/conv_side";

fn session(extra: &str) -> String {
    let base = r#"{"id":"conv_a","status":"idle","created_at":1,"permission_level":4,"harness":"claude-native"}"#;
    merge(json_str(base), &json_str(extra)).to_string()
}

fn side_chat(source: &str) -> RouteTransport {
    let t = RouteTransport::local();
    let side = r#"{"id":"conv_side","status":"idle","created_at":2,"permission_level":4,"runner_id":"run_1","labels":{"omnigent.side_chat":"1"}}"#;
    t.on_ok("GET", SESSION, session(source));
    t.on_ok("POST", "/v1/sessions/conv_a/fork", side);
    t.on_ok("PATCH", SIDE, side);
    t.on(
        "POST",
        "/v1/sessions/conv_side/events",
        202,
        r#"{"queued":true,"item_id":"item_1"}"#,
    );
    t
}

#[test]
fn side_chat_discovery_creation_and_binding() {
    let t = RouteTransport::local();
    let path = "/v1/sessions/conv_a/side_chats";
    let rep = [
        (200, r#"{"data":[{"id":"s2"},{"id":"s2"},{"id":"s3"}]}"#),
        (404, "{}"),
        (200, r#"{"data":[{"id":"s4"},{}]}"#),
    ];
    t.queue("GET", path, rep);
    let c = connected(t);
    assert_eq!(run(c.list_side_chats("conv_a")).unwrap(), ["s2", "s3"]);
    assert_eq!(lock(&c.state).routing.parent("s2"), Some("conv_a"));
    assert_eq!(run(c.list_side_chats("conv_a")), Ok(Vec::new()));
    assert!(run(c.list_side_chats("conv_a")).is_err() && !lock(&c.state).side_chats.contains("s4"));
    assert!(
        c.transport()
            .taken()
            .iter()
            .filter(|r| path_of(r) == path)
            .all(|r| r.url.ends_with("?limit=20"))
    );

    let c = connected(side_chat(
        r#"{"runner_id":"run_1","runner_online":true,"host_id":"h1"}"#,
    ));
    assert_eq!(
        run(c.create_side_chat("conv_a", " \n", &SideChatConfig::default())),
        Err(E::EmptyMessage)
    );
    let cfg = SideChatConfig {
        model_override: Some("gpt-5".into()),
        reasoning_effort: Some("high".into()),
    };
    let StartedSideChat::Created(cr) =
        run(c.start_side_chat("conv_a", Some("claude-native"), "Why?", &cfg)).unwrap()
    else {
        panic!()
    };
    assert!(cr.session_id == "conv_side" && matches!(cr.first_message, FirstMessage::Sent(_)));
    let b = c.transport().write_bodies();
    let want = r#"{"title":"Side chat","side_chat":true,"model_override":"gpt-5","reasoning_effort":"high"}"#;
    assert!(b[0] == json_str(want) && b[1] == json!({"runner_id": "run_1"}));

    let row = |id: &str, on: bool| {
        format!(
            r#"{{"id":"conv_side","status":"idle","created_at":2,"permission_level":4,"runner_id":{id},"runner_online":{on}}}"#
        )
    };
    let t = side_chat(r#"{"runner_id":"run_1","runner_online":true}"#);
    t.on_ok("POST", "/v1/sessions/conv_a/fork", row("null", false));
    let c = connected(t);
    c.transport().queue_ok(
        "PATCH",
        SIDE,
        [
            row(r#""run_1""#, true),
            row("null", false),
            r#"{"id":7}"#.into(),
        ],
    );
    let def = SideChatConfig::default();
    assert!(matches!(
        run(c.create_side_chat("conv_a", "Why?", &def))
            .unwrap()
            .first_message,
        FirstMessage::Sent(_)
    ));
    assert!(matches!(
        run(c.create_side_chat("conv_a", "Why?", &def))
            .unwrap()
            .first_message,
        FirstMessage::Failed(E::ExecutionUnavailable { .. })
    ));
    assert!(matches!(
        run(c.create_side_chat("conv_a", "Why?", &def)),
        Err(E::DeliveryUncertain { .. })
    ));

    let off = r#"{"runner_id":"run_1","runner_online":false,"host_id":"h1","host_online":false,"host_resumable":true}"#;
    let c3 = connected(side_chat(off));
    c3.transport()
        .on_ok("POST", EVENTS, r#"{"recovered":true}"#);
    assert!(matches!(
        run(c3.create_side_chat("conv_a", "Why?", &def)),
        Err(E::ExecutionUnavailable { .. })
    ));
    assert_eq!(
        c3.transport().write_bodies(),
        [json!({"type": "retry_session", "data": {}})]
    );
}

#[test]
fn codex_side_chat_policies_and_row_filtering() {
    let def = SideChatConfig::default();
    let t = RouteTransport::local();
    let old = r#"{"error":{"code":"invalid_input","message":"Host is too old."}}"#;
    let denied = r#"{"queued":false,"denied":true,"reason":"No."}"#;
    t.queue(
        "POST",
        EVENTS,
        [
            (200, "bad"),
            (202, r#"{"queued":true}"#),
            (400, old),
            (200, denied),
        ],
    );
    let c = live(t);
    c.update_composer("conv_a", "A draft").unwrap();
    assert!(matches!(
        run(c.send_message("conv_a", "Hi")),
        Err(E::DeliveryUncertain { .. })
    ));
    let side = || run(c.start_side_chat("conv_a", Some("codex-native"), "Why?", &def));
    assert_eq!(side(), Ok(StartedSideChat::AwaitingFork));
    let w1 = &c.transport().writes()[1];
    assert_eq!(body_json(w1)["data"]["content"][0]["text"], "/side Why?");
    assert_eq!(header(w1, "x-omnigent-hold-when-host-offline"), Some("on"));
    assert_eq!(c.composer_text("conv_a").unwrap(), "A draft");
    assert!(matches!(side(), Err(E::Rejected { .. })));
    assert!(matches!(side(), Err(E::MessageDenied { reason: Some(r) }) if r == "No."));
    assert_eq!(
        run(connected(RouteTransport::local()).start_side_chat(
            "conv_a",
            Some("codex-native"),
            "Why?",
            &def
        )),
        Err(E::StreamNotReady)
    );

    let s = side_chat_start(Some("codex-native"), Some("why?"));
    assert!(s.draft == "> why?\n\n" && matches!(s.delivery, SideChatDelivery::SendToParent { .. }));
    assert_eq!(
        reply_quote("Look:", "one\r\ntwo\n"),
        "Look:\n\n> one\n> two\n\n"
    );
    assert!(message_forks_side_chat(Some("codex-native"), " /side why?"));
    assert!(!message_forks_side_chat(Some("codex-native"), "/sidebar x"));
    assert!(offers_side_chat(Some("claude-native"), Some(true), Some(1)));
    let forked: BTreeMap<String, String> = [
        (SIDE_CHAT_LABEL.into(), "1".into()),
        ("omnigent.fork.source_id".into(), "conv_b".into()),
    ]
    .into();
    assert_eq!(side_chat_source_id(&forked), Some("conv_b"));
    assert_eq!(
        side_chat_inherited_before(Some(&forked), Some("claude-native"), 7),
        Some(7)
    );

    let c = connected(RouteTransport::local());
    let row = |id: &str, st: &str, labels: Value| json!({"id": id, "agent_id": "a", "status": st, "created_at": 1, "updated_at": 2, "title": id, "labels": labels});
    let rec = record(&c);
    let side_lbl = json!({SIDE_CHAT_LABEL: "1", SIDE_CHAT_SOURCE_LABEL: "conv_a"});
    assert!(
        c.apply_session_rows(vec![
            row("c1", "idle", Value::Null),
            row("bad", "future", Value::Null),
            row("side", "idle", side_lbl)
        ])
        .is_err()
    );
    c.apply_session_rows(vec![row("side", "idle", Value::Null)])
        .unwrap();
    let mut ids = Vec::new();
    for ev in rec.take() {
        if let ClientEvent::SessionsChanged { sessions } = ev {
            ids.extend(sessions.into_iter().map(|s| s.id));
        }
    }
    assert_eq!(ids, ["c1"]);
}

#[test]
fn plan_mode_quick_answer_and_goal_lifecycle() {
    assert_eq!(
        codex_plan_mode(Some("codex-native-ui"), Some("Plan")),
        Some(true)
    );
    assert_eq!(
        codex_plan_mode(Some("claude-native-ui"), Some("plan")),
        None
    );
    let t = RouteTransport::local();
    let ok = session(r#"{"labels":{"omnigent.codex_native.collaboration_mode":"plan"}}"#);
    t.queue_ok("PATCH", SESSION, [ok, r#"{"id":5}"#.into()])
        .ok(EVENTS, r#"{"queued":true}"#);
    let c = connected(t);
    assert_eq!(run(c.set_plan_mode("conv_a", true)), Ok(true));
    assert!(matches!(
        run(c.set_plan_mode("conv_a", true)),
        Err(E::DeliveryUncertain { .. })
    ));
    assert_eq!(run(c.dismiss_quick_answer("conv_a")), Ok(()));
    assert_eq!(
        c.transport().write_bodies()[2],
        json!({"type": "external_btw_dismiss", "data": {}})
    );

    assert_eq!(
        goal_control(None, Some("codex-native"), None, None),
        Some(GoalControl::Managed)
    );
    assert_eq!(goal_command(" ship it ").as_deref(), Some("/goal ship it"));
    for (strict, body, ok) in [
        (true, r#"{"goal":null}"#, true),
        (false, r#"{"goal":null}"#, false),
        (true, r#"{"available":false,"goal":null}"#, false),
        (false, r#"{"available":true,"goal":null}"#, true),
    ] {
        let c = core_ok("/v1/sessions/conv_a/codex_goal", body);
        assert_eq!(run(c.refresh_session_goal("conv_a", strict)).is_ok(), ok);
        assert_eq!(
            header(
                &c.transport().taken().pop().unwrap(),
                "X-Omnigent-Codex-Goal-Read"
            ),
            strict.then_some("strict")
        );
    }

    let path = "/v1/sessions/conv_a/codex_goal";
    let goal = r#"{"goal":{"thread_id":"t","objective":"Ship it","status":"active","token_budget":40000,"tokens_used":1200,"time_used_seconds":180}}"#;
    let bad =
        r#"{"goal":{"thread_id":"t","objective":"x","status":"active","token_budget":"many"}}"#;
    let t = RouteTransport::local();
    t.queue_ok("GET", path, [goal, r#"{"goal":null}"#, bad]);
    t.queue_ok("PUT", path, [goal, bad]);
    t.on_ok(
        "PATCH",
        "/v1/sessions/conv_a/codex_goal/status",
        goal.replace("active", "paused"),
    );
    t.queue_ok("DELETE", path, [r#"{"cleared":true}"#, "{}"]);
    let c = connected(t);
    let g = run(c.session_goal("conv_a")).unwrap().unwrap();
    assert!(g.objective == "Ship it" && g.can_pause() && !g.can_resume());
    assert_eq!(run(c.session_goal("conv_a")), Ok(None));
    assert!(matches!(
        run(c.session_goal("conv_a")),
        Err(E::MalformedResponse { .. })
    ));
    assert_eq!(
        run(c.set_session_goal("conv_a", " ", None, None)),
        Err(E::EmptyMessage)
    );
    run(c.set_session_goal("conv_a", " Ship it ", None, Some(true))).unwrap();
    assert!(matches!(
        run(c.set_session_goal("conv_a", "x", None, None)),
        Err(E::DeliveryUncertain { .. })
    ));
    assert!(
        run(c.set_session_goal_active("conv_a", false))
            .unwrap()
            .unwrap()
            .can_resume()
    );
    assert_eq!(run(c.clear_session_goal("conv_a")), Ok(true));
    assert!(matches!(
        run(c.clear_session_goal("conv_a")),
        Err(E::DeliveryUncertain { .. })
    ));
}
