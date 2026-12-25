//! Session creation REST tests, ported from `NativeLab`'s `SessionCreationTests`.

#![allow(clippy::too_many_lines, reason = "consolidated test cases")]
use super::ClientEvent;
use super::SessionError::{
    Creation, DeliveryUncertain, ExecutionUnavailable, InvalidIdentifier, InvalidPagination,
    Unauthorized,
};
use super::create::{FirstMessage, first_message_title};
use super::test_support::{
    RouteTransport, body_json, cache_row, connected, core_ok, envelopes, header, json_str,
    query_value, record, run, still_pending,
};
use crate::creation::CreationError::{Rejected, Unavailable, Uncertain};
use crate::creation::{CreationCapabilities, CreationGit, CreationSelection, SandboxTarget};
use crate::sandbox::SandboxModelStatus::{Empty, Ready, Unsupported};
use crate::testing::{asserts, chk, eqs, for_cases};
use serde_json::{Value, json};
use std::pin::pin;
const CREATION: &str = "sessions/SessionCreation--";
const PREVIEW: &str = "/v1/sandbox-providers/modal/harnesses/codex-native/model-options";
const EXT_FIX: &str = "201PostsExactExternalHostContractWithoutInitialPrompt.json";
const HEX_ID: &str = "0123456789abcdef0123456789abcdef";
fn sel() -> CreationSelection {
    CreationSelection {
        host_id: "host_a".into(),
        agent_id: "ag_codex".into(),
        workspace: "/work/project".into(),
        ..CreationSelection::default()
    }
}
fn git(branch: &str, base: Option<&str>) -> CreationGit {
    CreationGit {
        branch_name: branch.into(),
        base_branch: base.map(str::to_owned),
        existing_worktree: false,
    }
}
fn load(http: &RouteTransport, name: &str) {
    http.load(&format!("{CREATION}{name}"));
}
fn stub() -> RouteTransport {
    let http = RouteTransport::local();
    for shared in ["hosts", "agents", "model-options"] {
        load(&http, &format!("_shared--{shared}.json"));
    }
    load(&http, EXT_FIX);
    http
}
fn posts(http: &RouteTransport) -> usize {
    http.taken().iter().filter(|r| r.method == "POST").count()
}
fn sandbox(ws: &[&str]) -> SandboxTarget {
    SandboxTarget {
        workspaces: ws.iter().map(|w| (*w).to_owned()).collect(),
        host_id: Some(HEX_ID.into()),
        ..SandboxTarget::default()
    }
}

#[test]
fn catalog_pagination_and_host_filesystem() {
    let http = stub();
    load(
        &http,
        "CatalogPaginatesAndDeduplicatesDurableAgentIDs.jsonl",
    );
    let cat1 = run(connected(http).creation_catalog()).unwrap();
    let http2 = stub();
    http2.ok(
        "/v1/info",
        r#"{"single_user":true,"accounts_enabled":false,"agent_install":true}"#,
    );
    let rows: Vec<Value> = (0..50).map(|i| json!({"id": format!("ag_{i}"), "name": format!("n{i}"), "harness": "codex-native"}))
        .chain([json_str(r#"{"id":"ag_over","name":"over-limit","harness":"codex-native"}"#)]).collect();
    http2.queue_ok("GET", "/v1/agents", [
        r#"{"data":[{"id":"ag_codex","name":"n0","harness":"codex-native","builtin":true}],"has_more":false}"#.to_owned(),
        json!({"data": rows, "has_more": true, "last_id": "ag_over"}).to_string(),
    ]);
    let cat2 = run(connected(http2).creation_catalog()).unwrap();
    let http3 = stub();
    let pg = |id: &str| {
        format!(
            r#"{{"data":[{{"id":"ag_codex","name":"n","harness":"codex-native"}}],"has_more":true,"last_id":"{id}"}}"#
        )
    };
    http3.queue_ok("GET", "/v1/agents", [pg("ag_1"), pg("ag_2"), pg("ag_1")]);
    let http4 = stub();
    load(
        &http4,
        "DirectoryPaginationUsesPathAndDoesNotOfferFiles.jsonl",
    );
    let core4 = connected(http4);
    let ws = run(core4.creation_workspaces("host_a")).unwrap();
    let after = query_value(&core4.transport().taken().pop().unwrap(), "after");
    let core5 = connected(stub());
    core5.transport()
        .ok("/v1/hosts/host_a/filesystem", r#"{"data":[{"name":"src","path":"/Users/me/src","type":"directory"}],"has_more":false}"#)
        .ok("/v1/hosts/host_a/filesystem/Users/me/my%20repo", r#"{"data":[{"name":"app","path":"/Users/me/my repo/app","type":"directory"}],"has_more":false}"#)
        .queue("GET", "/v1/hosts/host_a/worktrees", [(200, r#"{"object":"list","data":[{"path":"/r","branch":"main","is_main":true,"detached":false}]}"#), (400, r#"{"detail":"not a git repository"}"#)]);
    let home = run(core5.host_directory("host_a", None)).unwrap();
    let entries = run(core5.host_entries("host_a", "/Users/me/my repo/")).unwrap();
    let wt1 = run(core5.host_worktrees("host_a", "/r")).unwrap();
    asserts! { cat2.capabilities.agent_install; !cat2.agents.iter().any(|x| x.id == "ag_over"); wt1[0].is_main; }
    chk! { run(core5.host_directory("host_a", Some("relative"))) => Err(InvalidIdentifier { .. }); }
    eqs! {
        cat1.agents.iter().map(|a| a.id.as_str()).collect::<Vec<_>>() => ["ag_first", "ag_codex"];
        run(connected(http3).creation_catalog()) => Err(InvalidPagination);
        (ws.iter().map(|w| w.path.as_str()).collect::<Vec<_>>(), after.as_deref()) => (vec!["/home/alpha", "/home/project"], Some("/home/notes.txt"));
        (home.path.as_deref(), entries[0].name.as_str(), run(core5.host_worktrees("host_a", "/tmp"))) => (Some("/Users/me"), "app", Ok(Vec::new()));
    }
}

#[test]
fn external_host_contract_options_and_revalidation() {
    let core = connected(stub());
    let rec = record(&core);
    let mut val = sel();
    (val.model, val.workspace) = (Some("provider-model".into()), " /work/project ".into());
    let sid = run(core.create_session(&val, " Review "))
        .unwrap()
        .session_id;
    let first_body = body_json(&core.transport().writes()[0]);
    let want = envelopes(&format!("{CREATION}{EXT_FIX}"))[0].body.clone();
    assert!(rec.take().iter().any(|e| matches!(e, ClientEvent::SessionsChanged { sessions } if sessions[0].id == "conv_created")));
    core.set_native_browser_relay(true);
    core.set_timezone(Some("America/Argentina/Buenos_Aires"));
    let mut full = sel();
    (full.reasoning_effort, full.approval_mode) = (Some("high".into()), Some("full-access".into()));
    (full.project_id, full.git) = (
        Some("proj_1".into()),
        Some(git(" feature/x ", Some("main"))),
    );
    run(core.create_session(&full, &"\u{1F600}".repeat(120))).unwrap();
    let w1 = core.transport().writes().remove(1);
    let b1 = body_json(&w1);
    let (mut bad_p, mut bad_g) = (sel(), sel());
    (bad_p.project_id, bad_g.git) = (Some("../x".into()), Some(git("bad name", None)));
    let http2 = stub();
    load(
        &http2,
        "UnadvertisedModelBlocksPostButDefaultNeedsNoModelCatalog.json",
    );
    let core2 = connected(http2);
    let mut with_m = sel();
    with_m.model = Some("provider-model".into());
    chk! {
        run(core.create_session(&bad_p, "")) => Err(InvalidIdentifier { .. });
        run(core.create_session(&bad_g, "")) => Err(Creation(Unavailable(_)));
        run(core.create_session(&sel(), &"\u{1F600}".repeat(121))) => Err(Creation(Unavailable(_)));
        run(core2.create_session(&with_m, "")) => Err(Creation(Unavailable(_)));
    }
    eqs! {
        (sid.as_str(), Some(first_body)) => ("conv_created", want);
        (header(&w1, "X-Omnigent-Native-Browser-Relay"), header(&w1, super::TIMEZONE_HEADER)) => (Some("on"), Some("America/Argentina/Buenos_Aires"));
        (b1["terminal_launch_args"].clone(), b1["git"].clone()) => (json_str(r#"["--sandbox","danger-full-access","--ask-for-approval","never"]"#), json_str(r#"{"branch_name":"feature/x","base_branch":"main"}"#));
        (posts(core.transport()), posts(core2.transport())) => (2, 0);
    }
}

#[test]
fn creation_uncertainty_failures_and_create_and_send() {
    let cases = envelopes(&format!(
        "{CREATION}UncertainWritesAreNeverAutomaticallyRetried.jsonl"
    ));
    assert_eq!(cases.len(), 11);
    for case in cases {
        let http = stub();
        http.enqueue("POST", "/v1/sessions", vec![case.reply]);
        let core = connected(http);
        assert_eq!(
            (
                run(core.create_session(&sel(), "")),
                posts(core.transport())
            ),
            (Err(Creation(Uncertain)), 1)
        );
    }
    let http = stub();
    let gate = http.gate("POST", "/v1/sessions");
    let core = connected(http);
    let chosen = sel();
    let mut creating = pin!(core.create_session(&chosen, ""));
    assert!(still_pending(creating.as_mut()));
    core.disconnect();
    gate.open();
    let http_rej = stub();
    load(
        &http_rej,
        "ValidationRejectionProvidesServerExplanation.json",
    );
    let http_401 = stub();
    http_401.on("POST", "/v1/sessions", 401, "{}");
    let core_401 = connected(http_401);
    let res_401 = run(core_401.create_session(&sel(), ""));
    let http_acc = stub();
    load(
        &http_acc,
        "AcceptedIDSurvivesUnknownSnapshotShapeAndFailedHydration.json",
    );
    let acc = run(connected(http_acc).create_session(&sel(), "")).unwrap();
    let ev = "/v1/sessions/conv_created/events";
    let core_send = connected(stub());
    core_send.transport().on("POST", ev, 500, "{}");
    let cs = run(core_send.create_session_and_send(&sel(), "", "First")).unwrap();
    let ack = core_send.acknowledge_uncertain_send("conv_created");
    core_send
        .transport()
        .on("POST", ev, 202, r#"{"queued":true,"item_id":"item_1"}"#);
    core_send.set_live_session("conv_created", true);
    let sent = run(core_send.send_message("conv_created", "First")).unwrap();
    asserts! { !core_401.is_connected(); acc.summary.is_none(); }
    chk! { cs.first_message => FirstMessage::Failed(DeliveryUncertain { .. }); }
    eqs! {
        run(creating).unwrap_err() => Creation(Uncertain);
        run(connected(http_rej).create_session(&sel(), "")) => Err(Creation(Rejected { status: 400, message: "workspace does not exist".into() }));
        (res_401, acc.session_id.as_str(), ack, sent.submission.item_id.as_deref()) => (Err(Unauthorized { reason: None }), "conv_created", Ok(true), Some("item_1"));
        first_message_title("[Attached file: a.txt]\n  Fix   build ") => Some("Fix build".into());
    }
}

#[test]
fn sandbox_creation_model_preview_and_capabilities() {
    let http = stub();
    http.ok("/v1/info", r#"{"single_user":true,"accounts_enabled":false,"managed_sandboxes_enabled":true,"sandbox_provider":"modal","sandbox_providers":["modal","agent_sandbox"],"sandbox_provider_capabilities":{"agent_sandbox":{"multi_repo":true}},"request_managed_sandbox_host_id":true}"#);
    let core = connected(http);
    let mut tgt = sandbox(&["https://github.com/o/a", "git@github.com:o/b.git#dev"]);
    (tgt.provider, tgt.profile) = (
        Some("agent_sandbox".into()),
        Some(("prof_1".into(), "rev_2".into())),
    );
    let mut codex = sel();
    (codex.reasoning_effort, codex.approval_mode) = (Some("high".into()), Some("bypass".into()));
    let id = run(core.create_sandbox_session(&codex, &tgt, ""))
        .unwrap()
        .session_id;
    let b = core.transport().last_body();
    cache_row(
        &core,
        &format!(
            r#"{{"id":"{id}","status":"idle","created_at":1,"permission_level":4,"harness":"codex-native","runner_id":null,"runner_online":false,"host_id":null}}"#
        ),
    );
    core.transport()
        .ok(&format!("/v1/sessions/{id}/events"), r#"{"queued":true}"#);
    let q_first = run(core.send_first_message(&id, "first"))
        .unwrap()
        .submission
        .queued;
    let q_again = run(core.send_first_message(&id, "again"));
    let bad_url =
        run(core.create_sandbox_session(&sel(), &sandbox(&["https://user@github.com/o/a"]), ""));
    let http2 = stub();
    http2.ok("/v1/info", r#"{"single_user":true,"accounts_enabled":false,"managed_sandboxes_enabled":true,"sandbox_provider":"modal","sandbox_providers":["modal"],"sandbox_provider_capabilities":{"modal":{"inference_models":true}}}"#)
        .ok(PREVIEW, r#"{"models":[{"id":"m","model":"provider-model"}],"configured":true,"configuration_revision":"cfg_7","status":"ready"}"#);
    let core2 = connected(http2);
    let make = |m: &str| {
        let mut s = sel();
        s.model = Some(m.into());
        run(core2.create_sandbox_session(&s, &sandbox(&[]), ""))
    };
    make("provider-model").unwrap();
    let rev = core2.transport().last_body()["inference_configuration_revision"].clone();
    let retired = make("retired");
    core2
        .transport()
        .on("GET", PREVIEW, 404, r#"{"detail":"Not Found"}"#);
    make("retired").unwrap();
    let no_rev = core2
        .transport()
        .last_body()
        .get("inference_configuration_revision")
        .is_none();
    core2.transport().on(
        "POST",
        "/v1/sessions",
        409,
        r#"{"detail":{"code":"inference_configuration_changed","message":"Refresh."}}"#,
    );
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
    let caps = CreationCapabilities::from_value(&json_str(r#"{"sandbox_provider_capabilities":{"modal":{"default_models":true},"gateway":{"default_models":true,"inference_models":true},"e2b":{"multi_repo":true}}}"#)).unwrap();
    asserts! { q_first; no_rev; }
    chk! { q_again => Err(ExecutionUnavailable { .. }); bad_url => Err(Creation(Unavailable(_))); retired => Err(Creation(Unavailable(_))); r409 => Err(Creation(Rejected { status: 409, .. })); }
    eqs! {
        (b["sandbox_provider"].as_str(), b["host_id"].as_str(), b["labels"]["omnigent.codex_native.bypass_sandbox"].as_str(), rev.as_str()) => (Some("agent_sandbox"), Some(HEX_ID), Some("1"), Some("cfg_7"));
        (caps.default_model_providers, caps.multi_repo_providers) => (vec!["modal".to_owned()], vec!["e2b".to_owned()]);
    }
}
