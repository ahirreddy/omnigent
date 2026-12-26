//! Session creation, nested creation, fork, host switch, replica routing, and sandbox tests.

use super::create::{FirstMessage, first_message_title};
use super::events::SendPayload;
use super::fork::RunnerLaunch::{Failed, Launched, NotRequested};
use super::fork::{
    ForkRequest, ForkSandbox, ForkStart, ForkedSession, agent_root_name, fork_plan,
    fork_target_carries_history, fork_unavailable_reason,
};
use super::host_switch::{SandboxMove, SandboxMoveTarget, SignInLink};
use super::sessions::test_support::summary_of;
use super::sessions::{DEFAULT_PAGE_LIMIT, ListedSessions, SessionSummary};
use super::test_support::prelude::*;
use super::{SLICE_KEY_HEADER, SLICE_KEY_QUERY, TIMEZONE_HEADER};
use crate::attachments::UploadFile;
use crate::auth::SecretString;
use crate::auth::endpoint::{DATABRICKS_ORG_HEADER, ServerEndpoint};
use crate::auth::testing::WORKSPACE_DOMAIN;
use crate::config::session::SessionConfiguration;
use crate::creation::CreationError as CE;
use crate::creation::{
    CreationAgent, CreationCatalog, CreationGit, CreationHost, CreationSelection, SandboxTarget,
};
use crate::decisions::DecisionResponse;
use crate::http::{HttpHeader, HttpRequest};
use crate::nested_creation::{CLIENT_CREATE_TOKEN_LABEL, NESTED_AGENTS_UNAVAILABLE, NestedRequest};
use crate::paired_workspace::PairedRequestKind::{EventStream, Http, WebSocket};
use crate::sandbox::SandboxModelStatus::{Empty, Ready, Unsupported};
use crate::sandbox_state::LaunchStage::{self, Cloning, Provisioning};
use crate::sandbox_state::SandboxOperation::{Stop, Wake};
use crate::sandbox_state::SandboxOperationOutcome::{AlreadyRunning, Started, Stopped};
use SessionError as E;
use std::pin::pin;

type Core = ClientCore<RouteTransport>;
const CREATION: &str = "sessions/SessionCreation--";
const PREVIEW: &str = "/v1/sandbox-providers/modal/harnesses/codex-native/model-options";
const EXT_FIX: &str = "201PostsExactExternalHostContractWithoutInitialPrompt.json";
const HEX_ID: &str = "0123456789abcdef0123456789abcdef";
const FORK_PATH: &str = "/v1/sessions/conv_src/fork";
const FORKED: &str = r#"{"id":"conv_fork","status":"idle","created_at":5,"title":"Fork of Plan","permission_level":4}"#;

fn create_sel() -> CreationSelection {
    CreationSelection { host_id: "host_a".into(), agent_id: "ag_codex".into(), workspace: "/work/project".into(), ..CreationSelection::default() }
}
fn create_git(branch: &str, base: Option<&str>) -> CreationGit {
    CreationGit { branch_name: branch.into(), base_branch: base.map(str::to_owned), existing_worktree: false }
}
fn load_creation(http: &RouteTransport, name: &str) { http.load(&format!("{CREATION}{name}")); }
fn creation_stub() -> RouteTransport {
    let http = RouteTransport::local();
    for shared in ["hosts", "agents", "model-options"] { load_creation(&http, &format!("_shared--{shared}.json")); }
    load_creation(&http, EXT_FIX);
    http
}
fn post_count(http: &RouteTransport) -> usize { http.taken().iter().filter(|r| r.method == "POST").count() }
fn sandbox_tgt(ws: &[&str]) -> SandboxTarget {
    SandboxTarget { workspaces: ws.iter().map(|w| (*w).to_owned()).collect(), host_id: Some(HEX_ID.into()), ..SandboxTarget::default() }
}

#[test]
fn catalog_pagination_and_host_filesystem() {
    let http = creation_stub();
    load_creation(&http, "CatalogPaginatesAndDeduplicatesDurableAgentIDs.jsonl");
    let cat1 = run(connected(http).creation_catalog()).unwrap();
    let http2 = creation_stub();
    http2.ok("/v1/info", r#"{"single_user":true,"accounts_enabled":false,"agent_install":true}"#);
    let rows: Vec<Value> = (0..50).map(|i| json!({"id": format!("ag_{i}"), "name": format!("n{i}"), "harness": "codex-native"}))
        .chain([json_str(r#"{"id":"ag_over","name":"over-limit","harness":"codex-native"}"#)]).collect();
    http2.queue_ok("GET", "/v1/agents", [
        r#"{"data":[{"id":"ag_codex","name":"n0","harness":"codex-native","builtin":true}],"has_more":false}"#.to_owned(),
        json!({"data": rows, "has_more": true, "last_id": "ag_over"}).to_string(),
    ]);
    let cat2 = run(connected(http2).creation_catalog()).unwrap();
    let http3 = creation_stub();
    let pg = |id: &str| format!(r#"{{"data":[{{"id":"ag_codex","name":"n","harness":"codex-native"}}],"has_more":true,"last_id":"{id}"}}"#);
    http3.queue_ok("GET", "/v1/agents", [pg("ag_1"), pg("ag_2"), pg("ag_1")]);
    let http4 = creation_stub();
    load_creation(&http4, "DirectoryPaginationUsesPathAndDoesNotOfferFiles.jsonl");
    let core4 = connected(http4);
    let ws = run(core4.creation_workspaces("host_a")).unwrap();
    let after = query_value(&core4.transport().taken().pop().unwrap(), "after");
    let core5 = connected(creation_stub());
    core5.transport()
        .ok("/v1/hosts/host_a/filesystem", r#"{"data":[{"name":"src","path":"/Users/me/src","type":"directory"}],"has_more":false}"#)
        .ok("/v1/hosts/host_a/filesystem/Users/me/my%20repo", r#"{"data":[{"name":"app","path":"/Users/me/my repo/app","type":"directory"}],"has_more":false}"#)
        .queue("GET", "/v1/hosts/host_a/worktrees", [(200, r#"{"object":"list","data":[{"path":"/r","branch":"main","is_main":true,"detached":false}]}"#), (400, r#"{"detail":"not a git repository"}"#)]);
    let home = run(core5.host_directory("host_a", None)).unwrap();
    let entries = run(core5.host_entries("host_a", "/Users/me/my repo/")).unwrap();
    let wt1 = run(core5.host_worktrees("host_a", "/r")).unwrap();
    asserts! { cat2.agent_install; !cat2.agents.iter().any(|x| x.id == "ag_over"); wt1[0].is_main; }
    chk! { run(core5.host_directory("host_a", Some("relative"))) => Err(E::InvalidIdentifier { .. }); }
    eqs! {
        cat1.agents.iter().map(|a| a.id.as_str()).collect::<Vec<_>>() => ["ag_first", "ag_codex"];
        run(connected(http3).creation_catalog()) => Err(E::InvalidPagination);
        (ws.iter().map(|w| w.path.as_str()).collect::<Vec<_>>(), after.as_deref()) => (vec!["/home/alpha", "/home/project"], Some("/home/notes.txt"));
        (home.path.as_deref(), entries[0].name.as_str(), run(core5.host_worktrees("host_a", "/tmp"))) => (Some("/Users/me"), "app", Ok(Vec::new()));
    }
}

#[test]
fn external_host_contract_options_and_revalidation() {
    let core = connected(creation_stub());
    let rec = record(&core);
    let mut val = create_sel();
    (val.model, val.workspace) = (Some("provider-model".into()), " /work/project ".into());
    let sid = run(core.create_session(&val, " Review ")).unwrap().session_id;
    let first_body = body_json(&core.transport().writes()[0]);
    let want = envelopes(&format!("{CREATION}{EXT_FIX}"))[0].body.clone();
    assert!(rec.take().iter().any(|e| matches!(e, ClientEvent::SessionsChanged { sessions } if sessions[0].id == "conv_created")));
    core.set_native_browser_relay(true);
    core.set_timezone(Some("America/Argentina/Buenos_Aires"));
    let mut full = create_sel();
    (full.reasoning_effort, full.approval_mode) = (Some("high".into()), Some("full-access".into()));
    (full.project_id, full.git) = (Some("proj_1".into()), Some(create_git(" feature/x ", Some("main"))));
    run(core.create_session(&full, &"\u{1F600}".repeat(120))).unwrap();
    let w1 = core.transport().writes().remove(1);
    let b1 = body_json(&w1);
    let (mut bad_p, mut bad_g) = (create_sel(), create_sel());
    (bad_p.project_id, bad_g.git) = (Some("../x".into()), Some(create_git("bad name", None)));
    let http2 = creation_stub();
    load_creation(&http2, "UnadvertisedModelBlocksPostButDefaultNeedsNoModelCatalog.json");
    let core2 = connected(http2);
    let mut with_m = create_sel();
    with_m.model = Some("provider-model".into());
    chk! {
        run(core.create_session(&bad_p, "")) => Err(E::InvalidIdentifier { .. });
        run(core.create_session(&bad_g, "")) => Err(E::Creation(CE::Unavailable(_)));
        run(core.create_session(&create_sel(), &"\u{1F600}".repeat(121))) => Err(E::Creation(CE::Unavailable(_)));
        run(core2.create_session(&with_m, "")) => Err(E::Creation(CE::Unavailable(_)));
    }
    eqs! {
        (sid.as_str(), Some(first_body)) => ("conv_created", want);
        (header(&w1, "X-Omnigent-Native-Browser-Relay"), header(&w1, TIMEZONE_HEADER)) => (Some("on"), Some("America/Argentina/Buenos_Aires"));
        (b1["terminal_launch_args"].clone(), b1["git"].clone()) => (json_str(r#"["--sandbox","danger-full-access","--ask-for-approval","never"]"#), json_str(r#"{"branch_name":"feature/x","base_branch":"main"}"#));
        (post_count(core.transport()), post_count(core2.transport())) => (2, 0);
    }
}

#[test]
fn creation_uncertainty_failures_and_create_and_send() {
    let cases = envelopes(&format!("{CREATION}UncertainWritesAreNeverAutomaticallyRetried.jsonl"));
    assert_eq!(cases.len(), 11);
    for case in cases {
        let http = creation_stub();
        http.enqueue("POST", "/v1/sessions", vec![case.reply]);
        let core = connected(http);
        assert_eq!((run(core.create_session(&create_sel(), "")), post_count(core.transport())), (Err(E::Creation(CE::Uncertain)), 1));
    }
    let http = creation_stub();
    let gate = http.gate("POST", "/v1/sessions");
    let core = connected(http);
    let chosen = create_sel();
    let mut creating = pin!(core.create_session(&chosen, ""));
    assert!(still_pending(creating.as_mut()));
    core.disconnect();
    gate.open();
    let http_rej = creation_stub();
    load_creation(&http_rej, "ValidationRejectionProvidesServerExplanation.json");
    let http_401 = creation_stub();
    http_401.on("POST", "/v1/sessions", 401, "{}");
    let core_401 = connected(http_401);
    let res_401 = run(core_401.create_session(&create_sel(), ""));
    let http_acc = creation_stub();
    load_creation(&http_acc, "AcceptedIDSurvivesUnknownSnapshotShapeAndFailedHydration.json");
    let acc = run(connected(http_acc).create_session(&create_sel(), "")).unwrap();
    let ev = "/v1/sessions/conv_created/events";
    let core_send = connected(creation_stub());
    core_send.transport().on("POST", ev, 500, "{}");
    let cs = run(core_send.create_session_and_send(&create_sel(), "", "First")).unwrap();
    let ack = core_send.acknowledge_uncertain_send("conv_created");
    core_send.transport().on("POST", ev, 202, r#"{"queued":true,"item_id":"item_1"}"#);
    core_send.set_live_session("conv_created", true);
    let sent = run(core_send.send_command("conv_created", "First", SendPayload::Message)).unwrap();
    asserts! { !core_401.is_connected(); acc.summary.is_none(); }
    chk! { cs.first_message => FirstMessage::Failed(E::DeliveryUncertain { .. }); }
    eqs! {
        run(creating).unwrap_err() => E::Creation(CE::Uncertain);
        run(connected(http_rej).create_session(&create_sel(), "")) => Err(E::Creation(CE::Rejected { status: 400, message: "workspace does not exist".into() }));
        (res_401, acc.session_id.as_str(), ack, sent.item_id.as_deref()) => (Err(E::Unauthorized { reason: None }), "conv_created", Ok(true), Some("item_1"));
        first_message_title("[Attached file: a.txt]\n  Fix   build ") => Some("Fix build".into());
    }
}

#[test]
fn sandbox_creation_model_preview_and_capabilities() {
    let http = creation_stub();
    http.ok("/v1/info", r#"{"single_user":true,"accounts_enabled":false,"managed_sandboxes_enabled":true,"sandbox_provider":"modal","sandbox_providers":["modal","agent_sandbox"],"sandbox_provider_capabilities":{"agent_sandbox":{"multi_repo":true}},"request_managed_sandbox_host_id":true}"#);
    let core = connected(http);
    let mut tgt = sandbox_tgt(&["https://github.com/o/a", "git@github.com:o/b.git#dev"]);
    (tgt.provider, tgt.profile) = (Some("agent_sandbox".into()), Some(("prof_1".into(), "rev_2".into())));
    let mut codex = create_sel();
    (codex.reasoning_effort, codex.approval_mode) = (Some("high".into()), Some("bypass".into()));
    let id = run(core.create_sandbox_session(&codex, &tgt, "")).unwrap().session_id;
    let b = core.transport().last_body();
    cache_row(&core, &format!(r#"{{"id":"{id}","status":"idle","created_at":1,"permission_level":4,"harness":"codex-native","runner_id":null,"runner_online":false,"host_id":null}}"#));
    core.transport().ok(&format!("/v1/sessions/{id}/events"), r#"{"queued":true}"#);
    let q_first = run(core.send_first_message(&id, "first")).unwrap().queued;
    let q_again = run(core.send_first_message(&id, "again"));
    let bad_url = run(core.create_sandbox_session(&create_sel(), &sandbox_tgt(&["https://user@github.com/o/a"]), ""));
    let http2 = creation_stub();
    http2.ok("/v1/info", r#"{"single_user":true,"accounts_enabled":false,"managed_sandboxes_enabled":true,"sandbox_provider":"modal","sandbox_providers":["modal"],"sandbox_provider_capabilities":{"modal":{"inference_models":true}}}"#)
        .ok(PREVIEW, r#"{"models":[{"id":"m","model":"provider-model"}],"configured":true,"configuration_revision":"cfg_7","status":"ready"}"#);
    let core2 = connected(http2);
    let make = |m: &str| {
        let mut s = create_sel();
        s.model = Some(m.into());
        run(core2.create_sandbox_session(&s, &sandbox_tgt(&[]), ""))
    };
    make("provider-model").unwrap();
    let rev = core2.transport().last_body()["inference_configuration_revision"].clone();
    let retired = make("retired");
    core2.transport().on("GET", PREVIEW, 404, r#"{"detail":"Not Found"}"#);
    make("retired").unwrap();
    let no_rev = core2.transport().last_body().get("inference_configuration_revision").is_none();
    core2.transport().on("POST", "/v1/sessions", 409, r#"{"detail":{"code":"inference_configuration_changed","message":"Refresh."}}"#);
    let r409 = make("retired");
    let path = "/v1/sandbox-providers/modal/harnesses/claude-native/model-options";
    for_cases! { (body, status, count) in {
        (r#"{"configured":true,"status":"ready","models":[{"id":"a","model":"a"},{"id":"q","model":"q","hidden":true}]}"#, Ready, 1);
        (r#"{"configured":false,"status":"unsupported","error":"No","models":[]}"#, Unsupported, 0);
        (r#"{"models":[]}"#, Empty, 0);
    } {
        let p = run(core_ok(path, body).sandbox_model_preview("modal", "claude-native", "ag_claude")).unwrap();
        assert!(p.status == status && p.models.len() == count);
    }}
    let caps = CreationCatalog::from_info(&json_str(r#"{"sandbox_provider_capabilities":{"modal":{"default_models":true},"gateway":{"default_models":true,"inference_models":true},"e2b":{"multi_repo":true}}}"#)).unwrap();
    asserts! { q_first; no_rev; }
    chk! { q_again => Err(E::ExecutionUnavailable { .. }); bad_url => Err(E::Creation(CE::Unavailable(_))); retired => Err(E::Creation(CE::Unavailable(_))); r409 => Err(E::Creation(CE::Rejected { status: 409, .. })); }
    eqs! {
        (b["sandbox_provider"].as_str(), b["host_id"].as_str(), b["labels"]["omnigent.codex_native.bypass_sandbox"].as_str(), rev.as_str()) => (Some("agent_sandbox"), Some(HEX_ID), Some("1"), Some("cfg_7"));
        (caps.default_model_providers, caps.multi_repo_providers) => (vec!["modal".to_owned()], vec!["e2b".to_owned()]);
    }
}

fn nested_server(policy: &str) -> RouteTransport {
    const HOSTS: &str = r#"{"hosts":[{"host_id":"mac","name":"mac","status":"online","configured_harnesses":{"codex-native":true}},{"host_id":"box","name":"box","status":"online","configured_harnesses":{"codex-native":true}},{"host_id":"sbx","name":"sbx","status":"online","sandbox_provider":"modal","configured_harnesses":{"codex-native":true}}]}"#;
    let t = RouteTransport::local();
    t.ok("/v1/info", format!(r#"{{"single_user":true,"accounts_enabled":false,"sibling_sessions":true,"sibling_session_destinations":"{policy}","managed_sandboxes_enabled":true,"sandbox_provider":"modal","request_managed_sandbox_host_id":true}}"#))
        .ok("/v1/hosts", HOSTS)
        .ok("/v1/agents", r#"{"data":[{"id":"ag_codex","name":"Codex","harness":"codex-native"}],"has_more":false}"#)
        .ok("/v1/hosts/mac/harnesses/codex-native/model-options", r#"{"models":[{"id":"fast","model":"codex-fast"}]}"#)
        .on("POST", "/v1/sessions", 201, r#"{"id":"conv_new","status":"idle","created_at":1,"agent_id":"ag_codex","host_id":"mac","permission_level":4}"#);
    t
}
fn nested_sel(host_id: &str) -> CreationSelection {
    CreationSelection { host_id: host_id.into(), agent_id: "ag_codex".into(), workspace: "/work/app".into(), project_id: Some("proj_ignored".into()), ..CreationSelection::default() }
}
fn nested_req(source_host: &str) -> NestedRequest {
    NestedRequest { source_id: "conv_source".into(), source_host_id: Some(source_host.into()), client_token: HEX_ID.into() }
}

#[test]
fn create_token_contract_and_approval_inheritance() {
    let created = summary_of(&json!({"labels": {CLIENT_CREATE_TOKEN_LABEL: HEX_ID}}), None, true);
    let c = connected(nested_server("any_host"));
    let go = |s: &CreationSelection, r: &NestedRequest, t: &str| run(c.create_nested_session(s, r, t, None));
    let sid = go(&nested_sel("mac"), &nested_req("mac"), " ").unwrap().session_id;
    let b = c.transport().last_body();
    let mut fast = nested_sel("mac");
    fast.model = Some("codex-fast".into());
    go(&fast, &nested_req("sbx"), "").unwrap();
    let mod_ov = c.transport().last_body()["model_override"].clone();
    fast.model = Some("retired".into());
    for_cases! { (h, mode, host, arg) in {
        ("codex-native", "read-only", "box", Some("read-only"));
        ("claude-native", "auto", "mac", Some("approvals_reviewer=\"auto_review\""));
        ("codex-native", "full-access", "box", None);
        ("claude-native", "bypassPermissions", "mac", None);
    } {
        let t = nested_server("any_host");
        t.ok("/v1/sessions/conv_source", format!(r#"{{"id":"conv_source","host_id":"mac","created_at":1,"status":"idle","harness":"{h}","permission_mode":"{mode}","permission_level":4}}"#));
        let core = connected(t);
        let mut s = nested_sel(host);
        s.approval_mode = Some("inherit".into());
        let res = run(core.create_nested_session(&s, &nested_req("mac"), "", None));
        if let Some(arg) = arg { res.unwrap(); assert!(core.transport().last_body()["terminal_launch_args"].as_array().unwrap().iter().any(|a| a == arg)); }
        else { assert!(res.is_err() && core.transport().writes().is_empty()); }
    }}
    assert!(["project_id", "initial_items", "parent_session_id", "title"].iter().all(|k| b.get(k).is_none()));
    chk! { go(&fast, &nested_req("sbx"), "") => Err(E::Creation(CE::Unavailable(_))); go(&nested_sel("sbx"), &nested_req("mac"), "") => Err(E::Creation(CE::Unavailable(_))); }
    eqs! {
        (created.client_create_token.as_deref(), summary_of(&json!({}), Some(&created), true).client_create_token.as_deref(), summary_of(&json!({"labels": Value::Null}), Some(&created), true).client_create_token) => (Some(HEX_ID), Some(HEX_ID), None);
        (sid.as_str(), b["sibling_source_id"].as_str(), b["labels"][CLIENT_CREATE_TOKEN_LABEL].as_str(), mod_ov.as_str()) => ("conv_new", Some("conv_source"), Some(HEX_ID), Some("codex-fast"));
    }
}

#[test]
fn preflight_policy_sandbox_minting_and_server_refusals() {
    let c = connected(nested_server("current_host"));
    let (e_host, e_sb) = (
        run(c.create_nested_session(&nested_sel("box"), &nested_req("mac"), "", None)),
        run(c.create_nested_sandbox_session(&nested_sel("mac"), &SandboxTarget::default(), &nested_req("mac"), "")),
    );
    c.transport().ok("/v1/info", r#"{"single_user":true,"accounts_enabled":false}"#);
    let e_dis = run(c.create_nested_session(&nested_sel("mac"), &nested_req("mac"), "", None));
    let mut bad = nested_req("mac");
    bad.client_token = "not a token".into();
    let e_tok = run(c.create_nested_session(&nested_sel("mac"), &bad, "", None));
    let c2 = connected(nested_server("current_host_or_new_sandbox"));
    let target = SandboxTarget { provider: Some("modal".into()), host_id: Some("fedcba9876543210fedcba9876543210".into()), ..SandboxTarget::default() };
    run(c2.create_nested_sandbox_session(&nested_sel("mac"), &target, &nested_req("mac"), "Spike")).unwrap();
    let b = c2.transport().last_body();
    c2.transport().ok("/v1/info", r#"{"single_user":true,"accounts_enabled":false,"sibling_sessions":true,"managed_sandboxes_enabled":true,"sandbox_provider":"modal"}"#);
    run(c2.create_nested_sandbox_session(&nested_sel("mac"), &target, &nested_req("mac"), "")).unwrap();
    let t = nested_server("any_host");
    t.ok("/v1/sessions/conv_source", r#"{"id":"conv_source","status":"idle","created_at":1,"title":"Coord","host_id":"mac","workspace":"/work/app","permission_level":4}"#)
        .queue("POST", "/v1/sessions/conv_new/events", [(202, r#"{"queued":false,"item_id":"i1"}"#), (400, r#"{"error":{"message":"no"}}"#)]);
    let c3 = connected(t);
    for_cases! { (st, msg, want) in {
        (403, "Nested agents are disabled", NESTED_AGENTS_UNAVAILABLE);
        (409, "Sibling source is no longer available", "The source session is no longer available. Nothing was created.");
    } {
        c3.transport().queue("POST", "/v1/sessions", [(st, format!(r#"{{"error":{{"message":"{msg}"}}}}"#))]);
        chk! { run(c3.create_nested_session(&nested_sel("mac"), &nested_req("mac"), "", None)) => Err(E::Creation(CE::Rejected { status, message })) if status == st && message == want; }
    }}
    c3.transport().queue("POST", "/v1/sessions", [(503, "{}")]);
    let r503 = run(c3.create_nested_session(&nested_sel("mac"), &nested_req("mac"), "", None));
    let ok = run(c3.create_nested_session_and_send(&nested_sel("mac"), &nested_req("mac"), "", "Hi")).unwrap();
    let fail = run(c3.create_nested_session_and_send(&nested_sel("mac"), &nested_req("mac"), "", "Again")).unwrap();
    let src = run(c3.nested_source("conv_source")).unwrap();
    assert!(c2.transport().last_body().get("host_id").is_none());
    chk! {
        e_host => Err(E::Creation(CE::Unavailable(r))) if r.contains("current host");
        e_sb => Err(E::Creation(CE::Unavailable(_)));
        e_dis => Err(E::Creation(CE::Unavailable(m))) if m == NESTED_AGENTS_UNAVAILABLE;
        e_tok => Err(E::InvalidIdentifier { .. });
        ok.first_message => FirstMessage::Sent(_); fail.first_message => FirstMessage::Failed(_);
        run(c3.nested_source("conv_missing")) => Err(E::SessionNotFound { .. });
    }
    eqs! {
        (b["host_type"].as_str(), b["host_id"].as_str(), r503) => (Some("managed"), Some("fedcba9876543210fedcba9876543210"), Err(E::Creation(CE::Uncertain)));
        (src.title.as_str(), src.workspace.as_str()) => ("Coord", "/work/app");
    }
}

fn fork_req() -> ForkRequest { ForkRequest { source_id: "conv_src".into(), up_to_response_id: Some("resp_2".into()), ..ForkRequest::default() } }
fn start_on(ws: &str, branch: Option<&str>) -> ForkStart { ForkStart { host_id: "host_a".into(), workspace: ws.into(), branch: branch.map(str::to_owned) } }
fn forking(status: u16, body: &str) -> Core { core_on("POST", FORK_PATH, status, body) }
fn do_fork(core: &Core, r: &ForkRequest) -> Result<ForkedSession, E> { run(core.fork_session_reporting(r, |_| async {})) }

#[test]
fn truncated_fork_host_launch_and_validation() {
    const RUNNERS: &str = "/v1/hosts/host_a/runners";
    let hosts = |status: &str| format!(r#"{{"hosts":[{{"host_id":"host_a","name":"Mac","status":"{status}"}}]}}"#);
    let core = forking(201, FORKED);
    let rec = record(&core);
    let mut r = fork_req();
    (r.agent_id, r.title) = (Some("ag_codex".into()), Some(" Try again ".into()));
    let f = do_fork(&core, &r).unwrap();
    let bad = forking(400, r#"{"error":{"message":"bad resp"}}"#);
    let core2 = forking(201, FORKED);
    let api = core2.transport();
    api.ok("/v1/hosts", hosts("online")).queue("POST", RUNNERS, [
        (200, r#"{"runner_id":"runner_1"}"#), (200, r#"{"runner_id":"runner_2"}"#), (409, r#"{"detail":"Host is offline"}"#),
    ]);
    let mut opened = Vec::new();
    let mut r2 = fork_req();
    r2.start = Some(start_on(" /work/project ", Some(" feature/copy ")));
    let forked = run(core2.fork_session_reporting(&r2, |id| { assert_eq!(api.write_paths(), [FORK_PATH]); opened.push(id); async {} })).unwrap();
    let git = CreationGit { branch_name: " feature ".into(), base_branch: Some("main".into()), existing_worktree: true };
    run(core2.launch_session_runner("host_a", "conv_a", "/w", Some(&git))).unwrap();
    let mut with_start = fork_req();
    with_start.start = Some(start_on("/work/project", None));
    let launch_409 = do_fork(&core2, &with_start).unwrap().launch;
    let offline = forking(201, FORKED);
    offline.transport().ok("/v1/hosts", hosts("offline"));
    asserts! { rec.take().contains(&ClientEvent::InventoryInvalidated); do_fork(&core, &ForkRequest { source_id: "../x".into(), ..fork_req() }).is_err(); }
    chk! { do_fork(&forking(503, "{}"), &fork_req()) => Err(E::DeliveryUncertain { .. }); do_fork(&offline, &with_start) => Err(E::Creation(CE::Unavailable(_))); }
    eqs! {
        (f.receipt.session_id.as_str(), f.launch, core.transport().last_body()) => ("conv_fork", NotRequested, json_str(r#"{"up_to_response_id":"resp_2","agent_id":"ag_codex","title":"Try again"}"#));
        do_fork(&bad, &fork_req()) => Err(E::Rejected { status: 400, message: "bad resp".into() });
        (opened, forked.launch) => (vec!["conv_fork".to_owned()], Launched { runner_id: "runner_1".into() });
        (api.write_bodies()[2]["git"].clone(), launch_409) => (json_str(r#"{"branch_name":"feature","existing_worktree":true}"#), Failed(E::Rejected { status: 409, message: "Host is offline".into() }));
    }
}

#[test]
fn sandbox_fork_preflight_and_connection_switch() {
    let sandbox_server = |enabled: bool, src_host: &str, status: &str| {
        let http = RouteTransport::local();
        http.on("POST", FORK_PATH, 201, FORKED)
            .ok("/v1/info", format!(r#"{{"single_user":true,"accounts_enabled":false,"sibling_sessions":{enabled}}}"#))
            .ok("/v1/hosts", format!(r#"{{"hosts":[{{"host_id":"host_a","name":"Sandbox","status":"{status}","sandbox_provider":"modal"}}]}}"#))
            .ok("/v1/sessions/conv_src", format!(r#"{{"id":"conv_src","status":"idle","created_at":1,"host_id":"{src_host}"}}"#))
            .on_ok("POST", "/v1/hosts/host_a/runners", r#"{"runner_id":"runner_a"}"#);
        http
    };
    let core = forking(201, FORKED);
    let sb = ForkSandbox {
        provider: Some("modal".into()), workspaces: Some(vec!["https://github.com/o/r#main".into()]),
        profile: Some(("prof_1".into(), "rev_1".into())), host_id: Some(HEX_ID.into()),
    };
    let mut r = fork_req();
    (r.sandbox, r.codex_bypass) = (Some(sb), true);
    let r_launch = do_fork(&core, &r).unwrap().launch;
    let last_b = core.transport().last_body();
    r.start = Some(start_on("/work/project", None));
    let mut with_start = fork_req();
    with_start.start = Some(start_on("/work/project", None));
    for_cases! { (enabled, src_host, allowed) in {
        (false, "host_a", false); (true, "other", false); (true, "host_a", true);
    } {
        let core = connected(sandbox_server(enabled, src_host, "online"));
        let res = do_fork(&core, &with_start);
        assert_eq!(res.is_ok(), allowed);
        if allowed {
            chk! { res.unwrap().launch => Launched { .. }; }
            assert!(body_json(&core.transport().writes()[0]).get("host_type").is_none());
        }
    }}
    let http = sandbox_server(true, "host_a", "online");
    let gate = http.gate("GET", "/v1/sessions/conv_src");
    let cg = connected(http);
    let mut pending = Box::pin(cg.fork_session_reporting(&with_start, |_| async {}));
    assert!(still_pending(pending.as_mut()));
    cg.disconnect();
    run(cg.connect(ServerEndpoint::new(LOCAL).unwrap(), None, None)).unwrap();
    gate.open();
    let pend_res = run(pending);
    assert_eq!(cg.transport().writes().len(), 0);
    chk! { do_fork(&core, &r) => Err(E::Creation(_)); }
    eqs! {
        (r_launch, last_b) => (NotRequested, json_str(r#"{"up_to_response_id":"resp_2","host_type":"managed","sandbox_provider":"modal","workspaces":["https://github.com/o/r#main"],"sandbox_profile_id":"prof_1","sandbox_profile_revision":"rev_1","codex_bypass_sandbox":true}"#));
        pend_res => Err(E::NotConnected);
    }
}

#[test]
fn fork_plan_and_model_preview() {
    let source = || {
        let cfg = SessionConfiguration { agent_id: Some("ag_clone".into()), harness: Some("codex-native".into()), host_id: Some("host_a".into()), ..SessionConfiguration::default() };
        let mut s = SessionSummary::new("conv_src", "Plan", "");
        (s.workspace, s.agent_name, s.is_read_only, s.configuration) = ("/work/project".into(), "codex-native-ui (fork ag_1)".into(), false, Some(cfg));
        s
    };
    let catalog = |status: &str, sandbox: Option<&str>| {
        let ag = |id: &str, name: &str, h: &str| CreationAgent { id: id.into(), name: name.into(), harness: Some(h.into()), ..CreationAgent::default() };
        let host = CreationHost { host_id: "host_a".into(), name: "Mac".into(), status: status.into(), sandbox_provider: sandbox.map(str::to_owned), configured_harnesses: None, is_available: status == "online" && sandbox.is_none() };
        CreationCatalog { hosts: vec![host], agents: vec![ag("ag_codex", "codex-native-ui", "codex-native"), ag("ag_claude", "claude-native-ui", "claude-native"), ag("ag_goose", "goose", "goose-native")], ..CreationCatalog::default() }
    };
    let plan = fork_plan(&source(), Some(&catalog("online", None)));
    let mut ro = source();
    (ro.is_read_only, ro.permission_level) = (true, Some(0));
    let mut modal = catalog("online", Some("modal"));
    modal.hosts.push(CreationHost { host_id: "host_reg".into(), name: "Reg".into(), status: "online".into(), sandbox_provider: None, configured_harnesses: None, is_available: true });
    let h1 = fork_plan(&source(), Some(&modal)).hosts.len();
    modal.sibling_sessions = true;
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
    let hits = core.transport().taken().into_iter().filter(|r| path_of(r).ends_with("model-options")).count();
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

const OWNED_HOST_SWITCH: &str = r#"{"id":"conv_a","status":"idle","created_at":1,"permission_level":4,"host_id":"host_a"}"#;

#[test]
fn switch_and_resume_release_runner_and_enforce_guards() {
    let hosts = |status: &str| format!(r#"{{"hosts":[{{"host_id":"host_a","name":"Old","status":"offline"}},{{"host_id":"host_b","name":"New","status":"{status}"}}]}}"#);
    let switching = |status: u16, body: &str| {
        let t = RouteTransport::local();
        t.on_ok("PATCH", "/v1/sessions/conv_a", OWNED_HOST_SWITCH).ok("/v1/hosts", hosts("online")).on("POST", "/v1/hosts/host_b/runners", status, body);
        connected(t)
    };
    let c = switching(201, r#"{"runner_id":"runner_new"}"#);
    cache_row(&c, OWNED_HOST_SWITCH);
    let got = run(c.switch_session_host("conv_a", "host_b", " /work/app ")).unwrap();
    let res = run(switching(400, r#"{"error":{"message":"outside sandbox"}}"#).switch_session_host("conv_a", "host_b", "/work/app")).unwrap();
    c.transport().ok("/v1/hosts", hosts("offline"));
    let off = run(c.switch_session_host("conv_a", "host_b", "/work/app")).err().unwrap();
    cache_row(&c, r#"{"id":"conv_a","status":"idle","created_at":1,"permission_level":2}"#);
    let ro = run(c.switch_session_host("conv_a", "host_b", "/work/app"));
    let rc = switching(201, r#"{"runner_id":"runner_new"}"#);
    let git = CreationGit { branch_name: "fix/login".into(), base_branch: Some("main".into()), existing_worktree: false };
    let rid = run(rc.resume_session_on_host("conv_a", "host_b", "/work/app", Some(&git))).unwrap();
    rc.transport().queue_ok("GET", "/v1/sessions/conv_a/sign-in-link", [
        r#"{"pending":true,"url":"https://example.cloud/oidc?x=1","code":"ABCD-1234"}"#,
        r#"{"pending":true,"url":"file:///etc/passwd","code":null}"#,
    ]);
    let (link, bad_link) = (run(rc.session_sign_in_link("conv_a")).unwrap(), run(rc.session_sign_in_link("conv_a")).unwrap());
    asserts! { link.pending && link.code.as_deref() == Some("ABCD-1234"); }
    chk! {
        got => Launched { runner_id } if runner_id == "runner_new";
        res => Failed(E::Rejected { status: 400, .. });
        off => E::Creation(CE::Unavailable(r)) if r.contains("offline");
        ro => Err(E::ReadOnly);
    }
    eqs! {
        (lines_after_connect(&c)[..3].join(",").as_str(), c.transport().write_bodies()) => ("GET /v1/hosts,PATCH /v1/sessions/conv_a,POST /v1/hosts/host_b/runners", vec![json!({"runner_id": "", "model_override": "default", "silent": true}), json!({"session_id": "conv_a", "workspace": "/work/app"})]);
        (rid.as_str(), rc.transport().last_body(), bad_link) => ("runner_new", json!({"session_id": "conv_a", "workspace": "/work/app", "git": {"branch_name": "fix/login", "base_branch": "main"}}), SignInLink::default());
    }
}

#[test]
fn sandbox_move_releases_runner_validates_inputs_and_handles_unconfirmed() {
    let writes = |t: &RouteTransport| t.writes().iter().map(|r| format!("{} {}", r.method, path_of(r))).collect::<Vec<_>>().join(",");
    let moving = |mints: bool, status: u16, body: &str| {
        let t = RouteTransport::local();
        t.ok("/v1/info", format!(r#"{{"single_user":true,"accounts_enabled":false,"managed_sandboxes_enabled":true,"move_to_managed_sandbox":true,"request_managed_sandbox_host_id":{mints},"sandbox_provider":"modal","sandbox_providers":["modal","docker"],"sandbox_provider_capabilities":{{"modal":{{"accepts_session_move":true}},"docker":{{"accepts_session_move":false}}}}}}"#))
            .on_ok("PATCH", "/v1/sessions/conv_a", OWNED_HOST_SWITCH)
            .on("POST", "/v1/sessions/conv_a/managed-host", status, body);
        connected(t)
    };
    let target = |provider: &str, repository: &str, branch: &str| SandboxMoveTarget {
        provider: Some(provider.into()), repository: repository.into(), branch: branch.into(), host_id: Some(HEX_ID.into()),
    };
    let c = moving(true, 202, OWNED_HOST_SWITCH);
    for_cases! { (p, r, b, want) in {
        ("modal", "", "main", "Add the repository");
        ("modal", "https://github.com/org/repo", "bad..name", "valid branch name");
        ("docker", "", "", "can't move a session");
    } {
        assert!(matches!(run(c.move_session_to_sandbox("conv_a", &target(p, r, b))), Err(E::Creation(CE::Unavailable(m))) if m.contains(want)));
    }}
    let empty_w = writes(c.transport());
    let started = run(c.move_session_to_sandbox("conv_a", &target("modal", " https://github.com/org/repo ", " main "))).unwrap();
    let no_mint = moving(false, 202, OWNED_HOST_SWITCH);
    run(no_mint.move_session_to_sandbox("conv_a", &target("modal", "", ""))).unwrap();
    let unconf = run(moving(true, 409, r#"{"error":{"message":"host in use"}}"#).move_session_to_sandbox("conv_a", &target("modal", "", ""))).unwrap();
    chk! { started => SandboxMove::Started; unconf => SandboxMove::Unconfirmed(_); }
    eqs! {
        (empty_w.as_str(), writes(c.transport()).as_str()) => ("", "PATCH /v1/sessions/conv_a,POST /v1/sessions/conv_a/managed-host");
        (c.transport().write_bodies(), no_mint.transport().last_body()) => (vec![json!({"runner_id": "", "model_override": "default", "silent": true}), json!({"sandbox_provider": "modal", "workspace": "https://github.com/org/repo#main", "host_id": HEX_ID})], json!({"sandbox_provider": "modal"}));
    }
}

fn mount_url(path: &str) -> String { format!("{MOUNT}/v1/{path}") }
fn workspace_core(http: RouteTransport) -> Core {
    let client = core(http);
    run(client.connect(ServerEndpoint::new(&format!("https://dbc-1.cloud.{WORKSPACE_DOMAIN}{MOUNT}")).unwrap(), Some(SecretString::new("token")), None)).unwrap();
    client
}
fn stub_listed_mount(http: &RouteTransport) {
    http.ok(&mount_url("sessions"), r#"{"object":"list","data":[{"id":"conv_a","status":"idle","created_at":1,"host_id":"host_a"},{"id":"conv_b","status":"idle","created_at":2,"host_id":"host_a"}],"has_more":false}"#);
}
fn slice_keys(http: &RouteTransport, path: &str) -> String {
    http.taken().iter().filter(|r| path_of(r) == path).map(|r| header(r, SLICE_KEY_HEADER).unwrap_or("-")).collect::<Vec<_>>().join(" ")
}

#[test]
fn sandbox_hosts_and_wrong_replica_routing() {
    const WRONG_REPLICA: &str = r#"{"error":{"code":"wrong_replica","message":"host shell inventory is on another replica"}}"#;
    let http = RouteTransport::with_prefix(MOUNT, false);
    http.ok(&mount_url("hosts"), r#"{"hosts":[{"host_id":"live","status":"online","name":"omnigent-example-12","sandbox_provider":"example"},{"host_id":"idle","status":"offline","name":"omnigent-example-34","sandbox_provider":"example"},{"host_id":"other","status":"online","name":"omnigent-example-56"}]}"#);
    for (id, f) in [
        ("active", r#""host_id":"live","permission_level":4"#),
        ("asleep", r#""host_id":"idle","permission_level":4,"host_online":false"#),
        ("shared", r#""host_id":"live","permission_level":3"#),
    ] {
        http.ok(&mount_url(&format!("sessions/{id}")), format!(r#"{{"id":"{id}",{f}}}"#));
    }
    let client = workspace_core(http);
    let acct = client.connected_server().unwrap().scope.account_id();
    let http2 = RouteTransport::with_prefix(MOUNT, false);
    stub_listed_mount(&http2);
    let (ag_a, ag_b, child_ag) = (mount_url("sessions/conv_a/agent"), mount_url("sessions/conv_b/agent"), mount_url("sessions/conv_child/agent"));
    let (bash, none) = (r#"{"terminals":["bash"]}"#, r#"{"terminals":[]}"#);
    http2.queue("GET", &ag_a, [(200, bash), (400, WRONG_REPLICA), (200, bash), (400, WRONG_REPLICA), (200, bash)]);
    http2.on("GET", &ag_b, 400, r#"{"error":{"code":"runner_unavailable"}}"#).ok(&child_ag, none)
        .ok(&mount_url("sessions/conv_child"), r#"{"id":"conv_child","status":"idle","created_at":3,"host_id":null,"parent_session_id":"conv_root"}"#)
        .ok(&mount_url("sessions/conv_root"), r#"{"id":"conv_root","status":"idle","created_at":1,"host_id":"host_r"}"#)
        .on("GET", &mount_url("sessions/conv_loop/agent"), 400, WRONG_REPLICA)
        .ok(&mount_url("sessions/conv_loop"), r#"{"id":"conv_loop","status":"idle","created_at":1,"parent_session_id":"conv_loop"}"#);
    let c = workspace_core(http2);
    let terms = |id| run(c.declared_terminal_names(id));
    run(c.listed_page(None, DEFAULT_PAGE_LIMIT, ListedSessions::WithArchived)).unwrap();
    let t1 = terms("conv_a").unwrap();
    terms("conv_a").unwrap();
    let (sk_none, t_err) = (c.slice_key("/v1/sessions/conv_a/stream").is_none(), terms("conv_a").is_err());
    terms("conv_a").unwrap();
    terms("conv_child").unwrap();
    asserts! { sk_none; t_err; terms("conv_loop").is_err(); core_local().modal_slice_key().is_none(); }
    chk! { terms("conv_b") => Err(E::HttpStatus { status: 400 }); }
    eqs! {
        run(client.sandbox_chrome_host_ids("example")).unwrap() => ["live"];
        (run(client.sandbox_chrome_host("active", &acct, "example")).unwrap().as_deref(), run(client.sandbox_chrome_host("shared", &acct, "example")).unwrap(), run(client.sandbox_runtime_host("asleep", &acct, "idle", "example")).unwrap().as_deref(), run(client.sandbox_chrome_host("active", "other", "example"))) => (Some("omnigent-example-12"), None, Some("omnigent-example-34"), Err(E::NotConnected));
        (t1, c.modal_slice_key().as_deref(), slice_keys(c.transport(), &ag_a).as_str(), slice_keys(c.transport(), &child_ag).as_str()) => (Some(vec!["bash".into()]), Some("host_a"), "host_a host_a - - host_a", "host_r");
    }
}

#[test]
fn sub_agent_stream_and_paired_workspace_routing() {
    const SUB_AGENT_SNAPSHOT: &str = r#"{"id":"conv_child","agent_id":"ag_1","agent_name":"codex-native-parent","status":"idle","created_at":1794446599,"updated_at":1794446599,"title":"worker","labels":{"omnigent.wrapper":"codex-native-ui-subagent"},"runner_id":"runner_1","host_id":null,"items":[],"kind":"sub_agent","parent_session_id":"conv_a","root_conversation_id":"conv_a","harness":"claude-sdk","pending_elicitations":[],"archived":false,"todos":[],"model_options":[]}"#;
    const SIDE_CHAT_SNAPSHOT: &str = r#"{"id":"conv_side","agent_id":"ag_1","agent_name":"codex-native-parent","status":"idle","created_at":1794446604,"updated_at":1794446604,"title":"Side chat","labels":{"omnigent.side_chat":"1","omnigent.side_chat.source_id":"conv_a"},"runner_id":"runner_1","host_id":null,"items":[],"kind":"default","parent_session_id":null,"root_conversation_id":"conv_side","harness":"claude-sdk","pending_elicitations":[],"archived":false,"todos":[],"model_options":[],"side_chat_parent_id":"conv_a"}"#;
    let http = RouteTransport::with_prefix(MOUNT, false);
    stub_listed_mount(&http);
    let (child, files, changes, resolve) = (
        mount_url("sessions/conv_child"),
        mount_url("sessions/conv_child/resources/files"),
        mount_url("sessions/conv_child/resources/environments/default/changes"),
        mount_url("sessions/conv_child/elicitations/ask1/resolve"),
    );
    http.ok(&child, SUB_AGENT_SNAPSHOT)
        .ok(&mount_url("sessions/conv_a"), r#"{"id":"conv_a","status":"running","created_at":1,"host_id":"host_a","permission_level":4,"pending_elicitations":[{"elicitation_id":"ask1","params":{"target_session_id":"conv_child","message":"Ok?"}}]}"#)
        .on("POST", &files, 201, r#"{"id":"file_1","session_id":"conv_child"}"#)
        .ok(&changes, r#"{"object":"list","data":[]}"#).on_ok("POST", &resolve, r#"{"queued":false}"#).ok(&mount_url("sessions/conv_side"), SIDE_CHAT_SNAPSHOT);
    let base = format!("https://dbc-1.cloud.{WORKSPACE_DOMAIN}{MOUNT}");
    let c = core(http);
    run(c.connect(ServerEndpoint::new(&format!("{base}?o=123")).unwrap(), Some(SecretString::new("token")), None)).unwrap();
    run(c.listed_page(None, DEFAULT_PAGE_LIMIT, ListedSessions::WithArchived)).unwrap();
    run(c.resolve_decision("conv_a", "ask1", &DecisionResponse::Approve)).unwrap();
    let item = c.add_attachment("conv_child", UploadFile::new("n.txt", Some("text/plain"), b"x".to_vec()).unwrap()).unwrap();
    run(c.upload_first_attachment("conv_child", item, "fixture")).unwrap();
    run(c.workspace_changes("conv_child", "default")).unwrap();
    let ev = crate::reducer::decode_event(json_str(r#"{"type":"session.created","conversation_id":"conv_a","child_session_id":"conv_live"}"#), "conv_a").unwrap().unwrap();
    c.record_stream_event("conv_a", &ev);
    let sk = |id| c.slice_key(&format!("/v1/sessions/{id}/stream"));
    let (need_live, need_side, res_side) = (c.stream_needs_host("conv_live"), c.stream_needs_host("conv_side"), run(c.resolve_session_host("conv_side")));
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
    asserts! { [&resolve, &files, &changes].iter().all(|p| slice_keys(c.transport(), p) == "host_a"); !need_live; need_side; res_side; }
    eqs! { (sk("conv_live").as_deref(), sk_after_true, sk("conv_side").as_deref()) => (Some("host_a"), None, Some("host_a")); }
}

#[test]
fn sandbox_profiles_github_and_fork_defaults() {
    let set_src = |t: &RouteTransport, repos: &str| {
        t.ok("/v1/sessions/conv_src", format!(
            r#"{{"id":"conv_src","status":"idle","created_at":1,"permission_level":4,"labels":{{"omnigent.sandbox.repo":"{repos}"}},"sandbox_profile":{{"id":"p1","name":"GPU","provider":"modal","revision":"r1"}}}}"#
        ));
    };
    let t = RouteTransport::local();
    t.ok("/v1/sandbox-profiles", r#"{"profiles":[{"id":"p1","name":"GPU","description":"","provider":"modal","revision":"r1"}],"managed_providers":["modal"],"next_cursor":null}"#)
        .ok("/v1/connections/github/repos/org/app/branches", r#"{"connected":true,"branches":["main","dev"]}"#)
        .ok("/v1/connections/github/repos", r#"{"connected":true,"repos":[{"full_name":"o/r"}],"truncated":true}"#);
    let c = connected(t);
    let profiles = run(c.sandbox_profiles("modal", "  gp ", Some("p1"))).unwrap();
    let req = c.transport().taken().pop().unwrap();
    for_cases! { (k, v) in { ("provider", "modal"); ("search", "gp"); ("profile_id", "p1"); ("limit", "20"); } {
        assert_eq!(query_value(&req, k).as_deref(), Some(v), "{k}");
    }}
    let listing = run(c.github_repos()).unwrap();
    let t2 = RouteTransport::local();
    set_src(&t2, "https://github.com/o/a#main https://github.com/o/b");
    t2.ok("/v1/info", r#"{"single_user":true,"accounts_enabled":false,"session_fork_workspaces":true}"#)
        .queue("GET", "/v1/sessions/conv_src/resources/repository-branches", [
            (200, r#"{"repositories":[{"url":"https://github.com/o/a","branch":"feat","pushed":true},{"url":"https://github.com/o/b","branch":"wip","pushed":false}]}"#),
            (404, r#"{"detail":"no"}"#),
        ]);
    let c2 = connected(t2);
    let (d, fb) = (run(c2.fork_sandbox_defaults("conv_src")).unwrap(), run(c2.fork_sandbox_defaults("conv_src")).unwrap());
    let got: Vec<_> = d.repos.iter().map(|r| format!("{}#{}", r.url, r.branch)).collect();
    let lim = core_local();
    set_src(lim.transport(), "https://github.com/o/a https://github.com/o/b");
    lim.transport().ok("/v1/info", r#"{"single_user":true,"accounts_enabled":false,"session_fork_workspaces":false}"#);
    let defs = run(lim.fork_sandbox_defaults("conv_src")).unwrap();
    asserts! {
        profiles.profiles[0].id == "p1" && profiles.requires_profile("modal") && !profiles.has_more;
        listing.repos[0].clone_url == "https://github.com/o/r.git" && listing.truncated;
        d.profile.unwrap().revision == "r1" && d.branch_check_error.is_none();
        fb.repos[0].branch == "main" && fb.branch_check_error.is_some();
        lim.transport().taken().iter().all(|r| !path_of(r).ends_with("repository-branches"));
    }
    chk! { run(c.github_branches("org/../x")) => Err(E::InvalidIdentifier { .. }); }
    eqs! {
        (run(c.github_branches("org/app")).unwrap(), d.notes.len(), defs.repos.len()) => (vec!["main".into(), "dev".into()], 1, 2);
        got.join(" ") => "https://github.com/o/a#feat https://github.com/o/b#";
    }
}

#[test]
fn wake_stop_guards_and_launch_stage_notifications() {
    let core = core_local();
    let op = |kind| run(core.sandbox_operation("conv_a", kind));
    cache_row(&core, r#"{"id":"conv_a","status":"idle","created_at":1,"permission_level":1}"#);
    let (ro_err, ro_lines) = (op(Wake), lines_after_connect(&core).len());
    core.transport().queue("POST", "/v1/sessions/conv_a/events", [
        (202, r#"{"queued":false,"recovered":true,"recovery":"runner_relaunched"}"#),
        (202, r#"{"queued":false,"recovered":false,"recovery":"already_connected"}"#),
        (204, ""),
        (503, r#"{"error":{"code":"runner_unavailable","message":"No runner available."}}"#),
        (503, "<html>busy</html>"),
        (200, r#"{"queued":false}"#),
    ]);
    cache_row(&core, r#"{"id":"conv_a","status":"idle","created_at":1,"permission_level":2}"#);
    let (w1, w2, st, rej) = (op(Wake), op(Wake), op(Stop), op(Wake));
    for want in ["answered HTTP 503", "`recovered` is missing"] {
        chk! { op(Wake) => Err(E::DeliveryUncertain { detail }) if detail.contains(want); }
    }
    let (retry, stop) = (json!({"type": "retry_session", "data": {}}), json!({"type": "stop_session", "data": {}}));
    eqs! {
        (ro_err, ro_lines, w1, w2, st) => (Err(E::ReadOnly), 0, Ok(Started), Ok(AlreadyRunning), Ok(Stopped));
        (rej, lines_after_connect(&core).len()) => (Err(E::Rejected { status: 503, message: "No runner available.".into() }), 6);
        core.transport().write_bodies()[..3] => [retry.clone(), retry, stop];
    }
    let c2 = core_ok("/v1/sessions/conv_a/items", r#"{"data":[],"has_more":false}"#);
    let rec = record(&c2);
    let stage_of = |ev: ClientEvent| -> Option<Option<LaunchStage>> {
        let ClientEvent::SessionsChanged { sessions } = ev else { return None; };
        Some(sessions[0].configuration.as_ref().and_then(|c| c.sandbox_launch.as_ref()).map(|l| l.stage))
    };
    for_cases! { (st, want) in {
        (Some(r#"{"stage":"provisioning","provider":"example"}"#), &[Some(Provisioning)][..]);
        (None, &[][..]); (Some(r#"{"stage":"cloning"}"#), &[Some(Cloning)][..]); (Some("null"), &[None][..]);
    } {
        if let Some(s) = st {
            c2.transport().ok("/v1/sessions/conv_a", format!(
                r#"{{"id":"conv_a","status":"idle","created_at":1,"permission_level":4,"harness":"codex-native","runner_id":null,"runner_online":false,"host_id":null,"sandbox_status":{s}}}"#
            ));
        }
        run(c2.conversation_snapshot("conv_a")).unwrap();
        assert_eq!(rec.take().into_iter().filter_map(stage_of).collect::<Vec<_>>(), want);
    }}
}
