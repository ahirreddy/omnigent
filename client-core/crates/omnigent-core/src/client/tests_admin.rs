//! Server administration, automations, branding, advisor settings, and user settings tests.

use super::automations::ServerPages;
use super::branding::{Branding, MAX_LOGO_BYTES};
use super::server_admin::ServerSettingsInfo;
use super::test_support::prelude::*;
use super::user_settings::DEFAULT_TITLE_INSTRUCTIONS_MAX_CHARS as DEFAULT_MAX;
use crate::session_families::SiblingDestinations;
use SessionError as E;

#[test]
fn settings_info_admin_view_password_and_mcp_registry() {
    let core = core_local();
    core.transport().ok("/v1/info", r#"{"single_user":false,"accounts_enabled":true,"archive_worktree_cleanup":true,"login_url":"/login","enabled_connections":["mcp","github","slack","databricks"],"agent_install":true,"session_title_instructions":true,"sibling_sessions":true,"proactive_agent_available":true}"#);
    let full = run(core.server_settings_info()).unwrap();
    let info = &fixture_json("sessions/recorded-v1-info.json")["response"];
    let rec =
        ServerSettingsInfo::from_values(info, &json!({"user_id":"local","is_admin":true})).unwrap();
    let offer = |[is_admin, single_user, off, hosted, sup]: [bool; 5]| {
        ServerSettingsInfo::from_values_with_endpoint(
            &json!({"single_user": single_user, "admin_view": sup}),
            &json!({"user_id": "u", "is_admin": is_admin}),
            off,
            hosted,
        )
        .unwrap()
        .admin_view
    };
    let c = core_on("POST", "/auth/users/me/password", 204, "");
    let bad_pw = run(c.change_password("old", "short"));
    run(c.change_password("old", "long enough")).unwrap();
    let pg = |cur: &str| format!(r#"{{"data":[],"next_cursor":"{cur}"}}"#);
    let cm = core_queue_ok(
        "GET",
        "/v1/mcp-registry/services",
        [
            r#"{"data":[{"id":"docs","title":"Docs","auth":"bearer","connected":false}],"next_cursor":"docs"}"#.into(),
            r#"{"data":[{"id":"wiki","title":"Wiki","auth":"oauth","connected":true}],"next_cursor":null}"#.into(),
            pg("a"),
            pg("a"),
        ],
    );
    let (s, s_err) = (run(cm.mcp_services()).unwrap(), run(cm.mcp_services()));
    asserts! {
        full.accounts_enabled; full.mcp_registry; full.custom_agents; full.advisor; rec.custom_agents;
        offer([true, false, false, false, true]); !offer([true, true, false, false, true]);
        offer([true, true, true, true, true]); !offer([true, false, true, false, false]);
        run(core_ok("/v1/info", r#"{"single_user":false,"accounts_enabled":true,"admin_view":true}"#).server_settings_info()).unwrap().admin_view;
        s.len() == 2; s[0].accepts_token(); !s[1].accepts_token();
    }
    chk! { bad_pw => Err(E::Rejected { status: 400, .. }); }
    eqs! {
        full.connections => ["github", "databricks"];
        (c.transport().last_body(), s_err) => (json!({"old_password": "old", "new_password": "long enough"}), Err(E::InvalidPagination));
    }
}

#[test]
fn server_pages_timezone_and_source_deletion() {
    let t = RouteTransport::local();
    t.on_ok("DELETE", "/v1/scheduled-tasks/t1", r#"{"deleted":true}"#)
        .on("DELETE", "/v1/scheduled-tasks/gone", 404, "{}")
        .on("DELETE", "/v1/scheduled-tasks/stuck", 409, r#"{"detail":"busy"}"#)
        .on_ok("PUT", "/v1/scheduled-tasks/default-timezone", r#"{"timezone":"America/Chicago"}"#);
    let c = connected(t);
    run(c.delete_source_automation("t1")).unwrap();
    run(c.delete_source_automation("gone")).unwrap();
    run(c.report_automation_timezone(" America/Chicago ")).unwrap();
    let rec = ServerPages::from_value(&fixture_json("sessions/recorded-v1-info.json")["response"])
        .unwrap();
    let full = ServerPages::from_value(&json_str(r#"{"single_user":false,"sharing_mode":"on","public_sharing_max_level":"edit","automations_enabled":true,"workflows":true,"workflow_sharing":true,"sibling_sessions":true,"sibling_session_destinations":"current_host_or_new_sandbox","automation_trigger_poll_minutes":15,"session_message_max_chars":32000,"scheduled_task_mcp_services":true,"enabled_connections":["mcp"],"features":{"usage_page":true,"automations_v2":true,"session_orchestration":true,"project_kanban":true,"workflows":true,"gadgets":true}}"#)).unwrap();
    let rest = ServerPages::from_value(&json_str(
        r#"{"sharing_mode":"restricted_read_only","public_sharing_enabled":false}"#,
    ))
    .unwrap();
    asserts! {
        rec.inbox_items; rec.automation_inbox; !rec.advisor; full.automations_v2; full.workflow_sharing; full.public_edit;
        rest.sharing_read_only; rest.sharing_restricted; !rest.public_sharing;
        ServerPages::from_value(&json_str(r#"{"sharing_mode":1}"#)).is_err();
    }
    chk! {
        run(c.delete_source_automation("stuck")) => Err(E::Rejected { status: 409, .. });
        run(c.report_automation_timezone("  ")) => Err(E::InvalidInput { .. });
    }
    eqs! { full.sibling_session_destinations => Some(SiblingDestinations::CurrentHostOrNewSandbox); }
}

#[test]
fn branding_parsing_and_logo_route_enforcement() {
    const LOGO: &str = "/v1/branding/logo/main";
    let b = Branding::from_info(&json_str(r#"{"branding":{"app_name":"Acme Agents","heading":"","powered_by":false,"logos":{"main":"/v1/branding/logo/main","loading":null,"favicon":7}}}"#)).unwrap();
    let h = Branding::from_info(&json!({"branding": {"heading": "Ship it"}})).unwrap();
    let png = |body| Reply::Typed { status: 200, content_type: "image/png".into(), body };
    let c = core_local();
    c.transport().enqueue("GET", LOGO, vec![png(b"\x89PNG".to_vec()), png(vec![0; MAX_LOGO_BYTES + 1])]);
    let logo = |p| run(c.branding_logo(p));
    let ok = logo(LOGO).unwrap();
    for p in ["/v1/sessions", "/v1/branding/logo/", "/v1/branding/logo/../me"] {
        chk! { logo(p) => Err(E::InvalidIdentifier { .. }); }
    }
    asserts! { !b.powered_by && b.logo_loading.is_none() && b.logo_favicon.is_none(); h.powered_by && h.app_name.is_none(); }
    chk! { logo(LOGO) => Err(E::MalformedResponse { .. }); }
    eqs! {
        (b.app_name.as_deref(), b.heading.as_deref(), b.logo_main.as_deref(), ok.as_slice()) => (Some("Acme Agents"), Some(""), Some(LOGO), b"\x89PNG".as_slice());
        (Branding::from_info(&json!({})), Branding::from_info(&json_str(r#"{"branding":{"app_name":"  ","powered_by":true,"logos":{"main":"https://example.com/x.png"}}}"#))) => (None, None);
    }
}

#[test]
fn advisor_settings_and_user_switch() {
    let reply = r#"{"workspace_enabled":true,"user_enabled":false,"enabled":false}"#;
    let core = core_queue_ok(
        "GET",
        "/v1/proactive-agent/settings",
        [r#"{"workspace_enabled":false,"user_enabled":true,"enabled":false}"#, "{}"],
    );
    core.transport().queue("PUT", "/v1/proactive-agent/settings/me", [(200, reply), (403, "{}")]);
    let (s, s2) = (run(core.advisor_settings()).unwrap(), run(core.advisor_settings()).unwrap());
    let me = run(core.set_advisor_enabled(false)).unwrap();
    let forb = run(core.set_advisor_enabled(true));
    asserts! { !s.shows_on(); s2.shows_on(); !me.enabled && !me.shows_on(); }
    eqs! {
        forb => Err(E::Forbidden);
        Value::Array(core.transport().write_bodies()) => json!([{"enabled":false},{"enabled":true}]);
    }
}

#[test]
fn reads_defaults_saves_trimmed_and_clears_with_null() {
    const PATH: &str = "/v1/settings/session-title-instructions";
    let clr = r#"{"instructions":null,"max_chars":4000}"#;
    let c = core_queue_ok(
        "GET",
        PATH,
        [r#"{"instructions":"Start with the ticket id.","max_chars":4000}"#, r#"{"instructions":null}"#],
    );
    c.transport().queue_ok("PUT", PATH, [r#"{"instructions":"Use French.","max_chars":4000}"#, clr, clr]);
    let (loaded, defaults) = (
        run(c.session_title_instructions()).unwrap(),
        run(c.session_title_instructions()).unwrap(),
    );
    let save = |v| run(c.save_session_title_instructions(v)).unwrap().instructions;
    eqs! {
        (loaded.instructions.as_deref(), loaded.max_chars, defaults.instructions.as_deref(), defaults.max_chars) => (Some("Start with the ticket id."), 4000, None, DEFAULT_MAX);
        (save(Some("  Use French.\n")).as_deref(), save(Some("   ")), save(None)) => (Some("Use French."), None, None);
        Value::Array(c.transport().write_bodies()) => json!([{"instructions":"Use French."},{"instructions":null},{"instructions":null}]);
    }
}
