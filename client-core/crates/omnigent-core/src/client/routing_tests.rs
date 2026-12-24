//! Replica routing over a Databricks workspace connection: routing keys, keyless re-addressing
//! after `wrong_replica`, ancestor host resolution, and paired-workspace header stripping.

use futures::executor::block_on;

use super::test_support::{Reply, RouteTransport, core, header, path_of, query_value};
use super::{SLICE_KEY_HEADER, SessionError};
use crate::auth::SecretString;
use crate::auth::endpoint::ServerEndpoint;
use crate::auth::testing::WORKSPACE_DOMAIN;

const MOUNT: &str = "/api/2.0/omnigent";
const WRONG_REPLICA: &str =
    r#"{"error":{"code":"wrong_replica","message":"host shell inventory is on another replica"}}"#;
const SUB_AGENT_SNAPSHOT: &str = r#"{"id":"conv_child","agent_id":"ag_1","agent_name":"codex-native-parent","status":"idle","created_at":1794446599,"updated_at":1794446599,"title":"worker","labels":{"omnigent.wrapper":"codex-native-ui-subagent"},"runner_id":"runner_1","host_id":null,"items":[],"kind":"sub_agent","parent_session_id":"conv_a","root_conversation_id":"conv_a","harness":"claude-sdk","pending_elicitations":[],"archived":false,"todos":[],"model_options":[]}"#;
const SIDE_CHAT_SNAPSHOT: &str = r#"{"id":"conv_side","agent_id":"ag_1","agent_name":"codex-native-parent","status":"idle","created_at":1794446604,"updated_at":1794446604,"title":"Side chat","labels":{"omnigent.side_chat":"1","omnigent.side_chat.source_id":"conv_a"},"runner_id":"runner_1","host_id":null,"items":[],"kind":"default","parent_session_id":null,"root_conversation_id":"conv_side","harness":"claude-sdk","pending_elicitations":[],"archived":false,"todos":[],"model_options":[],"side_chat_parent_id":"conv_a"}"#;

fn workspace(transport: RouteTransport) -> super::ClientCore<RouteTransport> {
    let core = core(transport);
    block_on(core.connect(
        ServerEndpoint::new(&format!("https://dbc-1.cloud.{WORKSPACE_DOMAIN}{MOUNT}")).unwrap(),
        Some(SecretString::new("token")),
        None,
    ))
    .unwrap();
    core
}

fn listed(transport: &RouteTransport) {
    transport.ok(
        &format!("{MOUNT}/v1/sessions"),
        r#"{"object":"list","data":[
            {"id":"conv_a","status":"idle","created_at":1,"host_id":"host_a"},
            {"id":"conv_b","status":"idle","created_at":2,"host_id":"host_a"}
        ],"has_more":false}"#,
    );
}

fn keys(transport: &RouteTransport, path: &str) -> Vec<Option<String>> {
    transport
        .taken()
        .iter()
        .filter(|request| path_of(request) == path)
        .map(|request| header(request, SLICE_KEY_HEADER).map(str::to_owned))
        .collect()
}

#[test]
fn sandbox_hosts_require_owned_managed_host() {
    let transport = RouteTransport::with_prefix(MOUNT, false);
    transport.ok(
        &format!("{MOUNT}/v1/hosts"),
        r#"{"hosts":[
            {"host_id":"live","status":"online","name":"omnigent-example-12","sandbox_provider":"example"},
            {"host_id":"idle","status":"offline","name":"omnigent-example-34","sandbox_provider":"example"},
            {"host_id":"other","status":"online","name":"omnigent-example-56"},
            {"host_id":"invalid","status":"online","name":"--help","sandbox_provider":"example"}
        ]}"#,
    );
    for (id, fields) in [
        ("active", r#""host_id":"live","permission_level":4"#),
        (
            "asleep",
            r#""host_id":"idle","permission_level":4,"host_online":false"#,
        ),
        ("shared", r#""host_id":"live","permission_level":3"#),
        (
            "archived",
            r#""host_id":"idle","permission_level":4,"archived":true"#,
        ),
    ] {
        transport.ok(
            &format!("{MOUNT}/v1/sessions/{id}"),
            format!(r#"{{"id":"{id}",{fields}}}"#),
        );
    }
    let core = workspace(transport);
    let account = core.connected_server().unwrap().scope.account_id();
    assert_eq!(
        block_on(core.sandbox_chrome_host_ids("example")).unwrap(),
        ["live"]
    );
    assert_eq!(
        block_on(core.sandbox_chrome_host("active", &account, "example"))
            .unwrap()
            .as_deref(),
        Some("omnigent-example-12")
    );
    assert_eq!(
        block_on(core.sandbox_chrome_host("asleep", &account, "example")).unwrap(),
        None
    );
    assert_eq!(
        block_on(core.sandbox_chrome_host("shared", &account, "example")).unwrap(),
        None
    );
    assert_eq!(
        block_on(core.sandbox_runtime_host("asleep", &account, "idle", "example"))
            .unwrap()
            .as_deref(),
        Some("omnigent-example-34")
    );
    assert_eq!(
        block_on(core.sandbox_runtime_host("archived", &account, "idle", "example")).unwrap(),
        None
    );
    assert_eq!(
        block_on(core.sandbox_chrome_host("active", "other", "example")),
        Err(SessionError::NotConnected)
    );
}

#[test]
fn session_requests_carry_host_key_and_modal_key_only_on_workspace_servers() {
    let transport = RouteTransport::with_prefix(MOUNT, false);
    listed(&transport);
    transport.ok(
        &format!("{MOUNT}/v1/sessions/conv_a/agent"),
        r#"{"terminals":["bash"]}"#,
    );
    let core = workspace(transport);
    block_on(core.sessions()).unwrap();
    assert_eq!(
        block_on(core.declared_terminal_names("conv_a")).unwrap(),
        Some(vec!["bash".to_owned()])
    );
    block_on(core.sessions()).unwrap();

    assert_eq!(
        keys(
            &core.transport,
            &format!("{MOUNT}/v1/sessions/conv_a/agent")
        ),
        [Some("host_a".to_owned())]
    );
    assert_eq!(
        keys(&core.transport, &format!("{MOUNT}/v1/sessions")),
        [None, Some("host_a".to_owned())]
    );
    assert_eq!(
        core.slice_key("/v1/sessions/conv_b/stream").as_deref(),
        Some("host_a")
    );
    assert_eq!(core.modal_slice_key().as_deref(), Some("host_a"));

    let local = super::test_support::connected(RouteTransport::local());
    assert_eq!(local.slice_key("/v1/sessions/conv_a/stream"), None);
    assert_eq!(local.modal_slice_key(), None);
}

#[test]
fn wrong_replica_demotes_to_keyless_and_restores_key_after_keyless_refusal() {
    let transport = RouteTransport::with_prefix(MOUNT, false);
    listed(&transport);
    let agent = format!("{MOUNT}/v1/sessions/conv_a/agent");
    let ok = Reply::json(200, r#"{"terminals":["bash"]}"#);
    transport.enqueue(
        "GET",
        &agent,
        vec![
            Reply::json(400, WRONG_REPLICA),
            ok.clone(),
            Reply::json(400, WRONG_REPLICA),
            ok,
        ],
    );
    let other = format!("{MOUNT}/v1/sessions/conv_b/agent");
    transport.respond(
        None,
        &other,
        None,
        Reply::json(400, r#"{"error":{"code":"runner_unavailable"}}"#),
    );
    let core = workspace(transport);
    block_on(core.sessions()).unwrap();

    block_on(core.declared_terminal_names("conv_a")).unwrap();
    assert_eq!(core.slice_key("/v1/sessions/conv_a/stream"), None);
    assert!(block_on(core.declared_terminal_names("conv_a")).is_err());
    block_on(core.declared_terminal_names("conv_a")).unwrap();
    assert_eq!(
        keys(&core.transport, &agent),
        [
            Some("host_a".to_owned()),
            None,
            None,
            Some("host_a".to_owned())
        ]
    );

    // Non-wrong_replica 400 is not retried.
    assert!(matches!(
        block_on(core.declared_terminal_names("conv_b")),
        Err(SessionError::HttpStatus { status: 400 })
    ));
    assert_eq!(keys(&core.transport, &other).len(), 1);
}

#[test]
fn unknown_session_learns_host_via_lookup_refusal_or_ancestor_chain() {
    let transport = RouteTransport::with_prefix(MOUNT, false);
    listed(&transport);
    let child_agent = format!("{MOUNT}/v1/sessions/conv_child/agent");
    transport.ok(&child_agent, r#"{"terminals":[]}"#);
    transport.ok(
        &format!("{MOUNT}/v1/sessions/conv_child"),
        r#"{"id":"conv_child","status":"idle","created_at":3,"host_id":null,"parent_session_id":"conv_mid"}"#,
    );
    transport.ok(
        &format!("{MOUNT}/v1/sessions/conv_mid"),
        r#"{"id":"conv_mid","status":"idle","created_at":2,"parent_session_id":"conv_root"}"#,
    );
    transport.ok(
        &format!("{MOUNT}/v1/sessions/conv_root"),
        r#"{"id":"conv_root","status":"idle","created_at":1,"host_id":"host_r"}"#,
    );
    // Late-bound host learned after refusal.
    let late = format!("{MOUNT}/v1/sessions/conv_late/agent");
    transport.enqueue(
        "GET",
        &late,
        vec![
            Reply::json(200, r#"{"terminals":[]}"#),
            Reply::json(400, WRONG_REPLICA),
            Reply::json(200, r#"{"terminals":["bash"]}"#),
        ],
    );
    transport.enqueue(
        "GET",
        &format!("{MOUNT}/v1/sessions/conv_late"),
        vec![
            Reply::json(
                200,
                r#"{"id":"conv_late","status":"idle","created_at":3,"host_id":null}"#,
            ),
            Reply::json(
                200,
                r#"{"id":"conv_late","status":"idle","created_at":3,"host_id":"host_n"}"#,
            ),
        ],
    );
    // Cycle terminates without re-addressing.
    transport.respond(
        None,
        &format!("{MOUNT}/v1/sessions/conv_loop/agent"),
        None,
        Reply::json(400, WRONG_REPLICA),
    );
    transport.ok(
        &format!("{MOUNT}/v1/sessions/conv_loop"),
        r#"{"id":"conv_loop","status":"idle","created_at":1,"parent_session_id":"conv_loop"}"#,
    );

    let core = workspace(transport);
    block_on(core.sessions()).unwrap();
    block_on(core.declared_terminal_names("conv_child")).unwrap();
    assert_eq!(
        keys(&core.transport, &child_agent),
        [Some("host_r".to_owned())]
    );

    block_on(core.declared_terminal_names("conv_late")).unwrap();
    assert_eq!(
        block_on(core.declared_terminal_names("conv_late")).unwrap(),
        Some(vec!["bash".to_owned()])
    );
    assert_eq!(
        keys(&core.transport, &late),
        [None, None, Some("host_n".to_owned())]
    );
    assert!(block_on(core.declared_terminal_names("conv_loop")).is_err());
}

#[test]
fn sub_agent_upload_workspace_and_decision_inherit_parent_replica() {
    use crate::attachments::UploadFile;

    let transport = RouteTransport::with_prefix(MOUNT, false);
    listed(&transport);
    let child = format!("{MOUNT}/v1/sessions/conv_child");
    let files = format!("{child}/resources/files");
    let changes = format!("{child}/resources/environments/default/changes");
    let resolve = format!("{child}/elicitations/ask1/resolve");
    transport.ok(&child, SUB_AGENT_SNAPSHOT);
    transport.respond(
        Some("POST"),
        &files,
        None,
        Reply::json(201, r#"{"id":"file_1","session_id":"conv_child"}"#),
    );
    transport.ok(&changes, r#"{"object":"list","data":[]}"#);
    transport.ok(
        &format!("{MOUNT}/v1/sessions/conv_a"),
        r#"{"id":"conv_a","status":"running","created_at":1,"host_id":"host_a","permission_level":4,"pending_elicitations":[{"elicitation_id":"ask1","params":{"target_session_id":"conv_child","message":"Approve?"}}]}"#,
    );
    transport.respond(
        Some("POST"),
        &resolve,
        None,
        Reply::json(200, r#"{"queued":false}"#),
    );

    let core = workspace(transport);
    block_on(core.sessions()).unwrap();
    // Decision mirrored on parent routes directly to parent's host without fetching child.
    block_on(core.resolve_decision(
        "conv_a",
        "ask1",
        &crate::decisions::DecisionResponse::Approve,
    ))
    .unwrap();
    assert_eq!(keys(&core.transport, &resolve), [Some("host_a".to_owned())]);

    let file = UploadFile::new("notes.txt", Some("text/plain"), b"notes".to_vec()).unwrap();
    let item = core.add_attachment("conv_child", file).unwrap();
    block_on(core.upload_first_attachment("conv_child", item, "fixture")).unwrap();
    assert_eq!(keys(&core.transport, &files), [Some("host_a".to_owned())]);
    block_on(core.workspace_changes("conv_child", "default")).unwrap();
    assert_eq!(keys(&core.transport, &changes), [Some("host_a".to_owned())]);
}

#[test]
fn stream_host_resolution_events_side_chat_and_refusal_flip() {
    let transport = RouteTransport::with_prefix(MOUNT, false);
    listed(&transport);
    transport.ok(
        &format!("{MOUNT}/v1/sessions/conv_side"),
        SIDE_CHAT_SNAPSHOT,
    );
    let core = workspace(transport);
    block_on(core.sessions()).unwrap();

    // Stream event teaches child's host without a lookup.
    let before = core.transport.taken().len();
    let event = crate::reducer::decode_event(
        serde_json::json!({"type": "session.created", "conversation_id": "conv_a", "child_session_id": "conv_live"}),
        "conv_a",
    )
    .unwrap()
    .unwrap();
    core.record_stream_event("conv_a", &event);
    assert!(!core.stream_needs_host("conv_live"));
    assert_eq!(
        core.slice_key("/v1/sessions/conv_live/stream").as_deref(),
        Some("host_a")
    );
    assert_eq!(core.transport.taken().len(), before);

    // Side chat resolves via its source session; refusal toggles keyed <-> keyless.
    assert!(core.stream_needs_host("conv_side"));
    assert!(block_on(core.resolve_session_host("conv_side")));
    assert_eq!(
        core.slice_key("/v1/sessions/conv_side/stream").as_deref(),
        Some("host_a")
    );
    core.stream_refused("/v1/sessions/conv_side/stream", true);
    assert_eq!(core.slice_key("/v1/sessions/conv_side/stream"), None);
    core.stream_refused("/v1/sessions/conv_side/stream", false);
    assert_eq!(
        core.slice_key("/v1/sessions/conv_side/stream").as_deref(),
        Some("host_a")
    );
}

#[test]
fn paired_workspace_routing_strips_client_headers_and_keys_by_transport() {
    use crate::http::{HttpHeader, HttpRequest};
    use crate::paired_workspace::PairedRequestKind::{EventStream, Http, WebSocket};

    let transport = RouteTransport::with_prefix(MOUNT, false);
    listed(&transport);
    let core = core(transport);
    let base = format!("https://dbc-1.cloud.{WORKSPACE_DOMAIN}{MOUNT}");
    block_on(core.connect(
        ServerEndpoint::new(&format!("{base}?o=123")).unwrap(),
        Some(SecretString::new("token")),
        None,
    ))
    .unwrap();
    block_on(core.sessions()).unwrap();
    let account = core.connected_server().unwrap().scope.account_id();
    let generation = core.paired_workspace_generation(&account).unwrap();
    let socket_root = base.replacen("https:", "wss:", 1);

    for (kind, root, path, key) in [
        (Http, &base, "/v1/sessions/conv_a/items", Some("host_a")),
        (
            EventStream,
            &base,
            "/v1/sessions/conv_b/stream",
            Some("host_a"),
        ),
        (
            WebSocket,
            &socket_root,
            "/v1/sessions/updates",
            Some("host_a"),
        ),
        (
            WebSocket,
            &socket_root,
            "/v1/sessions/unknown/resources/terminals/term_a/attach",
            None,
        ),
    ] {
        let request = HttpRequest {
            url: format!("{root}{path}?omnigent_slice_key=from_phone"),
            method: "GET".into(),
            body: None,
            headers: [SLICE_KEY_HEADER, "X-Databricks-Org-Id", "X-Forwarded-Host"]
                .into_iter()
                .map(|name| HttpHeader::new(name, "from_phone"))
                .collect(),
        };
        let upstream = core
            .prepare_paired_workspace_request(&account, generation, kind, request)
            .unwrap();
        if kind == WebSocket {
            assert_eq!(
                query_value(&upstream, super::SLICE_KEY_QUERY).as_deref(),
                key
            );
            assert!(header(&upstream, SLICE_KEY_HEADER).is_none());
        } else {
            assert_eq!(header(&upstream, SLICE_KEY_HEADER), key);
            assert!(query_value(&upstream, super::SLICE_KEY_QUERY).is_none());
        }
        assert_eq!(
            header(&upstream, crate::auth::endpoint::DATABRICKS_ORG_HEADER),
            Some("123")
        );
        assert!(upstream.headers.iter().all(|h| h.value != "from_phone"));
    }
}
