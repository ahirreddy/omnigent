//! The Agents panel's spawn tree (`useChildSessions`, `childStatus`, `childPrimaryLabel`).

use super::AgentActivity::{Disconnected, Done, Failed, Idle, Launching, NeedsYou, Working};
use super::AgentRole::Explore;
use super::*;
use crate::client::test_support::prelude::*;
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
    api.ok(
        &format!("/v1/sessions/{id}/child_sessions"),
        format!(r#"{{"object":"list","data":{rows}}}"#),
    );
}
fn shape(tree: &AgentTree) -> String {
    tree.nodes
        .iter()
        .map(|n| {
            format!(
                "{}/{}/{}/{}",
                n.session_id,
                n.parent_id.as_deref().unwrap_or("-"),
                n.depth,
                n.child_count
            )
        })
        .collect::<Vec<_>>()
        .join(" ")
}
fn lone_root(children_body: &str) -> RouteTransport {
    let http = RouteTransport::local();
    set_snap(&http, "conv_r", r#"{"root_conversation_id":"conv_r"}"#);
    http.ok("/v1/sessions/conv_r/items", r#"{"object":"list","has_more":false,"data":[{"id":"m","type":"message","role":"assistant","content":[{"type":"output_text","text":"   "}]}]}"#)
        .ok("/v1/sessions/conv_r/child_sessions", children_body);
    http
}

#[test]
fn status_names_roles_and_tree_walk() {
    for_cases! { (extra, act) in {
        (r#"{"busy":true,"pending_elicitations_count":2}"#, NeedsYou);
        (r#"{"busy":true,"current_task_status":"launching"}"#, Launching);
        (r#"{"busy":true}"#, Working); (r#"{"current_task_status":"completed"}"#, Done);
        (r#"{"current_task_status":"failed"}"#, Failed); ("{}", Idle);
    } { assert_eq!(row(extra).status().activity, act); }}
    let st = row(r#"{"current_task_status":"failed","last_task_error":{"code":"runner_disconnected","message":"\n  tunnel closed\nretrying"}}"#).status();
    let codex = row(
        r#"{"title":"codex-native-ui-subagent:0f9a","tool":"Archimedes","labels":{"omnigent.wrapper":"codex-native-ui-subagent","omnigent.codex_native.agent_role":"explorer"}}"#,
    );
    let side = row(
        r#"{"title":"codex-native-ui-subagent:1b2c","tool":"Side chat","labels":{"omnigent.wrapper":"codex-native-ui-subagent","omnigent.codex_native.agent_nickname":"Side chat"}}"#,
    );
    let cut = preview(&"é".repeat(PREVIEW_CHARS + 5)).unwrap();
    let core = core_local();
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
    let bad = run(connected(lone_root("[]")).agent_tree("conv_r"));
    asserts! {
        st.activity == Disconnected && st.detail.as_deref() == Some("tunnel closed");
        codex.display_name() == "Archimedes" && codex.role() == Explore && !codex.is_side_chat() && side.is_side_chat();
        cut.chars().count() == PREVIEW_CHARS + 1 && cut.ends_with('\u{2026}');
        tree.root_id == "conv_root" && tree.subagent_count() == 3;
        tree.nodes[0].name == "Claude Code" && tree.nodes[0].preview.as_deref() == Some("Done");
        tree.nodes[2].status.activity == NeedsYou && tree.nodes[3].routed_model.as_deref() == Some("claude-sonnet");
    }
    chk! { bad => Err(SessionError::MalformedResponse { .. }); }
    eqs! {
        (shape(&tree).as_str(), lock(&core.state).routing.parent("conv_a1")) => ("conv_root/-/0/2 conv_a/conv_root/1/1 conv_a1/conv_a/2/0 conv_b/conv_root/1/0", Some("conv_a"));
    }
}

#[test]
fn legacy_parent_cycles_and_native_harnesses() {
    let legacy = core_local();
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
    let t_leg = run(legacy.agent_tree("conv_c")).unwrap();
    let http =
        lone_root(r#"{"object":"list","data":[{"id":"conv_a"},{"id":"conv_a"},{"id":"conv_b"}]}"#);
    set_kids(
        &http,
        "conv_a",
        r#"[{"id":"conv_r"},{"id":"conv_a"},{"id":"conv_leaf"},{"id":"conv_leaf"}]"#,
    );
    set_kids(&http, "conv_leaf", r#"[{"id":"conv_a"}]"#);
    set_kids(&http, "conv_b", r#"[{"id":"conv_leaf"}]"#);
    let c_cyc = connected(http);
    let t_cyc = run(c_cyc.agent_tree("conv_r")).unwrap();
    let reads = c_cyc
        .transport()
        .taken()
        .iter()
        .filter(|r| path_of(r).ends_with("/v1/sessions/conv_r"))
        .count();
    let h2 = lone_root(
        r#"{"object":"list","data":[{"id":"claude","labels":{"omnigent.wrapper":"claude-code-native-ui-subagent"}},{"id":"codex","labels":{"omnigent.wrapper":"codex-native-ui"}},{"id":"pi","tool":"pi"},{"id":"side","tool":"Side chat","labels":{"omnigent.wrapper":"codex-native-ui-subagent","omnigent.codex_native.agent_nickname":"Side chat"}}]}"#,
    );
    for id in ["claude", "codex", "pi", "side"] {
        set_kids(&h2, id, "[]");
    }
    let t_nat = run(connected(h2).agent_tree("conv_r")).unwrap();
    let got: String = t_nat
        .nodes
        .iter()
        .map(|n| format!("{}:{}", n.harness.as_deref().unwrap_or("-"), n.is_side_chat))
        .collect::<Vec<_>>()
        .join(" ");
    asserts! { t_leg.root_id == "conv_p" && t_leg.nodes[0].status.activity == Disconnected; t_cyc.nodes[0].preview.is_none() && reads == 1; }
    eqs! {
        (shape(&t_cyc).as_str(), got.as_str()) => ("conv_r/-/0/2 conv_a/conv_r/1/1 conv_leaf/conv_a/2/0 conv_b/conv_r/1/0", "-:false claude-native:false codex-native:false pi-native:false codex-native:true");
    }
}
