//! Fork REST tests: truncated fork `POST`, status policy, start pre-flight and runner launch,
//! sandbox targeting, and the fork sheet's plan/model preview.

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

fn start() -> ForkStart {
    start_on(" /work/project ", None)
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
    let i =
        format!(r#"{{"single_user":true,"accounts_enabled":false,"sibling_sessions":{enabled}}}"#);
    let h = format!(
        r#"{{"hosts":[{{"host_id":"host_a","name":"Sandbox","status":"{status}","sandbox_provider":"modal"}}]}}"#
    );
    let s = format!(r#"{{"id":"conv_src","status":"idle","created_at":1,"host_id":"{src_host}"}}"#);
    http.on("POST", FORK, 201, FORKED)
        .ok("/v1/info", i)
        .ok("/v1/hosts", h);
    http.ok("/v1/sessions/conv_src", s)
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
    (s.workspace, s.agent_name) = ("/work/project".into(), "codex-native-ui (fork ag_1)".into());
    (s.is_read_only, s.configuration) = (false, Some(cfg));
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
    let agents = vec![
        ag("ag_codex", "codex-native-ui", "codex-native"),
        ag("ag_claude", "claude-native-ui", "claude-native"),
        ag("ag_goose", "goose", "goose-native"),
    ];
    CreationCatalog {
        hosts: vec![host],
        agents,
        ..CreationCatalog::default()
    }
}

#[test]
fn truncated_fork_errors_and_invalid_inputs() {
    let core = forking(201, FORKED);
    let rec = record(&core);
    let mut r = req();
    (r.agent_id, r.title) = (Some("ag_codex".into()), Some(" Try again ".into()));
    let f = run(core.fork_session(&r)).unwrap();
    assert!(f.receipt.session_id == "conv_fork" && f.launch == NotRequested);
    assert_eq!(f.receipt.summary.unwrap().title, "Fork of Plan");
    let want =
        json_str(r#"{"up_to_response_id":"resp_2","agent_id":"ag_codex","title":"Try again"}"#);
    assert_eq!(core.transport().last_body(), want);
    let evs = rec.take();
    let changed = |e: &ClientEvent| matches!(e, ClientEvent::SessionsChanged { sessions } if sessions[0].id == "conv_fork");
    assert!(evs.iter().any(changed) && evs.contains(&ClientEvent::InventoryInvalidated));
    let page = r#"{"object":"list","data":[{"id":"conv_other","status":"idle","created_at":1}],"has_more":false}"#;
    core.transport().ok("/v1/sessions", page);
    let rows = run(core.session_page(None, 50)).unwrap().sessions;
    let ids: Vec<_> = rows.iter().map(|x| x.id.as_str()).collect();
    assert_eq!(ids, ["conv_fork", "conv_other"]);
    let denied = forking(403, r#"{"detail":"Read access required"}"#);
    let rec = record(&denied);
    assert!(run(denied.fork_session(&req())).is_err());
    let mut_ev = |e: &ClientEvent| {
        matches!(
            e,
            ClientEvent::SessionsChanged { .. } | ClientEvent::InventoryInvalidated
        )
    };
    assert!(!rec.take().iter().any(mut_ev));
    let bad_body = r#"{"error":{"message":"up_to_response_id names no response"}}"#;
    let bad = forking(400, bad_body);
    let rej = Rejected {
        status: 400,
        message: "up_to_response_id names no response".into(),
    };
    assert_eq!(run(bad.fork_session(&req())), Err(rej));
    for (status, body) in [(503, "{}"), (201, r#"{"id":"../info"}"#)] {
        let core = forking(status, body);
        let res = run(core.fork_session(&req()));
        assert!(matches!(res, Err(DeliveryUncertain { .. })));
        assert_eq!(core.transport().write_paths(), [FORK]);
    }
    let core = forking(201, FORKED);
    let bad_req = |edit: fn(&mut ForkRequest)| {
        let mut r = req();
        edit(&mut r);
        assert!(run(core.fork_session(&r)).is_err());
    };
    bad_req(|r| r.source_id = "../x".into());
    bad_req(|r| r.title = Some("x".repeat(121)));
    bad_req(|r| r.start = Some(start_on("work", None)));
    bad_req(|r| r.start = Some(start_on("/work/project", Some("bad branch"))));
    assert_eq!(core.transport().writes(), []);
}

#[test]
fn host_fork_callback_ordering_worktree_and_launch_failures() {
    let core = forking(201, FORKED);
    let api = core.transport();
    let r1 = r#"{"runner_id":"runner_1","status":"launching"}"#;
    let r2 = r#"{"runner_id":"runner_2"}"#;
    let r3 = r#"{"detail":"Host is offline"}"#;
    let r4 = r#"{"status":"launching"}"#;
    let q = [(200, r1), (200, r2), (409, r3), (200, r4)];
    api.ok("/v1/hosts", hosts("online"))
        .queue("POST", RUNNERS, q);
    let evs = record(&core);
    let mut opened = Vec::new();
    let mut r = req();
    r.title = Some("  ".into());
    r.start = Some(start_on(" /work/project ", Some(" feature/copy ")));
    (r.model, r.reasoning_effort) = (Some("gpt-5".into()), Some("high".into()));
    r.terminal_launch_args = Some(vec!["--permission-mode".into(), "plan".into()]);
    let forked = run(core.fork_session_reporting(&r, |id| {
        assert_eq!(api.write_paths(), [FORK]);
        let has = |e: &ClientEvent| matches!(e, ClientEvent::SessionsChanged { sessions } if sessions[0].id == id);
        assert!(evs.take().iter().any(has));
        opened.push(id);
        async {}
    }))
    .unwrap();
    let r1 = Launched {
        runner_id: "runner_1".into(),
    };
    assert!(opened == ["conv_fork"] && forked.launch == r1);
    let raw0 = r#"{"up_to_response_id":"resp_2","model_override":"gpt-5","reasoning_effort":"high","terminal_launch_args":["--permission-mode","plan"]}"#;
    let raw1 = r#"{"session_id":"conv_fork","workspace":"/work/project","git":{"branch_name":"feature/copy"}}"#;
    assert_eq!(api.write_bodies()[..2], [json_str(raw0), json_str(raw1)]);
    let git = CreationGit {
        branch_name: " feature ".into(),
        base_branch: Some("main".into()),
        existing_worktree: true,
    };
    run(core.launch_session_runner("host_a", "conv_a", "/w", Some(&git))).unwrap();
    let want = json_str(r#"{"branch_name":"feature","existing_worktree":true}"#);
    assert_eq!(api.write_bodies()[2]["git"], want);
    let mut with_start = req();
    with_start.start = Some(start());
    let l1 = run(core.fork_session(&with_start)).unwrap().launch;
    let err409 = Failed(Rejected {
        status: 409,
        message: "Host is offline".into(),
    });
    assert_eq!(l1, err409);
    let l2 = run(core.fork_session(&with_start)).unwrap().launch;
    assert!(matches!(l2, Failed(DeliveryUncertain { .. })));
    let offline = forking(201, FORKED);
    offline.transport().ok("/v1/hosts", hosts("offline"));
    let err = run(offline.fork_session(&with_start));
    assert!(matches!(err, Err(Creation(Unavailable(m))) if m.contains("Connect this host")));
    assert_eq!(offline.transport().writes(), []);
}

#[test]
fn sandbox_fork_payload_preflight_and_connection_switch() {
    let core = forking(201, FORKED);
    let hex = "0123456789abcdef0123456789abcdef";
    let sb = ForkSandbox {
        provider: Some("modal".into()),
        workspaces: Some(vec!["https://github.com/o/r#main".into()]),
        profile: Some(("prof_1".into(), "rev_1".into())),
        host_id: Some(hex.into()),
    };
    let mut r = req();
    (r.sandbox, r.codex_bypass) = (Some(sb.clone()), true);
    assert_eq!(run(core.fork_session(&r)).unwrap().launch, NotRequested);
    let want_raw = r#"{"up_to_response_id":"resp_2","host_type":"managed","sandbox_provider":"modal","workspaces":["https://github.com/o/r#main"],"sandbox_profile_id":"prof_1","sandbox_profile_revision":"rev_1","codex_bypass_sandbox":true}"#;
    assert_eq!(core.transport().last_body(), json_str(want_raw));
    r.start = Some(start());
    assert!(matches!(run(core.fork_session(&r)), Err(Creation(_))));
    assert_eq!(core.transport().writes().len(), 1);
    let minted = RouteTransport::local();
    let info = r#"{"single_user":true,"accounts_enabled":false,"managed_sandboxes_enabled":true,"request_managed_sandbox_host_id":true}"#;
    minted.on("POST", FORK, 201, FORKED).ok("/v1/info", info);
    let core = connected(minted);
    let mut sreq = req();
    sreq.sandbox = Some(sb);
    run(core.fork_session(&sreq)).unwrap();
    assert_eq!(core.transport().last_body()["host_id"], hex);
    let mut with_start = req();
    with_start.start = Some(start());
    for (enabled, src_host, status, allowed) in [
        (false, "host_a", "online", false),
        (true, "another", "online", false),
        (true, "host_a", "offline", false),
        (true, "host_a", "online", true),
    ] {
        let core = connected(sandbox_server(enabled, src_host, status));
        let res = run(core.fork_session(&with_start));
        if allowed {
            assert!(matches!(res.unwrap().launch, Launched { .. }));
            assert_eq!(core.transport().write_paths(), [FORK, RUNNERS]);
            let b0 = body_json(&core.transport().writes()[0]);
            assert!(b0.get("host_type").is_none());
        } else {
            assert!(matches!(res, Err(Creation(Unavailable(_)))));
            assert_eq!(core.transport().writes(), []);
        }
    }
    // Connection switch aborts preflight or post-fork runner launch.
    let ep = || ServerEndpoint::new(LOCAL).unwrap();
    let http = sandbox_server(true, "host_a", "online");
    let gate = http.gate("GET", "/v1/sessions/conv_src");
    let core = connected(http);
    let mut pending = Box::pin(core.fork_session(&with_start));
    assert!(still_pending(pending.as_mut()));
    core.disconnect();
    run(core.connect(ep(), None, None)).unwrap();
    gate.open();
    assert_eq!(run(pending), Err(NotConnected));
    assert_eq!(core.transport().writes(), []);
    let core = forking(201, FORKED);
    core.transport().ok("/v1/hosts", hosts("online"));
    let f = run(core.fork_session_reporting(&with_start, |_| async {
        core.disconnect();
        core.connect(ep(), None, None).await.unwrap();
    }))
    .unwrap();
    assert!(f.receipt.session_id == "conv_fork" && f.launch == Failed(NotConnected));
    assert_eq!(core.transport().write_paths(), [FORK]);
}

#[test]
fn fork_plan_agents_availability_and_sandbox_reuse() {
    let root = agent_root_name("claude-native-ui (fork ag_a) (switch ag_b)");
    assert!(root == "claude-native-ui" && agent_root_name("Reviewer (beta)") == "Reviewer (beta)");
    assert!(fork_target_carries_history(Some("claude-native")));
    assert!(!fork_target_carries_history(Some("goose-native")));
    let plan = fork_plan(&source(), Some(&catalog("online", None)));
    let ids: Vec<_> = plan.agents.iter().map(|a| a.id.as_str()).collect();
    assert!(plan.is_coding && !plan.offers_sandbox && plan.start_unavailable_reason.is_none());
    assert_eq!(ids, ["ag_clone", "ag_claude"]);
    assert_eq!(plan.agents[0].name, "codex-native-ui (same as original)");
    let mut chat = source();
    chat.workspace.clear();
    assert!(!fork_plan(&chat, None).is_coding);
    let cats = [
        (None, "not loaded"),
        (Some(catalog("offline", None)), "Connect this host"),
        (Some(catalog("online", Some("modal"))), "managed sandbox"),
    ];
    for (cat, want) in cats {
        let reason = fork_plan(&source(), cat.as_ref()).start_unavailable_reason;
        assert!(reason.as_deref().is_some_and(|t| t.contains(want)));
    }
    let ro = |lvl| {
        let mut s = source();
        (s.is_read_only, s.permission_level) = (true, Some(lvl));
        s
    };
    let mut no_cfg = source();
    no_cfg.configuration = None;
    assert!(fork_unavailable_reason(&ro(0)).is_some() && fork_unavailable_reason(&ro(1)).is_none());
    assert!(fork_unavailable_reason(&no_cfg).is_some());
    let mut modal = catalog("online", Some("modal"));
    let (mut other, mut reg) = (modal.hosts[0].clone(), modal.hosts[0].clone());
    other.host_id = "host_other".into();
    (reg.host_id, reg.sandbox_provider) = ("host_regular".into(), None);
    modal.hosts.extend([other, reg]);
    let choices = |c: &CreationCatalog| -> String {
        let p = fork_plan(&source(), Some(c));
        let ids: Vec<_> = p.hosts.iter().map(|h| h.host_id.as_str()).collect();
        ids.join(" ")
    };
    assert_eq!(choices(&modal), "host_regular");
    let prov = fork_plan(&source(), Some(&modal)).source_sandbox_provider;
    assert_eq!(prov.as_deref(), Some("modal"));
    modal.capabilities.sibling_sessions = true;
    assert_eq!(choices(&modal), "host_a host_regular");
    modal.hosts[0].status = "offline".into();
    assert_eq!(choices(&modal), "host_regular");
}

#[test]
fn fork_models_follow_destination_and_sandbox_catalog_status() {
    let http = RouteTransport::local();
    let host_p = "/v1/hosts/other/harnesses/codex-native/model-options";
    let cloud_p = "/v1/sandbox-providers/cloud/harnesses/codex-native/model-options";
    let info = r#"{"single_user":true,"accounts_enabled":false,"sandbox_provider":"cloud","sandbox_provider_capabilities":{"cloud":{"default_models":true},"bound":{"default_models":true,"inference_models":true}}}"#;
    let h_body = r#"{"models":[{"id":"a","model":"local","isDefault":true,"supportedReasoningEfforts":[{"reasoningEffort":"high"}]}]}"#;
    let c1 = r#"{"models":[{"id":"remote"},{"id":"b","hidden":true}]}"#;
    let c2 = r#"{"status":"unsupported","models":[],"error":"No models"}"#;
    let c3 = r#"{"status":"unavailable","models":[],"error":"No models"}"#;
    http.ok("/v1/info", info).ok(host_p, h_body);
    http.queue_ok("GET", cloud_p, [c1, c2, c3]);
    let core = connected(http);
    let agent = &fork_plan(&source(), None).agents[0];
    let mut cfg = source().configuration.unwrap();
    (cfg.model_override, cfg.effort) = (Some("a".into()), Some("high".into()));
    let local = run(core.fork_models(agent, &cfg, Some("other"), None)).unwrap();
    assert!(local.selected_model.as_deref() == Some("local") && local.default_efforts == ["high"]);
    let cloud = run(core.fork_models(agent, &cfg, None, Some("cloud"))).unwrap();
    assert!(cloud.models.len() == 1 && cloud.models[0].id == "remote");
    let last = core.transport().taken().pop().unwrap();
    assert_eq!(query_value(&last, "agent_id").as_deref(), Some("ag_clone"));
    let kept = run(core.fork_models(agent, &cfg, None, Some("bound"))).unwrap();
    assert_eq!((kept.models.len(), kept.blocked_reason), (0, None));
    let unsup = run(core.fork_models(agent, &cfg, None, Some("cloud"))).unwrap();
    let unavail = run(core.fork_models(agent, &cfg, None, Some("cloud"))).unwrap();
    assert!(unsup.blocked_reason.is_some() && unsup.notice.is_none());
    assert!(unavail.blocked_reason.is_none() && unavail.notice.is_some());
    cfg.inference_configured = Some(true);
    let orig = run(core.fork_models(agent, &cfg, None, Some("cloud"))).unwrap();
    assert!(orig.notice.is_some());
    assert_eq!(orig.models.len(), 0);
    let reqs = core.transport().taken();
    let is_opt = |r: &_| path_of(r).ends_with("model-options");
    assert_eq!(reqs.into_iter().filter(is_opt).count(), 4);
}
