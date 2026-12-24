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
use crate::creation::CreationCapabilities;
use crate::projects::ProjectSummary;

#[test]
fn server_settings_info_capabilities_and_recorded_fixture() {
    let core = connected(RouteTransport::local());
    let old = block_on(core.server_settings_info()).unwrap();
    assert!(old.single_user && !old.mcp_registry && !old.custom_agents && !old.has_login_session);

    core.transport().ok(
        "/v1/info",
        r#"{"single_user":false,"accounts_enabled":true,"archive_worktree_cleanup":true,"login_url":"/login",
            "enabled_connections":["mcp","github","slack","databricks"],"agent_install":true,"agent_detail":true,
            "agent_config_edit":true,"session_title_instructions":true,"sibling_sessions":true,"proactive_agent_available":true}"#,
    );
    let full = block_on(core.server_settings_info()).unwrap();
    assert_eq!(full.connections, ["github", "databricks"]);
    assert_eq!(
        (
            full.single_user,
            full.accounts_enabled,
            full.mcp_registry,
            full.has_login_session
        ),
        (false, true, true, true)
    );
    assert_eq!(
        [
            full.archive_worktree_cleanup,
            full.custom_agents,
            full.agent_detail,
            full.agent_config_edit,
            full.session_title_instructions,
            full.nested_agents,
            full.advisor
        ],
        [true; 7]
    );

    core.transport().ok(
        "/v1/info",
        r#"{"single_user":true,"features":{"custom_agents_settings_ui":true},"login_url":null}"#,
    );
    let retired = block_on(core.server_settings_info()).unwrap();
    assert_eq!(
        (retired.custom_agents, retired.has_login_session),
        (false, false)
    );
    core.transport().ok("/v1/info", r#"{"single_user":false,"accounts_enabled":false,"login_url":"/auth/oidc/login","agent_install":true}"#);
    let sso = block_on(core.server_settings_info()).unwrap();
    assert_eq!(
        (
            sso.has_login_session,
            sso.accounts_enabled,
            sso.custom_agents,
            sso.agent_detail
        ),
        (true, false, true, false)
    );

    let info = &fixture_json("sessions/recorded-v1-info.json")["response"];
    let settings =
        ServerSettingsInfo::from_values(info, &json!({"user_id": "local", "is_admin": true}))
            .unwrap();
    assert!(settings.custom_agents && settings.agent_detail && settings.agent_config_edit);
    assert!(
        CreationCapabilities::from_value(info)
            .unwrap()
            .custom_agents_settings_enabled()
    );
}

#[test]
fn admin_view_offer_rules_and_server_flag() {
    for (admin, single, off, workspace, supported, expected) in [
        (true, false, false, false, true, true),
        (false, false, false, false, true, false),
        (true, true, false, false, true, false),
        (true, false, false, true, true, false),
        (true, true, true, true, true, true),
        (true, false, true, false, false, false),
    ] {
        let info = ServerSettingsInfo {
            is_admin: admin,
            single_user: single,
            admin_view_supported: supported,
            admin_view_off: off,
            workspace_hosted: workspace,
            ..ServerSettingsInfo::default()
        };
        assert_eq!(info.offers_admin_view(), expected);
    }
    let core = connected(RouteTransport::local());
    core.transport().ok(
        "/v1/info",
        r#"{"single_user":false,"accounts_enabled":true,"admin_view":true}"#,
    );
    let loaded = block_on(core.server_settings_info()).unwrap();
    assert!(loaded.admin_view_supported && !loaded.admin_view_off && loaded.offers_admin_view());
}

#[test]
fn members_admin_operations_and_password_validation() {
    let transport = RouteTransport::local();
    transport
        .enqueue("GET", "/auth/users", vec![
            Reply::json(200, r#"{"users":[{"id":"ada@example.com","is_admin":true,"created_at":1700000000.5,"last_login_at":null,"has_password":true}]}"#),
            Reply::json(403, r#"{"error":"admin only"}"#),
        ])
        .respond(Some("DELETE"), "/auth/users/ada@example.com", None, Reply::json(204, ""))
        .ok("/auth/users/ada@example.com/reset", r#"{"id":"ada@example.com","new_password":"fresh"}"#)
        .respond(Some("POST"), "/auth/users/me/password", None, Reply::json(204, ""));
    let core = connected(transport);

    assert_eq!(
        block_on(core.members()).unwrap(),
        [Member {
            id: "ada@example.com".into(),
            is_admin: true,
            created_at: Some(1_700_000_000),
            last_login_at: None,
            has_password: true
        }]
    );
    assert_eq!(block_on(core.members()), Err(SessionError::Forbidden));
    block_on(core.remove_member("ada@example.com")).unwrap();
    assert_eq!(
        block_on(core.reset_member_password("ada@example.com")).unwrap(),
        "fresh"
    );
    assert_eq!(
        block_on(core.remove_member("..")),
        Err(SessionError::InvalidIdentifier { value: "..".into() })
    );

    assert!(matches!(
        block_on(core.change_password("", "long enough")),
        Err(SessionError::Rejected { status: 400, .. })
    ));
    assert!(matches!(
        block_on(core.change_password("old", "short")),
        Err(SessionError::Rejected { status: 400, .. })
    ));
    block_on(core.change_password("old", "long enough")).unwrap();
    let writes = core.transport().writes();
    assert_eq!(
        writes.iter().map(path_of).collect::<Vec<_>>(),
        [
            "/auth/users/ada@example.com",
            "/auth/users/ada@example.com/reset",
            "/auth/users/me/password"
        ]
    );
    assert_eq!(
        body_json(&writes[2]),
        json!({"old_password": "old", "new_password": "long enough"})
    );
}

#[test]
fn policies_and_sharing_reads_and_updates() {
    let transport = RouteTransport::local();
    transport
        .respond(Some("GET"), "/v1/policies", None, Reply::json(200, r#"{"object":"list","data":[{"id":"pol-1","name":"Ask","handler":"a.b","enabled":true},{"id":null,"name":"Config","handler":"c.d","enabled":true,"source":"config"}]}"#))
        .respond(Some("PATCH"), "/v1/policies/pol-1", None, Reply::json(200, r#"{"id":"pol-1","name":"Ask","handler":"a.b","enabled":false}"#))
        .respond(Some("DELETE"), "/v1/policies/pol-1", None, Reply::json(204, ""))
        .ok("/v1/sharing", r#"{"object":"sharing","sharing_mode":"on","editable":true,"options":["on","read_only","off"],"public_sharing_enabled":false,"public_sharing_editable":true,"default_public_sessions":"off","default_public_sessions_editable":false,"default_public_sessions_options":["off","all"],"sibling_session_destinations":"any_host","sibling_session_destinations_editable":true,"sibling_session_destinations_options":["current_host","current_host_or_new_sandbox","any_host"]}"#);
    let core = connected(transport);

    let policies = block_on(core.default_policies()).unwrap();
    assert_eq!(
        policies[1],
        DefaultPolicy {
            id: None,
            name: "Config".into(),
            handler: "c.d".into(),
            enabled: true,
            from_config: true
        }
    );
    assert!(
        !block_on(core.set_default_policy_enabled("pol-1", false))
            .unwrap()
            .enabled
    );
    block_on(core.delete_default_policy("pol-1")).unwrap();

    let sharing = block_on(core.sharing_settings()).unwrap();
    assert_eq!(
        (
            sharing.mode.as_str(),
            sharing.nested_agent_destinations.as_deref()
        ),
        ("on", Some("any_host"))
    );
    assert!(sharing.public_sharing_editable && !sharing.default_public_sessions_editable);
    assert!(matches!(
        block_on(core.update_sharing(&SharingUpdate::default())),
        Err(SessionError::Rejected { status: 400, .. })
    ));
    block_on(core.update_sharing(&SharingUpdate {
        public_sharing: Some(true),
        ..SharingUpdate::default()
    }))
    .unwrap();
    block_on(core.update_sharing(&SharingUpdate {
        nested_agent_destinations: Some("current_host".into()),
        ..SharingUpdate::default()
    }))
    .unwrap();
    let bodies = core.transport().write_bodies();
    assert_eq!(
        (&bodies[0], &bodies[2], &bodies[3]),
        (
            &json!({"enabled": false}),
            &json!({"public_sharing": true}),
            &json!({"sibling_session_destinations": "current_host"})
        )
    );
}

#[test]
fn mcp_registry_pagination_connect_test_and_disconnect() {
    let page = |c: &str| Reply::json(200, format!(r#"{{"data":[],"next_cursor":"{c}"}}"#));
    let transport = RouteTransport::local();
    transport
        .enqueue("GET", "/v1/mcp-registry/services", vec![
            Reply::json(200, r#"{"data":[{"id":"docs","title":"Docs","auth":"bearer","connected":false,"tools":["search"]}],"next_cursor":"docs"}"#),
            Reply::json(200, r#"{"data":[{"id":"wiki","title":"Wiki","auth":"oauth","connected":true}],"next_cursor":null}"#),
            page("a"), page("b"), page("a"),
        ])
        .ok("/v1/mcp-registry/services/docs/connection", r#"{"connected":true}"#)
        .ok("/v1/mcp-registry/services/wiki/test", r#"{"tools":["read","write"]}"#);
    let core = connected(transport);

    let services = block_on(core.mcp_services()).unwrap();
    assert_eq!(services.len(), 2);
    assert!(
        services[0].accepts_token()
            && !services[0].can_disconnect()
            && services[1].can_disconnect()
    );
    let cursors: Vec<_> = core
        .transport()
        .taken()
        .iter()
        .filter(|r| path_of(r) == "/v1/mcp-registry/services")
        .map(|r| query_value(r, "after"))
        .collect();
    assert_eq!(cursors, [None, Some("docs".to_owned())]);
    assert_eq!(
        block_on(core.mcp_services()),
        Err(SessionError::InvalidPagination)
    );

    assert!(matches!(
        block_on(core.connect_mcp_service("docs", "two words")),
        Err(SessionError::Rejected { status: 400, .. })
    ));
    block_on(core.connect_mcp_service("docs", " tok ")).unwrap();
    assert_eq!(
        block_on(core.test_mcp_service("wiki")).unwrap(),
        ["read", "write"]
    );
    block_on(core.disconnect_mcp_service("docs")).unwrap();
    assert!(matches!(
        block_on(core.disconnect_mcp_service("../x")),
        Err(SessionError::InvalidIdentifier { .. })
    ));
    let writes = core.transport().writes();
    assert_eq!(body_json(&writes[0]), json!({"token": "tok"}));
    assert_eq!(
        (writes[2].method.as_str(), path_of(&writes[2]).as_str()),
        ("DELETE", "/v1/mcp-registry/services/docs/connection")
    );
}

#[test]
fn provider_connections_formatting_and_disconnect() {
    let transport = RouteTransport::local();
    transport
        .ok(
            "/v1/connections/github/status",
            r#"{"enabled":true,"connected":true,"login":"octocat"}"#,
        )
        .ok("/v1/connections/github/disconnect", "{}");
    let core = connected(transport);
    assert_eq!(
        block_on(core.provider_connection("github")).unwrap(),
        ProviderConnection {
            provider: "github".into(),
            connected: true,
            account: Some("octocat".into())
        }
    );
    for (body, account) in [
        (
            json!({"connected": true, "databricks_user": "ada", "workspace_host": "w.cloud"}),
            Some("ada at w.cloud"),
        ),
        (
            json!({"connected": true, "databricks_user": "ada"}),
            Some("ada"),
        ),
        (json!({"connected": false, "databricks_user": "ada"}), None),
    ] {
        core.transport()
            .ok("/v1/connections/databricks/status", body.to_string());
        assert_eq!(
            block_on(core.provider_connection("databricks"))
                .unwrap()
                .account
                .as_deref(),
            account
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
    block_on(core.disconnect_provider("github")).unwrap();
    assert!(matches!(
        block_on(core.disconnect_provider("slack")),
        Err(SessionError::InvalidIdentifier { .. })
    ));
    let writes = core.transport().writes();
    assert_eq!(
        (writes[0].method.as_str(), path_of(&writes[0]).as_str()),
        ("POST", "/v1/connections/github/disconnect")
    );
}

#[test]
fn local_import_hosts_validation_and_tally() {
    let transport = RouteTransport::local();
    transport
        .ok("/v1/hosts", r#"{"hosts":[{"host_id":"h2","name":"zeta","status":"online"},{"host_id":"h1","name":"alpha","status":"online"},{"host_id":"h3","name":"gone","status":"offline"},{"host_id":"h4","name":"box","status":"online","sandbox_provider":"modal"}]}"#)
        .ok("/v1/imports/local", r#"{"imported":2,"already_imported":1,"failed":2,"sessions":[],"failures":[{"external_session_id":"x1","source":"codex","reason":"unreadable"},{"reason":"odd"}]}"#);
    let core = connected(transport);

    assert_eq!(
        block_on(core.import_hosts())
            .unwrap()
            .into_iter()
            .map(|h| h.name)
            .collect::<Vec<_>>(),
        ["alpha", "zeta"]
    );
    assert!(matches!(
        block_on(core.import_local_sessions("h1", "vim", 10, None)),
        Err(SessionError::InvalidIdentifier { .. })
    ));
    assert_eq!(
        block_on(core.import_local_sessions("h1", "all", 0, None)),
        Err(SessionError::InvalidPageLimit { limit: 0 })
    );
    let long = "x".repeat(129);
    for (source, id) in [("claude", "  "), ("all", "abc"), ("claude", long.as_str())] {
        assert!(matches!(
            block_on(core.import_local_sessions("h1", source, 1, Some(id))),
            Err(SessionError::Rejected { status: 400, .. })
        ));
    }
    assert_eq!(core.transport().writes(), []);

    assert_eq!(
        block_on(core.import_local_sessions("h1", "codex", 25, Some(" sess-1 "))).unwrap(),
        ImportResult {
            imported: 2,
            already_imported: 1,
            failed: 2,
            failures: vec!["x1: unreadable".into(), "odd".into()]
        }
    );
    assert_eq!(
        body_json(&core.transport().writes()[0]),
        json!({"host_id": "h1", "source": "codex", "limit": 25, "session_id": "sess-1"})
    );
}

#[test]
fn archived_sessions_and_project_membership_pages() {
    let core = connected(RouteTransport::local());
    let rows: Vec<_> = [
        ("filed", "local", Some("p1"), None, true),
        ("legacy", "local", None, Some("Work"), true),
        ("shared", "other", None, Some("Work"), true),
        ("deleted", "local", Some("gone"), None, true),
        ("active", "local", Some("active-project"), Some("Active"), false),
    ]
    .into_iter()
    .map(|(id, owner, pid, label, archived)| json!({"id": id, "owner": owner, "project_id": pid, "labels": label.map(|l| json!({"omni_project": l})), "title": id, "status": "idle", "created_at": 1, "updated_at": 1, "archived": archived}))
    .collect();
    core.transport().ok(
        "/v1/sessions",
        json!({"data": rows, "has_more": true, "last_id": "active"}).to_string(),
    );

    let archived = block_on(core.archived_session_page(None, 50)).unwrap();
    assert_eq!(
        archived
            .sessions
            .iter()
            .map(|s| s.id.as_str())
            .collect::<Vec<_>>(),
        ["filed", "legacy", "shared", "deleted"]
    );
    let names = block_on(core.archived_project_memberships(None, 100)).unwrap();
    assert_eq!(names.ids.into_iter().collect::<Vec<_>>(), ["gone", "p1"]);
    assert_eq!(names.labels.into_iter().collect::<Vec<_>>(), ["Work"]);
    assert_eq!(names.next_cursor.as_deref(), Some("active"));

    let project = ProjectSummary {
        id: Some("p1".into()),
        name: "Work".into(),
        icon: None,
        muted: false,
    };
    let page = block_on(core.archived_project_page(&project, Some("previous"), 50)).unwrap();
    assert_eq!(
        page.sessions
            .iter()
            .map(|r| r.id.as_str())
            .collect::<Vec<_>>(),
        ["filed", "legacy"]
    );
    assert_eq!(page.next_cursor.as_deref(), Some("active"));

    let reqs: Vec<_> = core
        .transport()
        .taken()
        .into_iter()
        .filter(|r| path_of(r) == "/v1/sessions")
        .collect();
    assert_eq!(
        query_value(&reqs[0], "visibility").as_deref(),
        Some("archived")
    );
    assert_eq!(
        (
            query_value(&reqs[2], "visibility").as_deref(),
            query_value(&reqs[2], "project").as_deref(),
            query_value(&reqs[2], "after").as_deref(),
            query_value(&reqs[2], "include_archived").as_deref()
        ),
        (Some("all"), Some("Work"), Some("previous"), Some("true"))
    );
}

#[test]
fn malformed_reads_and_uncertain_write_acknowledgements() {
    let core = connected(RouteTransport::local());
    core.transport()
        .ok(
            "/auth/users",
            r#"{"users":[{"id":"u1","created_at":"yesterday"}]}"#,
        )
        .respond(
            Some("PATCH"),
            "/v1/policies/p1",
            None,
            Reply::json(200, r#"{"id":7}"#),
        )
        .respond(
            Some("POST"),
            "/auth/users/u1/reset",
            None,
            Reply::json(200, "{}"),
        )
        .respond(Some("PUT"), "/v1/sharing", None, Reply::json(200, "[]"))
        .ok("/v1/imports/local", r#"{"imported":"many"}"#);

    assert!(
        matches!(block_on(core.members()), Err(SessionError::MalformedResponse { detail }) if detail.contains("created_at"))
    );
    assert!(
        matches!(block_on(core.set_default_policy_enabled("p1", true)), Err(SessionError::DeliveryUncertain { detail }) if detail.contains("/v1/policies/p1"))
    );
    assert!(
        matches!(block_on(core.reset_member_password("u1")), Err(SessionError::DeliveryUncertain { detail }) if detail.contains("no password"))
    );
    let update = SharingUpdate {
        mode: Some("off".into()),
        public_max_level: Some("view".into()),
        default_public_sessions: Some("all".into()),
        ..SharingUpdate::default()
    };
    assert!(
        matches!(block_on(core.update_sharing(&update)), Err(SessionError::DeliveryUncertain { detail }) if detail.contains("/v1/sharing"))
    );
    assert!(
        matches!(block_on(core.import_local_sessions("h1", "claude", 3, None)), Err(SessionError::DeliveryUncertain { detail }) if detail.contains("tally"))
    );
    assert_eq!(
        core.transport().write_bodies()[2],
        json!({"sharing_mode": "off", "public_sharing_max_level": "view", "default_public_sessions": "all"})
    );
}
