//! Session creation REST tests, ported from `NativeLab`'s `SessionCreationTests`.

use std::pin::pin;

use futures::executor::block_on;
use serde_json::{Value, json};

use super::create::{FirstMessage, first_message_title};
use super::test_support::{
    Reply, RouteTransport, body_json, cache_row, connected, envelopes, header, path_of,
    query_value, record, still_pending,
};
use super::{ClientCore, ClientEvent, SessionError};
use crate::creation::{
    CreationCapabilities, CreationError, CreationGit, CreationSelection, SandboxTarget,
};
use crate::sandbox::SandboxModelStatus;

const CREATION: &str = "sessions/SessionCreation--";
const PREVIEW: &str = "/v1/sandbox-providers/modal/harnesses/codex-native/model-options";

fn selection() -> CreationSelection {
    CreationSelection {
        host_id: "host_a".into(),
        agent_id: "ag_codex".into(),
        workspace: "/work/project".into(),
        model: None,
        ..CreationSelection::default()
    }
}

fn stub() -> RouteTransport {
    let transport = RouteTransport::local();
    for shared in ["hosts", "agents", "model-options"] {
        transport.load(&format!("{CREATION}_shared--{shared}.json"));
    }
    transport.load(&format!(
        "{CREATION}201PostsExactExternalHostContractWithoutInitialPrompt.json"
    ));
    transport
}

fn posts(transport: &RouteTransport) -> usize {
    transport
        .taken()
        .iter()
        .filter(|r| r.method == "POST")
        .count()
}

fn sandbox(workspaces: &[&str]) -> SandboxTarget {
    SandboxTarget {
        workspaces: workspaces.iter().map(|w| (*w).to_owned()).collect(),
        host_id: Some("0123456789abcdef0123456789abcdef".into()),
        ..SandboxTarget::default()
    }
}

fn with_agent_install(transport: &RouteTransport) {
    transport.ok(
        "/v1/info",
        r#"{"single_user":true,"accounts_enabled":false,"agent_install":true,
            "managed_sandboxes_enabled":true,"sandbox_providers":["modal","docker"]}"#,
    );
}

fn previewing_sandboxes() -> ClientCore<RouteTransport> {
    let transport = stub();
    transport.ok(
        "/v1/info",
        r#"{"single_user":true,"accounts_enabled":false,"managed_sandboxes_enabled":true,
            "sandbox_provider":"modal","sandbox_providers":["modal"],
            "sandbox_provider_capabilities":{"modal":{"inference_models":true}}}"#,
    );
    transport.ok(
        PREVIEW,
        r#"{"models":[{"id":"m","model":"provider-model"}],"configured":true,
            "configuration_revision":"cfg_7","status":"ready"}"#,
    );
    connected(transport)
}

#[test]
#[allow(clippy::too_many_lines, reason = "consolidated scenario test")]
fn catalog_paginates_deduplicates_caps_user_agents_and_stops_cycles() {
    let transport = stub();
    transport.load(&format!(
        "{CREATION}CatalogPaginatesAndDeduplicatesDurableAgentIDs.jsonl"
    ));
    let core = connected(transport);
    let catalog = block_on(core.creation_catalog()).unwrap();
    assert_eq!(
        catalog
            .agents
            .iter()
            .map(|a| a.id.as_str())
            .collect::<Vec<_>>(),
        ["ag_first", "ag_codex"]
    );
    assert!(!catalog.capabilities.agent_install);
    let requests = core.transport().taken();
    assert!(
        requests
            .iter()
            .all(|r| r.method == "GET" && query_value(r, "scope").is_none())
    );
    let agent_pages: Vec<_> = requests
        .iter()
        .filter(|r| path_of(r) == "/v1/agents")
        .collect();
    assert_eq!(
        query_value(agent_pages[1], "after").as_deref(),
        Some("ag_first")
    );

    // User-installed agents are paged with scope=user, deduplicated, and capped at 50 root names.
    let transport = stub();
    with_agent_install(&transport);
    let rows: Vec<Value> = (0..50)
        .map(|i| json!({"id": format!("ag_{i}"), "name": format!("n{i}"), "harness": "codex-native"}))
        .chain([
            json!({"id": "ag_fork", "name": "n0", "harness": "codex-native"}),
            json!({"id": "ag_over", "name": "over-limit", "harness": "codex-native"}),
        ])
        .collect();
    transport.enqueue(
        "GET",
        "/v1/agents",
        vec![
            Reply::json(200, r#"{"data":[{"id":"ag_codex","name":"n0","harness":"codex-native","builtin":true}],"has_more":false}"#),
            Reply::json(200, json!({"data": rows, "has_more": true, "last_id": "ag_over"}).to_string()),
        ],
    );
    let core = connected(transport);
    let catalog = block_on(core.creation_catalog()).unwrap();
    assert!(catalog.capabilities.agent_install);
    assert!(!catalog.agents.iter().any(|a| a.id == "ag_over"));
    assert_eq!(
        core.transport()
            .taken()
            .iter()
            .filter(|r| query_value(r, "scope").as_deref() == Some("user"))
            .count(),
        1
    );

    // Host deduplication, cycling cursor rejection, and malformed payload reporting.
    let transport = stub();
    let page = |last: &str| {
        Reply::json(
            200,
            format!(
                r#"{{"data":[{{"id":"ag_codex","name":"n","harness":"codex-native"}}],"has_more":true,"last_id":"{last}"}}"#
            ),
        )
    };
    transport.enqueue(
        "GET",
        "/v1/agents",
        vec![page("ag_1"), page("ag_2"), page("ag_1")],
    );
    transport.ok("/v1/hosts", r#"{"hosts":[{"host_id":"host_a","name":"A","status":"online"},{"host_id":"host_a","name":"Dup","status":"offline"},{"host_id":"","name":"Blank","status":"online"}]}"#);
    let core = connected(transport);
    assert_eq!(
        block_on(core.hosts())
            .unwrap()
            .iter()
            .map(|h| h.name.as_str())
            .collect::<Vec<_>>(),
        ["A"]
    );
    assert_eq!(
        block_on(core.creation_catalog()).unwrap_err(),
        SessionError::InvalidPagination
    );
    core.transport().ok("/v1/hosts", r#"{"nope":[]}"#);
    assert!(matches!(
        block_on(core.hosts()),
        Err(SessionError::MalformedResponse { .. })
    ));
}

#[test]
fn host_filesystem_pagination_probing_entries_and_worktrees() {
    let transport = stub();
    transport.load(&format!(
        "{CREATION}DirectoryPaginationUsesPathAndDoesNotOfferFiles.jsonl"
    ));
    let core = connected(transport);
    let workspaces = block_on(core.creation_workspaces("host_a")).unwrap();
    assert_eq!(
        workspaces
            .iter()
            .map(|w| w.path.as_str())
            .collect::<Vec<_>>(),
        ["/home/alpha", "/home/project"]
    );
    assert_eq!(
        query_value(core.transport().taken().last().unwrap(), "after").as_deref(),
        Some("/home/notes.txt")
    );

    let transport = stub();
    transport.ok("/v1/hosts/host_a/filesystem", r#"{"data":[{"name":".zshrc","path":"/Users/me/.zshrc","type":"file"},{"name":"src","path":"/Users/me/src","type":"directory"}],"has_more":false}"#);
    transport.ok(
        "/v1/hosts/host_a/filesystem/",
        r#"{"data":[{"name":"etc","path":"/etc","type":"directory"}],"has_more":false}"#,
    );
    transport.ok("/v1/hosts/host_a/filesystem/Users/me/my%20repo", r#"{"data":[{"name":"app","path":"/Users/me/my repo/app","type":"directory"}],"has_more":false}"#);
    transport.enqueue(
        "GET",
        "/v1/hosts/host_a/worktrees",
        vec![
            Reply::json(200, r#"{"object":"list","data":[{"path":"/r","branch":"main","is_main":true,"detached":false},{"path":"/r-wt","branch":null,"is_main":false,"detached":true}]}"#),
            Reply::json(400, r#"{"detail":"not a git repository"}"#),
        ],
    );
    let core = connected(transport);
    let home = block_on(core.host_directory("host_a", None)).unwrap();
    assert_eq!(
        (
            home.path.as_deref(),
            home.parent.as_deref(),
            home.directories.len()
        ),
        (Some("/Users/me"), Some("/Users"), 1)
    );
    let root = block_on(core.host_directory("host_a", Some("/"))).unwrap();
    assert_eq!(
        (root.path.as_deref(), root.parent.as_deref()),
        (Some("/"), None)
    );
    let nested = block_on(core.host_directory("host_a", Some("/Users/me/my repo/"))).unwrap();
    assert_eq!(nested.directories[0].name, "app");
    core.transport().ok(
        "/v1/hosts/host_a/filesystem",
        r#"{"data":[{"path":"/Users/me/first"}],"has_more":true}"#,
    );
    assert_eq!(
        block_on(core.probe_host_directory("host_a", None))
            .unwrap()
            .as_deref(),
        Some("/Users/me")
    );
    let entries = block_on(core.host_entries("host_a", "/Users/me/my repo/")).unwrap();
    assert!(entries[0].is_directory && entries[0].path == "/Users/me/my repo/app");
    for bad in ["relative", "/a?b", "/a%20b", "  "] {
        assert!(matches!(
            block_on(core.host_directory("host_a", Some(bad))),
            Err(SessionError::InvalidIdentifier { .. })
        ));
    }
    let worktrees = block_on(core.host_worktrees("host_a", "/r")).unwrap();
    assert_eq!(worktrees.len(), 2);
    assert!(worktrees[0].is_main && worktrees[1].branch.is_none());
    assert_eq!(
        block_on(core.host_worktrees("host_a", "/tmp")),
        Ok(Vec::new())
    );
}

#[test]
fn external_host_creation_contract_headers_and_defaults() {
    let core = connected(stub());
    let recorder = record(&core);
    let value = CreationSelection {
        model: Some("provider-model".into()),
        workspace: " /work/project ".into(),
        ..selection()
    };
    let receipt = block_on(core.create_session(&value, " Review ")).unwrap();
    assert_eq!(receipt.session_id, "conv_created");
    let writes = core.transport().writes();
    let expected = envelopes(&format!(
        "{CREATION}201PostsExactExternalHostContractWithoutInitialPrompt.json"
    ))[0]
        .body
        .clone();
    assert_eq!(Some(body_json(&writes[0])), expected);
    assert_eq!(header(&writes[0], "Content-Type"), Some("application/json"));
    assert_eq!(header(&writes[0], "Authorization"), None);
    assert_eq!(header(&writes[0], "X-Omnigent-Native-Browser-Relay"), None);
    assert_eq!(header(&writes[0], super::TIMEZONE_HEADER), None);
    assert!(
        !core
            .transport()
            .lines()
            .iter()
            .any(|l| l.ends_with("/events"))
    );
    assert!(recorder.take().iter().any(|e| matches!(
        e, ClientEvent::SessionsChanged { sessions } if sessions[0].id == "conv_created"
    )));

    // Defaults omit optional keys; relay mode and valid timezones attach headers while invalid ones drop.
    core.set_native_browser_relay(false);
    core.set_timezone(Some("America/Argentina/Buenos_Aires"));
    block_on(core.create_session(&selection(), " \n ")).unwrap();
    core.set_native_browser_relay(true);
    core.set_timezone(Some("Europe/Paris\r\nX-Other: 1"));
    block_on(core.create_session(&selection(), "")).unwrap();
    let writes = core.transport().writes();
    for key in [
        "model_override",
        "title",
        "initial_items",
        "harness_override",
        "terminal_launch_args",
    ] {
        assert!(body_json(&writes[1]).get(key).is_none(), "{key}");
    }
    assert_eq!(
        writes
            .iter()
            .map(|r| header(r, "X-Omnigent-Native-Browser-Relay"))
            .collect::<Vec<_>>(),
        [None, Some("trusted"), Some("on")]
    );
    assert_eq!(
        writes
            .iter()
            .map(|r| header(r, super::TIMEZONE_HEADER))
            .collect::<Vec<_>>(),
        [None, Some("America/Argentina/Buenos_Aires"), None]
    );
}

#[test]
#[allow(clippy::too_many_lines, reason = "consolidated scenario test")]
fn creation_options_validation_and_pre_post_revalidation() {
    let core = connected(stub());
    let full = CreationSelection {
        reasoning_effort: Some("high".into()),
        approval_mode: Some("full-access".into()),
        project_id: Some("proj_1".into()),
        git: Some(CreationGit {
            branch_name: " feature/x ".into(),
            base_branch: Some("main".into()),
            existing_worktree: false,
        }),
        ..selection()
    };
    block_on(core.create_session(&full, &"\u{1F600}".repeat(120))).unwrap();
    let body = body_json(&core.transport().writes()[0]);
    assert_eq!(body["reasoning_effort"], "high");
    assert_eq!(body["project_id"], "proj_1");
    assert_eq!(
        body["terminal_launch_args"],
        json!([
            "--sandbox",
            "danger-full-access",
            "--ask-for-approval",
            "never"
        ])
    );
    assert_eq!(
        body["git"],
        json!({"branch_name": "feature/x", "base_branch": "main"})
    );

    // Default approval mode omits args; existing_worktree drops base_branch; invalid inputs fail before POST.
    let existing = CreationSelection {
        approval_mode: Some("ask-for-approval".into()),
        git: Some(CreationGit {
            branch_name: "wt".into(),
            base_branch: Some("ignored".into()),
            existing_worktree: true,
        }),
        ..selection()
    };
    block_on(core.create_session(&existing, "")).unwrap();
    let body = body_json(&core.transport().writes()[1]);
    assert!(body.get("terminal_launch_args").is_none());
    assert_eq!(
        body["git"],
        json!({"branch_name": "wt", "existing_worktree": true})
    );

    assert!(matches!(
        block_on(core.create_session(
            &CreationSelection {
                project_id: Some("../x".into()),
                ..selection()
            },
            ""
        )),
        Err(SessionError::InvalidIdentifier { .. })
    ));
    for (sel, title) in [
        (
            CreationSelection {
                approval_mode: Some("bypassPermissions".into()),
                ..selection()
            },
            String::new(),
        ),
        (
            CreationSelection {
                git: Some(CreationGit {
                    branch_name: "bad name".into(),
                    ..CreationGit::default()
                }),
                ..selection()
            },
            String::new(),
        ),
        (selection(), "\u{1F600}".repeat(121)),
    ] {
        assert!(matches!(
            block_on(core.create_session(&sel, &title)),
            Err(SessionError::Creation(CreationError::Unavailable(_)))
        ));
    }
    assert_eq!(posts(core.transport()), 2);
}

#[test]
fn readiness_and_model_revalidation_before_post() {
    // Readiness and model availability are revalidated right before POST; timed-out probe warns but posts.
    let transport = stub();
    transport.load(&format!(
        "{CREATION}UnadvertisedModelBlocksPostButDefaultNeedsNoModelCatalog.json"
    ));
    let core = connected(transport);
    assert!(matches!(
        block_on(core.create_session(
            &CreationSelection {
                model: Some("provider-model".into()),
                ..selection()
            },
            ""
        )),
        Err(SessionError::Creation(CreationError::Unavailable(_)))
    ));
    assert_eq!(posts(core.transport()), 0);
    core.transport().respond(
        Some("GET"),
        "/v1/hosts",
        None,
        Reply::json(200, json!({"hosts": [{"host_id": "host_a", "name": "Mac", "status": "online", "configured_harnesses": {"codex-native": "cli-unresponsive"}}]}).to_string()),
    );
    let catalog = block_on(core.creation_catalog()).unwrap();
    assert!(
        catalog.unavailable_reason("ag_codex", "host_a").is_none()
            && catalog.readiness_warning("ag_codex", "host_a").is_some()
    );
    assert!(block_on(core.create_session(&selection(), "")).is_ok());
}

#[test]
fn creation_failures_uncertainty_auth_and_hydration_resilience() {
    // Uncertain writes (all 11 transport/5xx cases) are never retried automatically.
    let cases = envelopes(&format!(
        "{CREATION}UncertainWritesAreNeverAutomaticallyRetried.jsonl"
    ));
    assert_eq!(cases.len(), 11);
    for case in cases {
        let transport = stub();
        transport.enqueue("POST", "/v1/sessions", vec![case.reply.clone()]);
        let core = connected(transport);
        assert_eq!(
            block_on(core.create_session(&selection(), "")),
            Err(SessionError::Creation(CreationError::Uncertain))
        );
        assert_eq!(posts(core.transport()), 1);
    }

    // Disconnect while POST is in flight is uncertain.
    let transport = stub();
    let gate = transport.gate("POST", "/v1/sessions");
    let core = connected(transport);
    let chosen = selection();
    let mut creating = pin!(core.create_session(&chosen, ""));
    assert!(still_pending(creating.as_mut()));
    core.disconnect();
    gate.open();
    assert_eq!(
        block_on(creating).unwrap_err(),
        SessionError::Creation(CreationError::Uncertain)
    );

    // Validation rejection surfaces server detail; 401 disconnects; unknown snapshot still keeps created ID.
    let transport = stub();
    transport.load(&format!(
        "{CREATION}ValidationRejectionProvidesServerExplanation.json"
    ));
    let core = connected(transport);
    assert_eq!(
        block_on(core.create_session(&selection(), "")),
        Err(SessionError::Creation(CreationError::Rejected {
            status: 400,
            message: "workspace does not exist".into()
        }))
    );

    let transport = stub();
    transport.respond(Some("POST"), "/v1/sessions", None, Reply::json(401, "{}"));
    let core = connected(transport);
    assert_eq!(
        block_on(core.create_session(&selection(), "")),
        Err(SessionError::Unauthorized { reason: None })
    );
    assert!(!core.is_connected());

    let transport = stub();
    transport.load(&format!(
        "{CREATION}AcceptedIDSurvivesUnknownSnapshotShapeAndFailedHydration.json"
    ));
    let core = connected(transport);
    let receipt = block_on(core.create_session(&selection(), "")).unwrap();
    assert_eq!(
        (receipt.session_id.as_str(), receipt.summary),
        ("conv_created", None)
    );
    assert!(block_on(core.conversation_snapshot(&receipt.session_id)).is_err());
}

#[test]
fn create_and_send_never_duplicates_session_and_supports_pre_registration_first_send() {
    let transport = stub();
    transport.respond(
        Some("POST"),
        "/v1/sessions/conv_created/events",
        None,
        Reply::json(500, "{}"),
    );
    let core = connected(transport);
    let created = block_on(core.create_session_and_send(&selection(), "", "First")).unwrap();
    assert_eq!(created.receipt.session_id, "conv_created");
    assert!(matches!(
        created.first_message,
        FirstMessage::Failed(SessionError::DeliveryUncertain { .. })
    ));
    assert_eq!(core.acknowledge_uncertain_send("conv_created"), Ok(true));
    core.transport().respond(
        Some("POST"),
        "/v1/sessions/conv_created/events",
        None,
        Reply::json(202, r#"{"queued":true,"item_id":"item_1"}"#),
    );
    core.set_live_session("conv_created", true);
    let sent = block_on(core.send_message("conv_created", "First")).unwrap();
    assert_eq!(sent.submission.item_id.as_deref(), Some("item_1"));
    assert_eq!(
        core.transport()
            .lines()
            .iter()
            .filter(|l| *l == "POST /v1/sessions")
            .count(),
        1
    );

    // Happy-path create_session_and_send posts create then events directly without reading session.
    let transport = stub();
    transport.respond(
        Some("POST"),
        "/v1/sessions/conv_created/events",
        None,
        Reply::json(202, r#"{"queued":true,"item_id":"item_1"}"#),
    );
    let core = connected(transport);
    let created = block_on(core.create_session_and_send(&selection(), "", "First")).unwrap();
    assert!(
        matches!(created.first_message, FirstMessage::Sent(s) if s.submission.item_id.as_deref() == Some("item_1"))
    );
    let lines = core.transport().lines();
    assert_eq!(
        lines[lines.len() - 2..],
        ["POST /v1/sessions", "POST /v1/sessions/conv_created/events"]
    );

    // Sandbox first message goes out once before runner registration, then refuses further sends without a host.
    let transport = stub();
    with_agent_install(&transport);
    let core = connected(transport);
    let session = block_on(core.create_sandbox_session(&selection(), &sandbox(&[]), ""))
        .unwrap()
        .session_id;
    cache_row(
        &core,
        &format!(
            r#"{{"id":"{session}","status":"idle","created_at":1,"permission_level":4,"harness":"codex-native","runner_id":null,"runner_online":false,"host_id":null}}"#
        ),
    );
    core.transport().ok(
        &format!("/v1/sessions/{session}/events"),
        r#"{"queued":true}"#,
    );
    assert!(
        block_on(core.send_first_message(&session, "first words"))
            .unwrap()
            .submission
            .queued
    );
    assert!(matches!(
        block_on(core.send_first_message(&session, "again")),
        Err(SessionError::ExecutionUnavailable { .. })
    ));
}

#[test]
fn new_session_row_pinning_and_optimistic_first_message_title() {
    // First-message title trimming, attachment marker stripping, and 60-char truncation.
    assert_eq!(
        first_message_title("  Fix   the\n build\t now "),
        Some("Fix the build now".to_owned())
    );
    assert_eq!(first_message_title("[Attached: a.png]"), None);
    assert_eq!(
        first_message_title("[Attached file: notes.txt]\nlook at this"),
        Some("look at this".to_owned())
    );
    assert_eq!(
        first_message_title("[Attached: ]"),
        Some("[Attached: ]".to_owned())
    );
    let long = format!("{} {}", "\u{e9}".repeat(58), "tail of the message");
    assert_eq!(
        first_message_title(&long),
        Some(format!("{}\u{2026}", "\u{e9}".repeat(58)))
    );

    // Stale list page keeps newly created session pinned until server lists it and later removes it.
    let core = connected(stub());
    let session = block_on(core.create_session(&selection(), ""))
        .unwrap()
        .session_id;
    let row = |id: &str, title: &str| {
        format!(r#"{{"id":"{id}","status":"idle","created_at":1,"permission_level":4{title}}}"#)
    };
    cache_row(&core, &row(&session, ""));
    let page = |ids: &[&str]| {
        format!(
            r#"{{"object":"list","data":[{}],"has_more":false}}"#,
            ids.iter()
                .map(|id| row(id, ""))
                .collect::<Vec<_>>()
                .join(",")
        )
    };
    let listed = |c: &ClientCore<RouteTransport>| {
        block_on(c.session_page(None, 50))
            .unwrap()
            .sessions
            .into_iter()
            .map(|r| r.id)
            .collect::<Vec<_>>()
    };
    core.transport().ok("/v1/sessions", page(&["conv_other"]));
    assert_eq!(listed(&core), [session.as_str(), "conv_other"]);
    core.transport()
        .ok("/v1/sessions", page(&[&session, "conv_other"]));
    assert_eq!(listed(&core), [session.as_str(), "conv_other"]);
    core.transport().ok("/v1/sessions", page(&["conv_other"]));
    assert_eq!(listed(&core), ["conv_other"]);

    // First message optimistically titles a newly created session until the server sends a real title.
    let core = connected(stub());
    let session = block_on(core.create_session(&selection(), ""))
        .unwrap()
        .session_id;
    cache_row(&core, &row(&session, ""));
    core.transport().ok(
        &format!("/v1/sessions/{session}/events"),
        r#"{"queued":true}"#,
    );
    let recorder = record(&core);
    block_on(core.send_first_message(&session, "Fix the\nflaky build")).unwrap();
    assert_eq!(
        core.cached_summary(&session).unwrap().title,
        "Fix the flaky build"
    );
    assert!(recorder.take().iter().any(|e| matches!(e, ClientEvent::SessionsChanged { sessions } if sessions.iter().any(|r| r.title == "Fix the flaky build"))));
    cache_row(&core, &row(&session, ""));
    assert_eq!(
        core.cached_summary(&session).unwrap().title,
        "Fix the flaky build"
    );
    cache_row(&core, &row(&session, r#","title":"Build fix""#));
    assert_eq!(core.cached_summary(&session).unwrap().title, "Build fix");
    cache_row(&core, &row(&session, ""));
    assert_eq!(
        core.cached_summary(&session).unwrap().title,
        "Untitled session"
    );
}

#[test]
#[allow(clippy::too_many_lines, reason = "consolidated scenario test")]
fn sandbox_creation_contract_provider_capabilities_and_validation() {
    let transport = stub();
    with_agent_install(&transport);
    let core = connected(transport);
    let filed = CreationSelection {
        project_id: Some("proj_1".into()),
        ..selection()
    };
    let receipt = block_on(core.create_sandbox_session(
        &filed,
        &sandbox(&["https://github.com/example/repo#main"]),
        " Scratch ",
    ))
    .unwrap();
    assert_eq!(receipt.session_id, "conv_created");
    let body = body_json(&core.transport().writes()[0]);
    assert_eq!(
        (
            &body["agent_id"],
            &body["host_type"],
            &body["title"],
            &body["project_id"]
        ),
        (
            &json!("ag_codex"),
            &json!("managed"),
            &json!("Scratch"),
            &json!("proj_1")
        )
    );
    assert_eq!(
        body["workspaces"],
        json!(["https://github.com/example/repo#main"])
    );
    assert!(body.get("host_id").is_none() && body.get("sandbox_provider").is_none());

    // Multi-repo provider, profile revision, server-requested host_id, effort & bypass label.
    let transport = stub();
    transport.ok(
        "/v1/info",
        r#"{"single_user":true,"accounts_enabled":false,"managed_sandboxes_enabled":true,
            "sandbox_provider":"modal","sandbox_providers":["modal","agent_sandbox"],
            "sandbox_provider_capabilities":{"agent_sandbox":{"multi_repo":true}},
            "request_managed_sandbox_host_id":true}"#,
    );
    let core = connected(transport);
    let target = SandboxTarget {
        provider: Some("agent_sandbox".into()),
        profile: Some(("prof_1".into(), "rev_2".into())),
        ..sandbox(&["https://github.com/o/a", "git@github.com:o/b.git#dev"])
    };
    let codex = CreationSelection {
        reasoning_effort: Some("high".into()),
        approval_mode: Some("bypass".into()),
        ..selection()
    };
    block_on(core.create_sandbox_session(&codex, &target, "")).unwrap();
    let body = body_json(&core.transport().writes()[0]);
    assert_eq!(body["sandbox_provider"], "agent_sandbox");
    assert_eq!(
        (
            &body["sandbox_profile_id"],
            &body["sandbox_profile_revision"],
            &body["host_id"]
        ),
        (
            &json!("prof_1"),
            &json!("rev_2"),
            &json!("0123456789abcdef0123456789abcdef")
        )
    );
    assert_eq!(body["labels"]["omnigent.codex_native.bypass_sandbox"], "1");
    assert!(body.get("terminal_launch_args").is_none());

    // Refusals: unknown agent, multi-repo on single-repo default, unknown provider, userinfo URL.
    for (sel, tgt) in [
        (
            CreationSelection {
                agent_id: "ag_missing".into(),
                ..selection()
            },
            sandbox(&[]),
        ),
        (
            selection(),
            SandboxTarget {
                provider: None,
                ..target.clone()
            },
        ),
        (
            selection(),
            SandboxTarget {
                provider: Some("docker".into()),
                ..target
            },
        ),
        (selection(), sandbox(&["https://user@github.com/o/a"])),
    ] {
        assert!(matches!(
            block_on(core.create_sandbox_session(&sel, &tgt, "")),
            Err(SessionError::Creation(CreationError::Unavailable(_)))
        ));
    }
    assert_eq!(posts(core.transport()), 1);
}

#[test]
#[allow(clippy::too_many_lines, reason = "consolidated scenario test")]
fn sandbox_model_preview_pins_configuration_revision_and_handles_refusals() {
    let core = previewing_sandboxes();
    let with_model = |m: &str| CreationSelection {
        model: Some(m.into()),
        ..selection()
    };
    block_on(core.create_sandbox_session(&with_model("provider-model"), &sandbox(&[]), ""))
        .unwrap();
    assert_eq!(
        body_json(&core.transport().writes()[0])["inference_configuration_revision"],
        "cfg_7"
    );
    assert!(matches!(
        block_on(core.create_sandbox_session(&with_model("retired"), &sandbox(&[]), "")),
        Err(SessionError::Creation(CreationError::Unavailable(t))) if t.contains("Choose a model again")
    ));
    // 404 preview route omits revision and delegates model validation to the server.
    core.transport().respond(
        None,
        PREVIEW,
        None,
        Reply::json(404, r#"{"detail":"Not Found"}"#),
    );
    block_on(core.create_sandbox_session(&with_model("retired"), &sandbox(&[]), "")).unwrap();
    assert!(
        core.transport()
            .write_bodies()
            .pop()
            .unwrap()
            .get("inference_configuration_revision")
            .is_none()
    );

    // Server refusal messages (409 structured/string, 403) propagate verbatim.
    for (status, body, words) in [
        (
            409,
            r#"{"detail":{"code":"inference_configuration_changed","message":"Harness configuration changed. Refresh the model choices."}}"#,
            "Refresh the model choices.",
        ),
        (
            403,
            r#"{"detail":"Sandbox profile access denied"}"#,
            "access denied",
        ),
    ] {
        core.transport().respond(
            Some("POST"),
            "/v1/sessions",
            None,
            Reply::json(status, body),
        );
        assert!(matches!(
            block_on(core.create_sandbox_session(&selection(), &sandbox(&[]), "")),
            Err(SessionError::Creation(CreationError::Rejected { status: got, message })) if got == status && message.contains(words)
        ));
    }

    // Preview statuses, hidden/duplicate filtering, and capability classification.
    let path = "/v1/sandbox-providers/modal/harnesses/claude-native/model-options";
    for (body, status, configured, error, count) in [
        (
            r#"{"configured":true,"status":"ready","models":[{"id":"a","model":"a"},{"id":"q","model":"q","hidden":true}]}"#,
            SandboxModelStatus::Ready,
            true,
            None,
            1,
        ),
        (
            r#"{"configured":false,"status":"unsupported","error":"  No route  ","models":[]}"#,
            SandboxModelStatus::Unsupported,
            false,
            Some("No route"),
            0,
        ),
        (
            r#"{"configured":true,"status":"unavailable","error":"","models":[{"id":"a","model":"a"}]}"#,
            SandboxModelStatus::Unavailable,
            true,
            None,
            0,
        ),
        (
            r#"{"models":[]}"#,
            SandboxModelStatus::Empty,
            false,
            None,
            0,
        ),
    ] {
        let t = RouteTransport::local();
        t.ok(path, body);
        let p = block_on(connected(t).sandbox_model_preview("modal", "claude-native", "ag_claude"))
            .unwrap();
        assert_eq!(
            (p.status, p.configured, p.error.as_deref(), p.models.len()),
            (status, configured, error, count)
        );
    }
    let caps = CreationCapabilities::from_value(&json!({"sandbox_provider_capabilities": {
        "modal": {"default_models": true}, "gateway": {"default_models": true, "inference_models": true}, "e2b": {"multi_repo": true}
    }})).unwrap();
    assert_eq!(
        (caps.default_model_providers, caps.multi_repo_providers),
        (vec!["modal".to_owned()], vec!["e2b".to_owned()])
    );
}
