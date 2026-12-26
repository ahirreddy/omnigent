//! Journal pagination, workflows, execution/stream logs, browser target, extensions, and inbox reads.

use super::browser_target::{BROWSER_TARGET_LABEL, BrowserTarget as T};
use super::extension_reads::ExtensionAsset;
use super::inbox_items::{AgentInboxUnread, AutomationFailurePage};
use super::stream_log::{MAX_BYTES, MAX_EVENTS};
use super::test_support::prelude::*;
use crate::extensions::SessionPageRequest;
use crate::http::HttpRequest;
use std::iter::repeat_n;

fn opt_q(s: Option<&str>) -> String {
    s.map_or_else(|| "null".to_owned(), |v| format!(r#""{v}""#))
}
fn journal_page(entries: &str, last: Option<&str>, more: bool) -> String {
    format!(
        r#"{{"object":"list","data":[{entries}],"first_id":null,"last_id":{},"has_more":{more}}}"#,
        opt_q(last)
    )
}
fn journal_entry(id: &str, pos: i64, kind: &str, step: Option<&str>, content: &str) -> String {
    format!(
        r#"{{"id":"{id}","position":{pos},"created_at":{},"scheduled_task_run_id":null,"step":{},"author":{{"type":"agent"}},"kind":"{kind}","content":{content},"workflow_id":null}}"#,
        1_795_080_000 + pos,
        opt_q(step)
    )
}
fn journal_ids(c: &ClientCore<RouteTransport>) -> Vec<String> {
    run(c.session_journal("conv_a")).unwrap().into_iter().map(|e| e.id).collect()
}
fn jreqs(c: &ClientCore<RouteTransport>) -> Vec<HttpRequest> {
    c.transport().taken().into_iter().filter(|r| r.url.contains("/journal")).collect()
}

#[test]
fn multi_page_short_and_catch_up_journal_pagination() {
    const PATH: &str = "/v1/sessions/conv_a/journal";
    let plan = journal_entry(
        "p", 0, "plan", None,
        r#"{"version":1,"name":"Ship","steps":[{"id":"a","name":"A","depends_on":[]},{"id":"b","name":"B","depends_on":["a"]}]}"#,
    );
    let newest = journal_entry("n", 300, "note", None, r#"{"body":"busy"}"#);
    let a_done = journal_entry("sa", 3, "status", Some("a"), r#"{"status":"done"}"#);
    let bound = r#"{"id":"r","position":1,"created_at":1,"scheduled_task_run_id":null,"step":null,"author":{"type":"omnigent"},"kind":"plan_status","content":{"status":"started"},"workflow_id":"wf_1"}"#;
    let c1 = core_queue_ok(
        "GET", PATH,
        [
            journal_page(&newest, Some("n"), true),
            journal_page(&plan, Some("p"), true),
            journal_page(&a_done, Some("sa"), false),
            journal_page("", None, false),
            journal_page(bound, Some("r"), false),
            journal_page(&plan, Some("p"), false),
        ],
    );
    let ids1 = journal_ids(&c1);
    let qs = jreqs(&c1)
        .iter()
        .map(|r| {
            format!(
                "{}/{}/{}",
                query_value(r, "kind").unwrap_or_default(),
                query_value(r, "step").unwrap_or_default(),
                query_value(r, "after").unwrap_or_default()
            )
        })
        .collect::<Vec<_>>()
        .join(" ");
    let plan2 = journal_entry(
        "p", 0, "plan", None,
        r#"{"version":1,"name":"Ship","steps":[{"id":"a","name":"A","depends_on":[]}]}"#,
    );
    let status = journal_entry("s", 1, "status", Some("a"), r#"{"status":"started"}"#);
    let (one, two) = (
        journal_entry("e1", 1, "note", None, r#"{"body":"x"}"#),
        journal_entry("e2", 2, "note", None, r#"{"body":"y"}"#),
    );
    let head = [
        journal_page(&format!("{status},{plan2}"), Some("p"), false),
        journal_page("", None, false),
        journal_page(&one, Some("e1"), true),
        journal_page(&two, Some("e2"), false),
    ];
    let c2 = core_queue_ok(
        "GET", PATH,
        head.into_iter().chain(repeat_n(journal_page(&one, Some("e1"), true), 5)),
    );
    let ids2 = journal_ids(&c2);
    let (s1, s2) = (
        run(c2.session_journal_since("conv_a", "e0")).unwrap().unwrap().len(),
        run(c2.session_journal_since("conv_a", "e0")),
    );
    let jr = jreqs(&c2);
    eqs! {
        (ids1, qs.as_str(), ids2) => (vec!["p".into(), "r".into(), "sa".into(), "n".into()], "// plan// status/a/ status/b/ plan_status// plan//r", vec!["p".into(), "s".into()]);
        (s1, s2, query_value(&jr[2], "after").as_deref(), query_value(&jr[3], "after").as_deref()) => (2, Ok(None), Some("e0"), Some("e1"));
    }
}

#[test]
fn paginated_workflow_reads() {
    let wf = |name: &str| {
        format!(
            r#"{{"id":"0123456789abcdef0123456789abcdef","object":"workflow","name":"{name}","description":"Rerun","created_at":1,"updated_at":2,"is_draft":false,"viewer_role":"owner"}}"#
        )
    };
    let core = core_local();
    core.transport()
        .ok("/v1/workflows", format!(r#"{{"data":[{}],"has_more":true,"next_cursor":"n"}}"#, wf("A")))
        .ok("/v1/workflows/shared", format!(r#"{{"data":[{}],"next_cursor":null}}"#, wf("B")));
    let wf_cur = run(core.workflows(Some("c1"))).unwrap().next_cursor;
    assert!(run(core.shared_workflows(None)).unwrap().workflows[0].shared_with_me);
    eqs! { wf_cur.as_deref() => Some("n"); }
}

#[test]
fn raw_session_items_paginate_oldest_first() {
    let path = "/v1/sessions/conv_a/items";
    let c = core_queue_ok(
        "GET", path,
        [
            r#"{"data":[{"id":"item_1","type":"message","role":"user"},{"type":"reasoning"}],"has_more":true,"last_id":"item_2"}"#,
            r#"{"data":[],"has_more":false,"last_id":"item_9"}"#,
        ],
    );
    let page = run(c.raw_session_items("conv_a", Some("item_0"))).unwrap();
    let reqs = c.transport().taken();
    let req = reqs.iter().find(|r| path_of(r) == path).unwrap();
    let last = run(c.raw_session_items("conv_a", None)).unwrap();
    assert!(page.items[0].pretty.contains("\n  \"role\": \"user\""));
    eqs! {
        (page.next.as_deref(), page.items[0].id.as_deref(), page.items[1].id.as_deref(), page.items[1].compact.as_str()) => (Some("item_2"), Some("item_1"), None, r#"{"type":"reasoning"}"#);
        (query_value(req, "order").as_deref(), query_value(req, "after").as_deref(), last.items.len(), last.next) => (Some("asc"), Some("item_0"), 0, None);
    }
}

#[test]
fn stream_log_orders_filters_clears_and_evicts() {
    let c = core_local();
    let empty = c.stream_log("conv_a", None);
    let delta = json!({"type": "response.output_text.delta", "delta": "hi"});
    c.record_stream_log("conv_a", &json!({"type": "response.created"}), 1_000);
    c.record_stream_log("conv_a", &delta, 1_250);
    c.record_stream_log("conv_b", &json!({"type": "session.status"}), 1_300);
    let (log, filtered, none) = (
        c.stream_log("conv_a", None),
        c.stream_log("conv_a", Some(0)),
        c.stream_log("conv_a", Some(1)),
    );
    c.clear_stream_log("conv_a");
    let c2 = core_local();
    for i in 0..MAX_EVENTS + 3 {
        c2.record_stream_log("conv_a", &json!({"n": i}), 0);
    }
    let large = "x".repeat(MAX_BYTES / 2);
    for _ in 0..3 {
        c2.record_stream_log("conv_b", &json!({"output": large}), 0);
    }
    c2.record_stream_log("conv_c", &json!({"output": "y".repeat(MAX_BYTES + 1)}), 0);
    let (la, lb) = (c2.stream_log("conv_a", None), c2.stream_log("conv_b", None));
    asserts! { !log[1].compact.contains('\n'); log[1].pretty.contains("\n  \"delta\": \"hi\""); }
    eqs! {
        (empty.len(), log.len(), log[0].index, log[0].received_at_ms, json_str(&log[1].compact)) => (0, 2, 0, 1_000, delta);
        (filtered.len(), filtered[0].index, none.len(), c.stream_log("conv_a", None).len(), c.stream_log("conv_b", None).len()) => (1, 1, 0, 0, 1);
        (la.len(), la[0].index, lb.len(), lb[0].index, c2.stream_log("conv_c", None).len()) => (MAX_EVENTS, 3, 1, 2, 1);
    }
}

#[test]
fn browser_target_and_relay_permission_guard() {
    const SESS: &str = "/v1/sessions/conv_a";
    let c = core_local();
    let set = |k: &str, v: &str| {
        let lbl = if v.is_empty() { "{}".into() } else { format!(r#"{{"{k}":"{v}"}}"#) };
        c.transport().ok(SESS, format!(r#"{{"id":"conv_a","labels":{lbl}}}"#));
    };
    for (v, want) in [("local", T::Local), ("phone", T::Auto), ("", T::Auto)] {
        set(BROWSER_TARGET_LABEL, v);
        assert_eq!(run(c.browser_target("conv_a")).unwrap(), want);
    }
    c.transport().on_ok("PATCH", SESS, "{}");
    for tgt in [T::Remote, T::Auto] {
        run(c.set_browser_target("conv_a", tgt)).unwrap();
    }
    let b = c.transport().write_bodies();
    let click = json!({"button": "right"});
    let check = |on| run(c.browser_relay_refusal("conv_a", "click", &click, on)).unwrap();
    assert!(check(false).is_some());
    for (v, ok) in [("", false), ("trusted", false), ("on", true)] {
        set("omnigent.browser_agent_tools", v);
        assert_eq!(check(true).is_none(), ok);
    }
    eqs! {
        (b[0]["labels"][BROWSER_TARGET_LABEL].as_str(), b[1]["labels"][BROWSER_TARGET_LABEL].as_str()) => (Some("remote"), Some(""));
        run(c.browser_relay_refusal("conv_a", "click", &json!({"ref": 1}), false)) => Ok(None);
    }
}

#[test]
fn extensions_catalog_assets_and_session_rows() {
    const CATALOG: &str = r#"{"object":"list","data":[{"object":"extension","id":"example.hello-page","display_name":"Hello","distribution":"ex","version":"1.0.0","extension_api":1,"status":"enabled","permissions":["navigation"],"pages":[{"id":"example.hello-page.home","title":"Hello","route":"hello","view":"hello"}],"primary_navigation":[],"browser":{"declared":true,"has_styles":false,"digest":"abc123","script_url":"/v1/extensions/example.hello-page/assets/abc123/extension.js","style_url":null}},{"object":"extension","id":"example.broken","display_name":"Broken","distribution":"x","version":"0.1.0","extension_api":1,"status":"unavailable","permissions":[],"pages":[],"primary_navigation":[],"browser":{"declared":true,"has_styles":false}}]}"#;
    let t = RouteTransport::local();
    let url = "/v1/extensions/example.hello-page/assets/abc123/extension.js";
    t.respond(
        None, url, None,
        Reply::Typed { status: 200, content_type: "text/javascript".into(), body: b"console.log('hi')".to_vec() },
    );
    let c = connected(t);
    let empty = run(c.extensions());
    c.transport().ok("/v1/extensions", CATALOG).queue("GET", "/v1/sessions", [
        (200, r#"{"data":[{"id":"conv_a","title":"Fix","status":"running","created_at":1,"updated_at":2.5,"workspace":"/w","git_branch":"main","project_id":null}],"has_more":true,"last_id":"conv_a"}"#),
        (403, "{}"), (503, "{}"), (400, r#"{"error":{"code":"stale_cursor","message":"gone"}}"#),
        (200, r#"{"data":[{"id":"a","status":"paused","created_at":1,"updated_at":1}],"has_more":false}"#),
    ]);
    let exts = run(c.extensions()).unwrap();
    let asset = |u: &str| run(c.extension_asset("example.hello-page", u));
    let rows = run(c.extension_session_rows(&SessionPageRequest { after: Some("conv_0".into()), limit: 5 })).unwrap();
    let sent = c.transport().taken().into_iter().rfind(|r| path_of(r) == "/v1/sessions").unwrap();
    let page = SessionPageRequest { after: None, limit: 25 };
    for want in ["PermissionDenied", "Unavailable", "StaleCursor", "HostError"] {
        assert_eq!(run(c.extension_session_rows(&page)).unwrap_err().code, want);
    }
    asserts! { exts.len() == 1 && exts[0].bundle.as_ref().unwrap().digest == "abc123"; rows.has_more && rows.rows[0].git_branch.as_deref() == Some("main"); }
    chk! {
        asset(url) => Ok(ExtensionAsset::Loaded { text }) if text == "console.log('hi')";
        asset("/v1/extensions/example.other/assets/abc/extension.js") => Err(SessionError::InvalidInput { .. });
    }
    eqs! {
        (empty, asset("/v1/extensions/example.hello-page/assets/old/extension.js"), query_value(&sent, "after").as_deref()) => (Ok(Vec::new()), Ok(ExtensionAsset::Stale), Some("conv_0"));
    }
}

#[test]
fn decodes_unread_counts_and_failures() {
    let unread = AgentInboxUnread::from_value(
        &json!({"data": [], "unread_count": 100, "unread_count_capped": true}),
    )
    .unwrap();
    let page = AutomationFailurePage::from_value(&json_str(r#"{"data":[{"task_id":"t1","run_id":"r1"},{"task_id":"t2","run_id":"r2"}],"next_cursor":"5:t2"}"#)).unwrap();
    let c = core_ok("/v1/scheduled-tasks/inbox", r#"{"data":[],"next_cursor":null}"#);
    let c2 = core_ok("/v1/inbox/items", r#"{"data":[],"unread_count":7,"unread_count_capped":false}"#);
    asserts! {
        unread.unread_count == 100 && unread.unread_count_capped;
        AgentInboxUnread::from_value(&json!({"data": []})).is_err();
    }
    eqs! {
        (page.failures.len(), page.next_cursor.as_deref(), run(c.automation_failures(Some("5:t2"))).unwrap().failures.len()) => (2, Some("5:t2"), 0);
        run(c2.agent_inbox_unread()).unwrap().unread_count => 7;
    }
}
