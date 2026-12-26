//! Server capabilities (`/v1/info`), default timezone reporting, and source automation deletion.

use super::super::test_support::prelude::*;
use super::ServerPages;
use crate::session_families::SiblingDestinations;
use SessionError as E;

#[test]
fn server_pages_timezone_and_source_deletion() {
    let t = RouteTransport::local();
    t.on_ok("DELETE", "/v1/scheduled-tasks/t1", r#"{"deleted":true}"#)
        .on("DELETE", "/v1/scheduled-tasks/gone", 404, "{}")
        .on(
            "DELETE",
            "/v1/scheduled-tasks/stuck",
            409,
            r#"{"detail":"busy"}"#,
        )
        .on_ok(
            "PUT",
            "/v1/scheduled-tasks/default-timezone",
            r#"{"timezone":"America/Chicago"}"#,
        );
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
