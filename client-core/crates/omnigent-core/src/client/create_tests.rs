//! Session creation REST tests, ported from `NativeLab`'s `SessionCreationTests`.

#![allow(clippy::too_many_lines, reason = "consolidated test cases")]
use std::pin::pin;

use serde_json::{Value, json};

use super::ClientEvent;
use super::SessionError::{
    self, Creation, DeliveryUncertain, ExecutionUnavailable, InvalidIdentifier, InvalidPagination,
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
    let workspaces = ws.iter().map(|w| (*w).to_owned()).collect();
    SandboxTarget {
        workspaces,
        host_id: Some(HEX_ID.into()),
        ..SandboxTarget::default()
    }
}
fn assert_unavail<T>(res: &Result<T, SessionError>) {
    assert!(matches!(res, Err(Creation(Unavailable(_)))));
}

#[test]
fn catalog_pagination_and_host_filesystem() {
    let http = stub();
    load(
        &http,
        "CatalogPaginatesAndDeduplicatesDurableAgentIDs.jsonl",
    );
    let cat = run(connected(http).creation_catalog()).unwrap();
    let ids: Vec<_> = cat.agents.iter().map(|a| a.id.as_str()).collect();
    assert_eq!(ids, ["ag_first", "ag_codex"]);

    let http = stub();
    let info = r#"{"single_user":true,"accounts_enabled":false,"agent_install":true}"#;
    http.ok("/v1/info", info);
    let mk =
        |i| json!({"id": format!("ag_{i}"), "name": format!("n{i}"), "harness": "codex-native"});
    let over = json_str(r#"{"id":"ag_over","name":"over-limit","harness":"codex-native"}"#);
    let rows: Vec<Value> = (0..50).map(mk).chain([over]).collect();
    let p1 = r#"{"data":[{"id":"ag_codex","name":"n0","harness":"codex-native","builtin":true}],"has_more":false}"#.to_owned();
    let p2 = json!({"data": rows, "has_more": true, "last_id": "ag_over"}).to_string();
    http.queue_ok("GET", "/v1/agents", [p1, p2]);
    let cat = run(connected(http).creation_catalog()).unwrap();
    assert!(cat.capabilities.agent_install && !cat.agents.iter().any(|x| x.id == "ag_over"));

    let http = stub();
    let pg = |id: &str| {
        format!(
            r#"{{"data":[{{"id":"ag_codex","name":"n","harness":"codex-native"}}],"has_more":true,"last_id":"{id}"}}"#
        )
    };
    http.queue_ok("GET", "/v1/agents", [pg("ag_1"), pg("ag_2"), pg("ag_1")]);
    assert_eq!(
        run(connected(http).creation_catalog()),
        Err(InvalidPagination)
    );

    let http = stub();
    load(
        &http,
        "DirectoryPaginationUsesPathAndDoesNotOfferFiles.jsonl",
    );
    let core = connected(http);
    let ws = run(core.creation_workspaces("host_a")).unwrap();
    let paths: Vec<_> = ws.iter().map(|w| w.path.as_str()).collect();
    let after = query_value(&core.transport().taken().pop().unwrap(), "after");
    assert_eq!(
        (paths.as_slice(), after.as_deref()),
        (
            &["/home/alpha", "/home/project"][..],
            Some("/home/notes.txt")
        )
    );

    let core = connected(stub());
    let api = core.transport();
    api.ok("/v1/hosts/host_a/filesystem", r#"{"data":[{"name":"src","path":"/Users/me/src","type":"directory"}],"has_more":false}"#)
        .ok("/v1/hosts/host_a/filesystem/Users/me/my%20repo", r#"{"data":[{"name":"app","path":"/Users/me/my repo/app","type":"directory"}],"has_more":false}"#)
        .queue("GET", "/v1/hosts/host_a/worktrees", [(200, r#"{"object":"list","data":[{"path":"/r","branch":"main","is_main":true,"detached":false}]}"#), (400, r#"{"detail":"not a git repository"}"#)]);
    let home = run(core.host_directory("host_a", None)).unwrap();
    assert_eq!(home.path.as_deref(), Some("/Users/me"));
    assert_eq!(
        run(core.host_entries("host_a", "/Users/me/my repo/")).unwrap()[0].name,
        "app"
    );
    assert!(matches!(
        run(core.host_directory("host_a", Some("relative"))),
        Err(InvalidIdentifier { .. })
    ));
    assert!(run(core.host_worktrees("host_a", "/r")).unwrap()[0].is_main);
    assert_eq!(run(core.host_worktrees("host_a", "/tmp")), Ok(Vec::new()));
}

#[test]
fn external_host_contract_options_and_revalidation() {
    let core = connected(stub());
    let rec = record(&core);
    let mut val = sel();
    (val.model, val.workspace) = (Some("provider-model".into()), " /work/project ".into());
    assert_eq!(
        run(core.create_session(&val, " Review "))
            .unwrap()
            .session_id,
        "conv_created"
    );
    let first = &core.transport().writes()[0];
    let want = envelopes(&format!("{CREATION}{EXT_FIX}"))[0].body.clone();
    assert_eq!(Some(body_json(first)), want);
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
    let w1 = &core.transport().writes()[1];
    let b1 = body_json(w1);
    assert_eq!(header(w1, "X-Omnigent-Native-Browser-Relay"), Some("on"));
    assert_eq!(
        header(w1, super::TIMEZONE_HEADER),
        Some("America/Argentina/Buenos_Aires")
    );
    let args = json_str(r#"["--sandbox","danger-full-access","--ask-for-approval","never"]"#);
    let g = json_str(r#"{"branch_name":"feature/x","base_branch":"main"}"#);
    assert!(b1["terminal_launch_args"] == args && b1["git"] == g);

    let (mut bad_p, mut bad_g) = (sel(), sel());
    bad_p.project_id = Some("../x".into());
    bad_g.git = Some(git("bad name", None));
    assert!(matches!(
        run(core.create_session(&bad_p, "")),
        Err(InvalidIdentifier { .. })
    ));
    assert_unavail(&run(core.create_session(&bad_g, "")));
    assert_unavail(&run(core.create_session(&sel(), &"\u{1F600}".repeat(121))));
    assert_eq!(posts(core.transport()), 2);

    let http = stub();
    load(
        &http,
        "UnadvertisedModelBlocksPostButDefaultNeedsNoModelCatalog.json",
    );
    let core = connected(http);
    let mut with_m = sel();
    with_m.model = Some("provider-model".into());
    assert_unavail(&run(core.create_session(&with_m, "")));
    assert_eq!(posts(core.transport()), 0);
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
            run(core.create_session(&sel(), "")),
            Err(Creation(Uncertain))
        );
        assert_eq!(posts(core.transport()), 1);
    }
    let http = stub();
    let gate = http.gate("POST", "/v1/sessions");
    let core = connected(http);
    let chosen = sel();
    let mut creating = pin!(core.create_session(&chosen, ""));
    assert!(still_pending(creating.as_mut()));
    core.disconnect();
    gate.open();
    assert_eq!(run(creating).unwrap_err(), Creation(Uncertain));

    let http = stub();
    load(&http, "ValidationRejectionProvidesServerExplanation.json");
    let rej = Rejected {
        status: 400,
        message: "workspace does not exist".into(),
    };
    assert_eq!(
        run(connected(http).create_session(&sel(), "")),
        Err(Creation(rej))
    );
    let http = stub();
    http.on("POST", "/v1/sessions", 401, "{}");
    let core = connected(http);
    assert_eq!(
        run(core.create_session(&sel(), "")),
        Err(Unauthorized { reason: None })
    );
    assert!(!core.is_connected());

    let http = stub();
    load(
        &http,
        "AcceptedIDSurvivesUnknownSnapshotShapeAndFailedHydration.json",
    );
    let core = connected(http);
    let r = run(core.create_session(&sel(), "")).unwrap();
    assert!(r.session_id == "conv_created" && r.summary.is_none());

    let ev = "/v1/sessions/conv_created/events";
    let core = connected(stub());
    core.transport().on("POST", ev, 500, "{}");
    let c = run(core.create_session_and_send(&sel(), "", "First")).unwrap();
    assert!(matches!(
        c.first_message,
        FirstMessage::Failed(DeliveryUncertain { .. })
    ));
    assert_eq!(core.acknowledge_uncertain_send("conv_created"), Ok(true));
    core.transport()
        .on("POST", ev, 202, r#"{"queued":true,"item_id":"item_1"}"#);
    core.set_live_session("conv_created", true);
    let sent = run(core.send_message("conv_created", "First")).unwrap();
    assert_eq!(sent.submission.item_id.as_deref(), Some("item_1"));
    assert_eq!(
        first_message_title("[Attached file: a.txt]\n  Fix   build "),
        Some("Fix build".into())
    );
}

#[test]
fn sandbox_creation_model_preview_and_capabilities() {
    let http = stub();
    let multi = r#"{"single_user":true,"accounts_enabled":false,"managed_sandboxes_enabled":true,"sandbox_provider":"modal","sandbox_providers":["modal","agent_sandbox"],"sandbox_provider_capabilities":{"agent_sandbox":{"multi_repo":true}},"request_managed_sandbox_host_id":true}"#;
    http.ok("/v1/info", multi);
    let core = connected(http);
    let mut tgt = sandbox(&["https://github.com/o/a", "git@github.com:o/b.git#dev"]);
    tgt.provider = Some("agent_sandbox".into());
    tgt.profile = Some(("prof_1".into(), "rev_2".into()));
    let mut codex = sel();
    (codex.reasoning_effort, codex.approval_mode) = (Some("high".into()), Some("bypass".into()));
    let id = run(core.create_sandbox_session(&codex, &tgt, ""))
        .unwrap()
        .session_id;
    let b = core.transport().last_body();
    assert!(b["sandbox_provider"] == "agent_sandbox" && b["host_id"] == HEX_ID);
    assert_eq!(b["labels"]["omnigent.codex_native.bypass_sandbox"], "1");
    let row = format!(
        r#"{{"id":"{id}","status":"idle","created_at":1,"permission_level":4,"harness":"codex-native","runner_id":null,"runner_online":false,"host_id":null}}"#
    );
    cache_row(&core, &row);
    core.transport()
        .ok(&format!("/v1/sessions/{id}/events"), r#"{"queued":true}"#);
    assert!(
        run(core.send_first_message(&id, "first"))
            .unwrap()
            .submission
            .queued
    );
    assert!(matches!(
        run(core.send_first_message(&id, "again")),
        Err(ExecutionUnavailable { .. })
    ));
    assert_unavail(&run(core.create_sandbox_session(
        &sel(),
        &sandbox(&["https://user@github.com/o/a"]),
        "",
    )));

    let http = stub();
    let info = r#"{"single_user":true,"accounts_enabled":false,"managed_sandboxes_enabled":true,"sandbox_provider":"modal","sandbox_providers":["modal"],"sandbox_provider_capabilities":{"modal":{"inference_models":true}}}"#;
    let prev = r#"{"models":[{"id":"m","model":"provider-model"}],"configured":true,"configuration_revision":"cfg_7","status":"ready"}"#;
    http.ok("/v1/info", info).ok(PREVIEW, prev);
    let core = connected(http);
    let make = |m: &str| {
        let mut s = sel();
        s.model = Some(m.into());
        run(core.create_sandbox_session(&s, &sandbox(&[]), ""))
    };
    make("provider-model").unwrap();
    assert_eq!(
        core.transport().last_body()["inference_configuration_revision"],
        "cfg_7"
    );
    assert_unavail(&make("retired"));
    core.transport()
        .on("GET", PREVIEW, 404, r#"{"detail":"Not Found"}"#);
    make("retired").unwrap();
    assert!(
        core.transport()
            .last_body()
            .get("inference_configuration_revision")
            .is_none()
    );
    let r409 = r#"{"detail":{"code":"inference_configuration_changed","message":"Refresh."}}"#;
    core.transport().on("POST", "/v1/sessions", 409, r409);
    assert!(matches!(
        make("retired"),
        Err(Creation(Rejected { status: 409, .. }))
    ));

    let path = "/v1/sandbox-providers/modal/harnesses/claude-native/model-options";
    let cases = [
        (
            r#"{"configured":true,"status":"ready","models":[{"id":"a","model":"a"},{"id":"q","model":"q","hidden":true}]}"#,
            Ready,
            1,
        ),
        (
            r#"{"configured":false,"status":"unsupported","error":"No","models":[]}"#,
            Unsupported,
            0,
        ),
        (r#"{"models":[]}"#, Empty, 0),
    ];
    for (body, status, count) in cases {
        let p =
            run(core_ok(path, body).sandbox_model_preview("modal", "claude-native", "ag_claude"))
                .unwrap();
        assert!(p.status == status && p.models.len() == count);
    }
    let raw = r#"{"sandbox_provider_capabilities":{"modal":{"default_models":true},"gateway":{"default_models":true,"inference_models":true},"e2b":{"multi_repo":true}}}"#;
    let caps = CreationCapabilities::from_value(&json_str(raw)).unwrap();
    assert!(caps.default_model_providers == ["modal"] && caps.multi_repo_providers == ["e2b"]);
}
