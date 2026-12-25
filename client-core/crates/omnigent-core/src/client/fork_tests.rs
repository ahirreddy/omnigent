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
    assert!(f.receipt.session_id == "conv_fork" && f.launch == NotRequested);
    let want =
        json_str(r#"{"up_to_response_id":"resp_2","agent_id":"ag_codex","title":"Try again"}"#);
    assert_eq!(core.transport().last_body(), want);
    assert!(rec.take().contains(&ClientEvent::InventoryInvalidated));

    let bad = forking(400, r#"{"error":{"message":"bad resp"}}"#);
    let rej = Rejected {
        status: 400,
        message: "bad resp".into(),
    };
    assert_eq!(run(bad.fork_session(&req())), Err(rej));
    assert!(matches!(
        run(forking(503, "{}").fork_session(&req())),
        Err(DeliveryUncertain { .. })
    ));
    assert!(
        run(core.fork_session(&ForkRequest {
            source_id: "../x".into(),
            ..req()
        }))
        .is_err()
    );

    let core = forking(201, FORKED);
    let api = core.transport();
    let q = [
        (200, r#"{"runner_id":"runner_1"}"#),
        (200, r#"{"runner_id":"runner_2"}"#),
        (409, r#"{"detail":"Host is offline"}"#),
    ];
    api.ok("/v1/hosts", hosts("online"))
        .queue("POST", RUNNERS, q);
    let mut opened = Vec::new();
    let mut r = req();
    r.start = Some(start_on(" /work/project ", Some(" feature/copy ")));
    let forked = run(core.fork_session_reporting(&r, |id| {
        assert_eq!(api.write_paths(), [FORK]);
        opened.push(id);
        async {}
    }))
    .unwrap();
    assert!(
        opened == ["conv_fork"]
            && forked.launch
                == Launched {
                    runner_id: "runner_1".into()
                }
    );
    let git = CreationGit {
        branch_name: " feature ".into(),
        base_branch: Some("main".into()),
        existing_worktree: true,
    };
    run(core.launch_session_runner("host_a", "conv_a", "/w", Some(&git))).unwrap();
    assert_eq!(
        api.write_bodies()[2]["git"],
        json_str(r#"{"branch_name":"feature","existing_worktree":true}"#)
    );

    let mut with_start = req();
    with_start.start = Some(start_on("/work/project", None));
    let err409 = Failed(Rejected {
        status: 409,
        message: "Host is offline".into(),
    });
    assert_eq!(run(core.fork_session(&with_start)).unwrap().launch, err409);
    let offline = forking(201, FORKED);
    offline.transport().ok("/v1/hosts", hosts("offline"));
    assert!(matches!(
        run(offline.fork_session(&with_start)),
        Err(Creation(Unavailable(_)))
    ));
}

#[test]
fn sandbox_fork_preflight_and_connection_switch() {
    let core = forking(201, FORKED);
    let hex = "0123456789abcdef0123456789abcdef";
    let sb = ForkSandbox {
        provider: Some("modal".into()),
        workspaces: Some(vec!["https://github.com/o/r#main".into()]),
        profile: Some(("prof_1".into(), "rev_1".into())),
        host_id: Some(hex.into()),
    };
    let mut r = req();
    (r.sandbox, r.codex_bypass) = (Some(sb), true);
    assert_eq!(run(core.fork_session(&r)).unwrap().launch, NotRequested);
    let want = r#"{"up_to_response_id":"resp_2","host_type":"managed","sandbox_provider":"modal","workspaces":["https://github.com/o/r#main"],"sandbox_profile_id":"prof_1","sandbox_profile_revision":"rev_1","codex_bypass_sandbox":true}"#;
    assert_eq!(core.transport().last_body(), json_str(want));
    r.start = Some(start_on("/work/project", None));
    assert!(matches!(run(core.fork_session(&r)), Err(Creation(_))));

    let mut with_start = req();
    with_start.start = Some(start_on("/work/project", None));
    for (enabled, src_host, allowed) in [
        (false, "host_a", false),
        (true, "other", false),
        (true, "host_a", true),
    ] {
        let core = connected(sandbox_server(enabled, src_host, "online"));
        let res = run(core.fork_session(&with_start));
        assert_eq!(res.is_ok(), allowed);
        if allowed {
            assert!(matches!(res.unwrap().launch, Launched { .. }));
            assert!(
                body_json(&core.transport().writes()[0])
                    .get("host_type")
                    .is_none()
            );
        }
    }

    let ep = || ServerEndpoint::new(LOCAL).unwrap();
    let http = sandbox_server(true, "host_a", "online");
    let gate = http.gate("GET", "/v1/sessions/conv_src");
    let core = connected(http);
    let mut pending = Box::pin(core.fork_session(&with_start));
    assert!(still_pending(pending.as_mut()));
    core.disconnect();
    run(core.connect(ep(), None, None)).unwrap();
    gate.open();
    assert!(run(pending) == Err(NotConnected) && core.transport().writes().is_empty());
}

#[test]
fn fork_plan_and_model_preview() {
    assert_eq!(
        agent_root_name("claude-native-ui (fork ag_a) (switch ag_b)"),
        "claude-native-ui"
    );
    assert!(
        fork_target_carries_history(Some("claude-native"))
            && !fork_target_carries_history(Some("goose-native"))
    );
    let plan = fork_plan(&source(), Some(&catalog("online", None)));
    let ids: Vec<_> = plan.agents.iter().map(|a| a.id.as_str()).collect();
    assert!(
        ids == ["ag_clone", "ag_claude"]
            && plan.is_coding
            && plan.start_unavailable_reason.is_none()
    );
    let mut ro = source();
    (ro.is_read_only, ro.permission_level) = (true, Some(0));
    assert!(fork_unavailable_reason(&ro).is_some());
    let mut modal = catalog("online", Some("modal"));
    let reg = CreationHost {
        host_id: "host_reg".into(),
        name: "Reg".into(),
        status: "online".into(),
        sandbox_provider: None,
        configured_harnesses: None,
    };
    modal.hosts.push(reg);
    assert_eq!(fork_plan(&source(), Some(&modal)).hosts.len(), 1);
    modal.capabilities.sibling_sessions = true;
    assert_eq!(fork_plan(&source(), Some(&modal)).hosts.len(), 2);

    let http = RouteTransport::local();
    let info = r#"{"single_user":true,"accounts_enabled":false,"sandbox_provider":"cloud","sandbox_provider_capabilities":{"cloud":{"default_models":true},"bound":{"default_models":true,"inference_models":true}}}"#;
    let h_body = r#"{"models":[{"id":"a","model":"local","isDefault":true,"supportedReasoningEfforts":[{"reasoningEffort":"high"}]}]}"#;
    let c1 = r#"{"models":[{"id":"remote"},{"id":"b","hidden":true}]}"#;
    let c2 = r#"{"status":"unsupported","models":[],"error":"No"}"#;
    http.ok("/v1/info", info).ok(
        "/v1/hosts/other/harnesses/codex-native/model-options",
        h_body,
    );
    http.queue_ok(
        "GET",
        "/v1/sandbox-providers/cloud/harnesses/codex-native/model-options",
        [c1, c2],
    );
    let core = connected(http);
    let agent = &fork_plan(&source(), None).agents[0];
    let mut cfg = source().configuration.unwrap();
    (cfg.model_override, cfg.effort) = (Some("a".into()), Some("high".into()));
    let local = run(core.fork_models(agent, &cfg, Some("other"), None)).unwrap();
    assert!(local.selected_model.as_deref() == Some("local") && local.default_efforts == ["high"]);
    let cloud = run(core.fork_models(agent, &cfg, None, Some("cloud"))).unwrap();
    assert_eq!(cloud.models.len(), 1);
    assert_eq!(
        query_value(&core.transport().taken().pop().unwrap(), "agent_id").as_deref(),
        Some("ag_clone")
    );
    assert_eq!(
        run(core.fork_models(agent, &cfg, None, Some("bound")))
            .unwrap()
            .models
            .len(),
        0
    );
    assert!(
        run(core.fork_models(agent, &cfg, None, Some("cloud")))
            .unwrap()
            .blocked_reason
            .is_some()
    );
    let hits = core
        .transport()
        .taken()
        .into_iter()
        .filter(|r| path_of(r).ends_with("model-options"))
        .count();
    assert_eq!(hits, 3);
}
