//! Server settings: capability gating, members, policies, sharing, the MCP registry, provider
//! connections, password change, import and archived sessions.

use futures::executor::block_on;
use serde_json::json;

use super::super::SessionError;
use super::super::test_support::{
    Reply, RouteTransport, body_json, connected, fixture_json, path_of, query_value,
};

use super::{
    DefaultPolicy, ImportResult, Member, ProviderConnection, ServerSettingsInfo, SharingUpdate,
};

#[test]
fn info_reads_admin_mode_and_known_connections() {
    let core = connected(RouteTransport::local());
    core.transport().ok(
        "/v1/info",
        r#"{"single_user":false,"accounts_enabled":true,"archive_worktree_cleanup":true,
            "login_url":"/login","enabled_connections":["mcp","github","slack","databricks"],
            "agent_install":true,"agent_detail":true,"agent_config_edit":true,
            "session_title_instructions":true,"sibling_sessions":true,
            "proactive_agent_available":true}"#,
    );
    assert_eq!(
        block_on(core.server_settings_info()).unwrap(),
        ServerSettingsInfo {
            user_id: "local".into(),
            is_admin: true,
            single_user: false,
            accounts_enabled: true,
            mcp_registry: true,
            connections: vec!["github".into(), "databricks".into()],
            archive_worktree_cleanup: true,
            has_login_session: true,
            custom_agents: true,
            agent_detail: true,
            agent_config_edit: true,
            session_title_instructions: true,
            nested_agents: true,
            advisor: true,
            admin_view_supported: false,
            admin_view_off: false,
            workspace_hosted: false,
        }
    );

    // An older server's info: every capability off.
    let core = connected(RouteTransport::local());
    let info = block_on(core.server_settings_info()).unwrap();
    assert!(info.single_user && !info.mcp_registry && info.connections.is_empty());
    assert!(!info.archive_worktree_cleanup && !info.has_login_session);
    assert!(!info.custom_agents && !info.agent_detail && !info.agent_config_edit);
    assert!(!info.session_title_instructions && !info.nested_agents && !info.advisor);
    assert!(!info.admin_view_supported && !info.offers_admin_view());

    // The retired `custom_agents_settings_ui` flag no longer matters: `agent_install` alone
    // shows the page, as on the web.
    let core = connected(RouteTransport::local());
    core.transport().ok(
        "/v1/info",
        r#"{"single_user":true,"features":{"custom_agents_settings_ui":true}}"#,
    );
    assert!(!block_on(core.server_settings_info()).unwrap().custom_agents);
    let core = connected(RouteTransport::local());
    core.transport()
        .ok("/v1/info", r#"{"single_user":true,"agent_install":true}"#);
    let info = block_on(core.server_settings_info()).unwrap();
    assert!(info.custom_agents && !info.agent_detail);
}

#[test]
fn recorded_main_info_shows_custom_agents_without_the_retired_flag() {
    let recorded = fixture_json("sessions/recorded-v1-info.json");
    let info = &recorded["response"];
    assert!(info["features"].get("custom_agents_settings_ui").is_none());
    let settings =
        ServerSettingsInfo::from_values(info, &json!({"user_id": "local", "is_admin": true}))
            .unwrap();
    assert!(settings.custom_agents && settings.agent_detail && settings.agent_config_edit);
    assert!(settings.session_title_instructions);
    let creation = crate::creation::CreationCapabilities::from_value(info).unwrap();
    assert!(creation.custom_agents_settings_enabled());
}

#[test]
fn info_reads_an_sso_login_session_without_accounts() {
    let core = connected(RouteTransport::local());
    core.transport().ok(
        "/v1/info",
        r#"{"single_user":false,"accounts_enabled":false,"login_url":"/auth/oidc/login"}"#,
    );
    let info = block_on(core.server_settings_info()).unwrap();
    assert!(info.has_login_session && !info.accounts_enabled);

    // Header single-user mode reports a null login URL.
    let core = connected(RouteTransport::local());
    core.transport()
        .ok("/v1/info", r#"{"single_user":true,"login_url":null}"#);
    assert!(
        !block_on(core.server_settings_info())
            .unwrap()
            .has_login_session
    );
}

#[test]
fn members_list_remove_and_reset_by_user_id() {
    let transport = RouteTransport::local();
    transport.ok(
        "/auth/users",
        r#"{"users":[{"id":"ada@example.com","is_admin":true,"created_at":1700000000.5,
            "last_login_at":null,"has_password":true}]}"#,
    );
    transport.respond(
        Some("DELETE"),
        "/auth/users/ada@example.com",
        None,
        Reply::json(204, ""),
    );
    transport.ok(
        "/auth/users/ada@example.com/reset",
        r#"{"id":"ada@example.com","new_password":"fresh"}"#,
    );
    let core = connected(transport);
    assert_eq!(
        block_on(core.members()).unwrap(),
        vec![Member {
            id: "ada@example.com".into(),
            is_admin: true,
            created_at: Some(1_700_000_000),
            last_login_at: None,
            has_password: true,
        }]
    );
    block_on(core.remove_member("ada@example.com")).unwrap();
    assert_eq!(
        block_on(core.reset_member_password("ada@example.com")).unwrap(),
        "fresh"
    );
    assert_eq!(
        block_on(core.remove_member("..")),
        Err(SessionError::InvalidIdentifier { value: "..".into() })
    );
    let paths: Vec<String> = core.transport().writes().iter().map(path_of).collect();
    assert_eq!(
        paths,
        [
            "/auth/users/ada@example.com",
            "/auth/users/ada@example.com/reset"
        ]
    );
}

#[test]
fn members_report_a_non_admin_as_forbidden() {
    let transport = RouteTransport::local();
    transport.respond(
        None,
        "/auth/users",
        None,
        Reply::json(403, r#"{"error":"admin only"}"#),
    );
    let core = connected(transport);
    assert_eq!(block_on(core.members()), Err(SessionError::Forbidden));
}

#[test]
fn password_change_validates_before_sending() {
    let transport = RouteTransport::local();
    transport.respond(
        Some("POST"),
        "/auth/users/me/password",
        None,
        Reply::json(204, ""),
    );
    let core = connected(transport);
    assert!(matches!(
        block_on(core.change_password("", "long enough")),
        Err(SessionError::Rejected { status: 400, .. })
    ));
    assert!(matches!(
        block_on(core.change_password("old", "short")),
        Err(SessionError::Rejected { status: 400, .. })
    ));
    assert_eq!(core.transport().writes().len(), 0);
    block_on(core.change_password("old", "long enough")).unwrap();
    assert_eq!(
        core.transport().write_bodies(),
        [json!({"old_password": "old", "new_password": "long enough"})]
    );
}

#[test]
fn policies_list_toggle_and_delete() {
    let transport = RouteTransport::local();
    transport.respond(
        Some("GET"),
        "/v1/policies",
        None,
        Reply::json(
            200,
            r#"{"object":"list","data":[
                {"id":"pol-1","name":"Ask","handler":"a.b","enabled":true},
                {"id":null,"name":"Config","handler":"c.d","enabled":true,"source":"config"}]}"#,
        ),
    );
    transport.respond(
        Some("PATCH"),
        "/v1/policies/pol-1",
        None,
        Reply::json(
            200,
            r#"{"id":"pol-1","name":"Ask","handler":"a.b","enabled":false}"#,
        ),
    );
    transport.respond(
        Some("DELETE"),
        "/v1/policies/pol-1",
        None,
        Reply::json(204, ""),
    );
    let core = connected(transport);
    let policies = block_on(core.default_policies()).unwrap();
    assert_eq!(
        policies[1],
        DefaultPolicy {
            id: None,
            name: "Config".into(),
            handler: "c.d".into(),
            enabled: true,
            from_config: true,
        }
    );
    let toggled = block_on(core.set_default_policy_enabled("pol-1", false)).unwrap();
    assert!(!toggled.enabled && !toggled.from_config);
    block_on(core.delete_default_policy("pol-1")).unwrap();
    assert_eq!(
        core.transport().write_bodies()[0],
        json!({"enabled": false})
    );
}

#[test]
fn sharing_reads_and_sends_only_the_changed_fields() {
    let state = r#"{"object":"sharing","sharing_mode":"on","editable":true,
        "options":["on","read_only","off"],"public_sharing_enabled":false,
        "public_sharing_editable":true,"default_public_sessions":"off",
        "default_public_sessions_editable":false,"default_public_sessions_options":["off","all"]}"#;
    let transport = RouteTransport::local();
    transport.ok("/v1/sharing", state);
    let core = connected(transport);
    let sharing = block_on(core.sharing_settings()).unwrap();
    assert_eq!(sharing.mode, "on");
    assert_eq!(sharing.mode_options, ["on", "read_only", "off"]);
    assert!(sharing.public_sharing_editable && !sharing.default_public_sessions_editable);
    assert_eq!(sharing.public_max_level, None);

    assert!(matches!(
        block_on(core.update_sharing(&SharingUpdate::default())),
        Err(SessionError::Rejected { status: 400, .. })
    ));
    let update = SharingUpdate {
        public_sharing: Some(true),
        ..SharingUpdate::default()
    };
    block_on(core.update_sharing(&update)).unwrap();
    let destinations = SharingUpdate {
        nested_agent_destinations: Some("current_host".into()),
        ..SharingUpdate::default()
    };
    block_on(core.update_sharing(&destinations)).unwrap();
    assert_eq!(
        core.transport().write_bodies(),
        [
            json!({"public_sharing": true}),
            json!({"sibling_session_destinations": "current_host"}),
        ]
    );
}

#[test]
fn sharing_reads_where_nested_agents_may_start() {
    let state = r#"{"object":"sharing","sharing_mode":"on",
        "sibling_session_destinations":"any_host","sibling_session_destinations_editable":true,
        "sibling_session_destinations_options":["current_host","current_host_or_new_sandbox",
        "any_host"]}"#;
    let transport = RouteTransport::local();
    transport.ok("/v1/sharing", state);
    let core = connected(transport);
    let sharing = block_on(core.sharing_settings()).unwrap();
    assert_eq!(
        sharing.nested_agent_destinations.as_deref(),
        Some("any_host")
    );
    assert!(sharing.nested_agent_destinations_editable);
    assert_eq!(sharing.nested_agent_destinations_options.len(), 3);
}

#[test]
fn mcp_services_follow_pages_and_connect_with_a_token() {
    let transport = RouteTransport::local();
    transport.enqueue(
        "GET",
        "/v1/mcp-registry/services",
        vec![
            Reply::json(
                200,
                r#"{"data":[{"id":"docs","title":"Docs","auth":"bearer","connected":false,
                    "tools":["search"]}],"next_cursor":"docs"}"#,
            ),
            Reply::json(
                200,
                r#"{"data":[{"id":"wiki","title":"Wiki","auth":"oauth","connected":true}],
                    "next_cursor":null}"#,
            ),
        ],
    );
    transport.ok(
        "/v1/mcp-registry/services/docs/connection",
        r#"{"connected":true}"#,
    );
    transport.ok(
        "/v1/mcp-registry/services/wiki/test",
        r#"{"tools":["read","write"]}"#,
    );
    let core = connected(transport);
    let services = block_on(core.mcp_services()).unwrap();
    assert_eq!(services.len(), 2);
    assert!(services[0].accepts_token() && !services[0].can_disconnect());
    assert!(services[1].can_disconnect());
    let reads: Vec<Option<String>> = core
        .transport()
        .taken()
        .iter()
        .filter(|request| path_of(request) == "/v1/mcp-registry/services")
        .map(|request| query_value(request, "after"))
        .collect();
    assert_eq!(reads, [None, Some("docs".into())]);

    assert!(matches!(
        block_on(core.connect_mcp_service("docs", "two words")),
        Err(SessionError::Rejected { status: 400, .. })
    ));
    block_on(core.connect_mcp_service("docs", " tok ")).unwrap();
    assert_eq!(core.transport().write_bodies(), [json!({"token": "tok"})]);
    assert_eq!(
        block_on(core.test_mcp_service("wiki")).unwrap(),
        ["read", "write"]
    );
}

#[test]
fn provider_connections_name_the_account() {
    let transport = RouteTransport::local();
    transport.ok(
        "/v1/connections/github/status",
        r#"{"enabled":true,"connected":true,"login":"octocat"}"#,
    );
    transport.ok(
        "/v1/connections/databricks/status",
        r#"{"enabled":true,"connected":true,"databricks_user":"ada","workspace_host":"w.cloud"}"#,
    );
    let core = connected(transport);
    assert_eq!(
        block_on(core.provider_connection("github")).unwrap(),
        ProviderConnection {
            provider: "github".into(),
            connected: true,
            account: Some("octocat".into()),
        }
    );
    assert_eq!(
        block_on(core.provider_connection("databricks"))
            .unwrap()
            .account
            .as_deref(),
        Some("ada at w.cloud")
    );
    assert!(matches!(
        block_on(core.provider_connection("../info")),
        Err(SessionError::InvalidIdentifier { .. })
    ));
}

#[test]
fn import_lists_online_hosts_and_reports_the_tally() {
    let transport = RouteTransport::local();
    transport.ok(
        "/v1/hosts",
        r#"{"hosts":[{"host_id":"h2","name":"zeta","status":"online"},
            {"host_id":"h1","name":"alpha","status":"online"},
            {"host_id":"h3","name":"gone","status":"offline"},
            {"host_id":"h4","name":"box","status":"online","sandbox_provider":"modal"}]}"#,
    );
    transport.ok(
        "/v1/imports/local",
        r#"{"imported":2,"already_imported":1,"failed":1,"sessions":[],
            "failures":[{"external_session_id":"x1","source":"codex","reason":"unreadable"}]}"#,
    );
    let core = connected(transport);
    let names: Vec<String> = block_on(core.import_hosts())
        .unwrap()
        .into_iter()
        .map(|host| host.name)
        .collect();
    assert_eq!(names, ["alpha", "zeta"]);
    assert!(matches!(
        block_on(core.import_local_sessions("h1", "vim", 10, None)),
        Err(SessionError::InvalidIdentifier { .. })
    ));
    assert_eq!(
        block_on(core.import_local_sessions("h1", "all", 0, None)),
        Err(SessionError::InvalidPageLimit { limit: 0 })
    );
    assert_eq!(
        block_on(core.import_local_sessions("h1", "codex", 25, None)).unwrap(),
        ImportResult {
            imported: 2,
            already_imported: 1,
            failed: 1,
            failures: vec!["x1: unreadable".into()],
        }
    );
    assert_eq!(
        body_json(&core.transport().writes()[0]),
        json!({"host_id": "h1", "source": "codex", "limit": 25})
    );
}

#[test]
fn import_by_session_id_sends_the_trimmed_id_for_one_harness() {
    let transport = RouteTransport::local();
    transport.ok(
        "/v1/imports/local",
        r#"{"imported":1,"already_imported":0,"failed":0}"#,
    );
    let core = connected(transport);
    for (id, source) in [("  ", "claude"), ("abc", "all")] {
        assert!(matches!(
            block_on(core.import_local_sessions("h1", source, 1, Some(id))),
            Err(SessionError::Rejected { status: 400, .. })
        ));
    }
    let long = "x".repeat(129);
    assert!(matches!(
        block_on(core.import_local_sessions("h1", "claude", 1, Some(&long))),
        Err(SessionError::Rejected { status: 400, .. })
    ));
    assert_eq!(core.transport().writes().len(), 0);
    assert_eq!(
        block_on(core.import_local_sessions("h1", "claude", 25, Some(" sess-1 ")))
            .unwrap()
            .imported,
        1
    );
    assert_eq!(
        body_json(&core.transport().writes()[0]),
        json!({"host_id": "h1", "source": "claude", "limit": 25, "session_id": "sess-1"})
    );
}

#[test]
fn archived_page_asks_for_archived_and_drops_others() {
    let transport = RouteTransport::local();
    transport.ok(
        "/v1/sessions",
        r#"{"object":"list","data":[
            {"id":"a1","title":"Old","status":"idle","created_at":1,"updated_at":2,"archived":true},
            {"id":"b2","title":"Live","status":"idle","created_at":1,"updated_at":3,"archived":false}],
            "has_more":false}"#,
    );
    let core = connected(transport);
    let page = block_on(core.archived_session_page(None, 50)).unwrap();
    let ids: Vec<&str> = page.sessions.iter().map(|s| s.id.as_str()).collect();
    assert_eq!(ids, ["a1"]);
    let list = core
        .transport()
        .taken()
        .into_iter()
        .find(|request| path_of(request) == "/v1/sessions")
        .unwrap();
    assert_eq!(
        query_value(&list, "visibility").as_deref(),
        Some("archived")
    );
}

#[test]
fn archived_project_pages_keep_the_raw_cursor_and_owner_scoped_membership() {
    let core = connected(RouteTransport::local());
    let mut rows = Vec::new();
    for (id, owner, project_id, label, archived) in [
        ("filed", "local", Some("p1"), None, true),
        ("legacy", "local", None, Some("Work"), true),
        ("shared", "other", None, Some("Work"), true),
        ("deleted", "local", Some("gone"), None, true),
        (
            "active",
            "local",
            Some("active-project"),
            Some("Active"),
            false,
        ),
    ] {
        rows.push(json!({"id":id,"owner":owner,"project_id":project_id,"labels":label.map(|label| json!({"omni_project":label})),
            "title":id,"status":"idle","created_at":1,"updated_at":1,"archived":archived}));
    }
    core.transport().ok(
        "/v1/sessions",
        json!({"data":rows,"has_more":true,"last_id":"active"}).to_string(),
    );
    let names = block_on(core.archived_project_memberships(None, 100)).unwrap();
    assert_eq!(names.ids.into_iter().collect::<Vec<_>>(), ["gone", "p1"]);
    assert_eq!(names.labels.into_iter().collect::<Vec<_>>(), ["Work"]);
    assert_eq!(names.next_cursor.as_deref(), Some("active"));
    let project = crate::projects::ProjectSummary {
        id: Some("p1".into()),
        name: "Work".into(),
        icon: None,
        muted: false,
    };
    let page = block_on(core.archived_project_page(&project, Some("previous"), 50)).unwrap();
    assert_eq!(
        page.sessions
            .iter()
            .map(|row| row.id.as_str())
            .collect::<Vec<_>>(),
        ["filed", "legacy"]
    );
    assert_eq!(page.next_cursor.as_deref(), Some("active"));
    let requests: Vec<_> = core
        .transport()
        .taken()
        .into_iter()
        .filter(|request| path_of(request) == "/v1/sessions")
        .collect();
    assert_eq!(
        query_value(&requests[0], "visibility").as_deref(),
        Some("archived")
    );
    assert_eq!(
        query_value(&requests[1], "visibility").as_deref(),
        Some("all")
    );
    assert_eq!(
        query_value(&requests[1], "project").as_deref(),
        Some("Work")
    );
    assert_eq!(
        query_value(&requests[1], "after").as_deref(),
        Some("previous")
    );
    for request in requests {
        assert_eq!(
            query_value(&request, "include_archived").as_deref(),
            Some("true")
        );
    }
}

#[test]
fn mcp_services_stop_at_a_cursor_that_comes_back() {
    let page =
        |cursor: &str| Reply::json(200, format!(r#"{{"data":[],"next_cursor":"{cursor}"}}"#));
    let transport = RouteTransport::local();
    transport.enqueue(
        "GET",
        "/v1/mcp-registry/services",
        vec![page("a"), page("b"), page("a")],
    );
    let core = connected(transport);
    assert_eq!(
        block_on(core.mcp_services()),
        Err(SessionError::InvalidPagination)
    );
    core.transport().enqueue(
        "GET",
        "/v1/mcp-registry/services",
        vec![page("a"), page("a")],
    );
    assert_eq!(
        block_on(core.mcp_services()),
        Err(SessionError::InvalidPagination)
    );
}

#[test]
fn acknowledgements_that_do_not_decode_are_uncertain() {
    let transport = RouteTransport::local();
    transport.respond(
        Some("PATCH"),
        "/v1/policies/p1",
        None,
        Reply::json(200, r#"{"id":7}"#),
    );
    transport.respond(
        Some("POST"),
        "/auth/users/u1/reset",
        None,
        Reply::json(200, "{}"),
    );
    transport.respond(Some("PUT"), "/v1/sharing", None, Reply::json(200, "[]"));
    let core = connected(transport);
    let unreadable = block_on(core.set_default_policy_enabled("p1", true));
    assert!(
        matches!(&unreadable, Err(SessionError::DeliveryUncertain { detail }) if detail.contains("/v1/policies/p1")),
        "{unreadable:?}"
    );
    assert!(matches!(
        block_on(core.reset_member_password("u1")),
        Err(SessionError::DeliveryUncertain { detail }) if detail.contains("no password")
    ));
    let update = SharingUpdate {
        mode: Some("off".into()),
        public_max_level: Some("view".into()),
        default_public_sessions: Some("all".into()),
        ..SharingUpdate::default()
    };
    assert!(matches!(
        block_on(core.update_sharing(&update)),
        Err(SessionError::DeliveryUncertain { detail }) if detail.contains("/v1/sharing")
    ));
    assert_eq!(
        core.transport().write_bodies().last().unwrap(),
        &json!({
            "sharing_mode": "off",
            "public_sharing_max_level": "view",
            "default_public_sessions": "all",
        })
    );
}

#[test]
fn disconnects_use_their_own_routes_and_check_the_name_first() {
    let transport = RouteTransport::local();
    transport.ok("/v1/mcp-registry/services/s1/connection", "{}");
    transport.ok("/v1/connections/github/disconnect", "{}");
    let core = connected(transport);
    block_on(core.disconnect_mcp_service("s1")).unwrap();
    block_on(core.disconnect_provider("github")).unwrap();
    assert_eq!(
        core.transport()
            .writes()
            .iter()
            .map(|request| (request.method.clone(), path_of(request)))
            .collect::<Vec<_>>(),
        [
            (
                "DELETE".to_owned(),
                "/v1/mcp-registry/services/s1/connection".to_owned()
            ),
            (
                "POST".to_owned(),
                "/v1/connections/github/disconnect".to_owned()
            ),
        ]
    );
    assert!(matches!(
        block_on(core.disconnect_mcp_service("../x")),
        Err(SessionError::InvalidIdentifier { .. })
    ));
    assert!(matches!(
        block_on(core.disconnect_provider("slack")),
        Err(SessionError::InvalidIdentifier { .. })
    ));
}

#[test]
fn a_provider_may_name_only_a_user_or_only_a_host_and_is_silent_when_disconnected() {
    let transport = RouteTransport::local();
    let core = connected(transport);
    for (body, account) in [
        (
            json!({"connected": true, "databricks_user": "ada"}),
            Some("ada"),
        ),
        (json!({"connected": true, "workspace_host": "w"}), Some("w")),
        (json!({"connected": true}), None),
        (json!({"connected": false, "databricks_user": "ada"}), None),
    ] {
        core.transport()
            .ok("/v1/connections/databricks/status", body.to_string());
        assert_eq!(
            block_on(core.provider_connection("databricks"))
                .unwrap()
                .account
                .as_deref(),
            account,
            "{body}"
        );
    }
    core.transport().ok(
        "/v1/connections/databricks/status",
        r#"{"connected":"yes"}"#,
    );
    assert!(matches!(
        block_on(core.provider_connection("databricks")),
        Err(SessionError::MalformedResponse { .. })
    ));
}

#[test]
fn an_import_reports_failures_with_or_without_a_session_id() {
    let transport = RouteTransport::local();
    transport.ok(
        "/v1/imports/local",
        r#"{"imported":0,"already_imported":0,"failed":2,
            "failures":[{"external_session_id":"x1","reason":"bad"},{"reason":"odd"}]}"#,
    );
    let core = connected(transport);
    let result = block_on(core.import_local_sessions("h1", "claude", 3, None)).unwrap();
    assert_eq!(result.failures, ["x1: bad", "odd"]);
    assert_eq!(
        core.transport().write_bodies(),
        [json!({"host_id": "h1", "source": "claude", "limit": 3})]
    );
}

#[test]
fn a_member_with_a_text_timestamp_is_malformed_and_an_odd_import_tally_is_uncertain() {
    let core = connected(RouteTransport::local());
    core.transport()
        .ok(
            "/auth/users",
            r#"{"users":[{"id":"u1","created_at":"yesterday"}]}"#,
        )
        .ok("/v1/imports/local", r#"{"imported":"many"}"#);
    assert!(matches!(
        block_on(core.members()),
        Err(SessionError::MalformedResponse { detail }) if detail.contains("created_at")
    ));
    assert!(matches!(
        block_on(core.import_local_sessions("h1", "claude", 3, None)),
        Err(SessionError::DeliveryUncertain { detail }) if detail.contains("tally")
    ));
}

#[test]
fn the_admin_view_switch_shows_as_the_web_offers_it() {
    let info = |admin: bool, single: bool, off: bool, workspace: bool| ServerSettingsInfo {
        is_admin: admin,
        single_user: single,
        admin_view_supported: true,
        admin_view_off: off,
        workspace_hosted: workspace,
        ..ServerSettingsInfo::default()
    };
    assert!(info(true, false, false, false).offers_admin_view());
    assert!(
        !info(false, false, false, false).offers_admin_view(),
        "admins only"
    );
    assert!(
        !info(true, true, false, false).offers_admin_view(),
        "not single-user"
    );
    assert!(
        !info(true, false, false, true).offers_admin_view(),
        "not in a workspace"
    );
    // Off, it always shows, so it can be turned back on.
    assert!(info(true, true, true, true).offers_admin_view());
    let unsupported = ServerSettingsInfo {
        admin_view_supported: false,
        ..info(true, false, true, false)
    };
    assert!(!unsupported.offers_admin_view());
}

#[test]
fn settings_info_reports_this_connections_admin_view() {
    let core = connected(RouteTransport::local());
    core.transport().ok(
        "/v1/info",
        r#"{"single_user":false,"accounts_enabled":true,"admin_view":true}"#,
    );
    let info = block_on(core.server_settings_info()).unwrap();
    assert!(info.admin_view_supported && !info.admin_view_off && !info.workspace_hosted);
    assert!(info.offers_admin_view());
}
