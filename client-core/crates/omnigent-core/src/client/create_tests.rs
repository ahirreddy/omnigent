//! Session creation REST tests, ported from `NativeLab`'s `SessionCreationTests`.

use std::pin::pin;

use serde_json::{Value, json};

use super::SessionError::{
    self, Creation, DeliveryUncertain, ExecutionUnavailable, InvalidIdentifier, InvalidPagination,
    MalformedResponse, Unauthorized,
};
use super::create::{FirstMessage, first_message_title};
use super::test_support::{
    RouteTransport, body_json, cache_row, connected, core_ok, envelopes, header, json_str, path_of,
    query_value, record, run, still_pending,
};
use super::{ClientCore, ClientEvent};
use crate::creation::CreationError::{Rejected, Unavailable, Uncertain};
use crate::creation::{CreationCapabilities, CreationGit, CreationSelection, SandboxTarget};
use crate::sandbox::SandboxModelStatus::{
    Empty, Ready, Unavailable as ModelUnavailable, Unsupported,
};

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

fn git(branch: &str, base: Option<&str>, existing: bool) -> CreationGit {
    let base_branch = base.map(str::to_owned);
    CreationGit {
        branch_name: branch.into(),
        base_branch,
        existing_worktree: existing,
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

fn with_agent_install(http: &RouteTransport) {
    let info = r#"{"single_user":true,"accounts_enabled":false,"agent_install":true,"managed_sandboxes_enabled":true,"sandbox_providers":["modal","docker"]}"#;
    http.ok("/v1/info", info);
}

fn assert_unavail<T>(res: &Result<T, SessionError>) {
    assert!(matches!(res, Err(Creation(Unavailable(_)))));
}

#[test]
fn catalog_paginates_deduplicates_caps_user_agents_and_stops_cycles() {
    let http = stub();
    let f = "CatalogPaginatesAndDeduplicatesDurableAgentIDs.jsonl";
    load(&http, f);
    let core = connected(http);
    let cat = run(core.creation_catalog()).unwrap();
    let ids: Vec<_> = cat.agents.iter().map(|a| a.id.as_str()).collect();
    assert!(ids == ["ag_first", "ag_codex"] && !cat.capabilities.agent_install);
    let reqs = core.transport().taken();
    assert!(
        reqs.iter()
            .all(|r| r.method == "GET" && query_value(r, "scope").is_none())
    );
    let pages: Vec<_> = reqs.iter().filter(|r| path_of(r) == "/v1/agents").collect();
    assert_eq!(query_value(pages[1], "after").as_deref(), Some("ag_first"));
    // User-installed agents are paged with scope=user, deduplicated, and capped at 50 root names.
    let http = stub();
    with_agent_install(&http);
    let a = json_str(r#"{"id":"ag_fork","name":"n0","harness":"codex-native"}"#);
    let b = json_str(r#"{"id":"ag_over","name":"over-limit","harness":"codex-native"}"#);
    let mk =
        |i| json!({"id": format!("ag_{i}"), "name": format!("n{i}"), "harness": "codex-native"});
    let rows: Vec<Value> = (0..50).map(mk).chain([a, b]).collect();
    let p1 = r#"{"data":[{"id":"ag_codex","name":"n0","harness":"codex-native","builtin":true}],"has_more":false}"#.to_owned();
    let p2 = json!({"data": rows, "has_more": true, "last_id": "ag_over"}).to_string();
    http.queue_ok("GET", "/v1/agents", [p1, p2]);
    let core = connected(http);
    let cat = run(core.creation_catalog()).unwrap();
    assert!(cat.capabilities.agent_install && !cat.agents.iter().any(|x| x.id == "ag_over"));
    let reqs = core.transport().taken();
    assert_eq!(
        reqs.into_iter()
            .filter(|r| query_value(r, "scope").as_deref() == Some("user"))
            .count(),
        1
    );
    // Host deduplication, cycling cursor rejection, and malformed payload reporting.
    let http = stub();
    let pg = |id: &str| {
        format!(
            r#"{{"data":[{{"id":"ag_codex","name":"n","harness":"codex-native"}}],"has_more":true,"last_id":"{id}"}}"#
        )
    };
    let q = [pg("ag_1"), pg("ag_2"), pg("ag_1")];
    http.queue_ok("GET", "/v1/agents", q);
    let hosts = r#"{"hosts":[{"host_id":"host_a","name":"A","status":"online"},{"host_id":"host_a","name":"Dup","status":"offline"},{"host_id":"","name":"Blank","status":"online"}]}"#;
    http.ok("/v1/hosts", hosts);
    let core = connected(http);
    let hosts = run(core.hosts()).unwrap();
    let names: Vec<_> = hosts.iter().map(|h| h.name.as_str()).collect();
    assert!(names == ["A"] && run(core.creation_catalog()) == Err(InvalidPagination));
    core.transport().ok("/v1/hosts", r#"{"nope":[]}"#);
    assert!(matches!(run(core.hosts()), Err(MalformedResponse { .. })));
}

#[test]
fn host_filesystem_pagination_probing_entries_and_worktrees() {
    let http = stub();
    let f = "DirectoryPaginationUsesPathAndDoesNotOfferFiles.jsonl";
    load(&http, f);
    let core = connected(http);
    let ws = run(core.creation_workspaces("host_a")).unwrap();
    let paths: Vec<_> = ws.iter().map(|w| w.path.as_str()).collect();
    let last = core.transport().taken().pop().unwrap();
    assert_eq!(paths, ["/home/alpha", "/home/project"]);
    let after = query_value(&last, "after");
    assert_eq!(after.as_deref(), Some("/home/notes.txt"));
    let core = connected(stub());
    let api = core.transport();
    let fs = "/v1/hosts/host_a/filesystem";
    let d1 = r#"{"data":[{"name":".zshrc","path":"/Users/me/.zshrc","type":"file"},{"name":"src","path":"/Users/me/src","type":"directory"}],"has_more":false}"#;
    let d2 = r#"{"data":[{"name":"etc","path":"/etc","type":"directory"}],"has_more":false}"#;
    let d3 = r#"{"data":[{"name":"app","path":"/Users/me/my repo/app","type":"directory"}],"has_more":false}"#;
    let wt1 = r#"{"object":"list","data":[{"path":"/r","branch":"main","is_main":true,"detached":false},{"path":"/r-wt","branch":null,"is_main":false,"detached":true}]}"#;
    let q = [(200, wt1), (400, r#"{"detail":"not a git repository"}"#)];
    api.ok(fs, d1).ok("/v1/hosts/host_a/filesystem/", d2);
    api.ok("/v1/hosts/host_a/filesystem/Users/me/my%20repo", d3);
    api.queue("GET", "/v1/hosts/host_a/worktrees", q);
    let dir = |p| run(core.host_directory("host_a", p));
    let home = dir(None).unwrap();
    assert!(home.path.as_deref() == Some("/Users/me") && home.parent.as_deref() == Some("/Users"));
    assert_eq!(home.directories.len(), 1);
    let root = dir(Some("/")).unwrap();
    assert!(root.path.as_deref() == Some("/") && root.parent.is_none());
    let sub = dir(Some("/Users/me/my repo/")).unwrap();
    assert_eq!(sub.directories[0].name, "app");
    api.ok(
        fs,
        r#"{"data":[{"path":"/Users/me/first"}],"has_more":true}"#,
    );
    let probed = run(core.probe_host_directory("host_a", None)).unwrap();
    let ents = run(core.host_entries("host_a", "/Users/me/my repo/")).unwrap();
    assert_eq!(probed.as_deref(), Some("/Users/me"));
    assert!(ents[0].is_directory && ents[0].path == "/Users/me/my repo/app");
    for bad in ["relative", "/a?b", "/a%20b", "  "] {
        assert!(matches!(dir(Some(bad)), Err(InvalidIdentifier { .. })));
    }
    let wts = run(core.host_worktrees("host_a", "/r")).unwrap();
    assert!(wts.len() == 2 && wts[0].is_main && wts[1].branch.is_none());
    assert_eq!(run(core.host_worktrees("host_a", "/tmp")), Ok(Vec::new()));
}

#[test]
fn external_host_creation_contract_headers_and_defaults() {
    let core = connected(stub());
    let rec = record(&core);
    let mut val = sel();
    (val.model, val.workspace) = (Some("provider-model".into()), " /work/project ".into());
    let id = run(core.create_session(&val, " Review "))
        .unwrap()
        .session_id;
    assert_eq!(id, "conv_created");
    let first = &core.transport().writes()[0];
    let want = envelopes(&format!("{CREATION}{EXT_FIX}"))[0].body.clone();
    let relay = "X-Omnigent-Native-Browser-Relay";
    assert_eq!(Some(body_json(first)), want);
    assert_eq!(header(first, "Content-Type"), Some("application/json"));
    assert!(header(first, "Authorization").is_none() && header(first, relay).is_none());
    assert_eq!(header(first, super::TIMEZONE_HEADER), None);
    let lines = core.transport().lines();
    assert!(!lines.iter().any(|l| l.ends_with("/events")));
    let hit = |e: &ClientEvent| matches!(e, ClientEvent::SessionsChanged { sessions } if sessions[0].id == "conv_created");
    assert!(rec.take().iter().any(hit));
    core.set_native_browser_relay(false);
    core.set_timezone(Some("America/Argentina/Buenos_Aires"));
    run(core.create_session(&sel(), " \n ")).unwrap();
    core.set_native_browser_relay(true);
    core.set_timezone(Some("Europe/Paris\r\nX-Other: 1"));
    run(core.create_session(&sel(), "")).unwrap();
    let writes = core.transport().writes();
    let b1 = body_json(&writes[1]);
    let omitted = "model_override title initial_items harness_override terminal_launch_args";
    assert!(omitted.split(' ').all(|k| b1.get(k).is_none()));
    let tz = super::TIMEZONE_HEADER;
    let relays: Vec<_> = writes.iter().map(|r| header(r, relay)).collect();
    let tzs: Vec<_> = writes.iter().map(|r| header(r, tz)).collect();
    assert_eq!(relays, [None, Some("trusted"), Some("on")]);
    assert_eq!(tzs, [None, Some("America/Argentina/Buenos_Aires"), None]);
}

#[test]
fn creation_options_validation_and_readiness_revalidation() {
    let core = connected(stub());
    let create = |s: &CreationSelection, t: &str| run(core.create_session(s, t));
    let mut full = sel();
    (full.reasoning_effort, full.approval_mode) = (Some("high".into()), Some("full-access".into()));
    (full.project_id, full.git) = (
        Some("proj_1".into()),
        Some(git(" feature/x ", Some("main"), false)),
    );
    create(&full, &"\u{1F600}".repeat(120)).unwrap();
    let b0 = body_json(&core.transport().writes()[0]);
    let args = json_str(r#"["--sandbox","danger-full-access","--ask-for-approval","never"]"#);
    let g0 = json_str(r#"{"branch_name":"feature/x","base_branch":"main"}"#);
    assert!(b0["reasoning_effort"] == "high" && b0["project_id"] == "proj_1");
    assert!(b0["terminal_launch_args"] == args && b0["git"] == g0);
    let mut existing = sel();
    existing.approval_mode = Some("ask-for-approval".into());
    existing.git = Some(git("wt", Some("ignored"), true));
    create(&existing, "").unwrap();
    let b1 = body_json(&core.transport().writes()[1]);
    let g1 = json_str(r#"{"branch_name":"wt","existing_worktree":true}"#);
    assert!(b1.get("terminal_launch_args").is_none() && b1["git"] == g1);
    let (mut bad_p, mut bad_m, mut bad_g) = (sel(), sel(), sel());
    bad_p.project_id = Some("../x".into());
    bad_m.approval_mode = Some("bypassPermissions".into());
    bad_g.git = Some(git("bad name", None, false));
    assert!(matches!(create(&bad_p, ""), Err(InvalidIdentifier { .. })));
    assert_unavail(&create(&bad_m, ""));
    assert_unavail(&create(&bad_g, ""));
    assert_unavail(&create(&sel(), &"\u{1F600}".repeat(121)));
    assert_eq!(posts(core.transport()), 2);
    // Unadvertised model blocks POST; unresponsive probe warns but still allows POST.
    let http = stub();
    let f = "UnadvertisedModelBlocksPostButDefaultNeedsNoModelCatalog.json";
    load(&http, f);
    let core = connected(http);
    let mut with_m = sel();
    with_m.model = Some("provider-model".into());
    assert_unavail(&run(core.create_session(&with_m, "")));
    assert_eq!(posts(core.transport()), 0);
    let slow = r#"{"hosts":[{"host_id":"host_a","name":"Mac","status":"online","configured_harnesses":{"codex-native":"cli-unresponsive"}}]}"#;
    core.transport().on_ok("GET", "/v1/hosts", slow);
    let cat = run(core.creation_catalog()).unwrap();
    assert!(cat.unavailable_reason("ag_codex", "host_a").is_none());
    assert!(cat.readiness_warning("ag_codex", "host_a").is_some());
    assert!(run(core.create_session(&sel(), "")).is_ok());
}

#[test]
fn creation_failures_uncertainty_auth_and_hydration_resilience() {
    let f = "UncertainWritesAreNeverAutomaticallyRetried.jsonl";
    let cases = envelopes(&format!("{CREATION}{f}"));
    assert_eq!(cases.len(), 11);
    for case in cases {
        let http = stub();
        http.enqueue("POST", "/v1/sessions", vec![case.reply]);
        let core = connected(http);
        let res = run(core.create_session(&sel(), ""));
        assert_eq!(res, Err(Creation(Uncertain)));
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
    let f = "ValidationRejectionProvidesServerExplanation.json";
    load(&http, f);
    let rej = Rejected {
        status: 400,
        message: "workspace does not exist".into(),
    };
    let err = run(connected(http).create_session(&sel(), ""));
    assert_eq!(err, Err(Creation(rej)));
    let http = stub();
    http.on("POST", "/v1/sessions", 401, "{}");
    let core = connected(http);
    let unauth = run(core.create_session(&sel(), ""));
    assert!(unauth == Err(Unauthorized { reason: None }) && !core.is_connected());
    let http = stub();
    let f = "AcceptedIDSurvivesUnknownSnapshotShapeAndFailedHydration.json";
    load(&http, f);
    let core = connected(http);
    let r = run(core.create_session(&sel(), "")).unwrap();
    assert!(r.session_id == "conv_created" && r.summary.is_none());
    assert!(run(core.conversation_snapshot(&r.session_id)).is_err());
}

#[test]
fn create_and_send_and_pre_registration_first_send() {
    let ev = "/v1/sessions/conv_created/events";
    let ok_ev = r#"{"queued":true,"item_id":"item_1"}"#;
    let core = connected(stub());
    core.transport().on("POST", ev, 500, "{}");
    let c = run(core.create_session_and_send(&sel(), "", "First")).unwrap();
    let is_unc = matches!(
        c.first_message,
        FirstMessage::Failed(DeliveryUncertain { .. })
    );
    assert!(c.receipt.session_id == "conv_created" && is_unc);
    assert_eq!(core.acknowledge_uncertain_send("conv_created"), Ok(true));
    core.transport().on("POST", ev, 202, ok_ev);
    core.set_live_session("conv_created", true);
    let sent = run(core.send_message("conv_created", "First")).unwrap();
    assert_eq!(sent.submission.item_id.as_deref(), Some("item_1"));
    let n = core
        .transport()
        .lines()
        .iter()
        .filter(|l| *l == "POST /v1/sessions")
        .count();
    assert_eq!(n, 1);
    let core = connected(stub());
    core.transport().on("POST", ev, 202, ok_ev);
    let c = run(core.create_session_and_send(&sel(), "", "First")).unwrap();
    let ok = matches!(c.first_message, FirstMessage::Sent(s) if s.submission.item_id.as_deref() == Some("item_1"));
    assert!(ok);
    let lines = core.transport().lines();
    let tail = ["POST /v1/sessions", "POST /v1/sessions/conv_created/events"];
    assert_eq!(lines[lines.len() - 2..], tail);
    let http = stub();
    with_agent_install(&http);
    let core = connected(http);
    let id = run(core.create_sandbox_session(&sel(), &sandbox(&[]), ""))
        .unwrap()
        .session_id;
    let row = format!(
        r#"{{"id":"{id}","status":"idle","created_at":1,"permission_level":4,"harness":"codex-native","runner_id":null,"runner_online":false,"host_id":null}}"#
    );
    cache_row(&core, &row);
    let ev_p = format!("/v1/sessions/{id}/events");
    core.transport().ok(&ev_p, r#"{"queued":true}"#);
    let sent = run(core.send_first_message(&id, "first words")).unwrap();
    assert!(sent.submission.queued);
    let again = run(core.send_first_message(&id, "again"));
    assert!(matches!(again, Err(ExecutionUnavailable { .. })));
}

#[test]
fn new_session_row_pinning_and_optimistic_first_message_title() {
    let long = format!("{} tail of the message", "\u{e9}".repeat(58));
    let cut = format!("{}\u{2026}", "\u{e9}".repeat(58));
    let att = "[Attached file: notes.txt]\nlook at this";
    let cases = [
        ("  Fix   the\n build\t now ", Some("Fix the build now")),
        ("[Attached: a.png]", None),
        (att, Some("look at this")),
        ("[Attached: ]", Some("[Attached: ]")),
        (long.as_str(), Some(cut.as_str())),
    ];
    for (input, want) in cases {
        assert_eq!(first_message_title(input).as_deref(), want);
    }
    let row = |id: &str, t: &str| {
        format!(r#"{{"id":"{id}","status":"idle","created_at":1,"permission_level":4{t}}}"#)
    };
    let page = |ids: &[&str]| {
        let items = ids.iter().map(|i| row(i, "")).collect::<Vec<_>>().join(",");
        format!(r#"{{"object":"list","data":[{items}],"has_more":false}}"#)
    };
    let listed = |c: &ClientCore<RouteTransport>| -> String {
        let p = run(c.session_page(None, 50)).unwrap();
        let ids: Vec<_> = p.sessions.iter().map(|r| r.id.as_str()).collect();
        ids.join(" ")
    };
    let core = connected(stub());
    let id = run(core.create_session(&sel(), "")).unwrap().session_id;
    cache_row(&core, &row(&id, ""));
    let both = format!("{id} conv_other");
    let steps: [(&[&str], &str); 3] = [
        (&["conv_other"], &both),
        (&[&id, "conv_other"], &both),
        (&["conv_other"], "conv_other"),
    ];
    for (server, want) in steps {
        core.transport().ok("/v1/sessions", page(server));
        assert_eq!(listed(&core), want);
    }
    let core = connected(stub());
    let id = run(core.create_session(&sel(), "")).unwrap().session_id;
    cache_row(&core, &row(&id, ""));
    let ev_p = format!("/v1/sessions/{id}/events");
    core.transport().ok(&ev_p, r#"{"queued":true}"#);
    let rec = record(&core);
    run(core.send_first_message(&id, "Fix the\nflaky build")).unwrap();
    let title = || core.cached_summary(&id).unwrap().title;
    assert_eq!(title(), "Fix the flaky build");
    let has = |e: &ClientEvent| matches!(e, ClientEvent::SessionsChanged { sessions } if sessions.iter().any(|r| r.title == "Fix the flaky build"));
    assert!(rec.take().iter().any(has));
    for (extra, want) in [
        ("", "Fix the flaky build"),
        (r#","title":"Build fix""#, "Build fix"),
        ("", "Untitled session"),
    ] {
        cache_row(&core, &row(&id, extra));
        assert_eq!(title(), want);
    }
}

#[test]
fn sandbox_creation_contract_provider_capabilities_and_validation() {
    let http = stub();
    with_agent_install(&http);
    let core = connected(http);
    let mut filed = sel();
    filed.project_id = Some("proj_1".into());
    let ws = sandbox(&["https://github.com/example/repo#main"]);
    let r = run(core.create_sandbox_session(&filed, &ws, " Scratch ")).unwrap();
    let b = core.transport().last_body();
    assert!(r.session_id == "conv_created" && b["agent_id"] == "ag_codex");
    assert!(b["host_type"] == "managed" && b["title"] == "Scratch" && b["project_id"] == "proj_1");
    let ws_j = json_str(r#"["https://github.com/example/repo#main"]"#);
    assert_eq!(b["workspaces"], ws_j);
    assert!(b.get("host_id").is_none() && b.get("sandbox_provider").is_none());
    let http = stub();
    let multi = r#"{"single_user":true,"accounts_enabled":false,"managed_sandboxes_enabled":true,"sandbox_provider":"modal","sandbox_providers":["modal","agent_sandbox"],"sandbox_provider_capabilities":{"agent_sandbox":{"multi_repo":true}},"request_managed_sandbox_host_id":true}"#;
    http.ok("/v1/info", multi);
    let core = connected(http);
    let mut tgt = sandbox(&["https://github.com/o/a", "git@github.com:o/b.git#dev"]);
    tgt.provider = Some("agent_sandbox".into());
    tgt.profile = Some(("prof_1".into(), "rev_2".into()));
    let mut codex = sel();
    (codex.reasoning_effort, codex.approval_mode) = (Some("high".into()), Some("bypass".into()));
    run(core.create_sandbox_session(&codex, &tgt, "")).unwrap();
    let b = core.transport().last_body();
    assert!(b["sandbox_provider"] == "agent_sandbox" && b["host_id"] == HEX_ID);
    assert!(b["sandbox_profile_id"] == "prof_1" && b["sandbox_profile_revision"] == "rev_2");
    assert_eq!(b["labels"]["omnigent.codex_native.bypass_sandbox"], "1");
    assert!(b.get("terminal_launch_args").is_none());
    let mut missing = sel();
    missing.agent_id = "ag_missing".into();
    let (mut no_prov, mut docker) = (tgt.clone(), tgt);
    (no_prov.provider, docker.provider) = (None, Some("docker".into()));
    let bad_url = sandbox(&["https://user@github.com/o/a"]);
    for (s, t) in [
        (missing, sandbox(&[])),
        (sel(), no_prov),
        (sel(), docker),
        (sel(), bad_url),
    ] {
        assert_unavail(&run(core.create_sandbox_session(&s, &t, "")));
    }
    assert_eq!(posts(core.transport()), 1);
}

#[test]
fn sandbox_model_preview_pins_configuration_revision_and_handles_refusals() {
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
    let rev = core.transport().last_body();
    assert_eq!(rev["inference_configuration_revision"], "cfg_7");
    let err = make("retired");
    assert!(matches!(err, Err(Creation(Unavailable(t))) if t.contains("Choose a model again")));
    // 404 preview route omits revision and delegates model validation to the server.
    core.transport()
        .on("GET", PREVIEW, 404, r#"{"detail":"Not Found"}"#);
    make("retired").unwrap();
    let last = core.transport().last_body();
    assert!(last.get("inference_configuration_revision").is_none());
    let r409 = r#"{"detail":{"code":"inference_configuration_changed","message":"Harness configuration changed. Refresh the model choices."}}"#;
    let r403 = r#"{"detail":"Sandbox profile access denied"}"#;
    for (status, body, words) in [
        (409, r409, "Refresh the model choices."),
        (403, r403, "access denied"),
    ] {
        core.transport().on("POST", "/v1/sessions", status, body);
        let err = run(core.create_sandbox_session(&sel(), &sandbox(&[]), ""));
        assert!(
            matches!(err, Err(Creation(Rejected { status: g, message })) if g == status && message.contains(words))
        );
    }
    let path = "/v1/sandbox-providers/modal/harnesses/claude-native/model-options";
    let r1 = r#"{"configured":true,"status":"ready","models":[{"id":"a","model":"a"},{"id":"q","model":"q","hidden":true}]}"#;
    let r2 = r#"{"configured":false,"status":"unsupported","error":"  No route  ","models":[]}"#;
    let r3 = r#"{"configured":true,"status":"unavailable","error":"","models":[{"id":"a","model":"a"}]}"#;
    for (body, status, cfg, err, count) in [
        (r1, Ready, true, None, 1),
        (r2, Unsupported, false, Some("No route"), 0),
        (r3, ModelUnavailable, true, None, 0),
        (r#"{"models":[]}"#, Empty, false, None, 0),
    ] {
        let c = core_ok(path, body);
        let p = run(c.sandbox_model_preview("modal", "claude-native", "ag_claude")).unwrap();
        assert!(p.status == status && p.configured == cfg);
        assert!(p.error.as_deref() == err && p.models.len() == count);
    }
    let raw = r#"{"sandbox_provider_capabilities":{"modal":{"default_models":true},"gateway":{"default_models":true,"inference_models":true},"e2b":{"multi_repo":true}}}"#;
    let caps = CreationCapabilities::from_value(&json_str(raw)).unwrap();
    assert!(caps.default_model_providers == ["modal"] && caps.multi_repo_providers == ["e2b"]);
}
