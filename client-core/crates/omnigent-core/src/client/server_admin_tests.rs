//! Server settings: capabilities, admin view, password changes, and MCP registry listing.

use super::super::test_support::prelude::*;
use super::ServerSettingsInfo;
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
    t.on("POST", "/auth/users/me/password", 204, "");
    let c = connected(t);
    let bad_pw = run(c.change_password("old", "short"));
    run(c.change_password("old", "long enough")).unwrap();
    let svcs = "/v1/mcp-registry/services";
    let pg = |cur: &str| format!(r#"{{"data":[],"next_cursor":"{cur}"}}"#);
    let tm = RouteTransport::local();
    tm.queue_ok("GET", svcs, [
        r#"{"data":[{"id":"docs","title":"Docs","auth":"bearer","connected":false}],"next_cursor":"docs"}"#.into(),
        r#"{"data":[{"id":"wiki","title":"Wiki","auth":"oauth","connected":true}],"next_cursor":null}"#.into(),
        pg("a"), pg("a"),
    ]);
    let cm = connected(tm);
    let (s, s_err) = (run(cm.mcp_services()).unwrap(), run(cm.mcp_services()));
    asserts! {
        full.accounts_enabled; full.mcp_registry; full.custom_agents; full.advisor; rec.custom_agents;
        offer([true, false, false, false, true]); !offer([true, true, false, false, true]);
        offer([true, true, true, true, true]); !offer([true, false, true, false, false]);
        run(core_ok("/v1/info", r#"{"single_user":false,"accounts_enabled":true,"admin_view":true}"#).server_settings_info()).unwrap().offers_admin_view();
        s.len() == 2; s[0].accepts_token(); !s[1].accepts_token();
    }
    chk! { bad_pw => Err(E::Rejected { status: 400, .. }); }
    eqs! {
        full.connections => ["github", "databricks"];
        (c.transport().last_body(), s_err) => (json!({"old_password": "old", "new_password": "long enough"}), Err(E::InvalidPagination));
    }
}
