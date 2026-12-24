//! Server settings: capability gating, members, policies, sharing, the MCP registry, provider
//! connections, password change, import and archived sessions.

use serde_json::json;

use super::super::SessionError as E;
use super::super::test_support::{
    RouteTransport, connected, core_ok, fixture_json, json_str, path_of, query_value, run,
};
use super::{ServerSettingsInfo, SharingUpdate};
use crate::creation::CreationCapabilities;
use crate::projects::ProjectSummary;

fn err<T>(r: Result<T, E>) -> E {
    r.err().unwrap()
}

#[test]
fn server_settings_info_capabilities_and_recorded_fixture() {
    let core = connected(RouteTransport::local());
    let transport = core.transport();
    let old = run(core.server_settings_info()).unwrap();
    assert!(old.single_user && !old.mcp_registry && !old.custom_agents && !old.has_login_session);
    let full_raw = r#"{"single_user":false,"accounts_enabled":true,"archive_worktree_cleanup":true,"login_url":"/login","enabled_connections":["mcp","github","slack","databricks"],"agent_install":true,"agent_detail":true,"agent_config_edit":true,"session_title_instructions":true,"sibling_sessions":true,"proactive_agent_available":true}"#;
    transport.ok("/v1/info", full_raw);
    let full = run(core.server_settings_info()).unwrap();
    assert_eq!(full.connections, ["github", "databricks"]);
    assert!(
        !full.single_user && full.accounts_enabled && full.mcp_registry && full.has_login_session
    );
    assert!(
        full.archive_worktree_cleanup
            && full.custom_agents
            && full.agent_detail
            && full.agent_config_edit
    );
    assert!(full.session_title_instructions && full.nested_agents && full.advisor);
    let ret =
        r#"{"single_user":true,"features":{"custom_agents_settings_ui":true},"login_url":null}"#;
    transport.ok("/v1/info", ret);
    let retired = run(core.server_settings_info()).unwrap();
    assert!(!retired.custom_agents && !retired.has_login_session);
    let sso_raw = r#"{"single_user":false,"accounts_enabled":false,"login_url":"/auth/oidc/login","agent_install":true}"#;
    transport.ok("/v1/info", sso_raw);
    let sso = run(core.server_settings_info()).unwrap();
    assert!(
        sso.has_login_session && !sso.accounts_enabled && sso.custom_agents && !sso.agent_detail
    );
    let info = &fixture_json("sessions/recorded-v1-info.json")["response"];
    let me = json!({"user_id": "local", "is_admin": true});
    let recorded = ServerSettingsInfo::from_values(info, &me).unwrap();
    assert!(recorded.custom_agents && recorded.agent_detail && recorded.agent_config_edit);
    let caps = CreationCapabilities::from_value(info).unwrap();
    assert!(caps.custom_agents_settings_enabled());
}

#[test]
fn admin_view_offer_rules_and_server_flag() {
    let offer = |[
        is_admin,
        single_user,
        admin_view_off,
        workspace_hosted,
        admin_view_supported,
    ]: [bool; 5]| {
        ServerSettingsInfo {
            is_admin,
            single_user,
            admin_view_supported,
            admin_view_off,
            workspace_hosted,
            ..ServerSettingsInfo::default()
        }
        .offers_admin_view()
    };
    assert!(offer([true, false, false, false, true]) && !offer([false, false, false, false, true]));
    assert!(!offer([true, true, false, false, true]) && !offer([true, false, false, true, true]));
    assert!(offer([true, true, true, true, true]) && !offer([true, false, true, false, false]));
    let body = r#"{"single_user":false,"accounts_enabled":true,"admin_view":true}"#;
    let l = run(core_ok("/v1/info", body).server_settings_info()).unwrap();
    assert!(l.admin_view_supported && !l.admin_view_off && l.offers_admin_view());
}

#[test]
fn members_admin_operations_and_password_validation() {
    let u = r#"{"users":[{"id":"ada@example.com","is_admin":true,"created_at":1700000000.5,"last_login_at":null,"has_password":true}]}"#;
    let reset = r#"{"id":"ada@example.com","new_password":"fresh"}"#;
    let t = RouteTransport::local();
    let u_rep = [(200, u), (403, r#"{"error":"admin only"}"#)];
    t.queue("GET", "/auth/users", u_rep);
    t.on("DELETE", "/auth/users/ada@example.com", 204, "");
    t.ok("/auth/users/ada@example.com/reset", reset);
    t.on("POST", "/auth/users/me/password", 204, "");
    let c = connected(t);
    let list = run(c.members()).unwrap();
    assert_eq!(list.len(), 1);
    let m = &list[0];
    assert!(m.id == "ada@example.com" && m.is_admin && m.created_at == Some(1_700_000_000));
    assert!(m.last_login_at.is_none() && m.has_password);
    assert_eq!(run(c.members()), Err(E::Forbidden));
    run(c.remove_member("ada@example.com")).unwrap();
    let fresh = run(c.reset_member_password("ada@example.com")).unwrap();
    assert_eq!(fresh, "fresh");
    assert!(
        matches!(err(run(c.remove_member(".."))), E::InvalidIdentifier { value } if value == "..")
    );
    assert!(matches!(
        err(run(c.change_password("", "long enough"))),
        E::Rejected { status: 400, .. }
    ));
    assert!(matches!(
        err(run(c.change_password("old", "short"))),
        E::Rejected { status: 400, .. }
    ));
    run(c.change_password("old", "long enough")).unwrap();
    let paths =
        "/auth/users/ada@example.com,/auth/users/ada@example.com/reset,/auth/users/me/password";
    assert_eq!(c.transport().write_paths().join(","), paths);
    let want = json!({"old_password": "old", "new_password": "long enough"});
    assert_eq!(c.transport().last_body(), want);
}

#[test]
fn policies_and_sharing_reads_and_updates() {
    let pols = r#"{"object":"list","data":[{"id":"pol-1","name":"Ask","handler":"a.b","enabled":true},{"id":null,"name":"Config","handler":"c.d","enabled":true,"source":"config"}]}"#;
    let pol_off = r#"{"id":"pol-1","name":"Ask","handler":"a.b","enabled":false}"#;
    let share = r#"{"object":"sharing","sharing_mode":"on","editable":true,"options":["on","read_only","off"],"public_sharing_enabled":false,"public_sharing_editable":true,"default_public_sessions":"off","default_public_sessions_editable":false,"default_public_sessions_options":["off","all"],"sibling_session_destinations":"any_host","sibling_session_destinations_editable":true,"sibling_session_destinations_options":["current_host","current_host_or_new_sandbox","any_host"]}"#;
    let transport = RouteTransport::local();
    transport.on_ok("GET", "/v1/policies", pols);
    transport.on_ok("PATCH", "/v1/policies/pol-1", pol_off);
    transport.on("DELETE", "/v1/policies/pol-1", 204, "");
    transport.ok("/v1/sharing", share);
    let core = connected(transport);
    let policy = &run(core.default_policies()).unwrap()[1];
    assert!(policy.id.is_none() && policy.name == "Config" && policy.handler == "c.d");
    assert!(policy.enabled && policy.from_config);
    assert!(
        !run(core.set_default_policy_enabled("pol-1", false))
            .unwrap()
            .enabled
    );
    run(core.delete_default_policy("pol-1")).unwrap();
    let sharing = run(core.sharing_settings()).unwrap();
    assert!(
        sharing.mode == "on" && sharing.nested_agent_destinations.as_deref() == Some("any_host")
    );
    assert!(sharing.public_sharing_editable && !sharing.default_public_sessions_editable);
    let empty_err = err(run(core.update_sharing(&SharingUpdate::default())));
    assert!(matches!(empty_err, E::Rejected { status: 400, .. }));
    let u1 = SharingUpdate {
        public_sharing: Some(true),
        ..SharingUpdate::default()
    };
    let u2 = SharingUpdate {
        nested_agent_destinations: Some("current_host".into()),
        ..SharingUpdate::default()
    };
    run(core.update_sharing(&u1)).unwrap();
    run(core.update_sharing(&u2)).unwrap();
    let bodies = core.transport().write_bodies();
    assert!(bodies[0] == json!({"enabled": false}) && bodies[2] == json!({"public_sharing": true}));
    let dest = json!({"sibling_session_destinations": "current_host"});
    assert_eq!(bodies[3], dest);
}

#[test]
fn mcp_registry_pagination_connect_test_and_disconnect() {
    let p1 = r#"{"data":[{"id":"docs","title":"Docs","auth":"bearer","connected":false,"tools":["search"]}],"next_cursor":"docs"}"#;
    let p2 = r#"{"data":[{"id":"wiki","title":"Wiki","auth":"oauth","connected":true}],"next_cursor":null}"#;
    let pg = |c: &str| format!(r#"{{"data":[],"next_cursor":"{c}"}}"#);
    let pages = [p1.into(), p2.into(), pg("a"), pg("b"), pg("a")];
    let svcs = "/v1/mcp-registry/services";
    let t = RouteTransport::local();
    t.queue_ok("GET", svcs, pages);
    t.ok(&format!("{svcs}/docs/connection"), r#"{"connected":true}"#);
    let tools = r#"{"tools":["read","write"]}"#;
    t.ok(&format!("{svcs}/wiki/test"), tools);
    let c = connected(t);
    let s = run(c.mcp_services()).unwrap();
    assert!(
        s.len() == 2 && s[0].accepts_token() && !s[0].can_disconnect() && s[1].can_disconnect()
    );
    let taken = c.transport().taken();
    let hits: Vec<_> = taken.iter().filter(|r| path_of(r) == svcs).collect();
    assert_eq!(query_value(hits[0], "after"), None);
    assert_eq!(query_value(hits[1], "after").as_deref(), Some("docs"));
    assert_eq!(run(c.mcp_services()), Err(E::InvalidPagination));
    let bad_tok = err(run(c.connect_mcp_service("docs", "two words")));
    assert!(matches!(bad_tok, E::Rejected { status: 400, .. }));
    run(c.connect_mcp_service("docs", " tok ")).unwrap();
    assert_eq!(run(c.test_mcp_service("wiki")).unwrap(), ["read", "write"]);
    run(c.disconnect_mcp_service("docs")).unwrap();
    assert!(matches!(
        err(run(c.disconnect_mcp_service("../x"))),
        E::InvalidIdentifier { .. }
    ));
    let w = c.transport().writes();
    assert_eq!(c.transport().write_bodies()[0], json!({"token": "tok"}));
    assert!(w[2].method == "DELETE" && path_of(&w[2]) == format!("{svcs}/docs/connection"));
}

#[test]
fn provider_connections_formatting_and_disconnect() {
    let gh_ok = r#"{"enabled":true,"connected":true,"login":"octocat"}"#;
    let t = RouteTransport::local();
    t.ok("/v1/connections/github/status", gh_ok);
    t.ok("/v1/connections/github/disconnect", "{}");
    let c = connected(t);
    let gh = run(c.provider_connection("github")).unwrap();
    assert!(gh.provider == "github" && gh.connected && gh.account.as_deref() == Some("octocat"));
    let db_path = "/v1/connections/databricks/status";
    let db = |body: &str, want: Option<&str>| {
        c.transport().ok(db_path, body);
        assert_eq!(
            run(c.provider_connection("databricks"))
                .unwrap()
                .account
                .as_deref(),
            want
        );
    };
    db(
        r#"{"connected":true,"databricks_user":"ada","workspace_host":"w.cloud"}"#,
        Some("ada at w.cloud"),
    );
    db(r#"{"connected":true,"databricks_user":"ada"}"#, Some("ada"));
    db(r#"{"connected":false,"databricks_user":"ada"}"#, None);
    c.transport().ok(db_path, r#"{"connected":"yes"}"#);
    assert!(matches!(
        err(run(c.provider_connection("databricks"))),
        E::MalformedResponse { .. }
    ));
    run(c.disconnect_provider("github")).unwrap();
    assert!(matches!(
        err(run(c.disconnect_provider("slack"))),
        E::InvalidIdentifier { .. }
    ));
    let w = c.transport().writes();
    assert!(w[0].method == "POST" && path_of(&w[0]) == "/v1/connections/github/disconnect");
}

#[test]
fn local_import_hosts_validation_and_tally() {
    let hosts = r#"{"hosts":[{"host_id":"h2","name":"zeta","status":"online"},{"host_id":"h1","name":"alpha","status":"online"},{"host_id":"h3","name":"gone","status":"offline"},{"host_id":"h4","name":"box","status":"online","sandbox_provider":"modal"}]}"#;
    let imp = r#"{"imported":2,"already_imported":1,"failed":2,"sessions":[],"failures":[{"external_session_id":"x1","source":"codex","reason":"unreadable"},{"reason":"odd"}]}"#;
    let t = RouteTransport::local();
    t.ok("/v1/hosts", hosts).ok("/v1/imports/local", imp);
    let c = connected(t);
    let got = run(c.import_hosts()).unwrap();
    let names: Vec<_> = got.iter().map(|h| h.name.as_str()).collect();
    assert_eq!(names, ["alpha", "zeta"]);
    let call =
        |src: &str, lim: u32, id: Option<&str>| run(c.import_local_sessions("h1", src, lim, id));
    assert!(matches!(
        err(call("vim", 10, None)),
        E::InvalidIdentifier { .. }
    ));
    assert!(matches!(
        err(call("all", 0, None)),
        E::InvalidPageLimit { limit: 0 }
    ));
    let long = "x".repeat(129);
    let bads = [("claude", "  "), ("all", "abc"), ("claude", long.as_str())];
    for (src, id) in bads {
        assert!(matches!(
            err(call(src, 1, Some(id))),
            E::Rejected { status: 400, .. }
        ));
    }
    assert_eq!(c.transport().writes(), []);
    let r = call("codex", 25, Some(" sess-1 ")).unwrap();
    assert!(r.imported == 2 && r.already_imported == 1 && r.failed == 2);
    assert_eq!(r.failures, ["x1: unreadable", "odd"]);
    let want = r#"{"host_id":"h1","source":"codex","limit":25,"session_id":"sess-1"}"#;
    assert_eq!(c.transport().last_body(), json_str(want));
}

#[test]
fn archived_sessions_and_project_membership_pages() {
    let payload = r#"{"data":[{"id":"filed","owner":"local","project_id":"p1","labels":null,"title":"filed","status":"idle","created_at":1,"updated_at":1,"archived":true},{"id":"legacy","owner":"local","project_id":null,"labels":{"omni_project":"Work"},"title":"legacy","status":"idle","created_at":1,"updated_at":1,"archived":true},{"id":"shared","owner":"other","project_id":null,"labels":{"omni_project":"Work"},"title":"shared","status":"idle","created_at":1,"updated_at":1,"archived":true},{"id":"deleted","owner":"local","project_id":"gone","labels":null,"title":"deleted","status":"idle","created_at":1,"updated_at":1,"archived":true},{"id":"active","owner":"local","project_id":"active-project","labels":{"omni_project":"Active"},"title":"active","status":"idle","created_at":1,"updated_at":1,"archived":false}],"has_more":true,"last_id":"active"}"#;
    let c = core_ok("/v1/sessions", payload);
    let arch = run(c.archived_session_page(None, 50)).unwrap();
    let arch_ids: Vec<_> = arch.sessions.iter().map(|s| s.id.as_str()).collect();
    assert_eq!(arch_ids, ["filed", "legacy", "shared", "deleted"]);
    let m = run(c.archived_project_memberships(None, 100)).unwrap();
    let ids: Vec<_> = m.ids.into_iter().collect();
    let labels: Vec<_> = m.labels.into_iter().collect();
    assert!(
        ids == ["gone", "p1"] && labels == ["Work"] && m.next_cursor.as_deref() == Some("active")
    );
    let proj = ProjectSummary {
        id: Some("p1".into()),
        name: "Work".into(),
        icon: None,
        muted: false,
    };
    let page = run(c.archived_project_page(&proj, Some("previous"), 50)).unwrap();
    let page_ids: Vec<_> = page.sessions.iter().map(|r| r.id.as_str()).collect();
    assert!(page_ids == ["filed", "legacy"] && page.next_cursor.as_deref() == Some("active"));
    let taken = c.transport().taken();
    let reqs: Vec<_> = taken
        .iter()
        .filter(|r| path_of(r) == "/v1/sessions")
        .collect();
    assert_eq!(
        query_value(reqs[0], "visibility").as_deref(),
        Some("archived")
    );
    let spec = "visibility=all project=Work after=previous include_archived=true";
    for pair in spec.split(' ') {
        let (k, v) = pair.split_once('=').unwrap();
        assert_eq!(query_value(reqs[2], k).as_deref(), Some(v), "{k}");
    }
}

#[test]
fn malformed_reads_and_uncertain_write_acknowledgements() {
    let c = connected(RouteTransport::local());
    let t = c.transport();
    let bad_u = r#"{"users":[{"id":"u1","created_at":"yesterday"}]}"#;
    t.ok("/auth/users", bad_u)
        .on_ok("PATCH", "/v1/policies/p1", r#"{"id":7}"#);
    t.on_ok("POST", "/auth/users/u1/reset", "{}")
        .on_ok("PUT", "/v1/sharing", "[]");
    t.ok("/v1/imports/local", r#"{"imported":"many"}"#);
    let e = err(run(c.members()));
    assert!(matches!(e, E::MalformedResponse { detail } if detail.contains("created_at")));
    let upd = SharingUpdate {
        mode: Some("off".into()),
        public_max_level: Some("view".into()),
        default_public_sessions: Some("all".into()),
        ..SharingUpdate::default()
    };
    let unc =
        |e: E, s: &str| assert!(matches!(e, E::DeliveryUncertain { detail } if detail.contains(s)));
    let e1 = err(run(c.set_default_policy_enabled("p1", true)));
    unc(e1, "/v1/policies/p1");
    unc(err(run(c.reset_member_password("u1"))), "no password");
    unc(err(run(c.update_sharing(&upd))), "/v1/sharing");
    let e4 = err(run(c.import_local_sessions("h1", "claude", 3, None)));
    unc(e4, "tally");
    let want = r#"{"sharing_mode":"off","public_sharing_max_level":"view","default_public_sessions":"all"}"#;
    assert_eq!(t.write_bodies()[2], json_str(want));
}
