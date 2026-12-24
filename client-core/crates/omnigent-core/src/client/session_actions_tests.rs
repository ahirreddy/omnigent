//! Stop, delete and leave: requests, permission guards and list updates.

use super::super::test_support::{
    RouteTransport, cache_row, connected, json_str, lines_after_connect, query_value, record, run,
};
use super::super::{ClientEvent, SessionError};

const SESS: &str = "/v1/sessions/conv_a";
const EV: &str = "/v1/sessions/conv_a/events";
const OWNED: &str = r#"{"id":"conv_a","status":"running","created_at":1,"permission_level":4,"host_id":"host-1","runner_id":"runner-1"}"#;

#[test]
fn stop_leave_and_delete_session_requests_and_guards() {
    let transport = RouteTransport::local();
    transport.on("POST", EV, 202, "{}");
    transport.on("DELETE", "/v1/sessions/conv_a/permissions/local", 204, "");
    let core = connected(transport);
    let rec = record(&core);
    run(core.stop_session("conv_a")).unwrap();
    let stop_b = json_str(r#"{"type":"stop_session","data":{}}"#);
    assert_eq!(core.transport().last_body(), stop_b);
    run(core.leave_session("conv_a")).unwrap();
    let any_rm = |e: &ClientEvent| matches!(e, ClientEvent::SessionsRemoved { .. });
    assert!(rec.take().iter().any(any_rm));
    let transport = RouteTransport::local();
    transport.on("POST", EV, 409, r#"{"error":{"message":"runner offline"}}"#);
    transport.queue("DELETE", SESS, [(204, "{}"), (200, "{}"), (200, "{}")]);
    let core = connected(transport);
    cache_row(&core, OWNED);
    let rec = record(&core);
    run(core.delete_session("conv_a")).unwrap();
    let want_lines = [format!("POST {EV}"), format!("DELETE {SESS}")];
    assert_eq!(lines_after_connect(&core), want_lines);
    let rm_a =
        |e: &ClientEvent| matches!(e, ClientEvent::SessionsRemoved { ids } if *ids == ["conv_a"]);
    assert!(rec.take().iter().any(rm_a) && core.cached_summary("conv_a").is_none());
    run(core.delete_session("conv_a")).unwrap();
    run(core.delete_session_with_branch("conv_a", true)).unwrap();
    let writes = core.transport().writes();
    assert_eq!(query_value(&writes[2], "delete_branch"), None);
    assert_eq!(
        query_value(&writes[3], "delete_branch").as_deref(),
        Some("true")
    );
    for (lvl, delete) in [(1, false), (2, true)] {
        let guarded = connected(RouteTransport::local());
        let row = format!(
            r#"{{"id":"conv_a","status":"running","created_at":1,"permission_level":{lvl}}}"#
        );
        cache_row(&guarded, &row);
        let res = if delete {
            run(guarded.delete_session("conv_a"))
        } else {
            run(guarded.stop_session("conv_a"))
        };
        let ro = Err(SessionError::ReadOnly);
        assert_eq!((res, lines_after_connect(&guarded).len()), (ro, 0));
    }
}
