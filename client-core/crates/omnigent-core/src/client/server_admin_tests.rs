//! Server settings: capabilities, admin view, members, policies, sharing, MCP registry,
//! provider connections, imports, and archived sessions.

use serde_json::json;

use super::super::SessionError as E;
use super::super::test_support::{
    RouteTransport, connected, core_ok, fixture_json, json_str, path_of, query_value, run,
};
use super::{ServerSettingsInfo, SharingUpdate};
use crate::creation::CreationCapabilities;
use crate::projects::ProjectSummary;

#[test]
fn settings_info_admin_view_and_members() {
    let core = connected(RouteTransport::local());
    let full_raw = r#"{"single_user":false,"accounts_enabled":true,"archive_worktree_cleanup":true,"login_url":"/login","enabled_connections":["mcp","github","slack","databricks"],"agent_install":true,"agent_detail":true,"agent_config_edit":true,"session_title_instructions":true,"sibling_sessions":true,"proactive_agent_available":true}"#;
    core.transport().ok("/v1/info", full_raw);
    let full = run(core.server_settings_info()).unwrap();
    assert_eq!(full.connections, ["github", "databricks"]);
    assert!(full.accounts_enabled && full.mcp_registry && full.custom_agents && full.advisor);
    let info = &fixture_json("sessions/recorded-v1-info.json")["response"];
    let rec =
        ServerSettingsInfo::from_values(info, &json!({"user_id":"local","is_admin":true})).unwrap();
    assert!(
        rec.custom_agents
            && CreationCapabilities::from_value(info)
                .unwrap()
                .custom_agents_settings_enabled()
    );

    let offer = |[is_admin, single_user, off, hosted, sup]: [bool; 5]| {
        ServerSettingsInfo {
            is_admin,
            single_user,
            admin_view_supported: sup,
            admin_view_off: off,
            workspace_hosted: hosted,
            ..ServerSettingsInfo::default()
        }
        .offers_admin_view()
    };
    assert!(offer([true, false, false, false, true]) && !offer([true, true, false, false, true]));
    assert!(offer([true, true, true, true, true]) && !offer([true, false, true, false, false]));
    let body = r#"{"single_user":false,"accounts_enabled":true,"admin_view":true}"#;
    assert!(
        run(core_ok("/v1/info", body).server_settings_info())
            .unwrap()
            .offers_admin_view()
    );

    let u = r#"{"users":[{"id":"ada@example.com","is_admin":true,"created_at":1700000000.5,"has_password":true}]}"#;
    let t = RouteTransport::local();
    t.queue("GET", "/auth/users", [(200, u), (403, "{}")]);
    t.on("DELETE", "/auth/users/ada@example.com", 204, "");
    t.ok(
        "/auth/users/ada@example.com/reset",
        r#"{"id":"ada@example.com","new_password":"fresh"}"#,
    );
    t.on("POST", "/auth/users/me/password", 204, "");
    let c = connected(t);
    let list = run(c.members()).unwrap();
    assert!(list[0].is_admin && list[0].created_at == Some(1_700_000_000));
    assert_eq!(run(c.members()), Err(E::Forbidden));
    run(c.remove_member("ada@example.com")).unwrap();
    assert_eq!(
        run(c.reset_member_password("ada@example.com")).unwrap(),
        "fresh"
    );
    assert!(matches!(
        run(c.change_password("old", "short")),
        Err(E::Rejected { status: 400, .. })
    ));
    run(c.change_password("old", "long enough")).unwrap();
    assert_eq!(
        c.transport().last_body(),
        json!({"old_password": "old", "new_password": "long enough"})
    );
}

#[test]
fn policies_sharing_mcp_registry_and_connections() {
    let pols = r#"{"object":"list","data":[{"id":"pol-1","name":"Ask","handler":"a.b","enabled":true},{"id":null,"name":"Config","handler":"c.d","enabled":true,"source":"config"}]}"#;
    let share = r#"{"object":"sharing","sharing_mode":"on","editable":true,"options":["on","off"],"public_sharing_enabled":false,"public_sharing_editable":true,"default_public_sessions":"off","default_public_sessions_editable":false,"default_public_sessions_options":["off"],"sibling_session_destinations":"any_host","sibling_session_destinations_editable":true,"sibling_session_destinations_options":["any_host"]}"#;
    let t = RouteTransport::local();
    t.on_ok("GET", "/v1/policies", pols)
        .on_ok(
            "PATCH",
            "/v1/policies/pol-1",
            r#"{"id":"pol-1","name":"Ask","handler":"a.b","enabled":false}"#,
        )
        .on("DELETE", "/v1/policies/pol-1", 204, "")
        .ok("/v1/sharing", share);
    let c = connected(t);
    assert!(run(c.default_policies()).unwrap()[1].from_config);
    assert!(
        !run(c.set_default_policy_enabled("pol-1", false))
            .unwrap()
            .enabled
    );
    run(c.delete_default_policy("pol-1")).unwrap();
    assert_eq!(
        run(c.sharing_settings())
            .unwrap()
            .nested_agent_destinations
            .as_deref(),
        Some("any_host")
    );
    assert!(matches!(
        run(c.update_sharing(&SharingUpdate::default())),
        Err(E::Rejected { status: 400, .. })
    ));
    run(c.update_sharing(&SharingUpdate {
        public_sharing: Some(true),
        ..SharingUpdate::default()
    }))
    .unwrap();
    assert_eq!(c.transport().last_body(), json!({"public_sharing": true}));

    let svcs = "/v1/mcp-registry/services";
    let p1 = r#"{"data":[{"id":"docs","title":"Docs","auth":"bearer","connected":false,"tools":["search"]}],"next_cursor":"docs"}"#;
    let p2 = r#"{"data":[{"id":"wiki","title":"Wiki","auth":"oauth","connected":true}],"next_cursor":null}"#;
    let pg = |cur: &str| format!(r#"{{"data":[],"next_cursor":"{cur}"}}"#);
    let t = RouteTransport::local();
    t.queue_ok("GET", svcs, [p1.into(), p2.into(), pg("a"), pg("a")]);
    t.ok(&format!("{svcs}/docs/connection"), r#"{"connected":true}"#);
    t.ok(&format!("{svcs}/wiki/test"), r#"{"tools":["read"]}"#);
    let c = connected(t);
    let s = run(c.mcp_services()).unwrap();
    assert!(s.len() == 2 && s[0].accepts_token() && s[1].can_disconnect());
    assert_eq!(run(c.mcp_services()), Err(E::InvalidPagination));
    assert!(run(c.connect_mcp_service("docs", "two words")).is_err());
    run(c.connect_mcp_service("docs", " tok ")).unwrap();
    assert_eq!(run(c.test_mcp_service("wiki")).unwrap(), ["read"]);
    run(c.disconnect_mcp_service("docs")).unwrap();

    let t = RouteTransport::local();
    t.ok(
        "/v1/connections/databricks/status",
        r#"{"connected":true,"databricks_user":"ada","workspace_host":"w.cloud"}"#,
    );
    t.ok("/v1/connections/github/disconnect", "{}");
    let c = connected(t);
    assert_eq!(
        run(c.provider_connection("databricks"))
            .unwrap()
            .account
            .as_deref(),
        Some("ada at w.cloud")
    );
    run(c.disconnect_provider("github")).unwrap();
    assert!(matches!(
        run(c.disconnect_provider("slack")),
        Err(E::InvalidIdentifier { .. })
    ));
}

#[test]
fn local_imports_archived_pages_and_uncertain_acks() {
    let hosts = r#"{"hosts":[{"host_id":"h2","name":"zeta","status":"online"},{"host_id":"h1","name":"alpha","status":"online"},{"host_id":"h3","name":"gone","status":"offline"}]}"#;
    let imp = r#"{"imported":2,"already_imported":1,"failed":1,"sessions":[],"failures":[{"external_session_id":"x1","source":"codex","reason":"bad"}]}"#;
    let t = RouteTransport::local();
    t.ok("/v1/hosts", hosts).ok("/v1/imports/local", imp);
    let c = connected(t);
    let names: Vec<_> = run(c.import_hosts())
        .unwrap()
        .into_iter()
        .map(|h| h.name)
        .collect();
    assert_eq!(names, ["alpha", "zeta"]);
    assert!(matches!(
        run(c.import_local_sessions("h1", "vim", 10, None)),
        Err(E::InvalidIdentifier { .. })
    ));
    assert!(matches!(
        run(c.import_local_sessions("h1", "all", 1, Some("abc"))),
        Err(E::Rejected { status: 400, .. })
    ));
    let r = run(c.import_local_sessions("h1", "codex", 25, Some(" sess-1 "))).unwrap();
    assert!(r.imported == 2 && r.failures == ["x1: bad"]);
    assert_eq!(
        c.transport().last_body(),
        json_str(r#"{"host_id":"h1","source":"codex","limit":25,"session_id":"sess-1"}"#)
    );

    let payload = r#"{"data":[{"id":"filed","owner":"local","project_id":"p1","labels":null,"title":"f","status":"idle","created_at":1,"updated_at":1,"archived":true},{"id":"legacy","owner":"local","project_id":null,"labels":{"omni_project":"Work"},"title":"l","status":"idle","created_at":1,"updated_at":1,"archived":true},{"id":"shared","owner":"other","project_id":null,"labels":{"omni_project":"Work"},"title":"s","status":"idle","created_at":1,"updated_at":1,"archived":true},{"id":"active","owner":"local","project_id":"ap","labels":null,"title":"a","status":"idle","created_at":1,"updated_at":1,"archived":false}],"has_more":true,"last_id":"active"}"#;
    let c = core_ok("/v1/sessions", payload);
    assert_eq!(
        run(c.archived_session_page(None, 50))
            .unwrap()
            .sessions
            .len(),
        3
    );
    let m = run(c.archived_project_memberships(None, 100)).unwrap();
    assert!(m.ids.contains("p1") && m.labels.contains("Work"));
    let proj = ProjectSummary {
        id: Some("p1".into()),
        name: "Work".into(),
        icon: None,
        muted: false,
    };
    let page = run(c.archived_project_page(&proj, Some("prev"), 50)).unwrap();
    assert_eq!(page.sessions.len(), 2);
    let reqs: Vec<_> = c
        .transport()
        .taken()
        .into_iter()
        .filter(|r| path_of(r) == "/v1/sessions")
        .collect();
    assert_eq!(
        query_value(&reqs[0], "visibility").as_deref(),
        Some("archived")
    );
    assert_eq!(query_value(&reqs[2], "project").as_deref(), Some("Work"));

    let c = connected(RouteTransport::local());
    c.transport()
        .on_ok("PATCH", "/v1/policies/p1", r#"{"id":7}"#)
        .on_ok("POST", "/auth/users/u1/reset", "{}");
    assert!(matches!(
        run(c.set_default_policy_enabled("p1", true)),
        Err(E::DeliveryUncertain { .. })
    ));
    assert!(matches!(
        run(c.reset_member_password("u1")),
        Err(E::DeliveryUncertain { .. })
    ));
}
