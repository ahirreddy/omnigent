//! Harness setup/inventory, import review, custom agents, agent info/costs/tree, and session MCP tests.

use super::agent_costs::AgentCost;
use super::agent_tree::AgentActivity::{Disconnected, Done, Failed, Idle, Launching, NeedsYou, Working};
use super::agent_tree::AgentRole::Explore;
use super::agent_tree::{AgentTree, ChildSessionRow, PREVIEW_CHARS, decode_child, preview};
use super::fork::RunnerLaunch;
use super::harness_inventory::{
    HostMcpServer, InventoryRead, harness_inventory, inventory_family, mcp_server_display_name,
};
use super::lock;
use super::server_admin::McpService;
use super::session_mcp::{
    AgentMcp, AgentMcpServer, LiveMcpRead, LiveMcpServer, McpAccount, McpLive, McpPanel,
    McpPanelSession, McpPanelSources, McpSignIn, SourceRead, mcp_panel, mcp_settings_target,
};
use super::sessions::{DEFAULT_PAGE_LIMIT, ListedSessions};
use super::test_support::prelude::*;
use crate::creation::{CreationGit, CreationSelection};
use crate::custom_agents::AgentDraft;
use crate::harness_accounts::{LoginStartOutcome, LoginState};
use crate::harness_setup::CredentialInput;
use crate::harness_setup::HarnessAvailability::{BinaryMissing, Ready};
use crate::slash::Skill;
use SessionError as E;
use std::pin::pin;

const HOSTS_SETUP: &str = r#"{"hosts":[{"host_id":"off","name":"Old","status":"offline","configured_harnesses":null},{"host_id":"h1","name":"Mac","status":"online","configured_harnesses":{"codex-native":"binary-missing"}}]}"#;
const HARNESS_BASE: &str = "/v1/hosts/h1/harnesses";

#[test]
fn catalog_install_and_credential_contracts() {
    let core = core_ok("/v1/hosts", HOSTS_SETUP);
    let api = core.transport();
    api.ok("/v1/info", r#"{"single_user":true,"features":{"harness_install":true},"installable_harnesses":["codex-native"]}"#)
        .ok("/v1/harnesses", r#"{"data":[{"id":"codex-native","label":"Codex","setup_steps":[]}]}"#);
    let cat = run(core.harness_setup_catalog()).unwrap();
    let older = core_ok("/v1/hosts", HOSTS_SETUP);
    let old_install = run(older.harness_setup_catalog()).unwrap().harness_install;
    older.transport().ok("/v1/harnesses", r#"{"harnesses":7}"#);
    let bad_cat = run(older.harness_setup_catalog());
    api.queue_ok("POST", &format!("{HARNESS_BASE}/codex-native/install"), [r#"{"configured_harnesses":{"codex-native":true}}"#, r#"{"version":7}"#])
        .ok(&format!("{HARNESS_BASE}/codex-native/credential"), r#"{"configured_harnesses":{"codex-native":true}}"#)
        .ok("/v1/hosts/h1/credentials/detected", r#"{"credentials":[{"family":"openai","source":"$OPENAI_API_KEY","env_var":"OPENAI_API_KEY"}]}"#);
    let blank_err = run(core.store_harness_credential("h1", "codex-native", &CredentialInput::Key { secret: " ".into() }));
    let installed = run(core.install_harness("h1", "codex-native")).unwrap();
    let unc_err = run(core.install_harness("h1", "codex-native"));
    let stored = run(core.store_harness_credential("h1", "codex-native", &CredentialInput::Key { secret: "sk-1".into() })).unwrap();
    let det = run(core.detected_credentials("h1")).unwrap();
    asserts! { cat.harness_install && cat.hosts[0].host_id == "h1"; !old_install; installed.iter().find(|e| e.harness == "codex-native").map(|e| &e.availability) == Some(&Ready); }
    chk! { bad_cat => Err(E::MalformedResponse { .. }); blank_err => Err(E::InvalidInput { .. }); unc_err => Err(E::DeliveryUncertain { .. }); }
    eqs! {
        (cat.host("h1").unwrap().availability("codex-native"), stored.iter().find(|e| e.harness == "codex-native").map(|e| &e.availability)) => (Some(&BinaryMissing), Some(&Ready));
        (api.last_body(), det[0].env_var.as_deref()) => (json!({"kind": "key", "secret": "sk-1"}), Some("OPENAI_API_KEY"));
    }
}

#[test]
fn login_and_refresh_contracts() {
    let core = core_local();
    let api = core.transport();
    let q = |m, p, r: &[(u16, &str)]| api.queue(m, &format!("{HARNESS_BASE}/{p}"), r.iter().copied());
    let l1 = r#"{"login_id":"l1","verification_url":"https://auth.openai.com/device","user_code":"AB-12","expires_at":1700000000}"#;
    q("POST", "codex/login", &[
        (200, l1),
        (409, r#"{"code":"login_busy","login_id":"l9"}"#),
        (409, r#"{"error":{"code":"login_unsupported","message":"no login"}}"#),
    ]);
    api.ok(&format!("{HARNESS_BASE}/codex/login/l1"), r#"{"status":"succeeded","error":null,"expired":false,"configured_harnesses":{"codex-native":true}}"#)
        .ok("/v1/hosts/h1", r#"{"host_id":"h1","configured_harnesses":{"codex-native":true}}"#);
    q("POST", "refresh", &[(409, r#"{"error":{"code":"refresh_unsupported"}}"#), (403, "{}")]);
    let s1 = run(core.start_harness_login("h1", "codex-native"));
    let st = run(core.harness_login_status("h1", "native-codex", "l1")).unwrap();
    run(core.cancel_harness_login("h1", "codex-native", "l1")).unwrap();
    let cancel_path = path_of(&api.writes().pop().unwrap());
    let (s2, s3) = (
        run(core.start_harness_login("h1", "codex-native")),
        run(core.start_harness_login("h1", "codex-native")),
    );
    let (r1, r2) = (
        run(core.refresh_harnesses("h1")).unwrap(),
        run(core.refresh_harnesses("h1")),
    );
    asserts! { st.state == LoginState::Succeeded && st.snapshot.is_ready("codex-native"); r1.is_ready("codex-native"); }
    chk! { s1 => Ok(LoginStartOutcome::Started(s)) if s.user_code == "AB-12"; }
    eqs! {
        (cancel_path, s2, s3, r2) => (format!("{HARNESS_BASE}/codex/login/l1"), Ok(LoginStartOutcome::Busy { login_id: "l9".into() }), Err(E::Rejected { status: 409, message: "no login".into() }), Err(E::Forbidden));
    }
}

#[test]
fn grouping_and_inventory_reads() {
    let skill = |name: &str| Skill { name: name.into(), description: format!("about {name}"), display_name: None };
    let server = |name: &str, harness: &str, plugin: &str| HostMcpServer {
        name: name.into(), harness: harness.into(), plugin: (!plugin.is_empty()).then(|| plugin.to_owned()),
        url_host: Some("mcp.example.com".into()), managed: false, auth_status: None, sign_in_url: None,
    };
    let srvs = [server("linear", "claude", ""), server("lint", "claude", "toolkit"), server("other", "codex", "")];
    let inv = harness_inventory("claude", &srvs, &[skill("review"), skill("toolkit:lint")]);
    let c = core_queue(
        "GET", "/v1/hosts/h1/mcp-servers",
        [
            (501, r#"{"detail":"update host"}"#),
            (200, r#"{"mcp_servers":[{"name":"github","harness":"claude","transport":"http","scope":"user","managed":false,"url_host":"api.example.com"}]}"#),
        ],
    );
    c.transport().ok("/v1/skills", r#"{"skills":[{"name":"review","description":"Review"}],"warnings":[]}"#);
    let r = run(c.host_inventory("h1", "claude-native")).unwrap();
    let sreq = c.transport().taken().into_iter().find(|r| path_of(r) == "/v1/skills").unwrap();
    let bad = run(c.host_inventory("h1", "gemini-native"));
    let host_srvs = run(c.host_mcp_servers("h1")).unwrap();
    asserts! {
        r.mcp_servers == InventoryRead::Unsupported && r.skills == InventoryRead::Loaded && r.plugins == InventoryRead::Loaded;
        host_srvs[0].url_host.as_deref() == Some("api.example.com");
    }
    chk! { bad => Err(E::InvalidInput { .. }); }
    eqs! {
        [inventory_family("claude-native"), inventory_family("gemini-native")] => [Some("claude"), None];
        (mcp_server_display_name("github").as_str(), inv.mcp_servers.as_slice(), inv.skills.as_slice(), inv.plugins.as_slice()) => (
            "GitHub", &["Linear".into(), "lint".into()][..], &["review".into()][..], &["toolkit".into()][..]
        );
        query_value(&sreq, "harness").as_deref() => Some("claude-native");
    }
}

#[test]
fn import_review_maps_installed_harnesses_credentials_plugins_and_offline() {
    let hosts = |status: &str| format!(
        r#"{{"hosts":[{{"host_id":"h1","name":"Work Mac","status":"{status}","configured_harnesses":{{"claude-native":true,"codex-native":"needs-auth","cursor-native":"binary-missing"}},"gateway_inference":{{"claude-native":true}}}}]}}"#
    );
    let t = RouteTransport::local();
    t.ok("/v1/hosts", hosts("online"))
        .ok("/v1/hosts/h1/mcp-servers", r#"{"mcp_servers":[{"name":"docs","harness":"claude","transport":"http","scope":"user"},{"name":"figma","harness":"claude","transport":"http","scope":"user","plugin":"design"}]}"#)
        .ok("/v1/skills", r#"{"skills":[{"name":"toolkit:lint","description":""},{"name":"review","description":"Diff"}],"warnings":[]}"#)
        .on_ok("GET", "/v1/hosts/h1/plugins", r#"{"plugins":[{"name":"disabled-one","marketplace":"m","enabled":false}]}"#);
    let c = connected(t);
    let rev = run(c.import_review("h1")).unwrap();
    c.transport().ok("/v1/hosts", hosts("offline"));
    let off = run(c.import_review("h1")).unwrap();
    let cl = &rev.harnesses[0];
    asserts! { rev.online && !off.online && off.harnesses.is_empty(); }
    chk! { run(c.import_review("h2")) => Err(E::InvalidInput { .. }); }
    eqs! {
        (rev.host_name.as_str(), rev.harnesses.iter().map(|h| h.label.as_str()).collect::<Vec<_>>()) => ("Work Mac", vec!["Claude Code", "Codex"]);
        (cl.credential.as_deref(), cl.mcp_servers.as_slice(), cl.plugins.as_slice(), cl.skills.as_slice()) => (Some("Databricks Unity Gateway"), &["docs".into(), "Figma".into()][..], &["toolkit".into(), "design".into()][..], &["review".into()][..]);
        (rev.harnesses[1].credential.as_deref(), rev.harnesses[1].skills.as_slice()) => (None, &["review".into()][..]);
    }
}

fn agent_draft() -> AgentDraft {
    AgentDraft { name: "reviewer".into(), harness: "claude-sdk".into(), model: "claude-sonnet".into(), ..AgentDraft::default() }
}
fn host_sel(workspace: &str) -> CreationSelection {
    CreationSelection {
        host_id: "host_a".into(),
        workspace: workspace.into(),
        git: Some(CreationGit { branch_name: "feat".into(), base_branch: Some("main".into()), existing_worktree: false }),
        ..CreationSelection::default()
    }
}

#[test]
fn install_agent_bundle_contract() {
    let c = core_queue_ok("POST", "/v1/agents", [r#"{"id":"a1","name":"reviewer"}"#, "[]"]);
    let inst = run(c.install_agent_bundle(b"\x1f\x8bgz", "agent.tar.gz", "B0und")).unwrap();
    let w = c.transport().writes();
    let body = String::from_utf8_lossy(w[0].body.as_deref().unwrap()).into_owned();
    let (e_empty, e_bad) = (
        run(c.install_agent_bundle(b"", "a.tar.gz", "B")),
        run(c.install_agent_bundle(b"tar", "a.tar.gz", "B")),
    );
    asserts! { body.contains("name=\"bundle\"; filename=\"agent.tar.gz\"") && body.ends_with("\r\n--B0und--\r\n"); }
    chk! { e_empty => Err(E::InvalidInput { .. }); e_bad => Err(E::DeliveryUncertain { .. }); }
    eqs! { (inst.name.as_str(), header(&w[0], "Content-Type")) => ("reviewer", Some("multipart/form-data; boundary=B0und")); }
}

#[test]
fn unsaved_agent_multipart_launch_and_validation() {
    let c = core_ok("/v1/hosts", r#"{"hosts":[{"host_id":"host_a","name":"Mac","status":"online"}]}"#);
    let t = c.transport();
    t.queue("POST", "/v1/sessions", [
        (201, r#"{"session_id":"conv_new","agent_id":"ag_new"}"#),
        (200, r#"{"id":"conv_2","status":"idle","created_at":1,"permission_level":4}"#),
    ])
    .queue("POST", "/v1/hosts/host_a/runners", [(201, r#"{"runner_id":"run_1"}"#), (500, "{}")]);
    let cr = run(c.create_session_with_agent(&agent_draft(), &host_sel(" /work/app "), "", "B0und")).unwrap();
    let w = t.writes();
    let body = String::from_utf8_lossy(w[0].body.as_deref().unwrap()).into_owned();
    let mut sel2 = host_sel("/w");
    sel2.project_id = Some("p1".into());
    let second = run(c.create_session_with_agent(&agent_draft(), &sel2, " Title ", "B")).unwrap();
    let b2 = String::from_utf8_lossy(t.writes()[2].body.as_deref().unwrap()).into_owned();
    let mut unnamed = agent_draft();
    unnamed.name = String::new();
    let (e_name, e_rel) = (
        run(c.create_session_with_agent(&unnamed, &host_sel("/w"), "", "B")),
        run(c.create_session_with_agent(&agent_draft(), &host_sel("relative"), "", "B")),
    );
    asserts! {
        body.contains("{\"workspace\":\"/work/app\"}") && body.contains("filename=\"reviewer.tar.gz\"");
        b2.contains(r#""project_id":"p1""#) && b2.contains(r#""title":"Title""#);
    }
    chk! {
        cr.launch => RunnerLaunch::Launched { runner_id } if runner_id == "run_1";
        second.launch => RunnerLaunch::Failed(_);
        e_name => Err(E::InvalidInput { .. });
        e_rel => Err(E::Creation(_));
    }
    eqs! { (cr.receipt.session_id.as_str(), body_json(&w[1])) => ("conv_new", json!({"session_id": "conv_new", "workspace": "/work/app", "git": {"branch_name": "feat", "base_branch": "main"}})); }
}

#[test]
fn agent_info_lists_deduped_tools_policies_and_404_fallback() {
    let c = core_ok("/v1/agents/agent_1", r#"{"id":"agent_1","name":"Polly","mcp_servers":[{"name":"github"},{"name":"github"},{"name":"linear"}]}"#);
    c.transport().ok("/v1/sessions/conv_a/policies", r#"{"object":"list","data":[{"name":"block_push","source":"spec"},{"name":"audit","source":"admin"}]}"#);
    let info = run(c.agent_info("conv_a", "agent_1")).unwrap();
    c.transport()
        .ok("/v1/agents/agent_1", r#"{"id":"agent_1","name":"Polly"}"#)
        .on("GET", "/v1/sessions/conv_a/policies", 404, r#"{"detail":"Not Found"}"#);
    let fb = run(c.agent_info("conv_a", "agent_1")).unwrap();
    eqs! {
        (info.name.as_str(), info.tools, info.policies) => ("Polly", vec!["github".into(), "linear".into()], vec!["block_push".into(), "audit".into()]);
        (fb.tools.len(), fb.policies.len()) => (0, 0);
    }
}

#[test]
fn cost_labels_and_paginated_costs_with_404_fallback() {
    const PATH: &str = "/v1/sessions/conv_a/agent_costs";
    for_cases! { (cost_usd, estimated_cost_usd, want) in {
        (Some(0.42), None, Some("$0.42")); (Some(0.004), None, Some("<$0.01"));
        (Some(0.0), None, Some("$0.00")); (None, Some(0.1), Some("~$0.10")); (None, None, None);
    } { assert_eq!(AgentCost { id: "conv_b".into(), cost_usd, estimated_cost_usd }.label().as_deref(), want); }}
    let c = core_queue(
        "GET", PATH,
        [
            (200, r#"{"object":"list","data":[{"id":"conv_a","cost_usd":1.5,"estimated_cost_usd":null}],"has_more":true,"last_id":"conv_a"}"#),
            (200, r#"{"object":"list","data":[{"id":"conv_b","cost_usd":null,"estimated_cost_usd":0.2}],"has_more":false,"last_id":"conv_b"}"#),
            (404, r#"{"detail":"Not Found"}"#),
        ],
    );
    let costs = run(c.agent_costs("conv_a")).unwrap().expect("supported");
    let reqs = c.transport().taken();
    let reads: Vec<_> = reqs.iter().filter(|r| path_of(r) == PATH).collect();
    eqs! {
        (costs.iter().map(|x| x.id.as_str()).collect::<Vec<_>>(), costs[1].estimated_cost_usd, run(c.agent_costs("conv_a")).unwrap()) => (vec!["conv_a", "conv_b"], Some(0.2), None);
        (query_value(reads[0], "limit").as_deref(), query_value(reads[1], "after").as_deref()) => (Some("1000"), Some("conv_a"));
    }
}

fn child_row(extra: &str) -> ChildSessionRow {
    decode_child(&merge(json_str(r#"{"id":"conv_c","busy":false}"#), &json_str(extra))).unwrap()
}
fn set_snap(api: &RouteTransport, id: &str, extra: &str) {
    let raw = format!(r#"{{"id":"{id}","status":"idle","created_at":1}}"#);
    api.ok(&format!("/v1/sessions/{id}"), merge(json_str(&raw), &json_str(extra)).to_string());
}
fn set_kids(api: &RouteTransport, id: &str, rows: &str) {
    api.ok(&format!("/v1/sessions/{id}/child_sessions"), format!(r#"{{"object":"list","data":{rows}}}"#));
}
fn tree_shape(tree: &AgentTree) -> String {
    tree.nodes
        .iter()
        .map(|n| format!("{}/{}/{}/{}", n.session_id, n.parent_id.as_deref().unwrap_or("-"), n.depth, n.child_count))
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
    } { assert_eq!(child_row(extra).status().activity, act); }}
    let st = child_row(r#"{"current_task_status":"failed","last_task_error":{"code":"runner_disconnected","message":"\n  tunnel closed\nretrying"}}"#).status();
    let codex = child_row(r#"{"title":"codex-native-ui-subagent:0f9a","tool":"Archimedes","labels":{"omnigent.wrapper":"codex-native-ui-subagent","omnigent.codex_native.agent_role":"explorer"}}"#);
    let side = child_row(r#"{"title":"codex-native-ui-subagent:1b2c","tool":"Side chat","labels":{"omnigent.wrapper":"codex-native-ui-subagent","omnigent.codex_native.agent_nickname":"Side chat"}}"#);
    let cut = preview(&"é".repeat(PREVIEW_CHARS + 5)).unwrap();
    let core = core_local();
    let api = core.transport();
    set_snap(api, "conv_b", r#"{"parent_session_id":"conv_root","root_conversation_id":"conv_root"}"#);
    set_snap(api, "conv_root", r#"{"status":"running","harness":"claude-native","agent_name":"x"}"#);
    api.ok("/v1/sessions/conv_root/items", r#"{"object":"list","has_more":false,"data":[{"id":"i2","type":"message","role":"assistant","content":[{"type":"output_text","text":"  Done  "}]}]}"#);
    set_kids(api, "conv_root", r#"[{"id":"conv_a","title":"researcher:a","tool":"researcher","busy":true},{"id":"conv_b","title":"tester:b","tool":"tester","busy":false,"routed_model":"claude-sonnet"}]"#);
    set_kids(api, "conv_a", r#"[{"id":"conv_a1","title":"Explore:x","tool":"Explore","busy":false,"pending_elicitations_count":1}]"#);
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
        tree.nodes[2].activity == NeedsYou && tree.nodes[3].routed_model.as_deref() == Some("claude-sonnet");
    }
    chk! { bad => Err(E::MalformedResponse { .. }); }
    eqs! { (tree_shape(&tree).as_str(), lock(&core.state).routing.parent("conv_a1")) => ("conv_root/-/0/2 conv_a/conv_root/1/1 conv_a1/conv_a/2/0 conv_b/conv_root/1/0", Some("conv_a")); }
}

#[test]
fn legacy_parent_cycles_and_native_harnesses() {
    let legacy = core_local();
    let lapi = legacy.transport();
    set_snap(lapi, "conv_c", r#"{"parent_session_id":"conv_p"}"#);
    set_snap(lapi, "conv_p", r#"{"agent_name":"polly","status":"failed","last_task_error":{"code":"runner_process_crash","message":"exited"}}"#);
    lapi.ok("/v1/sessions/conv_p/items", r#"{"object":"list","data":[],"has_more":false}"#);
    set_kids(lapi, "conv_p", "[]");
    let t_leg = run(legacy.agent_tree("conv_c")).unwrap();
    let http = lone_root(r#"{"object":"list","data":[{"id":"conv_a"},{"id":"conv_a"},{"id":"conv_b"}]}"#);
    set_kids(&http, "conv_a", r#"[{"id":"conv_r"},{"id":"conv_a"},{"id":"conv_leaf"},{"id":"conv_leaf"}]"#);
    set_kids(&http, "conv_leaf", r#"[{"id":"conv_a"}]"#);
    set_kids(&http, "conv_b", r#"[{"id":"conv_leaf"}]"#);
    let c_cyc = connected(http);
    let t_cyc = run(c_cyc.agent_tree("conv_r")).unwrap();
    let reads = c_cyc.transport().taken().iter().filter(|r| path_of(r).ends_with("/v1/sessions/conv_r")).count();
    let h2 = lone_root(r#"{"object":"list","data":[{"id":"claude","labels":{"omnigent.wrapper":"claude-code-native-ui-subagent"}},{"id":"codex","labels":{"omnigent.wrapper":"codex-native-ui"}},{"id":"pi","tool":"pi"},{"id":"side","tool":"Side chat","labels":{"omnigent.wrapper":"codex-native-ui-subagent","omnigent.codex_native.agent_nickname":"Side chat"}}]}"#);
    for id in ["claude", "codex", "pi", "side"] {
        set_kids(&h2, id, "[]");
    }
    let t_nat = run(connected(h2).agent_tree("conv_r")).unwrap();
    let got: String = t_nat.nodes.iter().map(|n| format!("{}:{}", n.harness.as_deref().unwrap_or("-"), n.is_side_chat)).collect::<Vec<_>>().join(" ");
    asserts! { t_leg.root_id == "conv_p" && t_leg.nodes[0].activity == Disconnected; t_cyc.nodes[0].preview.is_none() && reads == 1; }
    eqs! { (tree_shape(&t_cyc).as_str(), got.as_str()) => ("conv_r/-/0/2 conv_a/conv_r/1/1 conv_leaf/conv_a/2/0 conv_b/conv_r/1/0", "-:false claude-native:false codex-native:false pi-native:false codex-native:true"); }
}

fn mcp_part<'a>(p: &[&'a str], i: usize) -> Option<&'a str> {
    p.get(i).copied().filter(|s| !s.is_empty())
}
fn mcp_host(spec: &str) -> HostMcpServer {
    let p: Vec<_> = spec.split('|').collect();
    let g = |i| mcp_part(&p, i).map(str::to_owned);
    HostMcpServer {
        name: p[0].into(), harness: g(1).unwrap_or_else(|| "claude".into()), plugin: g(2),
        url_host: Some("mcp.example.com".into()), managed: false, auth_status: g(3), sign_in_url: g(4),
    }
}
fn mcp_agent(specs: &[&str], loads_user_settings: bool) -> SourceRead<AgentMcp> {
    let servers = specs.iter().map(|s| {
        let (n, t) = s.split_once(':').unwrap();
        AgentMcpServer { name: n.into(), description: None, transport: t.into() }
    }).collect();
    SourceRead::Loaded(AgentMcp { servers, loads_user_settings })
}
fn mcp_panel_of(f: impl FnOnce(&mut McpPanelSources)) -> McpPanel {
    let mut s = McpPanelSources {
        host_family: Some("claude".into()), has_host: true, claude_sdk: false,
        agent: None, host: None, registry: None, live: None,
    };
    f(&mut s);
    mcp_panel(&s)
}
fn mcp_names(p: &McpPanel) -> Vec<&str> {
    p.rows.iter().map(|r| r.name.as_str()).collect()
}

#[test]
fn host_agent_registry_and_live_panel_merging() {
    let live_srv = |name: &str, status: &str| LiveMcpServer {
        name: name.into(), status: status.into(), error: (status == "failed").then(|| "spawn failed".into()),
    };
    let hosts = [
        "docs||kit|sign_in_required|https://sign.example.com/a",
        "files|||connected",
        "notes|||sign_in_required|file:///etc",
        "other|codex",
    ].map(mcp_host).to_vec();
    let p = mcp_panel_of(|s| {
        (s.claude_sdk, s.agent, s.host, s.live) = (
            true,
            Some(mcp_agent(&[], true)),
            Some(SourceRead::Loaded(hosts)),
            Some(SourceRead::Loaded(LiveMcpRead::Live(vec![
                live_srv("plugin:kit:docs", "needs-auth"),
                live_srv("project", "failed"),
            ]))),
        );
    });
    let svc = |id: &str, auth: &str| McpService { id: id.into(), title: id.into(), description: None, auth: auth.into(), connected: false };
    let m = mcp_panel_of(|s| {
        s.agent = Some(mcp_agent(&["docs:http", "search:registry", "vault:registry", "gone:registry"], true));
        s.host = Some(SourceRead::Loaded(vec![mcp_host("docs||kit|connected"), mcp_host("docs|||sign_in_required")]));
        s.registry = Some(SourceRead::Loaded(vec![svc("search", "oauth"), svc("vault", "bearer")]));
    });
    let mut pinned = mcp_host("pinned");
    pinned.managed = true;
    let failed = mcp_panel_of(|s| {
        (s.claude_sdk, s.agent, s.host, s.live) = (
            true, Some(SourceRead::Failed), Some(SourceRead::Loaded(vec![mcp_host("mine"), pinned])),
            Some(SourceRead::Loaded(LiveMcpRead::NotRunning)),
        );
    });
    asserts! { p.rows[2].sign_in.is_none(); failed.status.is_some(); }
    eqs! {
        (mcp_names(&p), p.rows[3].key.as_str(), p.poll_after_ms) => (vec!["docs", "files", "notes", "project"], "live:project", Some(5_000));
        (p.rows[0].sign_in.clone(), p.rows[1].live.clone()) => (Some(McpSignIn::Url { url: "https://sign.example.com/a".into() }), Some(McpLive { status: "not-loaded".into(), error: None }));
        (m.rows.iter().filter(|r| r.name == "docs").count(), m.rows[1].sign_in.clone(), m.rows[2].sign_in.clone(), m.rows[3].account) => (1, Some(McpSignIn::Registry { service_id: "search".into(), typed: false }), Some(McpSignIn::Registry { service_id: "vault".into(), typed: true }), Some(McpAccount::Unavailable));
        (mcp_names(&failed), mcp_settings_target(Some("claude-sdk"), Some("h1")), mcp_settings_target(Some("claude-sdk"), None)) => (vec!["pinned"], (Some("claude-native".into()), Some("h1".into())), (None, None));
    }
}

#[test]
fn session_mcp_panel_fetches_reconnects_inherits_parent_and_cancels() {
    fn sess(spec: &str) -> McpPanelSession<'_> {
        let p: Vec<_> = spec.split('|').collect();
        McpPanelSession { session_id: p[0], agent_id: mcp_part(&p, 1), harness: mcp_part(&p, 2), host_id: mcp_part(&p, 3) }
    }
    let stubs = |t: &RouteTransport, specs: &[&str]| {
        for s in specs {
            let (p, b) = s.split_once('|').unwrap();
            t.ok(p, b);
        }
    };
    let t = RouteTransport::local();
    stubs(&t, &[
        r#"/v1/info|{"single_user":true,"accounts_enabled":false,"enabled_connections":["mcp"]}"#,
        r#"/v1/agents/agent_1|{"name":"Helper","loads_user_settings":true,"mcp_servers":[{"name":"search","transport":"registry"}]}"#,
        r#"/v1/hosts/h1/mcp-servers|{"mcp_servers":[{"name":"docs","harness":"claude","auth_status":"connected"}]}"#,
        r#"/v1/mcp-registry/services|{"data":[{"id":"search","title":"Search","auth":"oauth","connected":true}]}"#,
        r#"/v1/sessions/conv_a/live-mcp-servers|{"live":true,"servers":[{"name":"docs","status":"connected"}]}"#,
    ]);
    t.queue("POST", "/v1/sessions/conv_a/live-mcp-servers/reconnect", [
        (200, r#"{"live":true,"servers":[],"reconnect_error":"expired"}"#),
        (409, r#"{"error":{"message":"idle"}}"#),
    ]);
    let c = connected(t);
    let p1 = run(c.session_mcp_panel(sess("conv_a|agent_1|claude-sdk|h1"))).unwrap();
    let (r1, r2) = (
        run(c.reconnect_live_mcp_server("conv_a", "docs")),
        run(c.reconnect_live_mcp_server("conv_a", "docs")),
    );
    let t2 = RouteTransport::local();
    stubs(&t2, &[
        r#"/v1/sessions|{"object":"list","data":[{"id":"worker","status":"idle","created_at":1,"parent_session_id":"parent"}],"has_more":false}"#,
        r#"/v1/sessions/parent|{"id":"parent","status":"idle","created_at":1,"host_id":"parent_host","items":[]}"#,
        r#"/v1/hosts/parent_host/mcp-servers|{"mcp_servers":[{"name":"browser","harness":"codex"}]}"#,
        r#"/v1/agents/agent_1|{"mcp_servers":[{"name":"search","transport":"registry"}]}"#,
    ]);
    let c2 = connected(t2);
    run(c2.listed_page(None, DEFAULT_PAGE_LIMIT, ListedSessions::WithArchived)).unwrap();
    let p2 = run(c2.session_mcp_panel(sess("worker|agent_1|native-codex"))).unwrap();
    let t3 = RouteTransport::local();
    let gate = t3.gate("GET", "/v1/hosts/host_a/mcp-servers");
    stubs(&t3, &[
        r#"/v1/hosts/host_a/mcp-servers|{"mcp_servers":[]}"#,
        r#"/v1/agents/a|{"mcp_servers":[{"name":"s","transport":"registry"}]}"#,
    ]);
    let c3 = connected(t3);
    let mut pending = pin!(c3.session_mcp_panel(sess("conv_a|a|codex-native|host_a")));
    assert!(still_pending(pending.as_mut()));
    c3.disconnect();
    gate.open();
    chk! { r2 => Err(E::Rejected { status: 409, .. }); }
    eqs! {
        (mcp_names(&p1), p1.rows[1].account, r1, c.transport().last_body()) => (vec!["docs", "search"], Some(McpAccount::Connected), Ok(Some("expired".into())), json_str(r#"{"name":"docs"}"#));
        (p2.settings_host_id.as_deref(), mcp_names(&p2), run(pending)) => (Some("parent_host"), vec!["browser", "search"], Err(E::NotConnected));
    }
}
