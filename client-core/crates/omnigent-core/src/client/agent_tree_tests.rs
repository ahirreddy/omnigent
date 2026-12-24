//! The Agents panel's spawn tree (`useChildSessions`, `childStatus`, `childPrimaryLabel`).

use omnigent_protocol::FromWire;

use super::AgentActivity::{Disconnected, Done, Failed, Idle, Launching, NeedsYou, Other, Working};
use super::AgentRole::{Code, Docs, Explore, Generic, Plan, Research, Review, Test};
use super::*;
use crate::client::test_support::{RouteTransport, connected, json_str, merge, path_of, run};

fn row(extra: &str) -> ChildSessionRow {
    let base = json_str(r#"{"id":"conv_c","busy":false}"#);
    decode_child(&merge(base, &json_str(extra))).expect("a child row")
}

fn snap(id: &str, extra: &str) -> String {
    let raw = format!(r#"{{"id":"{id}","status":"idle","created_at":1}}"#);
    merge(json_str(&raw), &json_str(extra)).to_string()
}

fn set_snap(api: &RouteTransport, id: &str, extra: &str) {
    api.ok(&format!("/v1/sessions/{id}"), snap(id, extra));
}

fn set_kids(api: &RouteTransport, id: &str, rows: &str) {
    api.ok(
        &format!("/v1/sessions/{id}/child_sessions"),
        format!(r#"{{"object":"list","data":{rows}}}"#),
    );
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
fn status_names_roles_side_chat_and_preview() {
    let c1 = r#"{"busy":true,"pending_elicitations_count":2}"#;
    let c2 = r#"{"busy":true,"current_task_status":"launching"}"#;
    let cases = [
        (c1, NeedsYou, "Needs you"),
        (c2, Launching, "Launching"),
        (r#"{"busy":true}"#, Working, "Working"),
        (r#"{"current_task_status":"completed"}"#, Done, "Done"),
        (r#"{"current_task_status":"failed"}"#, Failed, "Failed"),
        (r#"{"current_task_status":"cancelled"}"#, Other, "cancelled"),
        ("{}", Idle, "Idle"),
    ];
    for (extra, act, lbl) in cases {
        let st = row(extra).status();
        assert!(st.activity == act && st.label == lbl);
    }
    let disc = r#"{"current_task_status":"failed","last_task_error":{"code":"runner_disconnected","message":"\n  tunnel closed\nretrying"}}"#;
    let st = row(disc).status();
    assert!(
        st.activity == Disconnected
            && st.label == "Disconnected"
            && st.detail.as_deref() == Some("tunnel closed")
    );
    assert!(Done.is_settled() && !Failed.is_settled());
    for (status, want) in [("launching", Launching), ("failed", Failed), ("idle", Idle)] {
        let raw = snap("conv_s", &format!(r#"{{"status":"{status}"}}"#));
        let s = SessionSnapshot::from_value(json_str(&raw)).unwrap();
        assert_eq!(root_status(&s).activity, want);
    }

    let codex_j = r#"{"title":"codex-native-ui-subagent:0f9a","tool":"Archimedes","labels":{"omnigent.wrapper":"codex-native-ui-subagent","omnigent.codex_native.agent_role":"explorer"}}"#;
    let added_j = r#"{"title":"ui:codex:helper","tool":"codex","session_name":"helper","labels":{"omnigent.wrapper":"codex-native-ui-subagent"}}"#;
    let side_j = r#"{"title":"codex-native-ui-subagent:1b2c","tool":"Side chat","labels":{"omnigent.wrapper":"codex-native-ui-subagent","omnigent.codex_native.agent_nickname":"Side chat"}}"#;
    let summary_j = r#"{"title":"researcher:auth","task_summary":"Investigate auth"}"#;
    let names = [
        (summary_j, "Investigate auth"),
        (r#"{"title":"researcher:a:b"}"#, "a:b"),
        ("{}", "conv_c"),
        (codex_j, "Archimedes"),
        (added_j, "helper"),
    ];
    for (extra, want) in names {
        assert_eq!(row(extra).display_name(), want);
    }
    let codex = row(codex_j);
    assert!(codex.role() == Explore && !codex.is_side_chat() && row(side_j).is_side_chat());
    let roles = [
        (Some("Explore"), Explore),
        (Some("deep-researcher"), Research),
        (Some("architect"), Plan),
        (Some("code-reviewer"), Review),
        (Some("tester"), Test),
        (Some("doc_writer"), Docs),
        (Some("frontend"), Code),
        (None, Generic),
    ];
    for (kind, role) in roles {
        assert_eq!(AgentRole::of(kind), role);
    }
    assert_eq!(preview("   "), None);
    let cut = preview(&"é".repeat(PREVIEW_CHARS + 5)).unwrap();
    assert!(cut.chars().count() == PREVIEW_CHARS + 1 && cut.ends_with('\u{2026}'));
}

#[test]
fn subagent_tree_walks_root_legacy_parent_and_rejects_malformed() {
    let core = connected(RouteTransport::local());
    let api = core.transport();
    let b_ex = r#"{"parent_session_id":"conv_root","root_conversation_id":"conv_root"}"#;
    let r_ex = r#"{"status":"running","harness":"claude-native","agent_name":"x"}"#;
    let items = r#"{"object":"list","has_more":false,"data":[{"id":"i2","type":"message","role":"assistant","content":[{"type":"output_text","text":"  Done with it  "}]}]}"#;
    let r_kids = r#"[{"id":"conv_a","title":"researcher:a","tool":"researcher","busy":true},{"id":"conv_b","title":"tester:b","tool":"tester","busy":false,"current_task_status":"completed","routed_model":"claude-sonnet"}]"#;
    let a_kids = r#"[{"id":"conv_a1","title":"Explore:x","tool":"Explore","busy":false,"pending_elicitations_count":1}]"#;
    set_snap(api, "conv_b", b_ex);
    set_snap(api, "conv_root", r_ex);
    api.ok("/v1/sessions/conv_root/items", items);
    set_kids(api, "conv_root", r_kids);
    set_kids(api, "conv_a", a_kids);
    set_kids(api, "conv_b", "[]");
    set_kids(api, "conv_a1", "[]");

    let tree = run(core.agent_tree("conv_b")).expect("tree");
    let want = "conv_root/-/0/2 conv_a/conv_root/1/1 conv_a1/conv_a/2/0 conv_b/conv_root/1/0";
    assert!(tree.root_id == "conv_root" && tree.subagent_count() == 3 && shape(&tree) == want);
    let n0 = &tree.nodes[0];
    assert!(
        n0.name == "Claude Code"
            && n0.status.activity == Working
            && n0.preview.as_deref() == Some("Done with it")
    );
    assert!(tree.nodes[2].status.activity == NeedsYou && tree.nodes[2].role == Explore);
    assert_eq!(tree.nodes[3].routed_model.as_deref(), Some("claude-sonnet"));
    {
        let st = lock(&core.state);
        for (c, p) in [
            ("conv_a", Some("conv_root")),
            ("conv_b", Some("conv_root")),
            ("conv_a1", Some("conv_a")),
            ("conv_root", None),
        ] {
            assert_eq!(st.routing.parent(c), p);
        }
    }

    let legacy = connected(RouteTransport::local());
    let lapi = legacy.transport();
    let p_ex = r#"{"agent_name":"polly","status":"failed","last_task_error":{"code":"runner_process_crash","message":"exited"}}"#;
    set_snap(lapi, "conv_c", r#"{"parent_session_id":"conv_p"}"#);
    set_snap(lapi, "conv_p", p_ex);
    lapi.ok(
        "/v1/sessions/conv_p/items",
        r#"{"object":"list","data":[],"has_more":false}"#,
    );
    set_kids(lapi, "conv_p", "[]");
    let tree = run(legacy.agent_tree("conv_c")).expect("tree");
    assert!(
        tree.root_id == "conv_p"
            && tree.nodes[0].name == "polly"
            && tree.nodes[0].status.activity == Disconnected
    );
    assert!(decode_child_sessions(&json_str(r#"{"object":"list"}"#)).is_err());
    let bad = run(connected(lone_root("[]")).agent_tree("conv_r"));
    assert!(
        matches!(bad, Err(SessionError::MalformedResponse { detail }) if detail.contains("/child_sessions"))
    );
}

#[test]
fn tree_deduplicates_cycles_and_identifies_native_harnesses() {
    let root_kids = r#"{"object":"list","data":[{"id":"conv_a"},{"id":"conv_a"},{"id":"conv_b"}]}"#;
    let a_kids = r#"[{"id":"conv_r"},{"id":"conv_a"},{"id":"conv_b"},{"id":"conv_leaf"},{"id":"conv_leaf"}]"#;
    let http = lone_root(root_kids);
    set_kids(&http, "conv_a", a_kids);
    set_kids(&http, "conv_leaf", r#"[{"id":"conv_a"}]"#);
    set_kids(&http, "conv_b", r#"[{"id":"conv_leaf"}]"#);
    let core = connected(http);
    let tree = run(core.agent_tree("conv_r")).unwrap();
    let reqs = core.transport().taken();
    let reads = reqs
        .iter()
        .filter(|r| path_of(r).ends_with("/v1/sessions/conv_r"))
        .count();
    let want = "conv_r/-/0/2 conv_a/conv_r/1/1 conv_leaf/conv_a/2/0 conv_b/conv_r/1/0";
    assert!(tree.nodes[0].preview.is_none() && reads == 1 && shape(&tree) == want);
    {
        let st = lock(&core.state);
        assert!(
            tree.nodes
                .iter()
                .all(|n| st.routing.parent(&n.session_id) == n.parent_id.as_deref())
        );
    }

    let kids = r#"{"object":"list","data":[{"id":"claude","labels":{"omnigent.wrapper":"claude-code-native-ui-subagent"}},{"id":"codex","labels":{"omnigent.wrapper":"codex-native-ui"}},{"id":"pi","tool":"pi"},{"id":"side","tool":"Side chat","labels":{"omnigent.wrapper":"codex-native-ui-subagent","omnigent.codex_native.agent_nickname":"Side chat"}},{"id":"other","tool":"pipeline","labels":{"omnigent.wrapper":"custom-ui"}}]}"#;
    let http = lone_root(kids);
    for id in ["claude", "codex", "pi", "side", "other"] {
        set_kids(&http, id, "[]");
    }
    let tree = run(connected(http).agent_tree("conv_r")).unwrap();
    let fmt = |n: &AgentNode| format!("{}:{}", n.harness.as_deref().unwrap_or("-"), n.is_side_chat);
    let got = tree.nodes.iter().map(fmt).collect::<Vec<_>>().join(" ");
    let want =
        "-:false claude-native:false codex-native:false pi-native:false codex-native:true -:false";
    assert_eq!(got, want);
}
