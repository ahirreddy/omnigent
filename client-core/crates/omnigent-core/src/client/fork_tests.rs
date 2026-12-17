//! Fork REST tests: the truncated fork `POST`, its status policy, the start pre-flight and
//! runner launch, and the fork sheet's plan.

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
use crate::config::session::SessionConfiguration;
use crate::creation::{CreationAgent, CreationCatalog, CreationError, CreationHost};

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

#[test]
fn posts_a_truncated_fork_and_records_its_summary() {
    let core = connected(forking(Reply::json(201, FORKED)));
    let recorder = record(&core);
    let forked = block_on(core.fork_session(&ForkRequest {
        title: Some("  ".into()),
        ..request()
    }))
    .unwrap();
    assert_eq!(forked.receipt.session_id, "conv_fork");
    assert_eq!(
        forked.receipt.summary.map(|summary| summary.title),
        Some("Fork of Plan".to_owned())
    );
    assert_eq!(forked.launch, RunnerLaunch::NotRequested);
    let writes = core.transport().writes();
    assert_eq!(writes.len(), 1);
    assert_eq!(
        body_json(&writes[0]),
        json!({"up_to_response_id": "resp_2"})
    );
    let events = recorder.take();
    assert!(events.iter().any(|event| matches!(
        event,
        ClientEvent::SessionsChanged { sessions } if sessions[0].id == "conv_fork"
    )));
    assert!(events.contains(&ClientEvent::InventoryInvalidated));
}

#[test]
fn losing_read_access_creates_no_local_fork() {
    let core = connected(forking(Reply::json(
        403,
        r#"{"detail":"Read access required"}"#,
    )));
    let recorder = record(&core);
    assert!(block_on(core.fork_session(&request())).is_err());
    assert_eq!(core.transport().writes().len(), 1);
    assert!(!recorder.take().iter().any(|event| matches!(
        event,
        ClientEvent::SessionsChanged { .. } | ClientEvent::InventoryInvalidated
    )));
}

#[test]
fn a_list_page_that_lags_the_fork_keeps_its_row() {
    let core = connected(forking(Reply::json(201, FORKED)));
    block_on(core.fork_session(&request())).unwrap();
    core.transport().ok(
        "/v1/sessions",
        r#"{"object":"list","data":[{"id":"conv_other","status":"idle","created_at":1}],"has_more":false}"#,
    );
    let listed: Vec<String> = block_on(core.session_page(None, 50))
        .unwrap()
        .sessions
        .into_iter()
        .map(|row| row.id)
        .collect();
    assert_eq!(listed, ["conv_fork", "conv_other"]);
}

#[test]
fn sends_a_switched_agent_and_trimmed_title() {
    let core = connected(forking(Reply::json(201, FORKED)));
    block_on(core.fork_session(&ForkRequest {
        agent_id: Some("ag_codex".into()),
        title: Some(" Try again ".into()),
        up_to_response_id: None,
        ..request()
    }))
    .unwrap();
    assert_eq!(
        body_json(&core.transport().writes()[0]),
        json!({"agent_id": "ag_codex", "title": "Try again"})
    );
}

#[test]
fn a_rejection_names_the_server_reason() {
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
}

#[test]
fn unclear_outcomes_are_uncertain_and_never_retried() {
    for reply in [
        Reply::json(503, "{}"),
        Reply::json(201, r#"{"status":"idle"}"#),
        Reply::json(201, r#"{"id":"../info"}"#),
    ] {
        let core = connected(forking(reply));
        assert!(matches!(
            block_on(core.fork_session(&request())),
            Err(SessionError::DeliveryUncertain { .. })
        ));
        assert_eq!(posts(core.transport()), [FORK]);
    }
}

#[test]
fn invalid_input_sends_nothing() {
    let cases = [
        (
            ForkRequest {
                source_id: "../x".into(),
                ..request()
            },
            "InvalidIdentifier",
        ),
        (
            ForkRequest {
                up_to_response_id: Some("resp 2".into()),
                ..request()
            },
            "InvalidIdentifier",
        ),
        (
            ForkRequest {
                title: Some("x".repeat(121)),
                ..request()
            },
            "InvalidTitle",
        ),
        (
            ForkRequest {
                start: Some(ForkStart {
                    workspace: "work".into(),
                    ..start()
                }),
                ..request()
            },
            "Creation",
        ),
    ];
    for (input, kind) in cases {
        let core = connected(forking(Reply::json(201, FORKED)));
        let before = core.transport().taken().len();
        let error = block_on(core.fork_session(&input)).unwrap_err();
        let matched = match kind {
            "InvalidIdentifier" => matches!(error, SessionError::InvalidIdentifier { .. }),
            "InvalidTitle" => error == SessionError::InvalidTitle,
            _ => matches!(error, SessionError::Creation(CreationError::Unavailable(_))),
        };
        assert!(matched, "{kind}: {error:?}");
        assert_eq!(core.transport().taken().len(), before, "{kind}");
    }
}

#[test]
fn an_offline_host_blocks_the_fork_before_any_write() {
    let transport = forking(Reply::json(201, FORKED));
    transport.ok("/v1/hosts", hosts("offline"));
    let core = connected(transport);
    assert_eq!(
        block_on(core.fork_session(&ForkRequest {
            start: Some(start()),
            ..request()
        })),
        Err(SessionError::Creation(CreationError::Unavailable(
            "Connect this host before starting the copy.".into()
        )))
    );
    assert_eq!(posts(core.transport()), Vec::<String>::new());
}

#[test]
fn starts_the_fork_on_the_host() {
    let transport = forking(Reply::json(201, FORKED));
    transport.ok("/v1/hosts", hosts("online"));
    transport.respond(
        Some("POST"),
        RUNNERS,
        None,
        Reply::json(200, r#"{"runner_id":"runner_1","status":"launching"}"#),
    );
    let core = connected(transport);
    let events = record(&core);
    let mut opened = Vec::new();
    let forked = block_on(core.fork_session_reporting(
        &ForkRequest {
            start: Some(start()),
            ..request()
        },
        |id| {
            assert_eq!(posts(core.transport()), [FORK]);
            assert!(events.take().iter().any(|event| matches!(
                event,
                ClientEvent::SessionsChanged { sessions } if sessions[0].id == id
            )));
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
    let writes = core.transport().writes();
    assert_eq!(posts(core.transport()), [FORK, RUNNERS]);
    assert_eq!(
        body_json(&writes[1]),
        json!({"session_id": "conv_fork", "workspace": "/work/project"})
    );
}

#[test]
fn sends_the_run_configuration_and_a_worktree_branch() {
    let transport = forking(Reply::json(201, FORKED));
    transport.ok("/v1/hosts", hosts("online"));
    transport.respond(
        Some("POST"),
        RUNNERS,
        None,
        Reply::json(200, r#"{"runner_id":"runner_1"}"#),
    );
    let core = connected(transport);
    block_on(core.fork_session(&ForkRequest {
        start: Some(ForkStart {
            branch: Some(" feature/copy ".into()),
            ..start()
        }),
        model: Some("gpt-5".into()),
        reasoning_effort: Some("high".into()),
        terminal_launch_args: Some(vec!["--permission-mode".into(), "plan".into()]),
        ..request()
    }))
    .unwrap();
    let writes = core.transport().writes();
    assert_eq!(
        body_json(&writes[0]),
        json!({
            "up_to_response_id": "resp_2", "model_override": "gpt-5", "reasoning_effort": "high",
            "terminal_launch_args": ["--permission-mode", "plan"]
        })
    );
    assert_eq!(
        body_json(&writes[1])["git"],
        json!({"branch_name": "feature/copy"})
    );
}

#[test]
fn forks_onto_a_new_sandbox_but_never_also_a_host() {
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
    // The server mints the host id unless it asks clients to.
    assert_eq!(
        body_json(&core.transport().writes()[0]),
        json!({
            "up_to_response_id": "resp_2", "host_type": "managed", "sandbox_provider": "modal",
            "workspaces": ["https://github.com/o/r#main"], "sandbox_profile_id": "prof_1",
            "sandbox_profile_revision": "rev_1", "codex_bypass_sandbox": true
        })
    );
    let both = block_on(core.fork_session(&ForkRequest {
        sandbox: Some(sandbox),
        start: Some(start()),
        ..request()
    }));
    assert!(matches!(both, Err(SessionError::Creation(_))));
    let bad_branch = block_on(core.fork_session(&ForkRequest {
        start: Some(ForkStart {
            branch: Some("bad branch".into()),
            ..start()
        }),
        ..request()
    }));
    assert!(matches!(bad_branch, Err(SessionError::Creation(_))));
    assert_eq!(core.transport().writes().len(), 1);
}

fn sandbox_server(enabled: bool, source_host: &str, status: &str) -> RouteTransport {
    let transport = forking(Reply::json(201, FORKED));
    transport.ok(
        "/v1/info",
        json!({"single_user":true,"accounts_enabled":false,
        "sibling_sessions":enabled})
        .to_string(),
    );
    transport.ok(
        "/v1/hosts",
        json!({"hosts":[{"host_id":"host_a","name":"Sandbox",
        "status":status,"sandbox_provider":"modal"}]})
        .to_string(),
    );
    transport.ok(
        "/v1/sessions/conv_src",
        json!({"id":"conv_src", "status":"idle",
        "created_at":1, "host_id":source_host})
        .to_string(),
    );
    transport.respond(
        Some("POST"),
        RUNNERS,
        None,
        Reply::json(200, r#"{"runner_id":"runner_a"}"#),
    );
    transport
}

#[test]
fn a_shared_sandbox_start_checks_the_current_source_before_either_write() {
    for (enabled, source_host, status, allowed) in [
        (false, "host_a", "online", false),
        (true, "another", "online", false),
        (true, "host_a", "offline", false),
        (true, "host_a", "online", true),
    ] {
        let transport = sandbox_server(enabled, source_host, status);
        let core = connected(transport);
        let result = block_on(core.fork_session(&ForkRequest {
            start: Some(start()),
            ..request()
        }));
        if allowed {
            assert!(matches!(
                result.unwrap().launch,
                RunnerLaunch::Launched { .. }
            ));
            assert_eq!(posts(core.transport()), [FORK, RUNNERS]);
            let writes = core.transport().writes();
            assert!(body_json(&writes[0]).get("host_type").is_none());
        } else {
            assert!(matches!(
                result,
                Err(SessionError::Creation(CreationError::Unavailable(_)))
            ));
            assert_eq!(posts(core.transport()), Vec::<String>::new());
        }
    }
}

#[test]
fn reconnecting_during_the_sandbox_binding_check_sends_no_fork() {
    let transport = sandbox_server(true, "host_a", "online");
    let gate = transport.gate("GET", "/v1/sessions/conv_src");
    let core = connected(transport);
    let request = ForkRequest {
        start: Some(start()),
        ..request()
    };
    let mut pending = Box::pin(core.fork_session(&request));
    assert!(still_pending(pending.as_mut()));
    core.disconnect();
    block_on(core.connect(
        crate::auth::endpoint::ServerEndpoint::new(LOCAL).unwrap(),
        None,
        None,
    ))
    .unwrap();
    gate.open();
    assert_eq!(block_on(pending), Err(SessionError::NotConnected));
    assert_eq!(posts(core.transport()), Vec::<String>::new());
}

#[test]
fn switching_accounts_on_open_never_starts_the_runner_on_the_new_connection() {
    let transport = forking(Reply::json(201, FORKED));
    transport.ok("/v1/hosts", hosts("online"));
    let core = connected(transport);
    let forked = block_on(core.fork_session_reporting(
        &ForkRequest {
            start: Some(start()),
            ..request()
        },
        |_| async {
            core.disconnect();
            core.connect(
                crate::auth::endpoint::ServerEndpoint::new(LOCAL).unwrap(),
                None,
                None,
            )
            .await
            .unwrap();
        },
    ))
    .unwrap();
    assert_eq!(forked.receipt.session_id, "conv_fork");
    assert_eq!(
        forked.launch,
        RunnerLaunch::Failed(SessionError::NotConnected)
    );
    assert_eq!(posts(core.transport()), [FORK]);
}

#[test]
fn a_failed_launch_still_returns_the_fork() {
    let transport = forking(Reply::json(201, FORKED));
    transport.ok("/v1/hosts", hosts("online"));
    transport.respond(
        Some("POST"),
        RUNNERS,
        None,
        Reply::json(409, r#"{"detail":"Host is offline"}"#),
    );
    let core = connected(transport);
    let forked = block_on(core.fork_session(&ForkRequest {
        start: Some(start()),
        ..request()
    }))
    .unwrap();
    assert_eq!(forked.receipt.session_id, "conv_fork");
    assert_eq!(
        forked.launch,
        RunnerLaunch::Failed(SessionError::Rejected {
            status: 409,
            message: "Host is offline".into()
        })
    );
    assert_eq!(posts(core.transport()), [FORK, RUNNERS]);
}

#[test]
fn root_names_peel_every_clone_suffix() {
    assert_eq!(
        agent_root_name("claude-native-ui (fork ag_a) (switch ag_b)"),
        "claude-native-ui"
    );
    assert_eq!(agent_root_name("Reviewer (beta)"), "Reviewer (beta)");
    assert_eq!(agent_root_name("Plain"), "Plain");
    assert_eq!(agent_root_name("x (fork )"), "x (fork )");
}

#[test]
fn only_history_carrying_harnesses_are_targets() {
    for harness in [
        "claude-native",
        "native-codex",
        "cursor-native",
        "claude_sdk",
        "openai-agents",
    ] {
        assert!(fork_target_carries_history(Some(harness)), "{harness}");
    }
    for harness in [None, Some(""), Some("goose-native"), Some("kiro-native")] {
        assert!(!fork_target_carries_history(harness), "{harness:?}");
    }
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

fn agent(id: &str, name: &str, harness: Option<&str>) -> CreationAgent {
    CreationAgent {
        id: id.into(),
        name: name.into(),
        harness: harness.map(str::to_owned),
        description: None,
        ..CreationAgent::default()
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
            agent("ag_codex", "codex-native-ui", Some("codex-native")),
            agent("ag_claude", "claude-native-ui", Some("claude-native")),
            agent("ag_goose", "goose", Some("goose-native")),
        ],
        ..CreationCatalog::default()
    }
}

#[test]
fn the_plan_offers_the_source_first_then_switch_targets() {
    let plan = fork_plan(&source(), Some(&catalog("online", None)));
    assert!(plan.is_coding);
    let mut chat = source();
    chat.workspace.clear();
    assert!(!fork_plan(&chat, None).is_coding);
    let ids: Vec<_> = plan.agents.iter().map(|agent| agent.id.as_str()).collect();
    assert_eq!(ids, ["ag_clone", "ag_claude"]);
    assert_eq!(plan.agents[0].name, "codex-native-ui (same as original)");
    assert_eq!(plan.agent_id, "ag_clone");
    assert_eq!(plan.directory, "/work/project");
    assert_eq!(plan.host_id.as_deref(), Some("host_a"));
    assert_eq!(plan.start_unavailable_reason, None);
    assert_eq!(plan.hosts.len(), 1);
    assert_eq!(plan.hosts[0].unavailable_reason, None);
    assert!(!plan.offers_sandbox);
    let offline = fork_plan(&source(), Some(&catalog("offline", None)));
    assert!(offline.hosts[0].unavailable_reason.is_some());
    assert_eq!(
        fork_plan(&source(), Some(&catalog("online", Some("modal"))))
            .hosts
            .len(),
        0
    );
}

#[test]
fn only_the_sources_online_sandbox_is_offered_when_reuse_is_supported() {
    let mut catalog = catalog("online", Some("modal"));
    catalog.hosts.extend([
        CreationHost {
            host_id: "host_other".into(),
            ..catalog.hosts[0].clone()
        },
        CreationHost {
            host_id: "host_regular".into(),
            sandbox_provider: None,
            ..catalog.hosts[0].clone()
        },
    ]);
    let choices = |catalog: &CreationCatalog| {
        fork_plan(&source(), Some(catalog))
            .hosts
            .into_iter()
            .map(|host| host.host_id)
            .collect::<Vec<_>>()
    };
    assert_eq!(choices(&catalog), ["host_regular"]);
    assert_eq!(
        fork_plan(&source(), Some(&catalog))
            .source_sandbox_provider
            .as_deref(),
        Some("modal")
    );
    catalog.capabilities.sibling_sessions = true;
    assert_eq!(choices(&catalog), ["host_a", "host_regular"]);
    assert_eq!(
        fork_plan(&source(), Some(&catalog)).start_unavailable_reason,
        None
    );
    catalog.hosts[0].status = "offline".into();
    assert_eq!(choices(&catalog), ["host_regular"]);
}

#[test]
fn fork_models_follow_the_destination_even_for_a_cloned_agent() {
    let transport = RouteTransport::local();
    transport.ok("/v1/info", r#"{"single_user":true,"accounts_enabled":false,
        "sandbox_provider":"cloud","sandbox_provider_capabilities":{
            "cloud":{"default_models":true},"bound":{"default_models":true,"inference_models":true}}}"#);
    let host_path = "/v1/hosts/other/harnesses/codex-native/model-options";
    let cloud_path = "/v1/sandbox-providers/cloud/harnesses/codex-native/model-options";
    transport.ok(
        host_path,
        r#"{"models":[{"id":"a","model":"local","isDefault":true,
        "supportedReasoningEfforts":[{"reasoningEffort":"high"}]}]}"#,
    );
    transport.ok(
        cloud_path,
        r#"{"models":[{"id":"remote"},{"id":"b","hidden":true}]}"#,
    );
    let core = connected(transport);
    let agent = &fork_plan(&source(), None).agents[0];
    let mut config = source().configuration.unwrap();
    config.model_override = Some("a".into());
    config.effort = Some("high".into());
    let local = block_on(core.fork_models(agent, &config, Some("other"), None)).unwrap();
    assert_eq!(local.selected_model.as_deref(), Some("local"));
    assert_eq!(local.selected_effort.as_deref(), Some("high"));
    assert_eq!(local.default_efforts, ["high"]);
    let cloud = block_on(core.fork_models(agent, &config, None, Some("cloud"))).unwrap();
    assert_eq!(cloud.models.len(), 1);
    assert_eq!(cloud.models[0].id, "remote");
    assert_eq!(cloud.selected_model, None);
    assert_eq!(cloud.selected_effort, None);
    let last = core.transport().taken().pop().unwrap();
    assert_eq!(path_of(&last), cloud_path);
    assert_eq!(query_value(&last, "agent_id").as_deref(), Some("ag_clone"));
    for provider in ["bound", "legacy"] {
        let kept = block_on(core.fork_models(agent, &config, None, Some(provider))).unwrap();
        assert_eq!(kept.models, []);
        assert!(kept.blocked_reason.is_none());
    }
    config.inference_configured = Some(true);
    let original = block_on(core.fork_models(agent, &config, None, Some("cloud"))).unwrap();
    assert!(original.notice.is_some());
    assert_eq!(original.models, []);
    assert_eq!(
        core.transport()
            .taken()
            .iter()
            .filter(|req| path_of(req).ends_with("model-options"))
            .count(),
        2
    );
}

#[test]
fn only_an_unsupported_sandbox_catalog_blocks_the_fork() {
    for status in ["unsupported", "unavailable"] {
        let transport = RouteTransport::local();
        transport.ok(
            "/v1/info",
            r#"{"single_user":true,"accounts_enabled":false,
            "sandbox_provider_capabilities":{"cloud":{"default_models":true}}}"#,
        );
        transport.ok(
            "/v1/sandbox-providers/cloud/harnesses/codex-native/model-options",
            json!({"status":status, "models":[], "error":"No models"}).to_string(),
        );
        let core = connected(transport);
        let plan = fork_plan(&source(), None);
        let preview = block_on(core.fork_models(
            &plan.agents[0],
            &source().configuration.unwrap(),
            None,
            Some("cloud"),
        ))
        .unwrap();
        assert_eq!(preview.blocked_reason.is_some(), status == "unsupported");
        assert_eq!(preview.notice.is_some(), status == "unavailable");
    }
}

#[test]
fn the_plan_says_why_a_start_is_unavailable() {
    let no_host = SessionSummary {
        workspace: "Local server".into(),
        configuration: Some(SessionConfiguration {
            agent_id: Some("ag_clone".into()),
            ..SessionConfiguration::default()
        }),
        ..source()
    };
    let unbound = fork_plan(&no_host, Some(&catalog("online", None)));
    assert_eq!(unbound.directory, "");
    let cases = [
        (unbound.start_unavailable_reason, "no host to start"),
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
    ];
    for (reason, expected) in cases {
        assert!(
            reason
                .as_deref()
                .is_some_and(|text| text.contains(expected)),
            "{reason:?} should mention {expected:?}"
        );
    }
}

#[test]
fn forking_requires_read_access_and_an_agent_binding() {
    assert_eq!(fork_unavailable_reason(&source()), None);
    let read_only = SessionSummary {
        is_read_only: true,
        ..source()
    };
    assert_eq!(fork_unavailable_reason(&read_only), None);
    for level in [0, 1, 2, 4] {
        let viewer = SessionSummary {
            permission_level: Some(level),
            ..read_only.clone()
        };
        assert_eq!(fork_unavailable_reason(&viewer).is_none(), level >= 1);
    }
    let no_agent = SessionSummary {
        configuration: None,
        ..source()
    };
    assert!(fork_unavailable_reason(&no_agent).is_some());
}

#[test]
fn a_host_that_left_the_list_cannot_host_the_fork() {
    let transport = forking(Reply::json(201, FORKED));
    transport.ok("/v1/hosts", r#"{"hosts":[]}"#);
    let core = connected(transport);
    assert_eq!(
        block_on(core.fork_session(&ForkRequest {
            start: Some(start()),
            ..request()
        })),
        Err(SessionError::Creation(CreationError::Unavailable(
            "The original session's host is no longer registered.".into()
        )))
    );
}

#[test]
fn a_runner_launch_acknowledged_without_an_id_is_uncertain_but_keeps_the_fork() {
    let transport = forking(Reply::json(201, FORKED));
    transport.ok("/v1/hosts", hosts("online"));
    transport.respond(
        Some("POST"),
        RUNNERS,
        None,
        Reply::json(200, r#"{"status":"launching"}"#),
    );
    let core = connected(transport);
    let forked = block_on(core.fork_session(&ForkRequest {
        start: Some(start()),
        ..request()
    }))
    .unwrap();
    assert!(matches!(
        forked.launch,
        RunnerLaunch::Failed(SessionError::DeliveryUncertain { .. })
    ));
}

#[test]
fn an_existing_worktree_is_sent_instead_of_a_base_branch() {
    let transport = RouteTransport::local();
    transport.respond(
        Some("POST"),
        RUNNERS,
        None,
        Reply::json(200, r#"{"runner_id":"r"}"#),
    );
    let core = connected(transport);
    let git = crate::creation::CreationGit {
        branch_name: " feature ".into(),
        base_branch: Some("main".into()),
        existing_worktree: true,
    };
    block_on(core.launch_session_runner("host_a", "conv_a", "/w", Some(&git))).unwrap();
    assert_eq!(
        core.transport().write_bodies()[0]["git"],
        json!({"branch_name": "feature", "existing_worktree": true})
    );
}

#[test]
fn a_server_that_asks_clients_to_mint_sandbox_hosts_receives_the_id() {
    let transport = forking(Reply::json(201, FORKED));
    transport.ok(
        "/v1/info",
        r#"{"single_user":true,"accounts_enabled":false,"managed_sandboxes_enabled":true,
            "request_managed_sandbox_host_id":true}"#,
    );
    let core = connected(transport);
    block_on(core.fork_session(&ForkRequest {
        sandbox: Some(ForkSandbox {
            provider: None,
            workspaces: None,
            profile: None,
            host_id: Some("0123456789abcdef0123456789abcdef".into()),
        }),
        ..request()
    }))
    .unwrap();
    assert_eq!(
        body_json(&core.transport().writes()[0])["host_id"],
        "0123456789abcdef0123456789abcdef"
    );
}
