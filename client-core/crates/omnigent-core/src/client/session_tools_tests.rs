//! Side chats, plan mode and the session goal.

#![allow(clippy::too_many_lines, reason = "consolidated test cases")]
use super::*;
use crate::client::test_support::{
    RouteTransport, body_json, connected, core_ok, header, json_str, live, merge, path_of, record,
    run,
};
use crate::client::{ClientEvent, SessionError as E};
use crate::testing::{asserts, chk, eqs, for_cases};
use serde_json::{Value, json};
use std::collections::BTreeMap;
const SESSION: &str = "/v1/sessions/conv_a";
const EVENTS: &str = "/v1/sessions/conv_a/events";
const SIDE: &str = "/v1/sessions/conv_side";
fn session(extra: &str) -> String {
    merge(json_str(r#"{"id":"conv_a","status":"idle","created_at":1,"permission_level":4,"harness":"claude-native"}"#), &json_str(extra)).to_string()
}
fn side_chat(source: &str) -> RouteTransport {
    let t = RouteTransport::local();
    let side = r#"{"id":"conv_side","status":"idle","created_at":2,"permission_level":4,"runner_id":"run_1","labels":{"omnigent.side_chat":"1"}}"#;
    t.on_ok("GET", SESSION, session(source))
        .on_ok("POST", "/v1/sessions/conv_a/fork", side)
        .on_ok("PATCH", SIDE, side)
        .on(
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
    t.queue(
        "GET",
        path,
        [
            (200, r#"{"data":[{"id":"s2"},{"id":"s2"},{"id":"s3"}]}"#),
            (404, "{}"),
            (200, r#"{"data":[{"id":"s4"},{}]}"#),
        ],
    );
    let c = connected(t);
    let (ls1, par, ls2, ls3) = (
        run(c.list_side_chats("conv_a")).unwrap(),
        lock(&c.state).routing.parent("s2").map(str::to_owned),
        run(c.list_side_chats("conv_a")),
        run(c.list_side_chats("conv_a")),
    );
    let c2 = connected(side_chat(
        r#"{"runner_id":"run_1","runner_online":true,"host_id":"h1"}"#,
    ));
    let empty_err = run(c2.create_side_chat("conv_a", " \n", &SideChatConfig::default()));
    let cfg = SideChatConfig {
        model_override: Some("gpt-5".into()),
        reasoning_effort: Some("high".into()),
    };
    let StartedSideChat::Created(cr) =
        run(c2.start_side_chat("conv_a", Some("claude-native"), "Why?", &cfg)).unwrap()
    else {
        panic!()
    };
    let b = c2.transport().write_bodies();
    let row = |id: &str, on: bool| {
        format!(
            r#"{{"id":"conv_side","status":"idle","created_at":2,"permission_level":4,"runner_id":{id},"runner_online":{on}}}"#
        )
    };
    let t3 = side_chat(r#"{"runner_id":"run_1","runner_online":true}"#);
    t3.on_ok("POST", "/v1/sessions/conv_a/fork", row("null", false));
    let c3 = connected(t3);
    c3.transport().queue_ok(
        "PATCH",
        SIDE,
        [
            row(r#""run_1""#, true),
            row("null", false),
            r#"{"id":7}"#.into(),
        ],
    );
    let def = SideChatConfig::default();
    let (sc1, sc2, sc3) = (
        run(c3.create_side_chat("conv_a", "Why?", &def))
            .unwrap()
            .first_message,
        run(c3.create_side_chat("conv_a", "Why?", &def))
            .unwrap()
            .first_message,
        run(c3.create_side_chat("conv_a", "Why?", &def)),
    );
    let c4 = connected(side_chat(
        r#"{"runner_id":"run_1","runner_online":false,"host_id":"h1","host_online":false,"host_resumable":true}"#,
    ));
    c4.transport()
        .on_ok("POST", EVENTS, r#"{"recovered":true}"#);
    let sc4 = run(c4.create_side_chat("conv_a", "Why?", &def));
    asserts! { ls3.is_err(); !lock(&c.state).side_chats.contains("s4"); c.transport().taken().iter().filter(|r| path_of(r) == path).all(|r| r.url.ends_with("?limit=20")); }
    chk! { cr.first_message => FirstMessage::Sent(_); sc1 => FirstMessage::Sent(_); sc2 => FirstMessage::Failed(E::ExecutionUnavailable { .. }); sc3 => Err(E::DeliveryUncertain { .. }); sc4 => Err(E::ExecutionUnavailable { .. }); }
    eqs! {
        (ls1, par.as_deref(), ls2) => (vec!["s2".to_owned(), "s3".to_owned()], Some("conv_a"), Ok(Vec::new()));
        (empty_err, cr.session_id.as_str(), b[0].clone(), b[1].clone()) => (Err(E::EmptyMessage), "conv_side", json_str(r#"{"title":"Side chat","side_chat":true,"model_override":"gpt-5","reasoning_effort":"high"}"#), json!({"runner_id": "run_1"}));
        c4.transport().write_bodies() => [json!({"type": "retry_session", "data": {}})];
    }
}

#[test]
fn codex_side_chat_policies_and_row_filtering() {
    let def = SideChatConfig::default();
    let t = RouteTransport::local();
    t.queue(
        "POST",
        EVENTS,
        [
            (200, "bad"),
            (202, r#"{"queued":true}"#),
            (
                400,
                r#"{"error":{"code":"invalid_input","message":"Host is too old."}}"#,
            ),
            (200, r#"{"queued":false,"denied":true,"reason":"No."}"#),
        ],
    );
    let c = live(t);
    c.update_composer("conv_a", "A draft").unwrap();
    let send_unc = run(c.send_message("conv_a", "Hi"));
    let side = || run(c.start_side_chat("conv_a", Some("codex-native"), "Why?", &def));
    let (s1, w1, draft) = (
        side(),
        c.transport().writes().remove(1),
        c.composer_text("conv_a").unwrap(),
    );
    let (s2, s3) = (side(), side());
    let st = side_chat_start(Some("codex-native"), Some("why?"));
    let forked: BTreeMap<String, String> = [
        (SIDE_CHAT_LABEL.into(), "1".into()),
        ("omnigent.fork.source_id".into(), "conv_b".into()),
    ]
    .into();
    let cf = connected(RouteTransport::local());
    let row = |id: &str, st: &str, labels: Value| json!({"id": id, "agent_id": "a", "status": st, "created_at": 1, "updated_at": 2, "title": id, "labels": labels});
    let rec = record(&cf);
    let err_rows = cf.apply_session_rows(vec![
        row("c1", "idle", Value::Null),
        row("bad", "future", Value::Null),
        row(
            "side",
            "idle",
            json!({SIDE_CHAT_LABEL: "1", SIDE_CHAT_SOURCE_LABEL: "conv_a"}),
        ),
    ]);
    cf.apply_session_rows(vec![row("side", "idle", Value::Null)])
        .unwrap();
    let ids: Vec<String> = rec
        .take()
        .into_iter()
        .flat_map(|e| match e {
            ClientEvent::SessionsChanged { sessions } => sessions,
            _ => Vec::new(),
        })
        .map(|s| s.id)
        .collect();
    asserts! {
        message_forks_side_chat(Some("codex-native"), " /side why?"); !message_forks_side_chat(Some("codex-native"), "/sidebar x");
        offers_side_chat(Some("claude-native"), Some(true), Some(1)); err_rows.is_err();
    }
    chk! {
        send_unc => Err(E::DeliveryUncertain { .. }); s2 => Err(E::Rejected { .. });
        s3 => Err(E::MessageDenied { reason: Some(r) }) if r == "No."; st.delivery => SideChatDelivery::SendToParent { .. };
    }
    eqs! {
        (s1, body_json(&w1)["data"]["content"][0]["text"].as_str(), header(&w1, "x-omnigent-hold-when-host-offline"), draft.as_str()) => (Ok(StartedSideChat::AwaitingFork), Some("/side Why?"), Some("on"), "A draft");
        run(connected(RouteTransport::local()).start_side_chat("conv_a", Some("codex-native"), "Why?", &def)) => Err(E::StreamNotReady);
        (st.draft.as_str(), reply_quote("Look:", "one\r\ntwo\n").as_str(), side_chat_source_id(&forked), side_chat_inherited_before(Some(&forked), Some("claude-native"), 7)) => ("> why?\n\n", "Look:\n\n> one\n> two\n\n", Some("conv_b"), Some(7));
        ids => ["c1"];
    }
}

#[test]
fn plan_mode_quick_answer_and_goal_lifecycle() {
    let t = RouteTransport::local();
    let ok = session(r#"{"labels":{"omnigent.codex_native.collaboration_mode":"plan"}}"#);
    t.queue_ok("PATCH", SESSION, [ok, r#"{"id":5}"#.into()])
        .ok(EVENTS, r#"{"queued":true}"#);
    let c = connected(t);
    let (pm1, pm2, dis) = (
        run(c.set_plan_mode("conv_a", true)),
        run(c.set_plan_mode("conv_a", true)),
        run(c.dismiss_quick_answer("conv_a")),
    );
    for_cases! { (strict, body, ok_res) in {
        (true, r#"{"goal":null}"#, true); (false, r#"{"goal":null}"#, false);
        (true, r#"{"available":false,"goal":null}"#, false); (false, r#"{"available":true,"goal":null}"#, true);
    } {
        let c = core_ok("/v1/sessions/conv_a/codex_goal", body);
        assert_eq!(run(c.refresh_session_goal("conv_a", strict)).is_ok(), ok_res);
        assert_eq!(header(&c.transport().taken().pop().unwrap(), "X-Omnigent-Codex-Goal-Read"), strict.then_some("strict"));
    }}
    let path = "/v1/sessions/conv_a/codex_goal";
    let goal = r#"{"goal":{"thread_id":"t","objective":"Ship it","status":"active","token_budget":40000,"tokens_used":1200,"time_used_seconds":180}}"#;
    let bad =
        r#"{"goal":{"thread_id":"t","objective":"x","status":"active","token_budget":"many"}}"#;
    let tg = RouteTransport::local();
    tg.queue_ok("GET", path, [goal, r#"{"goal":null}"#, bad]);
    tg.queue_ok("PUT", path, [goal, bad]);
    tg.on_ok(
        "PATCH",
        "/v1/sessions/conv_a/codex_goal/status",
        goal.replace("active", "paused"),
    );
    tg.queue_ok("DELETE", path, [r#"{"cleared":true}"#, "{}"]);
    let cg = connected(tg);
    let (g1, g2, g3) = (
        run(cg.session_goal("conv_a")).unwrap().unwrap(),
        run(cg.session_goal("conv_a")),
        run(cg.session_goal("conv_a")),
    );
    let s_empty = run(cg.set_session_goal("conv_a", " ", None, None));
    run(cg.set_session_goal("conv_a", " Ship it ", None, Some(true))).unwrap();
    let (s_bad, paused, clr1, clr2) = (
        run(cg.set_session_goal("conv_a", "x", None, None)),
        run(cg.set_session_goal_active("conv_a", false))
            .unwrap()
            .unwrap(),
        run(cg.clear_session_goal("conv_a")),
        run(cg.clear_session_goal("conv_a")),
    );
    asserts! { g1.can_pause(); !g1.can_resume(); paused.can_resume(); }
    chk! { pm2 => Err(E::DeliveryUncertain { .. }); g3 => Err(E::MalformedResponse { .. }); s_bad => Err(E::DeliveryUncertain { .. }); clr2 => Err(E::DeliveryUncertain { .. }); }
    eqs! {
        (codex_plan_mode(Some("codex-native-ui"), Some("Plan")), codex_plan_mode(Some("claude-native-ui"), Some("plan"))) => (Some(true), None);
        (pm1, dis, c.transport().write_bodies()[2].clone()) => (Ok(true), Ok(()), json!({"type": "external_btw_dismiss", "data": {}}));
        (goal_control(None, Some("codex-native"), None, None), goal_command(" ship it ").as_deref()) => (Some(GoalControl::Managed), Some("/goal ship it"));
        (g1.objective.as_str(), g2, s_empty, clr1) => ("Ship it", Ok(None), Err(E::EmptyMessage), Ok(true));
    }
}
