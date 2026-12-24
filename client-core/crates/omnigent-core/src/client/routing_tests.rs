//! Replica routing over a Databricks workspace connection: routing keys, keyless re-addressing
//! after `wrong_replica`, ancestor host resolution, and paired-workspace header stripping.

use super::SessionError::{HttpStatus, NotConnected};
use super::test_support::{
    RouteTransport, connected, core, header, json_str, path_of, query_value, run,
};
use super::{ClientCore, SLICE_KEY_HEADER, SLICE_KEY_QUERY};
use crate::attachments::UploadFile;
use crate::auth::SecretString;
use crate::auth::endpoint::{DATABRICKS_ORG_HEADER, ServerEndpoint};
use crate::auth::testing::WORKSPACE_DOMAIN;
use crate::decisions::DecisionResponse;
use crate::http::{HttpHeader, HttpRequest};
use crate::paired_workspace::PairedRequestKind::{EventStream, Http, WebSocket};

const MOUNT: &str = "/api/2.0/omnigent";
const WRONG_REPLICA: &str =
    r#"{"error":{"code":"wrong_replica","message":"host shell inventory is on another replica"}}"#;
const SUB_AGENT_SNAPSHOT: &str = r#"{"id":"conv_child","agent_id":"ag_1","agent_name":"codex-native-parent","status":"idle","created_at":1794446599,"updated_at":1794446599,"title":"worker","labels":{"omnigent.wrapper":"codex-native-ui-subagent"},"runner_id":"runner_1","host_id":null,"items":[],"kind":"sub_agent","parent_session_id":"conv_a","root_conversation_id":"conv_a","harness":"claude-sdk","pending_elicitations":[],"archived":false,"todos":[],"model_options":[]}"#;
const SIDE_CHAT_SNAPSHOT: &str = r#"{"id":"conv_side","agent_id":"ag_1","agent_name":"codex-native-parent","status":"idle","created_at":1794446604,"updated_at":1794446604,"title":"Side chat","labels":{"omnigent.side_chat":"1","omnigent.side_chat.source_id":"conv_a"},"runner_id":"runner_1","host_id":null,"items":[],"kind":"default","parent_session_id":null,"root_conversation_id":"conv_side","harness":"claude-sdk","pending_elicitations":[],"archived":false,"todos":[],"model_options":[],"side_chat_parent_id":"conv_a"}"#;

fn url(path: &str) -> String {
    format!("{MOUNT}/v1/{path}")
}

fn workspace(http: RouteTransport) -> ClientCore<RouteTransport> {
    let client = core(http);
    let base = format!("https://dbc-1.cloud.{WORKSPACE_DOMAIN}{MOUNT}");
    let ep = ServerEndpoint::new(&base).unwrap();
    run(client.connect(ep, Some(SecretString::new("token")), None)).unwrap();
    client
}

fn listed(http: &RouteTransport) {
    let list = r#"{"object":"list","data":[{"id":"conv_a","status":"idle","created_at":1,"host_id":"host_a"},{"id":"conv_b","status":"idle","created_at":2,"host_id":"host_a"}],"has_more":false}"#;
    http.ok(&url("sessions"), list);
}

fn keys(http: &RouteTransport, path: &str) -> String {
    let reqs = http.taken();
    reqs.iter()
        .filter(|r| path_of(r) == path)
        .map(|r| header(r, SLICE_KEY_HEADER).unwrap_or("-"))
        .collect::<Vec<_>>()
        .join(" ")
}

#[test]
fn sandbox_hosts_require_owned_managed_host() {
    let http = RouteTransport::with_prefix(MOUNT, false);
    let hosts = r#"{"hosts":[{"host_id":"live","status":"online","name":"omnigent-example-12","sandbox_provider":"example"},{"host_id":"idle","status":"offline","name":"omnigent-example-34","sandbox_provider":"example"},{"host_id":"other","status":"online","name":"omnigent-example-56"},{"host_id":"invalid","status":"online","name":"--help","sandbox_provider":"example"}]}"#;
    http.ok(&url("hosts"), hosts);
    let f1 = r#""host_id":"live","permission_level":4"#;
    let f2 = r#""host_id":"idle","permission_level":4,"host_online":false"#;
    let f3 = r#""host_id":"live","permission_level":3"#;
    let f4 = r#""host_id":"idle","permission_level":4,"archived":true"#;
    for (id, f) in [
        ("active", f1),
        ("asleep", f2),
        ("shared", f3),
        ("archived", f4),
    ] {
        let body = format!(r#"{{"id":"{id}",{f}}}"#);
        http.ok(&url(&format!("sessions/{id}")), body);
    }
    let client = workspace(http);
    let acct = client.connected_server().unwrap().scope.account_id();
    let ids = run(client.sandbox_chrome_host_ids("example")).unwrap();
    assert_eq!(ids, ["live"]);
    let chrome = [
        ("active", Some("omnigent-example-12")),
        ("asleep", None),
        ("shared", None),
    ];
    for (id, want) in chrome {
        let got = run(client.sandbox_chrome_host(id, &acct, "example")).unwrap();
        assert_eq!(got.as_deref(), want);
    }
    for (id, want) in [("asleep", Some("omnigent-example-34")), ("archived", None)] {
        let got = run(client.sandbox_runtime_host(id, &acct, "idle", "example")).unwrap();
        assert_eq!(got.as_deref(), want);
    }
    let denied = run(client.sandbox_chrome_host("active", "other", "example"));
    assert_eq!(denied, Err(NotConnected));
}

#[test]
fn host_keys_wrong_replica_and_unknown_session_lookup() {
    let http = RouteTransport::with_prefix(MOUNT, false);
    listed(&http);
    let (ag_a, ag_b) = (url("sessions/conv_a/agent"), url("sessions/conv_b/agent"));
    let (bash, none) = (r#"{"terminals":["bash"]}"#, r#"{"terminals":[]}"#);
    let q = [
        (200, bash),
        (400, WRONG_REPLICA),
        (200, bash),
        (400, WRONG_REPLICA),
        (200, bash),
    ];
    let unavail = r#"{"error":{"code":"runner_unavailable"}}"#;
    http.queue("GET", &ag_a, q).on("GET", &ag_b, 400, unavail);
    let (child_ag, late) = (
        url("sessions/conv_child/agent"),
        url("sessions/conv_late/agent"),
    );
    let s_child = r#"{"id":"conv_child","status":"idle","created_at":3,"host_id":null,"parent_session_id":"conv_mid"}"#;
    let s_mid =
        r#"{"id":"conv_mid","status":"idle","created_at":2,"parent_session_id":"conv_root"}"#;
    let s_root = r#"{"id":"conv_root","status":"idle","created_at":1,"host_id":"host_r"}"#;
    let l1 = r#"{"id":"conv_late","status":"idle","created_at":3,"host_id":null}"#;
    let l2 = r#"{"id":"conv_late","status":"idle","created_at":3,"host_id":"host_n"}"#;
    let s_loop =
        r#"{"id":"conv_loop","status":"idle","created_at":1,"parent_session_id":"conv_loop"}"#;
    http.ok(&child_ag, none)
        .ok(&url("sessions/conv_child"), s_child);
    http.ok(&url("sessions/conv_mid"), s_mid)
        .ok(&url("sessions/conv_root"), s_root);
    http.queue(
        "GET",
        &late,
        [(200, none), (400, WRONG_REPLICA), (200, bash)],
    );
    http.queue_ok("GET", &url("sessions/conv_late"), [l1, l2]);
    http.on("GET", &url("sessions/conv_loop/agent"), 400, WRONG_REPLICA);
    http.ok(&url("sessions/conv_loop"), s_loop);

    let client = workspace(http);
    let api = client.transport();
    let terms = |id| run(client.declared_terminal_names(id));
    let sk = |id| client.slice_key(&format!("/v1/sessions/{id}/stream"));
    run(client.sessions()).unwrap();
    assert_eq!(terms("conv_a").unwrap(), Some(vec!["bash".into()]));
    run(client.sessions()).unwrap();
    assert_eq!(keys(api, &url("sessions")), "- host_a");
    assert_eq!(sk("conv_b").as_deref(), Some("host_a"));
    assert_eq!(client.modal_slice_key().as_deref(), Some("host_a"));
    // Wrong replica demotes to keyless, then keyless refusal restores host key; other 400 isn't retried.
    terms("conv_a").unwrap();
    assert!(sk("conv_a").is_none() && terms("conv_a").is_err());
    terms("conv_a").unwrap();
    assert_eq!(keys(api, &ag_a), "host_a host_a - - host_a");
    assert!(matches!(terms("conv_b"), Err(HttpStatus { status: 400 })));
    assert_eq!(keys(api, &ag_b), "host_a");
    // Ancestor chain, late-bound host, cycle termination, and local server.
    terms("conv_child").unwrap();
    assert_eq!(keys(api, &child_ag), "host_r");
    terms("conv_late").unwrap();
    assert_eq!(terms("conv_late").unwrap(), Some(vec!["bash".into()]));
    assert!(keys(api, &late) == "- - host_n" && terms("conv_loop").is_err());
    let local = connected(RouteTransport::local());
    assert!(local.slice_key("/v1/sessions/conv_a/stream").is_none());
    assert!(local.modal_slice_key().is_none());
}

#[test]
fn sub_agent_and_stream_routing_inherit_parent_replica() {
    let http = RouteTransport::with_prefix(MOUNT, false);
    listed(&http);
    let (child, files) = (
        url("sessions/conv_child"),
        url("sessions/conv_child/resources/files"),
    );
    let changes = url("sessions/conv_child/resources/environments/default/changes");
    let resolve = url("sessions/conv_child/elicitations/ask1/resolve");
    let parent = r#"{"id":"conv_a","status":"running","created_at":1,"host_id":"host_a","permission_level":4,"pending_elicitations":[{"elicitation_id":"ask1","params":{"target_session_id":"conv_child","message":"Approve?"}}]}"#;
    let f_ok = r#"{"id":"file_1","session_id":"conv_child"}"#;
    http.ok(&child, SUB_AGENT_SNAPSHOT)
        .ok(&url("sessions/conv_a"), parent);
    http.on("POST", &files, 201, f_ok)
        .ok(&changes, r#"{"object":"list","data":[]}"#);
    http.on_ok("POST", &resolve, r#"{"queued":false}"#)
        .ok(&url("sessions/conv_side"), SIDE_CHAT_SNAPSHOT);

    let client = workspace(http);
    let api = client.transport();
    run(client.sessions()).unwrap();
    run(client.resolve_decision("conv_a", "ask1", &DecisionResponse::Approve)).unwrap();
    let file = UploadFile::new("notes.txt", Some("text/plain"), b"notes".to_vec()).unwrap();
    let item = client.add_attachment("conv_child", file).unwrap();
    run(client.upload_first_attachment("conv_child", item, "fixture")).unwrap();
    run(client.workspace_changes("conv_child", "default")).unwrap();
    assert!(
        [&resolve, &files, &changes]
            .iter()
            .all(|p| keys(api, p) == "host_a")
    );

    let before = api.taken().len();
    let raw =
        r#"{"type":"session.created","conversation_id":"conv_a","child_session_id":"conv_live"}"#;
    let ev = crate::reducer::decode_event(json_str(raw), "conv_a")
        .unwrap()
        .unwrap();
    client.record_stream_event("conv_a", &ev);
    let sk = |id| client.slice_key(&format!("/v1/sessions/{id}/stream"));
    assert!(!client.stream_needs_host("conv_live") && api.taken().len() == before);
    assert_eq!(sk("conv_live").as_deref(), Some("host_a"));
    assert!(client.stream_needs_host("conv_side") && run(client.resolve_session_host("conv_side")));
    assert_eq!(sk("conv_side").as_deref(), Some("host_a"));
    client.stream_refused("/v1/sessions/conv_side/stream", true);
    assert_eq!(sk("conv_side"), None);
    client.stream_refused("/v1/sessions/conv_side/stream", false);
    assert_eq!(sk("conv_side").as_deref(), Some("host_a"));
}

#[test]
fn paired_workspace_routing_strips_client_headers_and_keys_by_transport() {
    let http = RouteTransport::with_prefix(MOUNT, false);
    listed(&http);
    let client = core(http);
    let base = format!("https://dbc-1.cloud.{WORKSPACE_DOMAIN}{MOUNT}");
    let ep = ServerEndpoint::new(&format!("{base}?o=123")).unwrap();
    run(client.connect(ep, Some(SecretString::new("token")), None)).unwrap();
    run(client.sessions()).unwrap();
    let acct = client.connected_server().unwrap().scope.account_id();
    let epoch = client.paired_workspace_generation(&acct).unwrap();
    let ws = base.replacen("https:", "wss:", 1);
    let p4 = "/v1/sessions/unknown/resources/terminals/term_a/attach";
    let cases = [
        (Http, &base, "/v1/sessions/conv_a/items", Some("host_a")),
        (
            EventStream,
            &base,
            "/v1/sessions/conv_b/stream",
            Some("host_a"),
        ),
        (WebSocket, &ws, "/v1/sessions/updates", Some("host_a")),
        (WebSocket, &ws, p4, None),
    ];
    let hdrs = [SLICE_KEY_HEADER, DATABRICKS_ORG_HEADER, "X-Forwarded-Host"];
    for (kind, root, path, key) in cases {
        let req = HttpRequest {
            url: format!("{root}{path}?omnigent_slice_key=from_phone"),
            method: "GET".into(),
            body: None,
            headers: hdrs.map(|n| HttpHeader::new(n, "from_phone")).to_vec(),
        };
        let up = client
            .prepare_paired_workspace_request(&acct, epoch, kind, req)
            .unwrap();
        let (wh, wq) = if kind == WebSocket {
            (None, key)
        } else {
            (key, None)
        };
        assert_eq!(header(&up, SLICE_KEY_HEADER), wh);
        assert_eq!(query_value(&up, SLICE_KEY_QUERY).as_deref(), wq);
        assert_eq!(header(&up, DATABRICKS_ORG_HEADER), Some("123"));
        assert!(up.headers.iter().all(|h| h.value != "from_phone"));
    }
}
