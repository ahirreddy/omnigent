//! Replica routing over a Databricks workspace connection: routing keys, keyless re-addressing
//! after `wrong_replica`, ancestor host resolution, and paired-workspace header stripping.

#![allow(clippy::too_many_lines, reason = "consolidated test cases")]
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
use crate::testing::{asserts, chk, eqs, for_cases};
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
    run(client.connect(
        ServerEndpoint::new(&format!("https://dbc-1.cloud.{WORKSPACE_DOMAIN}{MOUNT}")).unwrap(),
        Some(SecretString::new("token")),
        None,
    ))
    .unwrap();
    client
}
fn listed(http: &RouteTransport) {
    http.ok(&url("sessions"), r#"{"object":"list","data":[{"id":"conv_a","status":"idle","created_at":1,"host_id":"host_a"},{"id":"conv_b","status":"idle","created_at":2,"host_id":"host_a"}],"has_more":false}"#);
}
fn keys(http: &RouteTransport, path: &str) -> String {
    http.taken()
        .iter()
        .filter(|r| path_of(r) == path)
        .map(|r| header(r, SLICE_KEY_HEADER).unwrap_or("-"))
        .collect::<Vec<_>>()
        .join(" ")
}

#[test]
fn sandbox_hosts_and_wrong_replica_routing() {
    let http = RouteTransport::with_prefix(MOUNT, false);
    http.ok(&url("hosts"), r#"{"hosts":[{"host_id":"live","status":"online","name":"omnigent-example-12","sandbox_provider":"example"},{"host_id":"idle","status":"offline","name":"omnigent-example-34","sandbox_provider":"example"},{"host_id":"other","status":"online","name":"omnigent-example-56"}]}"#);
    for (id, f) in [
        ("active", r#""host_id":"live","permission_level":4"#),
        (
            "asleep",
            r#""host_id":"idle","permission_level":4,"host_online":false"#,
        ),
        ("shared", r#""host_id":"live","permission_level":3"#),
    ] {
        http.ok(
            &url(&format!("sessions/{id}")),
            format!(r#"{{"id":"{id}",{f}}}"#),
        );
    }
    let client = workspace(http);
    let acct = client.connected_server().unwrap().scope.account_id();
    let http2 = RouteTransport::with_prefix(MOUNT, false);
    listed(&http2);
    let (ag_a, ag_b, child_ag) = (
        url("sessions/conv_a/agent"),
        url("sessions/conv_b/agent"),
        url("sessions/conv_child/agent"),
    );
    let (bash, none) = (r#"{"terminals":["bash"]}"#, r#"{"terminals":[]}"#);
    http2.queue(
        "GET",
        &ag_a,
        [
            (200, bash),
            (400, WRONG_REPLICA),
            (200, bash),
            (400, WRONG_REPLICA),
            (200, bash),
        ],
    );
    http2.on("GET", &ag_b, 400, r#"{"error":{"code":"runner_unavailable"}}"#).ok(&child_ag, none)
        .ok(&url("sessions/conv_child"), r#"{"id":"conv_child","status":"idle","created_at":3,"host_id":null,"parent_session_id":"conv_root"}"#)
        .ok(&url("sessions/conv_root"), r#"{"id":"conv_root","status":"idle","created_at":1,"host_id":"host_r"}"#)
        .on("GET", &url("sessions/conv_loop/agent"), 400, WRONG_REPLICA)
        .ok(&url("sessions/conv_loop"), r#"{"id":"conv_loop","status":"idle","created_at":1,"parent_session_id":"conv_loop"}"#);
    let c = workspace(http2);
    let terms = |id| run(c.declared_terminal_names(id));
    run(c.sessions()).unwrap();
    let t1 = terms("conv_a").unwrap();
    terms("conv_a").unwrap();
    let (sk_none, t_err) = (
        c.slice_key("/v1/sessions/conv_a/stream").is_none(),
        terms("conv_a").is_err(),
    );
    terms("conv_a").unwrap();
    terms("conv_child").unwrap();
    asserts! { sk_none; t_err; terms("conv_loop").is_err(); connected(RouteTransport::local()).modal_slice_key().is_none(); }
    chk! { terms("conv_b") => Err(HttpStatus { status: 400 }); }
    eqs! {
        run(client.sandbox_chrome_host_ids("example")).unwrap() => ["live"];
        (run(client.sandbox_chrome_host("active", &acct, "example")).unwrap().as_deref(), run(client.sandbox_chrome_host("shared", &acct, "example")).unwrap(), run(client.sandbox_runtime_host("asleep", &acct, "idle", "example")).unwrap().as_deref(), run(client.sandbox_chrome_host("active", "other", "example"))) => (Some("omnigent-example-12"), None, Some("omnigent-example-34"), Err(NotConnected));
        (t1, c.modal_slice_key().as_deref(), keys(c.transport(), &ag_a).as_str(), keys(c.transport(), &child_ag).as_str()) => (Some(vec!["bash".into()]), Some("host_a"), "host_a host_a - - host_a", "host_r");
    }
}

#[test]
fn sub_agent_stream_and_paired_workspace_routing() {
    let http = RouteTransport::with_prefix(MOUNT, false);
    listed(&http);
    let (child, files, changes, resolve) = (
        url("sessions/conv_child"),
        url("sessions/conv_child/resources/files"),
        url("sessions/conv_child/resources/environments/default/changes"),
        url("sessions/conv_child/elicitations/ask1/resolve"),
    );
    http.ok(&child, SUB_AGENT_SNAPSHOT)
        .ok(&url("sessions/conv_a"), r#"{"id":"conv_a","status":"running","created_at":1,"host_id":"host_a","permission_level":4,"pending_elicitations":[{"elicitation_id":"ask1","params":{"target_session_id":"conv_child","message":"Ok?"}}]}"#)
        .on("POST", &files, 201, r#"{"id":"file_1","session_id":"conv_child"}"#)
        .ok(&changes, r#"{"object":"list","data":[]}"#).on_ok("POST", &resolve, r#"{"queued":false}"#).ok(&url("sessions/conv_side"), SIDE_CHAT_SNAPSHOT);
    let base = format!("https://dbc-1.cloud.{WORKSPACE_DOMAIN}{MOUNT}");
    let c = core(http);
    run(c.connect(
        ServerEndpoint::new(&format!("{base}?o=123")).unwrap(),
        Some(SecretString::new("token")),
        None,
    ))
    .unwrap();
    run(c.sessions()).unwrap();
    run(c.resolve_decision("conv_a", "ask1", &DecisionResponse::Approve)).unwrap();
    let item = c
        .add_attachment(
            "conv_child",
            UploadFile::new("n.txt", Some("text/plain"), b"x".to_vec()).unwrap(),
        )
        .unwrap();
    run(c.upload_first_attachment("conv_child", item, "fixture")).unwrap();
    run(c.workspace_changes("conv_child", "default")).unwrap();
    let ev = crate::reducer::decode_event(json_str(r#"{"type":"session.created","conversation_id":"conv_a","child_session_id":"conv_live"}"#), "conv_a").unwrap().unwrap();
    c.record_stream_event("conv_a", &ev);
    let sk = |id| c.slice_key(&format!("/v1/sessions/{id}/stream"));
    let (need_live, need_side, res_side) = (
        c.stream_needs_host("conv_live"),
        c.stream_needs_host("conv_side"),
        run(c.resolve_session_host("conv_side")),
    );
    c.stream_refused("/v1/sessions/conv_side/stream", true);
    let sk_after_true = sk("conv_side");
    c.stream_refused("/v1/sessions/conv_side/stream", false);
    let acct = c.connected_server().unwrap().scope.account_id();
    let epoch = c.paired_workspace_generation(&acct).unwrap();
    let ws = base.replacen("https:", "wss:", 1);
    let hdrs = [SLICE_KEY_HEADER, DATABRICKS_ORG_HEADER, "X-Forwarded-Host"];
    for_cases! { (kind, root, path, key) in {
        (Http, &base, "/v1/sessions/conv_a/items", Some("host_a"));
        (EventStream, &base, "/v1/sessions/conv_b/stream", Some("host_a"));
        (WebSocket, &ws, "/v1/sessions/updates", Some("host_a"));
        (WebSocket, &ws, "/v1/sessions/unknown/resources/terminals/t/attach", None);
    } {
        let req = HttpRequest { url: format!("{root}{path}?omnigent_slice_key=from_phone"), method: "GET".into(), body: None, headers: hdrs.map(|n| HttpHeader::new(n, "from_phone")).to_vec() };
        let up = c.prepare_paired_workspace_request(&acct, epoch, kind, req).unwrap();
        let (wh, wq) = if kind == WebSocket { (None, key) } else { (key, None) };
        assert!(up.headers.iter().all(|h| h.value != "from_phone"));
        eqs! { (header(&up, SLICE_KEY_HEADER), query_value(&up, SLICE_KEY_QUERY).as_deref(), header(&up, DATABRICKS_ORG_HEADER)) => (wh, wq, Some("123")); }
    }}
    asserts! { [&resolve, &files, &changes].iter().all(|p| keys(c.transport(), p) == "host_a"); !need_live; need_side; res_side; }
    eqs! { (sk("conv_live").as_deref(), sk_after_true, sk("conv_side").as_deref()) => (Some("host_a"), None, Some("host_a")); }
}
