//! The Agents panel's spawn tree (`useChildSessions`, `childStatus`, `childPrimaryLabel`).

use futures::executor::block_on;
use serde_json::{Value, json};

use omnigent_protocol::FromWire;

use super::*;
use crate::client::test_support::{Reply, RouteTransport, connected, path_of};

fn row(fields: &Value) -> ChildSessionRow {
    let mut value = json!({"id": "conv_c", "busy": false});
    if let (Some(value), Some(fields)) = (value.as_object_mut(), fields.as_object()) {
        value.extend(fields.clone());
    }
    decode_child(&value).expect("a child row")
}

fn snapshot(id: &str, fields: &Value) -> String {
    let mut session = json!({"id": id, "status": "idle", "created_at": 1});
    if let (Some(session), Some(fields)) = (session.as_object_mut(), fields.as_object()) {
        session.extend(fields.clone());
    }
    session.to_string()
}

fn children(rows: &Value) -> Reply {
    Reply::json(200, json!({"object": "list", "data": rows}).to_string())
}

fn respond(transport: &RouteTransport, path: &str, reply: Reply) {
    transport.respond(Some("GET"), path, None, reply);
}

fn two_level_tree() -> RouteTransport {
    let transport = RouteTransport::local();
    respond(
        &transport,
        "/v1/sessions/conv_b",
        Reply::json(
            200,
            snapshot(
                "conv_b",
                &json!({"parent_session_id": "conv_root", "root_conversation_id": "conv_root"}),
            ),
        ),
    );
    respond(
        &transport,
        "/v1/sessions/conv_root",
        Reply::json(
            200,
            snapshot(
                "conv_root",
                &json!({"status": "running", "harness": "claude-native", "agent_name": "x"}),
            ),
        ),
    );
    respond(
        &transport,
        "/v1/sessions/conv_root/items",
        Reply::json(
            200,
            r#"{"object":"list","has_more":false,"data":[{"id":"i2","type":"message","role":"assistant","content":[{"type":"output_text","text":"  Done with it  "}]}]}"#,
        ),
    );
    respond(
        &transport,
        "/v1/sessions/conv_root/child_sessions",
        children(&json!([
            {"id": "conv_a", "title": "researcher:a", "tool": "researcher", "busy": true},
            {"id": "conv_b", "title": "tester:b", "tool": "tester", "busy": false, "current_task_status": "completed", "routed_model": "claude-sonnet"}
        ])),
    );
    respond(
        &transport,
        "/v1/sessions/conv_a/child_sessions",
        children(
            &json!([{"id": "conv_a1", "title": "Explore:x", "tool": "Explore", "busy": false, "pending_elicitations_count": 1}]),
        ),
    );
    for leaf in ["conv_b", "conv_a1"] {
        respond(
            &transport,
            &format!("/v1/sessions/{leaf}/child_sessions"),
            children(&json!([])),
        );
    }
    transport
}

fn lone_root(children_reply: Reply) -> RouteTransport {
    let transport = RouteTransport::local();
    respond(
        &transport,
        "/v1/sessions/conv_r",
        Reply::json(
            200,
            snapshot("conv_r", &json!({"root_conversation_id": "conv_r"})),
        ),
    );
    respond(
        &transport,
        "/v1/sessions/conv_r/items",
        Reply::json(
            200,
            r#"{"object":"list","has_more":false,"data":[{"id":"m","type":"message","role":"assistant","content":[{"type":"output_text","text":"   "}]}]}"#,
        ),
    );
    respond(
        &transport,
        "/v1/sessions/conv_r/child_sessions",
        children_reply,
    );
    transport
}

#[test]
fn status_precedence_and_root_activity_rules() {
    let waiting = row(&json!({"busy": true, "pending_elicitations_count": 2})).status();
    assert_eq!(
        (waiting.activity, waiting.label.as_str()),
        (AgentActivity::NeedsYou, "Needs you")
    );
    assert_eq!(
        row(&json!({"busy": true, "current_task_status": "launching"}))
            .status()
            .activity,
        AgentActivity::Launching
    );
    assert_eq!(
        row(&json!({"busy": true})).status().activity,
        AgentActivity::Working
    );
    let gone = row(
        &json!({"current_task_status": "failed", "last_task_error": {"code": "runner_disconnected", "message": "\n  tunnel closed\nretrying"}}),
    );
    assert_eq!(
        gone.status(),
        AgentStatus {
            activity: AgentActivity::Disconnected,
            label: "Disconnected".into(),
            detail: Some("tunnel closed".into())
        }
    );
    for (task, activity, label) in [
        ("completed", AgentActivity::Done, "Done"),
        ("failed", AgentActivity::Failed, "Failed"),
        ("cancelled", AgentActivity::Other, "cancelled"),
    ] {
        let status = row(&json!({"current_task_status": task})).status();
        assert_eq!((status.activity, status.label.as_str()), (activity, label));
    }
    assert_eq!(row(&json!({})).status().activity, AgentActivity::Idle);
    assert!(AgentActivity::Done.is_settled() && !AgentActivity::Failed.is_settled());
    for (status, expected) in [
        ("launching", AgentActivity::Launching),
        ("failed", AgentActivity::Failed),
        ("idle", AgentActivity::Idle),
    ] {
        let snap = SessionSnapshot::from_value(
            serde_json::from_str(&snapshot("conv_s", &json!({"status": status}))).unwrap(),
        )
        .unwrap();
        assert_eq!(root_status(&snap).activity, expected);
    }
}

#[test]
fn display_names_roles_side_chat_and_preview_truncation() {
    assert_eq!(
        row(&json!({"title": "researcher:auth", "task_summary": "Investigate auth"}))
            .display_name(),
        "Investigate auth"
    );
    assert_eq!(
        row(&json!({"title": "researcher:a:b"})).display_name(),
        "a:b"
    );
    assert_eq!(row(&json!({})).display_name(), "conv_c");
    let codex = row(
        &json!({"title": "codex-native-ui-subagent:0f9a", "tool": "Archimedes",
        "labels": {"omnigent.wrapper": "codex-native-ui-subagent", "omnigent.codex_native.agent_role": "explorer"}}),
    );
    assert_eq!(codex.display_name(), "Archimedes");
    assert_eq!(
        (codex.role(), codex.is_side_chat()),
        (AgentRole::Explore, false)
    );
    let added = row(
        &json!({"title": "ui:codex:helper", "tool": "codex", "session_name": "helper",
        "labels": {"omnigent.wrapper": "codex-native-ui-subagent"}}),
    );
    assert_eq!(added.display_name(), "helper");
    let side = row(
        &json!({"title": "codex-native-ui-subagent:1b2c", "tool": "Side chat",
        "labels": {"omnigent.wrapper": "codex-native-ui-subagent", "omnigent.codex_native.agent_nickname": "Side chat"}}),
    );
    assert!(side.is_side_chat());

    for (kind, role) in [
        (Some("Explore"), AgentRole::Explore),
        (Some("deep-researcher"), AgentRole::Research),
        (Some("architect"), AgentRole::Plan),
        (Some("code-reviewer"), AgentRole::Review),
        (Some("tester"), AgentRole::Test),
        (Some("doc_writer"), AgentRole::Docs),
        (Some("frontend"), AgentRole::Code),
        (None, AgentRole::Generic),
    ] {
        assert_eq!(AgentRole::of(kind), role);
    }
    assert_eq!(preview("   "), None);
    let cut = preview(&"é".repeat(PREVIEW_CHARS + 5)).unwrap();
    assert_eq!(cut.chars().count(), PREVIEW_CHARS + 1);
    assert!(cut.ends_with('\u{2026}'));
}

#[test]
fn subagent_tree_walks_from_root_depth_first_and_records_routing() {
    let core = connected(two_level_tree());
    let tree = block_on(core.agent_tree("conv_b")).expect("tree");
    assert_eq!(
        (tree.root_id.as_str(), tree.subagent_count()),
        ("conv_root", 3)
    );
    let shape: Vec<_> = tree
        .nodes
        .iter()
        .map(|n| {
            (
                n.session_id.as_str(),
                n.parent_id.as_deref(),
                n.depth,
                n.child_count,
            )
        })
        .collect();
    assert_eq!(
        shape,
        [
            ("conv_root", None, 0, 2),
            ("conv_a", Some("conv_root"), 1, 1),
            ("conv_a1", Some("conv_a"), 2, 0),
            ("conv_b", Some("conv_root"), 1, 0)
        ]
    );
    assert_eq!(
        (
            tree.nodes[0].name.as_str(),
            tree.nodes[0].status.activity,
            tree.nodes[0].preview.as_deref()
        ),
        ("Claude Code", AgentActivity::Working, Some("Done with it"))
    );
    assert_eq!(
        (
            tree.nodes[2].status.activity,
            tree.nodes[2].role,
            tree.nodes[3].routed_model.as_deref()
        ),
        (
            AgentActivity::NeedsYou,
            AgentRole::Explore,
            Some("claude-sonnet")
        )
    );
    let state = lock(&core.state);
    for (child, parent) in [
        ("conv_a", Some("conv_root")),
        ("conv_b", Some("conv_root")),
        ("conv_a1", Some("conv_a")),
        ("conv_root", None),
    ] {
        assert_eq!(state.routing.parent(child), parent);
    }
}

#[test]
fn legacy_server_walks_parent_chain_and_rejects_malformed_lists() {
    let transport = RouteTransport::local();
    respond(
        &transport,
        "/v1/sessions/conv_c",
        Reply::json(
            200,
            snapshot("conv_c", &json!({"parent_session_id": "conv_p"})),
        ),
    );
    respond(
        &transport,
        "/v1/sessions/conv_p",
        Reply::json(
            200,
            snapshot(
                "conv_p",
                &json!({"agent_name": "polly", "status": "failed",
        "last_task_error": {"code": "runner_process_crash", "message": "exited"}}),
            ),
        ),
    );
    respond(
        &transport,
        "/v1/sessions/conv_p/items",
        Reply::json(200, r#"{"object":"list","data":[],"has_more":false}"#),
    );
    respond(
        &transport,
        "/v1/sessions/conv_p/child_sessions",
        children(&json!([])),
    );
    let tree = block_on(connected(transport).agent_tree("conv_c")).expect("tree");
    assert_eq!(
        (
            tree.root_id.as_str(),
            tree.nodes[0].name.as_str(),
            tree.nodes[0].status.activity
        ),
        ("conv_p", "polly", AgentActivity::Disconnected)
    );
    assert!(decode_child_sessions(&json!({"object": "list"})).is_err());
    assert!(matches!(
        block_on(connected(lone_root(Reply::json(200, "[]"))).agent_tree("conv_r")),
        Err(SessionError::MalformedResponse { detail }) if detail.contains("/child_sessions")
    ));
}

#[test]
fn tree_deduplicates_cycles_and_reads_self_root_once() {
    let transport = lone_root(children(
        &json!([{"id": "conv_a"}, {"id": "conv_a"}, {"id": "conv_b"}]),
    ));
    respond(
        &transport,
        "/v1/sessions/conv_a/child_sessions",
        children(
            &json!([{"id": "conv_r"}, {"id": "conv_a"}, {"id": "conv_b"}, {"id": "conv_leaf"}, {"id": "conv_leaf"}]),
        ),
    );
    respond(
        &transport,
        "/v1/sessions/conv_leaf/child_sessions",
        children(&json!([{"id": "conv_a"}])),
    );
    respond(
        &transport,
        "/v1/sessions/conv_b/child_sessions",
        children(&json!([{"id": "conv_leaf"}])),
    );
    let core = connected(transport);
    let tree = block_on(core.agent_tree("conv_r")).unwrap();
    assert_eq!(tree.nodes[0].preview, None);
    assert_eq!(
        core.transport()
            .taken()
            .iter()
            .filter(|r| path_of(r).ends_with("/v1/sessions/conv_r"))
            .count(),
        1
    );
    let rows: Vec<_> = tree
        .nodes
        .iter()
        .map(|n| (n.session_id.as_str(), n.parent_id.as_deref(), n.child_count))
        .collect();
    assert_eq!(
        rows,
        [
            ("conv_r", None, 2),
            ("conv_a", Some("conv_r"), 1),
            ("conv_leaf", Some("conv_a"), 0),
            ("conv_b", Some("conv_r"), 0)
        ]
    );
    let state = lock(&core.state);
    for node in tree.nodes {
        assert_eq!(
            state.routing.parent(&node.session_id),
            node.parent_id.as_deref()
        );
    }
}

#[test]
fn tree_identifies_native_harnesses_and_codex_side_chats() {
    let transport = lone_root(children(&json!([
        {"id": "claude", "labels": {"omnigent.wrapper": "claude-code-native-ui-subagent"}},
        {"id": "codex", "labels": {"omnigent.wrapper": "codex-native-ui"}},
        {"id": "pi", "tool": "pi"},
        {"id": "side", "tool": "Side chat", "labels": {"omnigent.wrapper": "codex-native-ui-subagent", "omnigent.codex_native.agent_nickname": "Side chat"}},
        {"id": "other", "tool": "pipeline", "labels": {"omnigent.wrapper": "custom-ui"}}
    ])));
    for id in ["claude", "codex", "pi", "side", "other"] {
        respond(
            &transport,
            &format!("/v1/sessions/{id}/child_sessions"),
            children(&json!([])),
        );
    }
    let tree = block_on(connected(transport).agent_tree("conv_r")).unwrap();
    let summary: Vec<_> = tree
        .nodes
        .iter()
        .map(|n| (n.harness.as_deref(), n.is_side_chat))
        .collect();
    assert_eq!(
        summary,
        [
            (None, false),
            (Some("claude-native"), false),
            (Some("codex-native"), false),
            (Some("pi-native"), false),
            (Some("codex-native"), true),
            (None, false)
        ]
    );
}
