//! Fork REST tests: truncated fork `POST`, status policy, start pre-flight and runner launch,
//! sandbox targeting, and the fork sheet's plan/model preview.

#![allow(clippy::too_many_lines, reason = "consolidated test cases")]
use super::SessionError::{Creation, DeliveryUncertain, NotConnected, Rejected};
use super::fork::RunnerLaunch::{Failed, Launched, NotRequested};
use super::fork::{
    ForkRequest, ForkSandbox, ForkStart, agent_root_name, fork_plan, fork_target_carries_history,
    fork_unavailable_reason,
};
use super::sessions::SessionSummary;
use super::test_support::{
    LOCAL, RouteTransport, body_json, connected, json_str, path_of, query_value, record, run,
    still_pending,
};
use super::{ClientCore, ClientEvent};
use crate::auth::endpoint::ServerEndpoint;
use crate::config::session::SessionConfiguration;
use crate::creation::CreationError::Unavailable;
use crate::creation::{CreationAgent, CreationCatalog, CreationGit, CreationHost};
use crate::testing::{asserts, chk, eqs, for_cases};
const FORK: &str = "/v1/sessions/conv_src/fork";
const RUNNERS: &str = "/v1/hosts/host_a/runners";
const FORKED: &str = r#"{"id":"conv_fork","status":"idle","created_at":5,"title":"Fork of Plan","permission_level":4}"#;
fn req() -> ForkRequest {
    ForkRequest {
        source_id: "conv_src".into(),
        up_to_response_id: Some("resp_2".into()),
        ..ForkRequest::default()
    }
}
fn start_on(ws: &str, branch: Option<&str>) -> ForkStart {
    ForkStart {
        host_id: "host_a".into(),
        workspace: ws.into(),
        branch: branch.map(str::to_owned),
    }
}
fn hosts(status: &str) -> String {
    format!(r#"{{"hosts":[{{"host_id":"host_a","name":"Mac","status":"{status}"}}]}}"#)
}
fn forking(status: u16, body: &str) -> ClientCore<RouteTransport> {
    let http = RouteTransport::local();
    http.on("POST", FORK, status, body);
    connected(http)
}
fn sandbox_server(enabled: bool, src_host: &str, status: &str) -> RouteTransport {
    let http = RouteTransport::local();
    http.on("POST", FORK, 201, FORKED)
        .ok("/v1/info", format!(r#"{{"single_user":true,"accounts_enabled":false,"sibling_sessions":{enabled}}}"#))
        .ok("/v1/hosts", format!(r#"{{"hosts":[{{"host_id":"host_a","name":"Sandbox","status":"{status}","sandbox_provider":"modal"}}]}}"#))
        .ok("/v1/sessions/conv_src", format!(r#"{{"id":"conv_src","status":"idle","created_at":1,"host_id":"{src_host}"}}"#))
        .on_ok("POST", RUNNERS, r#"{"runner_id":"runner_a"}"#);
    http
}
fn source() -> SessionSummary {
    let cfg = SessionConfiguration {
        agent_id: Some("ag_clone".into()),
        harness: Some("codex-native".into()),
        host_id: Some("host_a".into()),
        ..SessionConfiguration::default()
    };
    let mut s = SessionSummary::new("conv_src", "Plan", "");
    (s.workspace, s.agent_name, s.is_read_only, s.configuration) = (
        "/work/project".into(),
        "codex-native-ui (fork ag_1)".into(),
        false,
        Some(cfg),
    );
    s
}
fn catalog(status: &str, sandbox: Option<&str>) -> CreationCatalog {
    let ag = |id: &str, name: &str, h: &str| CreationAgent {
        id: id.into(),
        name: name.into(),
        harness: Some(h.into()),
        ..CreationAgent::default()
    };
    let host = CreationHost {
        host_id: "host_a".into(),
        name: "Mac".into(),
        status: status.into(),
        sandbox_provider: sandbox.map(str::to_owned),
        configured_harnesses: None,
    };
    CreationCatalog {
        hosts: vec![host],
        agents: vec![
            ag("ag_codex", "codex-native-ui", "codex-native"),
            ag("ag_claude", "claude-native-ui", "claude-native"),
            ag("ag_goose", "goose", "goose-native"),
        ],
        ..CreationCatalog::default()
    }
}

#[test]
fn truncated_fork_host_launch_and_validation() {
    let core = forking(201, FORKED);
    let rec = record(&core);
    let mut r = req();
    (r.agent_id, r.title) = (Some("ag_codex".into()), Some(" Try again ".into()));
    let f = run(core.fork_session(&r)).unwrap();
    let bad = forking(400, r#"{"error":{"message":"bad resp"}}"#);
    let core2 = forking(201, FORKED);
    let api = core2.transport();
    api.ok("/v1/hosts", hosts("online")).queue(
        "POST",
        RUNNERS,
        [
            (200, r#"{"runner_id":"runner_1"}"#),
            (200, r#"{"runner_id":"runner_2"}"#),
            (409, r#"{"detail":"Host is offline"}"#),
        ],
    );
    let mut opened = Vec::new();
    let mut r2 = req();
    r2.start = Some(start_on(" /work/project ", Some(" feature/copy ")));
    let forked = run(core2.fork_session_reporting(&r2, |id| {
        assert_eq!(api.write_paths(), [FORK]);
        opened.push(id);
        async {}
    }))
    .unwrap();
    let git = CreationGit {
        branch_name: " feature ".into(),
        base_branch: Some("main".into()),
        existing_worktree: true,
    };
    run(core2.launch_session_runner("host_a", "conv_a", "/w", Some(&git))).unwrap();
    let mut with_start = req();
    with_start.start = Some(start_on("/work/project", None));
    let launch_409 = run(core2.fork_session(&with_start)).unwrap().launch;
    let offline = forking(201, FORKED);
    offline.transport().ok("/v1/hosts", hosts("offline"));
    asserts! { rec.take().contains(&ClientEvent::InventoryInvalidated); run(core.fork_session(&ForkRequest { source_id: "../x".into(), ..req() })).is_err(); }
    chk! { run(forking(503, "{}").fork_session(&req())) => Err(DeliveryUncertain { .. }); run(offline.fork_session(&with_start)) => Err(Creation(Unavailable(_))); }
    eqs! {
        (f.receipt.session_id.as_str(), f.launch, core.transport().last_body()) => ("conv_fork", NotRequested, json_str(r#"{"up_to_response_id":"resp_2","agent_id":"ag_codex","title":"Try again"}"#));
        run(bad.fork_session(&req())) => Err(Rejected { status: 400, message: "bad resp".into() });
        (opened, forked.launch) => (vec!["conv_fork".to_owned()], Launched { runner_id: "runner_1".into() });
        (api.write_bodies()[2]["git"].clone(), launch_409) => (json_str(r#"{"branch_name":"feature","existing_worktree":true}"#), Failed(Rejected { status: 409, message: "Host is offline".into() }));
    }
}

#[test]
fn sandbox_fork_preflight_and_connection_switch() {
    let core = forking(201, FORKED);
    let sb = ForkSandbox {
        provider: Some("modal".into()),
        workspaces: Some(vec!["https://github.com/o/r#main".into()]),
        profile: Some(("prof_1".into(), "rev_1".into())),
        host_id: Some("0123456789abcdef0123456789abcdef".into()),
    };
    let mut r = req();
    (r.sandbox, r.codex_bypass) = (Some(sb), true);
    let r_launch = run(core.fork_session(&r)).unwrap().launch;
    let last_b = core.transport().last_body();
    r.start = Some(start_on("/work/project", None));
    let mut with_start = req();
    with_start.start = Some(start_on("/work/project", None));
    for_cases! { (enabled, src_host, allowed) in {
        (false, "host_a", false); (true, "other", false); (true, "host_a", true);
    } {
        let core = connected(sandbox_server(enabled, src_host, "online"));
        let res = run(core.fork_session(&with_start));
        assert_eq!(res.is_ok(), allowed);
        if allowed {
            chk! { res.unwrap().launch => Launched { .. }; }
            assert!(body_json(&core.transport().writes()[0]).get("host_type").is_none());
        }
    }}
    let http = sandbox_server(true, "host_a", "online");
    let gate = http.gate("GET", "/v1/sessions/conv_src");
    let cg = connected(http);
    let mut pending = Box::pin(cg.fork_session(&with_start));
    assert!(still_pending(pending.as_mut()));
    cg.disconnect();
    run(cg.connect(ServerEndpoint::new(LOCAL).unwrap(), None, None)).unwrap();
    gate.open();
    let pend_res = run(pending);
    assert_eq!(cg.transport().writes().len(), 0);
    chk! { run(core.fork_session(&r)) => Err(Creation(_)); }
    eqs! {
        (r_launch, last_b) => (NotRequested, json_str(r#"{"up_to_response_id":"resp_2","host_type":"managed","sandbox_provider":"modal","workspaces":["https://github.com/o/r#main"],"sandbox_profile_id":"prof_1","sandbox_profile_revision":"rev_1","codex_bypass_sandbox":true}"#));
        pend_res => Err(NotConnected);
    }
}

#[test]
fn fork_plan_and_model_preview() {
    let plan = fork_plan(&source(), Some(&catalog("online", None)));
    let mut ro = source();
    (ro.is_read_only, ro.permission_level) = (true, Some(0));
    let mut modal = catalog("online", Some("modal"));
    modal.hosts.push(CreationHost {
        host_id: "host_reg".into(),
        name: "Reg".into(),
        status: "online".into(),
        sandbox_provider: None,
        configured_harnesses: None,
    });
    let h1 = fork_plan(&source(), Some(&modal)).hosts.len();
    modal.capabilities.sibling_sessions = true;
    let h2 = fork_plan(&source(), Some(&modal)).hosts.len();
    let http = RouteTransport::local();
    http.ok("/v1/info", r#"{"single_user":true,"accounts_enabled":false,"sandbox_provider":"cloud","sandbox_provider_capabilities":{"cloud":{"default_models":true},"bound":{"default_models":true,"inference_models":true}}}"#)
        .ok("/v1/hosts/other/harnesses/codex-native/model-options", r#"{"models":[{"id":"a","model":"local","isDefault":true,"supportedReasoningEfforts":[{"reasoningEffort":"high"}]}]}"#)
        .queue_ok("GET", "/v1/sandbox-providers/cloud/harnesses/codex-native/model-options", [r#"{"models":[{"id":"remote"},{"id":"b","hidden":true}]}"#, r#"{"status":"unsupported","models":[],"error":"No"}"#]);
    let core = connected(http);
    let agent = &fork_plan(&source(), None).agents[0];
    let mut cfg = source().configuration.unwrap();
    (cfg.model_override, cfg.effort) = (Some("a".into()), Some("high".into()));
    let local = run(core.fork_models(agent, &cfg, Some("other"), None)).unwrap();
    let cloud = run(core.fork_models(agent, &cfg, None, Some("cloud"))).unwrap();
    let cloud_ag = query_value(&core.transport().taken().pop().unwrap(), "agent_id");
    let bound = run(core.fork_models(agent, &cfg, None, Some("bound"))).unwrap();
    let blocked = run(core.fork_models(agent, &cfg, None, Some("cloud"))).unwrap();
    let hits = core
        .transport()
        .taken()
        .into_iter()
        .filter(|r| path_of(r).ends_with("model-options"))
        .count();
    asserts! {
        fork_target_carries_history(Some("claude-native")); !fork_target_carries_history(Some("goose-native"));
        plan.is_coding; plan.start_unavailable_reason.is_none(); fork_unavailable_reason(&ro).is_some();
        bound.models.is_empty(); blocked.blocked_reason.is_some();
    }
    eqs! {
        agent_root_name("claude-native-ui (fork ag_a) (switch ag_b)") => "claude-native-ui";
        plan.agents.iter().map(|a| a.id.as_str()).collect::<Vec<_>>() => ["ag_clone", "ag_claude"];
        (h1, h2, local.selected_model.as_deref(), local.default_efforts) => (1, 2, Some("local"), vec!["high".to_owned()]);
        (cloud.models.len(), cloud_ag.as_deref(), hits) => (1, Some("ag_clone"), 3);
    }
}
