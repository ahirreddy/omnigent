//! Side chats, plan mode and the session goal (web `createSideChat`, `setCodexPlanMode`,
//! `codexGoalApi`).

use std::collections::BTreeMap;

use serde_json::{Value, json};

use super::*;
use crate::client::test_support::{
    RouteTransport, body_json, connected, core_ok, header, json_str, lines_after_connect, live,
    merge, path_of, record, run,
};
use crate::client::{ClientEvent, SessionError as E};

const SESSION: &str = "/v1/sessions/conv_a";
const EVENTS: &str = "/v1/sessions/conv_a/events";
const SIDE: &str = "/v1/sessions/conv_side";

fn err<T>(r: Result<T, E>) -> E {
    r.err().unwrap()
}

fn session(extra: &str) -> String {
    let base = r#"{"id":"conv_a","status":"idle","created_at":1,"permission_level":4,"harness":"claude-native"}"#;
    merge(json_str(base), &json_str(extra)).to_string()
}

fn side_chat(source: &str) -> RouteTransport {
    let t = RouteTransport::local();
    let side = r#"{"id":"conv_side","status":"idle","created_at":2,"permission_level":4,"runner_id":"run_1","labels":{"omnigent.side_chat":"1"}}"#;
    let ev = r#"{"queued":true,"item_id":"item_1"}"#;
    t.on_ok("GET", SESSION, session(source));
    t.on_ok("POST", "/v1/sessions/conv_a/fork", side);
    t.on_ok("PATCH", SIDE, side);
    t.on("POST", "/v1/sessions/conv_side/events", 202, ev);
    t
}

#[test]
fn side_chat_discovery_dedups_routes_and_handles_errors() {
    let t = RouteTransport::local();
    let path = "/v1/sessions/conv_a/side_chats";
    let ok = r#"{"data":[{"id":"side_2"},{"id":"side_2"},{"id":"side_3"}]}"#;
    let bad = r#"{"data":[{"id":"side_4"},{}]}"#;
    let rep = [(200, ok), (404, "{}"), (403, "{}"), (200, bad)];
    t.queue("GET", path, rep);
    let c = connected(t);
    let list = || run(c.list_side_chats("conv_a"));
    assert_eq!(list().unwrap(), ["side_2", "side_3"]);
    assert_eq!(lock(&c.state).routing.parent("side_2"), Some("conv_a"));
    assert_eq!(list(), Ok(Vec::new()));
    assert_eq!(list(), Err(E::Forbidden));
    assert!(list().is_err() && !lock(&c.state).side_chats.contains("side_4"));
    let taken = c.transport().taken();
    let ok_lim = taken
        .iter()
        .filter(|r| path_of(r) == path)
        .all(|r| r.url.ends_with("?limit=20"));
    assert!(ok_lim);
}

#[test]
fn side_chat_creation_forks_binds_runner_and_forwards_config() {
    let src = r#"{"runner_id":"run_1","runner_online":true,"host_id":"host_1"}"#;
    let c = connected(side_chat(src));
    let empty = run(c.create_side_chat("conv_a", "  \n", &SideChatConfig::default()));
    assert_eq!(empty, Err(E::EmptyMessage));
    assert_eq!(c.transport().writes(), []);
    let cfg = SideChatConfig {
        model_override: Some("gpt-5".into()),
        reasoning_effort: Some("high".into()),
    };
    let started = run(c.start_side_chat("conv_a", Some("claude-native"), "Why?", &cfg)).unwrap();
    let StartedSideChat::Created(cr) = started else {
        panic!("expected fork")
    };
    let FirstMessage::Sent(sent) = cr.first_message else {
        panic!("not sent")
    };
    assert!(cr.session_id == "conv_side" && sent.submission.item_id.as_deref() == Some("item_1"));
    let paths = "/v1/sessions/conv_a/fork,/v1/sessions/conv_side,/v1/sessions/conv_side/events";
    assert_eq!(c.transport().write_paths().join(","), paths);
    let b = c.transport().write_bodies();
    let want = r#"{"title":"Side chat","side_chat":true,"model_override":"gpt-5","reasoning_effort":"high"}"#;
    assert!(b[0] == json_str(want) && b[1] == json!({"runner_id": "run_1"}));
    assert_eq!(b[2]["data"]["content"][0]["text"], "Why?");
}

#[test]
fn side_chat_binding_row_gates_first_message_and_relaunch() {
    let row = |id: &str, on: bool| {
        format!(
            r#"{{"id":"conv_side","status":"idle","created_at":2,"permission_level":4,"runner_id":{id},"runner_online":{on}}}"#
        )
    };
    let t = side_chat(r#"{"runner_id":"run_1","runner_online":true}"#);
    t.on_ok("POST", "/v1/sessions/conv_a/fork", row("null", false));
    let c = connected(t);
    let (r1, r2) = (row(r#""run_1""#, true), row("null", false));
    c.transport()
        .queue_ok("PATCH", SIDE, [r1, r2, r#"{"id":7}"#.into()]);
    let cfg = SideChatConfig::default();
    let create = || run(c.create_side_chat("conv_a", "Why?", &cfg));
    assert!(matches!(
        create().unwrap().first_message,
        FirstMessage::Sent(_)
    ));
    let want = "GET /v1/sessions/conv_a,POST /v1/sessions/conv_a/fork,PATCH /v1/sessions/conv_side,POST /v1/sessions/conv_side/events";
    assert_eq!(lines_after_connect(&c).join(","), want);
    let before = c.transport().writes().len();
    let unbound = create().unwrap().first_message;
    assert!(matches!(
        unbound,
        FirstMessage::Failed(E::ExecutionUnavailable { .. })
    ));
    assert_eq!(c.transport().writes().len(), before + 2);
    let e = err(create());
    assert!(matches!(e, E::DeliveryUncertain { detail } if detail.contains("acknowledgement")));

    let c2 = connected(side_chat(r#"{"runner_online":true}"#));
    run(c2.create_side_chat("conv_a", "Why?", &cfg)).unwrap();
    assert!(!c2.transport().writes().iter().any(|r| r.method == "PATCH"));
    let off = r#"{"runner_id":"run_1","runner_online":false,"host_id":"host_1","host_online":false,"host_resumable":true}"#;
    let c3 = connected(side_chat(off));
    c3.transport()
        .on_ok("POST", EVENTS, r#"{"recovered":true}"#);
    let e = err(run(c3.create_side_chat("conv_a", "Why?", &cfg)));
    assert!(matches!(e, E::ExecutionUnavailable { .. }));
    let retry = json!({"type": "retry_session", "data": {}});
    assert_eq!(c3.transport().write_bodies(), [retry]);
}

#[test]
fn codex_side_chat_sends_to_parent_and_maps_refusals() {
    let cfg = SideChatConfig::default();
    let t = RouteTransport::local();
    let old = r#"{"error":{"code":"invalid_input","message":"Host is too old."}}"#;
    let denied = r#"{"queued":false,"denied":true,"reason":"No."}"#;
    let q = r#"{"queued":true}"#;
    t.queue(
        "POST",
        EVENTS,
        [(200, "not json"), (202, q), (400, old), (200, denied)],
    );
    let c = live(t);
    c.update_composer("conv_a", "A draft").unwrap();
    assert!(matches!(
        err(run(c.send_message("conv_a", "Hi"))),
        E::DeliveryUncertain { .. }
    ));
    assert_eq!(c.is_send_blocked("conv_a"), Ok(true));
    let side = || run(c.start_side_chat("conv_a", Some("codex-native"), "Why?", &cfg));
    assert_eq!(side(), Ok(StartedSideChat::AwaitingFork));
    let w = c.transport().writes();
    let want = r#"{"type":"message","data":{"role":"user","content":[{"type":"input_text","text":"/side Why?"}]}}"#;
    assert_eq!(body_json(&w[1]), json_str(want));
    assert_eq!(
        header(&w[1], "x-omnigent-hold-when-host-offline"),
        Some("on")
    );
    assert_eq!(c.composer_text("conv_a").unwrap(), "A draft");
    assert!(matches!(err(side()), E::Rejected { message, .. } if message.contains("too old")));
    assert!(matches!(err(side()), E::MessageDenied { reason } if reason.as_deref() == Some("No.")));
    let non_live = connected(RouteTransport::local());
    let res = run(non_live.start_side_chat("conv_a", Some("codex-native"), "Why?", &cfg));
    assert_eq!(res, Err(E::StreamNotReady));
    assert_eq!(lines_after_connect(&non_live), Vec::<String>::new());
}

#[test]
fn side_chat_policies_labels_and_reply_quotes() {
    let s = side_chat_start(Some("codex-native"), Some("why?"));
    assert_eq!(s.draft, "> why?\n\n");
    assert!(
        matches!(s.delivery, SideChatDelivery::SendToParent { prefix } if prefix == SIDE_CHAT_COMMAND_PREFIX)
    );
    let cl = side_chat_start(Some("claude-native"), None).delivery;
    assert_eq!(cl, SideChatDelivery::ForkThenSend);
    assert_eq!(reply_quote("", "one\r\ntwo\n"), "> one\n> two\n\n");
    assert!(
        reply_quote("Look:", "x") == "Look:\n\n> x\n\n" && reply_quote("keep", "  \n ") == "keep"
    );
    assert!(message_forks_side_chat(
        Some("codex-native"),
        "  \n/side   why?\n"
    ));
    assert!(!message_forks_side_chat(
        Some("codex-native"),
        "/sidebar why?"
    ));
    assert!(!message_forks_side_chat(
        Some("claude-native"),
        "/side why?"
    ));
    let c = Some("claude-native");
    assert!(offers_side_chat(c, Some(true), Some(1)) && !offers_side_chat(c, Some(false), Some(4)));
    assert!(offers_side_chat(c, None, Some(4)) && !offers_side_chat(c, None, Some(3)));
    assert!(!offers_side_chat(None, Some(true), Some(4)));

    let map = |ps: &[(&str, &str)]| -> BTreeMap<String, String> {
        ps.iter().map(|(k, v)| ((*k).into(), (*v).into())).collect()
    };
    let forked = map(&[
        (SIDE_CHAT_LABEL, "1"),
        ("omnigent.fork.source_id", "conv_b"),
    ]);
    let plain = map(&[("omnigent.fork.source_id", "conv_b")]);
    assert!(
        side_chat_source_id(&forked) == Some("conv_b") && side_chat_source_id(&plain).is_none()
    );
    let inh = |h| side_chat_inherited_before(Some(&forked), Some(h), 7);
    assert!(inh("claude-native") == Some(7) && inh("codex-native").is_none());
    let check = |ps: &[(&str, &str)]| {
        let m: BTreeMap<&str, &str> = ps.iter().copied().collect();
        is_side_chat(|k| m.get(k).copied())
    };
    let w = ("omnigent.wrapper", "codex-native-ui-subagent");
    let n = ("omnigent.codex_native.agent_nickname", "Side chat");
    assert!(check(&[w, n]) && !check(&[("omnigent.codex_native.agent_nickname", "Euclid")]));
}

#[test]
fn session_row_updates_skip_unreadable_rows_and_hide_side_chats() {
    let c = connected(RouteTransport::local());
    let row = |id: &str, st: &str, labels: Value| json!({"id": id, "agent_id": "agent", "status": st, "created_at": 1, "updated_at": 2, "title": id, "labels": labels});
    let rec = record(&c);
    let side_lbl = json!({SIDE_CHAT_LABEL: "1", SIDE_CHAT_SOURCE_LABEL: "conv_a"});
    let fork_lbl = json!({"omnigent.fork.source_id": "conv_a"});
    let rows = vec![
        row("conv_first", "idle", Value::Null),
        row("conv_future", "from-the-future", Value::Null),
        row("conv_side", "idle", side_lbl),
        row("conv_fork", "running", fork_lbl),
    ];
    let e = err(c.apply_session_rows(rows));
    assert!(
        matches!(e, E::MalformedResponse { detail } if detail.contains("unknown session status"))
    );
    c.apply_session_rows(vec![row("conv_side", "idle", Value::Null)])
        .unwrap();
    let mut ids = Vec::new();
    for ev in rec.take() {
        if let ClientEvent::SessionsChanged { sessions } = ev {
            ids.extend(sessions.into_iter().map(|s| s.id));
        }
    }
    assert_eq!(ids, ["conv_first", "conv_fork"]);
    assert!(c.apply_session_rows(vec![json!({"id": 7})]).is_err());
    assert_eq!(rec.take(), []);
}

#[test]
fn plan_mode_and_quick_answer_dismissal() {
    assert_eq!(
        codex_plan_mode(Some("codex-native-ui"), Some("Plan")),
        Some(true)
    );
    assert_eq!(codex_plan_mode(Some("codex-native-ui"), None), Some(false));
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
    let e = err(run(c.set_plan_mode("conv_a", true)));
    assert!(matches!(e, E::DeliveryUncertain { detail } if detail.contains("acknowledgement")));
    assert_eq!(run(c.dismiss_quick_answer("conv_a")), Ok(()));
    assert!(matches!(
        err(run(c.dismiss_quick_answer("a/b"))),
        E::InvalidIdentifier { .. }
    ));
    let b = c.transport().write_bodies();
    assert_eq!(b[0], json!({"collaboration_mode": "plan"}));
    assert_eq!(b[2], json!({"type": "external_btw_dismiss", "data": {}}));
}

#[test]
fn goal_control_and_refresh_availability() {
    let gc = goal_control;
    assert_eq!(
        gc(None, Some("codex-native"), None, None),
        Some(GoalControl::Managed)
    );
    let cl = gc(
        Some("claude-code-native-ui"),
        Some("claude-native"),
        None,
        None,
    );
    assert!(matches!(cl, Some(GoalControl::Command { backend }) if backend == "Claude"));
    assert!(gc(None, Some("pi-native"), Some("polly"), None).is_none());
    assert!(
        gc(
            Some("codex-native-ui-subagent"),
            Some("codex-native"),
            None,
            Some("p")
        )
        .is_none()
    );
    assert_eq!(goal_command(" ship it ").as_deref(), Some("/goal ship it"));
    assert_eq!(goal_command("  "), None);
    let chk = |strict: bool, body: &str, ok: bool| {
        let c = core_ok("/v1/sessions/conv_a/codex_goal", body);
        assert_eq!(
            run(c.refresh_session_goal("conv_a", strict)).is_ok(),
            ok,
            "{strict} {body}"
        );
        let last = c.transport().taken().pop().unwrap();
        assert_eq!(
            header(&last, "X-Omnigent-Codex-Goal-Read"),
            strict.then_some("strict")
        );
    };
    chk(true, r#"{"goal":null}"#, true);
    chk(false, r#"{"goal":null}"#, false);
    chk(true, r#"{"available":false,"goal":null}"#, false);
    chk(false, r#"{"available":true,"goal":null}"#, true);
    chk(true, "{}", false);
}

#[test]
fn goal_lifecycle_and_malformed_replies() {
    let path = "/v1/sessions/conv_a/codex_goal";
    let goal = r#"{"goal":{"thread_id":"t","objective":"Ship it","status":"active","token_budget":40000,"tokens_used":1200,"time_used_seconds":180}}"#;
    let bad =
        r#"{"goal":{"thread_id":"t","objective":"x","status":"active","token_budget":"many"}}"#;
    let transport = RouteTransport::local();
    transport.queue_ok("GET", path, [goal, r#"{"goal":null}"#, bad]);
    transport.queue_ok("PUT", path, [goal, bad]);
    transport.on_ok(
        "PATCH",
        "/v1/sessions/conv_a/codex_goal/status",
        goal.replace("active", "paused"),
    );
    transport.queue_ok("DELETE", path, [r#"{"cleared":true}"#, "{}"]);
    let core = connected(transport);
    let active_goal = run(core.session_goal("conv_a")).unwrap().unwrap();
    assert!(
        active_goal.objective == "Ship it"
            && active_goal.status == "active"
            && active_goal.token_budget == Some(40_000)
    );
    assert!(
        active_goal.tokens_used == 1_200
            && active_goal.time_used_seconds == 180
            && active_goal.can_pause()
            && !active_goal.can_resume()
    );
    assert_eq!(run(core.session_goal("conv_a")), Ok(None));
    let failure = err(run(core.session_goal("conv_a")));
    assert!(matches!(failure, E::MalformedResponse { detail } if detail.contains("codex_goal")));
    let set = |obj, act| run(core.set_session_goal("conv_a", obj, None, act));
    assert_eq!(set("  ", None), Err(E::EmptyMessage));
    set(" Ship it ", Some(true)).unwrap();
    assert!(
        matches!(err(set("x", None)), E::DeliveryUncertain { detail } if detail.contains("acknowledgement"))
    );
    assert!(
        run(core.set_session_goal_active("conv_a", false))
            .unwrap()
            .unwrap()
            .can_resume()
    );
    assert_eq!(run(core.clear_session_goal("conv_a")), Ok(true));
    let failure = err(run(core.clear_session_goal("conv_a")));
    assert!(matches!(failure, E::DeliveryUncertain { detail } if detail.contains("`cleared`")));
    let writes = core.transport().writes();
    let want = json!({"objective": "Ship it", "token_budget": null, "status": "active"});
    assert!(body_json(&writes[0]) == want && body_json(&writes[2]) == json!({"status": "paused"}));
    assert_eq!(writes[3].method, "DELETE");
}
