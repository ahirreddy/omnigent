//! The Agents panel's spawn tree (`useChildSessions`, `childStatus`, `childPrimaryLabel`).

use super::AgentActivity::{Disconnected, Done, Failed, Idle, Launching, NeedsYou, Working};
use super::AgentRole::Explore;
use super::*;
use crate::client::test_support::{RouteTransport, connected, json_str, merge, path_of, run};

fn row(extra: &str) -> ChildSessionRow {
    decode_child(&merge(
        json_str(r#"{"id":"conv_c","busy":false}"#),
        &json_str(extra),
    ))
    .unwrap()
}
fn set_snap(api: &RouteTransport, id: &str, extra: &str) {
    let raw = format!(r#"{{"id":"{id}","status":"idle","created_at":1}}"#);
    api.ok(
        &format!("/v1/sessions/{id}"),
        merge(json_str(&raw), &json_str(extra)).to_string(),
    );
}
fn set_kids(api: &RouteTransport, id: &str, rows: &str) {
    let path = format!("/v1/sessions/{id}/child_sessions");
    api.ok(&path, format!(r#"{{"object":"list","data":{rows}}}"#));
}
fn shape(tree: &AgentTree) -> String {
    let fmt = |n: &AgentNode| {
        let p = n.parent_id.as_deref().unwrap_or("-");
        format!("{}/{p}/{}/{}", n.session_id, n.depth, n.child_count)
    };
    tree.nodes.iter().map(fmt).collect::<Vec<_>>().join(" ")
}
fn lone_root(children_body: &str) -> RouteTransport {
    let http = RouteTransport::local();
    set_snap(&http, "conv_r", r#"{"root_conversation_id":"conv_r"}"#);
    let items = r#"{"object":"list","has_more":false,"data":[{"id":"m","type":"message","role":"assistant","content":[{"type":"output_text","text":"   "}]}]}"#;
    http.ok("/v1/sessions/conv_r/items", items);
    http.ok("/v1/sessions/conv_r/child_sessions", children_body);
    http
}

#[test]
fn status_names_roles_and_tree_walk() {
    for (extra, act) in [
        (r#"{"busy":true,"pending_elicitations_count":2}"#, NeedsYou),
        (
            r#"{"busy":true,"current_task_status":"launching"}"#,
            Launching,
        ),
        (r#"{"busy":true}"#, Working),
        (r#"{"current_task_status":"completed"}"#, Done),
        (r#"{"current_task_status":"failed"}"#, Failed),
        ("{}", Idle),
    ] {
        assert_eq!(row(extra).status().activity, act);
    }
    let disc = r#"{"current_task_status":"failed","last_task_error":{"code":"runner_disconnected","message":"\n  tunnel closed\nretrying"}}"#;
    let st = row(disc).status();
    assert!(st.activity == Disconnected && st.detail.as_deref() == Some("tunnel closed"));
    let codex_j = r#"{"title":"codex-native-ui-subagent:0f9a","tool":"Archimedes","labels":{"omnigent.wrapper":"codex-native-ui-subagent","omnigent.codex_native.agent_role":"explorer"}}"#;
    let side_j = r#"{"title":"codex-native-ui-subagent:1b2c","tool":"Side chat","labels":{"omnigent.wrapper":"codex-native-ui-subagent","omnigent.codex_native.agent_nickname":"Side chat"}}"#;
    let codex = row(codex_j);
    assert!(
        codex.display_name() == "Archimedes" && codex.role() == Explore && !codex.is_side_chat()
    );
    assert!(row(side_j).is_side_chat());
    let cut = preview(&"é".repeat(PREVIEW_CHARS + 5)).unwrap();
    assert!(cut.chars().count() == PREVIEW_CHARS + 1 && cut.ends_with('\u{2026}'));

    let core = connected(RouteTransport::local());
    let api = core.transport();
    set_snap(
        api,
        "conv_b",
        r#"{"parent_session_id":"conv_root","root_conversation_id":"conv_root"}"#,
    );
    set_snap(
        api,
        "conv_root",
        r#"{"status":"running","harness":"claude-native","agent_name":"x"}"#,
    );
    api.ok("/v1/sessions/conv_root/items", r#"{"object":"list","has_more":false,"data":[{"id":"i2","type":"message","role":"assistant","content":[{"type":"output_text","text":"  Done  "}]}]}"#);
    set_kids(
        api,
        "conv_root",
        r#"[{"id":"conv_a","title":"researcher:a","tool":"researcher","busy":true},{"id":"conv_b","title":"tester:b","tool":"tester","busy":false,"routed_model":"claude-sonnet"}]"#,
    );
    set_kids(
        api,
        "conv_a",
        r#"[{"id":"conv_a1","title":"Explore:x","tool":"Explore","busy":false,"pending_elicitations_count":1}]"#,
    );
    set_kids(api, "conv_b", "[]");
    set_kids(api, "conv_a1", "[]");
    let tree = run(core.agent_tree("conv_b")).unwrap();
    let want = "conv_root/-/0/2 conv_a/conv_root/1/1 conv_a1/conv_a/2/0 conv_b/conv_root/1/0";
    assert!(tree.root_id == "conv_root" && tree.subagent_count() == 3 && shape(&tree) == want);
    assert!(
        tree.nodes[0].name == "Claude Code" && tree.nodes[0].preview.as_deref() == Some("Done")
    );
    assert!(
        tree.nodes[2].status.activity == NeedsYou
            && tree.nodes[3].routed_model.as_deref() == Some("claude-sonnet")
    );
    assert_eq!(lock(&core.state).routing.parent("conv_a1"), Some("conv_a"));
    let bad = run(connected(lone_root("[]")).agent_tree("conv_r"));
    assert!(matches!(bad, Err(SessionError::MalformedResponse { .. })));
}

#[test]
fn legacy_parent_cycles_and_native_harnesses() {
    let legacy = connected(RouteTransport::local());
    let lapi = legacy.transport();
    set_snap(lapi, "conv_c", r#"{"parent_session_id":"conv_p"}"#);
    set_snap(
        lapi,
        "conv_p",
        r#"{"agent_name":"polly","status":"failed","last_task_error":{"code":"runner_process_crash","message":"exited"}}"#,
    );
    lapi.ok(
        "/v1/sessions/conv_p/items",
        r#"{"object":"list","data":[],"has_more":false}"#,
    );
    set_kids(lapi, "conv_p", "[]");
    let tree = run(legacy.agent_tree("conv_c")).unwrap();
    assert!(tree.root_id == "conv_p" && tree.nodes[0].status.activity == Disconnected);

    let root_kids = r#"{"object":"list","data":[{"id":"conv_a"},{"id":"conv_a"},{"id":"conv_b"}]}"#;
    let http = lone_root(root_kids);
    set_kids(
        &http,
        "conv_a",
        r#"[{"id":"conv_r"},{"id":"conv_a"},{"id":"conv_leaf"},{"id":"conv_leaf"}]"#,
    );
    set_kids(&http, "conv_leaf", r#"[{"id":"conv_a"}]"#);
    set_kids(&http, "conv_b", r#"[{"id":"conv_leaf"}]"#);
    let core = connected(http);
    let tree = run(core.agent_tree("conv_r")).unwrap();
    let reads = core
        .transport()
        .taken()
        .iter()
        .filter(|r| path_of(r).ends_with("/v1/sessions/conv_r"))
        .count();
    let want = "conv_r/-/0/2 conv_a/conv_r/1/1 conv_leaf/conv_a/2/0 conv_b/conv_r/1/0";
    assert!(tree.nodes[0].preview.is_none() && reads == 1 && shape(&tree) == want);

    let kids = r#"{"object":"list","data":[{"id":"claude","labels":{"omnigent.wrapper":"claude-code-native-ui-subagent"}},{"id":"codex","labels":{"omnigent.wrapper":"codex-native-ui"}},{"id":"pi","tool":"pi"},{"id":"side","tool":"Side chat","labels":{"omnigent.wrapper":"codex-native-ui-subagent","omnigent.codex_native.agent_nickname":"Side chat"}}]}"#;
    let http = lone_root(kids);
    for id in ["claude", "codex", "pi", "side"] {
        set_kids(&http, id, "[]");
    }
    let tree = run(connected(http).agent_tree("conv_r")).unwrap();
    let fmt = |n: &AgentNode| format!("{}:{}", n.harness.as_deref().unwrap_or("-"), n.is_side_chat);
    let got = tree.nodes.iter().map(fmt).collect::<Vec<_>>().join(" ");
    assert_eq!(
        got,
        "-:false claude-native:false codex-native:false pi-native:false codex-native:true"
    );
}
