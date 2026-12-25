//! Server settings: capabilities, admin view, members, policies, sharing, MCP registry,
//! provider connections, imports, and archived sessions.

#![allow(clippy::too_many_lines, reason = "consolidated test cases")]
use super::super::SessionError as E;
use super::super::test_support::{
    RouteTransport, connected, core_ok, fixture_json, json_str, path_of, query_value, run,
};
use super::{ServerSettingsInfo, SharingUpdate};
use crate::creation::CreationCapabilities;
use crate::projects::ProjectSummary;
use crate::testing::{asserts, chk, eqs};
use serde_json::json;

#[test]
fn settings_info_admin_view_and_members() {
    let core = connected(RouteTransport::local());
    core.transport().ok("/v1/info", r#"{"single_user":false,"accounts_enabled":true,"archive_worktree_cleanup":true,"login_url":"/login","enabled_connections":["mcp","github","slack","databricks"],"agent_install":true,"agent_detail":true,"agent_config_edit":true,"session_title_instructions":true,"sibling_sessions":true,"proactive_agent_available":true}"#);
    let full = run(core.server_settings_info()).unwrap();
    let info = &fixture_json("sessions/recorded-v1-info.json")["response"];
    let rec =
        ServerSettingsInfo::from_values(info, &json!({"user_id":"local","is_admin":true})).unwrap();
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
    let t = RouteTransport::local();
    t.queue("GET", "/auth/users", [(200, r#"{"users":[{"id":"ada@example.com","is_admin":true,"created_at":1700000000.5,"has_password":true}]}"#), (403, "{}")]);
    t.on("DELETE", "/auth/users/ada@example.com", 204, "")
        .ok(
            "/auth/users/ada@example.com/reset",
            r#"{"id":"ada@example.com","new_password":"fresh"}"#,
        )
        .on("POST", "/auth/users/me/password", 204, "");
    let c = connected(t);
    let (list, m403) = (run(c.members()).unwrap(), run(c.members()));
    run(c.remove_member("ada@example.com")).unwrap();
    let (pw, bad_pw) = (
        run(c.reset_member_password("ada@example.com")).unwrap(),
        run(c.change_password("old", "short")),
    );
    run(c.change_password("old", "long enough")).unwrap();
    asserts! {
        full.accounts_enabled; full.mcp_registry; full.custom_agents; full.advisor; rec.custom_agents;
        CreationCapabilities::from_value(info).unwrap().custom_agents_settings_enabled();
        offer([true, false, false, false, true]); !offer([true, true, false, false, true]);
        offer([true, true, true, true, true]); !offer([true, false, true, false, false]);
        run(core_ok("/v1/info", r#"{"single_user":false,"accounts_enabled":true,"admin_view":true}"#).server_settings_info()).unwrap().offers_admin_view();
        list[0].is_admin;
    }
    chk! { bad_pw => Err(E::Rejected { status: 400, .. }); }
    eqs! {
        full.connections => ["github", "databricks"];
        (list[0].created_at, m403, pw.as_str(), c.transport().last_body()) => (Some(1_700_000_000), Err(E::Forbidden), "fresh", json!({"old_password": "old", "new_password": "long enough"}));
    }
}

#[test]
fn policies_sharing_mcp_registry_and_connections() {
    let t = RouteTransport::local();
    t.on_ok("GET", "/v1/policies", r#"{"object":"list","data":[{"id":"pol-1","name":"Ask","handler":"a.b","enabled":true},{"id":null,"name":"Config","handler":"c.d","enabled":true,"source":"config"}]}"#)
        .on_ok("PATCH", "/v1/policies/pol-1", r#"{"id":"pol-1","name":"Ask","handler":"a.b","enabled":false}"#)
        .on("DELETE", "/v1/policies/pol-1", 204, "")
        .ok("/v1/sharing", r#"{"object":"sharing","sharing_mode":"on","editable":true,"options":["on","off"],"public_sharing_enabled":false,"public_sharing_editable":true,"default_public_sessions":"off","default_public_sessions_editable":false,"default_public_sessions_options":["off"],"sibling_session_destinations":"any_host","sibling_session_destinations_editable":true,"sibling_session_destinations_options":["any_host"]}"#);
    let c = connected(t);
    let from_cfg = run(c.default_policies()).unwrap()[1].from_config;
    let enabled = run(c.set_default_policy_enabled("pol-1", false))
        .unwrap()
        .enabled;
    run(c.delete_default_policy("pol-1")).unwrap();
    let dest = run(c.sharing_settings()).unwrap().nested_agent_destinations;
    let empty_sh = run(c.update_sharing(&SharingUpdate::default()));
    run(c.update_sharing(&SharingUpdate {
        public_sharing: Some(true),
        ..SharingUpdate::default()
    }))
    .unwrap();
    let svcs = "/v1/mcp-registry/services";
    let pg = |cur: &str| format!(r#"{{"data":[],"next_cursor":"{cur}"}}"#);
    let tm = RouteTransport::local();
    tm.queue_ok("GET", svcs, [
        r#"{"data":[{"id":"docs","title":"Docs","auth":"bearer","connected":false,"tools":["search"]}],"next_cursor":"docs"}"#.into(),
        r#"{"data":[{"id":"wiki","title":"Wiki","auth":"oauth","connected":true}],"next_cursor":null}"#.into(),
        pg("a"), pg("a"),
    ]);
    tm.ok(&format!("{svcs}/docs/connection"), r#"{"connected":true}"#)
        .ok(&format!("{svcs}/wiki/test"), r#"{"tools":["read"]}"#);
    let cm = connected(tm);
    let (s, s_err) = (run(cm.mcp_services()).unwrap(), run(cm.mcp_services()));
    let bad_tok = run(cm.connect_mcp_service("docs", "two words"));
    run(cm.connect_mcp_service("docs", " tok ")).unwrap();
    let tools = run(cm.test_mcp_service("wiki")).unwrap();
    run(cm.disconnect_mcp_service("docs")).unwrap();
    let tp = RouteTransport::local();
    tp.ok(
        "/v1/connections/databricks/status",
        r#"{"connected":true,"databricks_user":"ada","workspace_host":"w.cloud"}"#,
    )
    .ok("/v1/connections/github/disconnect", "{}");
    let cp = connected(tp);
    let acct = run(cp.provider_connection("databricks")).unwrap().account;
    run(cp.disconnect_provider("github")).unwrap();
    asserts! { from_cfg; !enabled; s.len() == 2; s[0].accepts_token(); s[1].can_disconnect(); bad_tok.is_err(); }
    chk! { empty_sh => Err(E::Rejected { status: 400, .. }); run(cp.disconnect_provider("slack")) => Err(E::InvalidIdentifier { .. }); }
    eqs! {
        (dest.as_deref(), c.transport().last_body(), s_err, tools, acct.as_deref()) => (Some("any_host"), json!({"public_sharing": true}), Err(E::InvalidPagination), vec!["read".to_owned()], Some("ada at w.cloud"));
    }
}

#[test]
fn local_imports_archived_pages_and_uncertain_acks() {
    let t = RouteTransport::local();
    t.ok("/v1/hosts", r#"{"hosts":[{"host_id":"h2","name":"zeta","status":"online"},{"host_id":"h1","name":"alpha","status":"online"},{"host_id":"h3","name":"gone","status":"offline"}]}"#)
        .ok("/v1/imports/local", r#"{"imported":2,"already_imported":1,"failed":1,"sessions":[],"failures":[{"external_session_id":"x1","source":"codex","reason":"bad"}]}"#);
    let c = connected(t);
    let names: Vec<_> = run(c.import_hosts())
        .unwrap()
        .into_iter()
        .map(|h| h.name)
        .collect();
    let r = run(c.import_local_sessions("h1", "codex", 25, Some(" sess-1 "))).unwrap();
    let c2 = core_ok(
        "/v1/sessions",
        r#"{"data":[{"id":"filed","owner":"local","project_id":"p1","labels":null,"title":"f","status":"idle","created_at":1,"updated_at":1,"archived":true},{"id":"legacy","owner":"local","project_id":null,"labels":{"omni_project":"Work"},"title":"l","status":"idle","created_at":1,"updated_at":1,"archived":true},{"id":"shared","owner":"other","project_id":null,"labels":{"omni_project":"Work"},"title":"s","status":"idle","created_at":1,"updated_at":1,"archived":true},{"id":"active","owner":"local","project_id":"ap","labels":null,"title":"a","status":"idle","created_at":1,"updated_at":1,"archived":false}],"has_more":true,"last_id":"active"}"#,
    );
    let arch_n = run(c2.archived_session_page(None, 50))
        .unwrap()
        .sessions
        .len();
    let m = run(c2.archived_project_memberships(None, 100)).unwrap();
    let proj = ProjectSummary {
        id: Some("p1".into()),
        name: "Work".into(),
        icon: None,
        muted: false,
    };
    let page = run(c2.archived_project_page(&proj, Some("prev"), 50)).unwrap();
    let reqs: Vec<_> = c2
        .transport()
        .taken()
        .into_iter()
        .filter(|r| path_of(r) == "/v1/sessions")
        .collect();
    let c3 = connected(RouteTransport::local());
    c3.transport()
        .on_ok("PATCH", "/v1/policies/p1", r#"{"id":7}"#)
        .on_ok("POST", "/auth/users/u1/reset", "{}");
    asserts! { m.ids.contains("p1"); m.labels.contains("Work"); }
    chk! {
        run(c.import_local_sessions("h1", "vim", 10, None)) => Err(E::InvalidIdentifier { .. });
        run(c.import_local_sessions("h1", "all", 1, Some("abc"))) => Err(E::Rejected { status: 400, .. });
        run(c3.set_default_policy_enabled("p1", true)) => Err(E::DeliveryUncertain { .. });
        run(c3.reset_member_password("u1")) => Err(E::DeliveryUncertain { .. });
    }
    eqs! {
        (names, r.imported, r.failures, c.transport().last_body()) => (vec!["alpha".into(), "zeta".into()], 2, vec!["x1: bad".into()], json_str(r#"{"host_id":"h1","source":"codex","limit":25,"session_id":"sess-1"}"#));
        (arch_n, page.sessions.len(), query_value(&reqs[0], "visibility").as_deref(), query_value(&reqs[2], "project").as_deref()) => (3, 2, Some("archived"), Some("Work"));
    }
}
