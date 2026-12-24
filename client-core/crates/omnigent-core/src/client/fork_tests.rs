//! Fork REST tests: truncated fork `POST`, status policy, start pre-flight and runner launch,
//! sandbox targeting, and the fork sheet's plan/model preview.

use futures::executor::block_on;
use serde_json::json;

use super::fork::{
    ForkRequest, ForkSandbox, ForkStart, RunnerLaunch, agent_root_name, fork_plan,
    fork_target_carries_history, fork_unavailable_reason,
};
use super::sessions::SessionSummary;
use super::test_support::{
    LOCAL, Reply, RouteTransport, body_json, connected, path_of, query_value, record, still_pending,
};
use super::{ClientEvent, SessionError};
use crate::auth::endpoint::ServerEndpoint;
use crate::config::session::SessionConfiguration;
use crate::creation::{CreationAgent, CreationCatalog, CreationError, CreationGit, CreationHost};

const FORK: &str = "/v1/sessions/conv_src/fork";
const RUNNERS: &str = "/v1/hosts/host_a/runners";
const FORKED: &str = r#"{"id":"conv_fork","status":"idle","created_at":5,"title":"Fork of Plan","permission_level":4}"#;

fn request() -> ForkRequest {
    ForkRequest {
        source_id: "conv_src".into(),
        up_to_response_id: Some("resp_2".into()),
        ..ForkRequest::default()
    }
}

fn start() -> ForkStart {
    ForkStart {
        host_id: "host_a".into(),
        workspace: " /work/project ".into(),
        branch: None,
    }
}

fn hosts(status: &str) -> String {
    json!({"hosts": [{"host_id": "host_a", "name": "Mac", "status": status}]}).to_string()
}

fn forking(reply: Reply) -> RouteTransport {
    let transport = RouteTransport::local();
    transport.respond(Some("POST"), FORK, None, reply);
    transport
}

fn posts(transport: &RouteTransport) -> Vec<String> {
    transport.writes().iter().map(path_of).collect()
}

fn sandbox_server(enabled: bool, source_host: &str, status: &str) -> RouteTransport {
    let transport = forking(Reply::json(201, FORKED));
    transport
        .ok("/v1/info", json!({"single_user":true,"accounts_enabled":false,"sibling_sessions":enabled}).to_string())
        .ok("/v1/hosts", json!({"hosts":[{"host_id":"host_a","name":"Sandbox","status":status,"sandbox_provider":"modal"}]}).to_string())
        .ok("/v1/sessions/conv_src", json!({"id":"conv_src","status":"idle","created_at":1,"host_id":source_host}).to_string())
        .respond(Some("POST"), RUNNERS, None, Reply::json(200, r#"{"runner_id":"runner_a"}"#));
    transport
}

fn source() -> SessionSummary {
    SessionSummary {
        workspace: "/work/project".into(),
        agent_name: "codex-native-ui (fork ag_1)".into(),
        is_read_only: false,
        configuration: Some(SessionConfiguration {
            agent_id: Some("ag_clone".into()),
            harness: Some("codex-native".into()),
            host_id: Some("host_a".into()),
            ..SessionConfiguration::default()
        }),
        ..SessionSummary::new("conv_src", "Plan", "")
    }
}

fn catalog(status: &str, sandbox: Option<&str>) -> CreationCatalog {
    CreationCatalog {
        hosts: vec![CreationHost {
            host_id: "host_a".into(),
            name: "Mac".into(),
            status: status.into(),
            sandbox_provider: sandbox.map(str::to_owned),
            configured_harnesses: None,
        }],
        agents: vec![
            CreationAgent {
                id: "ag_codex".into(),
                name: "codex-native-ui".into(),
                harness: Some("codex-native".into()),
                ..CreationAgent::default()
            },
            CreationAgent {
                id: "ag_claude".into(),
                name: "claude-native-ui".into(),
                harness: Some("claude-native".into()),
                ..CreationAgent::default()
            },
            CreationAgent {
                id: "ag_goose".into(),
                name: "goose".into(),
                harness: Some("goose-native".into()),
                ..CreationAgent::default()
            },
        ],
        ..CreationCatalog::default()
    }
}

#[test]
fn truncated_fork_records_summary_and_survives_lagging_list() {
    let core = connected(forking(Reply::json(201, FORKED)));
    let recorder = record(&core);
    let forked = block_on(core.fork_session(&ForkRequest {
        agent_id: Some("ag_codex".into()),
        title: Some(" Try again ".into()),
        ..request()
    }))
    .unwrap();
    assert_eq!(forked.receipt.session_id, "conv_fork");
    assert_eq!(
        forked.receipt.summary.map(|s| s.title).as_deref(),
        Some("Fork of Plan")
    );
    assert_eq!(forked.launch, RunnerLaunch::NotRequested);
    assert_eq!(
        body_json(&core.transport().writes()[0]),
        json!({"up_to_response_id": "resp_2", "agent_id": "ag_codex", "title": "Try again"})
    );
    let events = recorder.take();
    assert!(events.iter().any(
        |e| matches!(e, ClientEvent::SessionsChanged { sessions } if sessions[0].id == "conv_fork")
    ));
    assert!(events.contains(&ClientEvent::InventoryInvalidated));

    core.transport().ok("/v1/sessions", r#"{"object":"list","data":[{"id":"conv_other","status":"idle","created_at":1}],"has_more":false}"#);
    let listed: Vec<_> = block_on(core.session_page(None, 50))
        .unwrap()
        .sessions
        .into_iter()
        .map(|r| r.id)
        .collect();
    assert_eq!(listed, ["conv_fork", "conv_other"]);
}

#[test]
fn fork_errors_and_invalid_inputs_preserve_state() {
    let core = connected(forking(Reply::json(
        403,
        r#"{"detail":"Read access required"}"#,
    )));
    let recorder = record(&core);
    assert!(block_on(core.fork_session(&request())).is_err());
    assert!(!recorder.take().iter().any(|e| matches!(
        e,
        ClientEvent::SessionsChanged { .. } | ClientEvent::InventoryInvalidated
    )));

    let core = connected(forking(Reply::json(
        400,
        r#"{"error":{"message":"up_to_response_id names no response"}}"#,
    )));
    assert_eq!(
        block_on(core.fork_session(&request())),
        Err(SessionError::Rejected {
            status: 400,
            message: "up_to_response_id names no response".into()
        })
    );

    for reply in [
        Reply::json(503, "{}"),
        Reply::json(201, r#"{"id":"../info"}"#),
    ] {
        let core = connected(forking(reply));
        assert!(matches!(
            block_on(core.fork_session(&request())),
            Err(SessionError::DeliveryUncertain { .. })
        ));
        assert_eq!(posts(core.transport()), [FORK]);
    }

    let core = connected(forking(Reply::json(201, FORKED)));
    for input in [
        ForkRequest {
            source_id: "../x".into(),
            ..request()
        },
        ForkRequest {
            title: Some("x".repeat(121)),
            ..request()
        },
        ForkRequest {
            start: Some(ForkStart {
                workspace: "work".into(),
                ..start()
            }),
            ..request()
        },
        ForkRequest {
            start: Some(ForkStart {
                branch: Some("bad branch".into()),
                ..start()
            }),
            ..request()
        },
    ] {
        assert!(block_on(core.fork_session(&input)).is_err());
    }
    assert_eq!(posts(core.transport()), Vec::<String>::new());
}

#[test]
#[allow(clippy::too_many_lines, reason = "consolidated scenario test")]
fn host_fork_callback_ordering_worktree_and_launch_failures() {
    let transport = forking(Reply::json(201, FORKED));
    transport.ok("/v1/hosts", hosts("online")).enqueue(
        "POST",
        RUNNERS,
        vec![
            Reply::json(200, r#"{"runner_id":"runner_1","status":"launching"}"#),
            Reply::json(200, r#"{"runner_id":"runner_2"}"#),
            Reply::json(409, r#"{"detail":"Host is offline"}"#),
            Reply::json(200, r#"{"status":"launching"}"#),
        ],
    );
    let core = connected(transport);
    let events = record(&core);
    let mut opened = Vec::new();
    let forked = block_on(core.fork_session_reporting(
        &ForkRequest {
            title: Some("  ".into()),
            start: Some(ForkStart {
                branch: Some(" feature/copy ".into()),
                ..start()
            }),
            model: Some("gpt-5".into()),
            reasoning_effort: Some("high".into()),
            terminal_launch_args: Some(vec!["--permission-mode".into(), "plan".into()]),
            ..request()
        },
        |id| {
            assert_eq!(posts(core.transport()), [FORK]);
            assert!(events.take().iter().any(
                |e| matches!(e, ClientEvent::SessionsChanged { sessions } if sessions[0].id == id)
            ));
            opened.push(id);
            async {}
        },
    ))
    .unwrap();
    assert_eq!(opened, ["conv_fork"]);
    assert_eq!(
        forked.launch,
        RunnerLaunch::Launched {
            runner_id: "runner_1".into()
        }
    );
    let bodies = core.transport().write_bodies();
    assert_eq!(
        bodies[0],
        json!({"up_to_response_id": "resp_2", "model_override": "gpt-5", "reasoning_effort": "high", "terminal_launch_args": ["--permission-mode", "plan"]})
    );
    assert_eq!(
        bodies[1],
        json!({"session_id": "conv_fork", "workspace": "/work/project", "git": {"branch_name": "feature/copy"}})
    );

    let git = CreationGit {
        branch_name: " feature ".into(),
        base_branch: Some("main".into()),
        existing_worktree: true,
    };
    block_on(core.launch_session_runner("host_a", "conv_a", "/w", Some(&git))).unwrap();
    assert_eq!(
        core.transport().write_bodies()[2]["git"],
        json!({"branch_name": "feature", "existing_worktree": true})
    );

    let rejected = block_on(core.fork_session(&ForkRequest {
        start: Some(start()),
        ..request()
    }))
    .unwrap();
    assert_eq!(
        rejected.launch,
        RunnerLaunch::Failed(SessionError::Rejected {
            status: 409,
            message: "Host is offline".into()
        })
    );
    let uncertain = block_on(core.fork_session(&ForkRequest {
        start: Some(start()),
        ..request()
    }))
    .unwrap();
    assert!(matches!(
        uncertain.launch,
        RunnerLaunch::Failed(SessionError::DeliveryUncertain { .. })
    ));

    let offline = forking(Reply::json(201, FORKED));
    offline.ok("/v1/hosts", hosts("offline"));
    let core = connected(offline);
    assert!(
        matches!(block_on(core.fork_session(&ForkRequest { start: Some(start()), ..request() })), Err(SessionError::Creation(CreationError::Unavailable(m))) if m.contains("Connect this host"))
    );
    assert_eq!(posts(core.transport()), Vec::<String>::new());
}

#[test]
fn sandbox_fork_payload_minted_host_id_and_shared_preflight() {
    let core = connected(forking(Reply::json(201, FORKED)));
    let sandbox = ForkSandbox {
        provider: Some("modal".into()),
        workspaces: Some(vec!["https://github.com/o/r#main".into()]),
        profile: Some(("prof_1".into(), "rev_1".into())),
        host_id: Some("0123456789abcdef0123456789abcdef".into()),
    };
    let forked = block_on(core.fork_session(&ForkRequest {
        sandbox: Some(sandbox.clone()),
        codex_bypass: true,
        ..request()
    }))
    .unwrap();
    assert_eq!(forked.launch, RunnerLaunch::NotRequested);
    assert_eq!(
        body_json(&core.transport().writes()[0]),
        json!({"up_to_response_id": "resp_2", "host_type": "managed", "sandbox_provider": "modal",
               "workspaces": ["https://github.com/o/r#main"], "sandbox_profile_id": "prof_1",
               "sandbox_profile_revision": "rev_1", "codex_bypass_sandbox": true})
    );
    assert!(matches!(
        block_on(core.fork_session(&ForkRequest {
            sandbox: Some(sandbox.clone()),
            start: Some(start()),
            ..request()
        })),
        Err(SessionError::Creation(_))
    ));
    assert_eq!(core.transport().writes().len(), 1);

    let minted = forking(Reply::json(201, FORKED));
    minted.ok("/v1/info", r#"{"single_user":true,"accounts_enabled":false,"managed_sandboxes_enabled":true,"request_managed_sandbox_host_id":true}"#);
    let core = connected(minted);
    block_on(core.fork_session(&ForkRequest {
        sandbox: Some(sandbox),
        ..request()
    }))
    .unwrap();
    assert_eq!(
        body_json(&core.transport().writes()[0])["host_id"],
        "0123456789abcdef0123456789abcdef"
    );

    for (enabled, source_host, status, allowed) in [
        (false, "host_a", "online", false),
        (true, "another", "online", false),
        (true, "host_a", "offline", false),
        (true, "host_a", "online", true),
    ] {
        let core = connected(sandbox_server(enabled, source_host, status));
        let res = block_on(core.fork_session(&ForkRequest {
            start: Some(start()),
            ..request()
        }));
        if allowed {
            assert!(matches!(res.unwrap().launch, RunnerLaunch::Launched { .. }));
            assert_eq!(posts(core.transport()), [FORK, RUNNERS]);
            assert!(
                body_json(&core.transport().writes()[0])
                    .get("host_type")
                    .is_none()
            );
        } else {
            assert!(matches!(
                res,
                Err(SessionError::Creation(CreationError::Unavailable(_)))
            ));
            assert_eq!(posts(core.transport()), Vec::<String>::new());
        }
    }
}

#[test]
fn connection_switch_aborts_preflight_or_post_fork_runner_launch() {
    let transport = sandbox_server(true, "host_a", "online");
    let gate = transport.gate("GET", "/v1/sessions/conv_src");
    let core = connected(transport);
    let req = ForkRequest {
        start: Some(start()),
        ..request()
    };
    let mut pending = Box::pin(core.fork_session(&req));
    assert!(still_pending(pending.as_mut()));
    core.disconnect();
    block_on(core.connect(ServerEndpoint::new(LOCAL).unwrap(), None, None)).unwrap();
    gate.open();
    assert_eq!(block_on(pending), Err(SessionError::NotConnected));
    assert_eq!(posts(core.transport()), Vec::<String>::new());

    let transport = forking(Reply::json(201, FORKED));
    transport.ok("/v1/hosts", hosts("online"));
    let core = connected(transport);
    let forked = block_on(core.fork_session_reporting(&req, |_| async {
        core.disconnect();
        core.connect(ServerEndpoint::new(LOCAL).unwrap(), None, None)
            .await
            .unwrap();
    }))
    .unwrap();
    assert_eq!(
        (forked.receipt.session_id.as_str(), forked.launch),
        (
            "conv_fork",
            RunnerLaunch::Failed(SessionError::NotConnected)
        )
    );
    assert_eq!(posts(core.transport()), [FORK]);
}

#[test]
#[allow(clippy::too_many_lines, reason = "consolidated scenario test")]
fn fork_plan_agents_availability_and_sandbox_reuse() {
    assert_eq!(
        agent_root_name("claude-native-ui (fork ag_a) (switch ag_b)"),
        "claude-native-ui"
    );
    assert_eq!(agent_root_name("Reviewer (beta)"), "Reviewer (beta)");
    assert!(
        fork_target_carries_history(Some("claude-native"))
            && !fork_target_carries_history(Some("goose-native"))
    );

    let plan = fork_plan(&source(), Some(&catalog("online", None)));
    assert!(plan.is_coding && !plan.offers_sandbox && plan.start_unavailable_reason.is_none());
    assert_eq!(
        plan.agents
            .iter()
            .map(|a| a.id.as_str())
            .collect::<Vec<_>>(),
        ["ag_clone", "ag_claude"]
    );
    assert_eq!(plan.agents[0].name, "codex-native-ui (same as original)");

    let mut chat = source();
    chat.workspace.clear();
    assert!(!fork_plan(&chat, None).is_coding);
    for (reason, expected) in [
        (
            fork_plan(&source(), None).start_unavailable_reason,
            "not loaded",
        ),
        (
            fork_plan(&source(), Some(&catalog("offline", None))).start_unavailable_reason,
            "Connect this host",
        ),
        (
            fork_plan(&source(), Some(&catalog("online", Some("modal")))).start_unavailable_reason,
            "managed sandbox",
        ),
    ] {
        assert!(reason.as_deref().is_some_and(|t| t.contains(expected)));
    }
    assert!(
        fork_unavailable_reason(&SessionSummary {
            is_read_only: true,
            permission_level: Some(0),
            ..source()
        })
        .is_some()
    );
    assert!(
        fork_unavailable_reason(&SessionSummary {
            is_read_only: true,
            permission_level: Some(1),
            ..source()
        })
        .is_none()
    );
    assert!(
        fork_unavailable_reason(&SessionSummary {
            configuration: None,
            ..source()
        })
        .is_some()
    );

    let mut modal_catalog = catalog("online", Some("modal"));
    modal_catalog.hosts.extend([
        CreationHost {
            host_id: "host_other".into(),
            ..modal_catalog.hosts[0].clone()
        },
        CreationHost {
            host_id: "host_regular".into(),
            sandbox_provider: None,
            ..modal_catalog.hosts[0].clone()
        },
    ]);
    let choices = |c: &CreationCatalog| {
        fork_plan(&source(), Some(c))
            .hosts
            .into_iter()
            .map(|h| h.host_id)
            .collect::<Vec<_>>()
    };
    assert_eq!(choices(&modal_catalog), ["host_regular"]);
    assert_eq!(
        fork_plan(&source(), Some(&modal_catalog))
            .source_sandbox_provider
            .as_deref(),
        Some("modal")
    );
    modal_catalog.capabilities.sibling_sessions = true;
    assert_eq!(choices(&modal_catalog), ["host_a", "host_regular"]);
    modal_catalog.hosts[0].status = "offline".into();
    assert_eq!(choices(&modal_catalog), ["host_regular"]);
}

#[test]
fn fork_models_follow_destination_and_sandbox_catalog_status() {
    let transport = RouteTransport::local();
    let host_path = "/v1/hosts/other/harnesses/codex-native/model-options";
    let cloud_path = "/v1/sandbox-providers/cloud/harnesses/codex-native/model-options";
    transport
        .ok("/v1/info", r#"{"single_user":true,"accounts_enabled":false,"sandbox_provider":"cloud","sandbox_provider_capabilities":{"cloud":{"default_models":true},"bound":{"default_models":true,"inference_models":true}}}"#)
        .ok(host_path, r#"{"models":[{"id":"a","model":"local","isDefault":true,"supportedReasoningEfforts":[{"reasoningEffort":"high"}]}]}"#)
        .enqueue("GET", cloud_path, vec![
            Reply::json(200, r#"{"models":[{"id":"remote"},{"id":"b","hidden":true}]}"#),
            Reply::json(200, r#"{"status":"unsupported","models":[],"error":"No models"}"#),
            Reply::json(200, r#"{"status":"unavailable","models":[],"error":"No models"}"#),
        ]);
    let core = connected(transport);
    let agent = &fork_plan(&source(), None).agents[0];
    let mut cfg = source().configuration.unwrap();
    cfg.model_override = Some("a".into());
    cfg.effort = Some("high".into());

    let local = block_on(core.fork_models(agent, &cfg, Some("other"), None)).unwrap();
    assert_eq!(local.selected_model.as_deref(), Some("local"));
    assert_eq!(local.default_efforts, ["high"]);
    let cloud = block_on(core.fork_models(agent, &cfg, None, Some("cloud"))).unwrap();
    assert_eq!(
        (cloud.models.len(), cloud.models[0].id.as_str()),
        (1, "remote")
    );
    assert_eq!(
        query_value(&core.transport().taken().pop().unwrap(), "agent_id").as_deref(),
        Some("ag_clone")
    );

    let kept = block_on(core.fork_models(agent, &cfg, None, Some("bound"))).unwrap();
    assert!(kept.models.is_empty() && kept.blocked_reason.is_none());
    let unsupported = block_on(core.fork_models(agent, &cfg, None, Some("cloud"))).unwrap();
    assert!(unsupported.blocked_reason.is_some() && unsupported.notice.is_none());
    let unavailable = block_on(core.fork_models(agent, &cfg, None, Some("cloud"))).unwrap();
    assert!(unavailable.blocked_reason.is_none() && unavailable.notice.is_some());

    cfg.inference_configured = Some(true);
    let original = block_on(core.fork_models(agent, &cfg, None, Some("cloud"))).unwrap();
    assert!(original.notice.is_some() && original.models.is_empty());
    assert_eq!(
        core.transport()
            .taken()
            .iter()
            .filter(|r| path_of(r).ends_with("model-options"))
            .count(),
        4
    );
}
