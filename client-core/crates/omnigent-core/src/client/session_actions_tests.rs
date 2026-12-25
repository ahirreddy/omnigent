//! Stop, delete and leave: requests, permission guards and list updates.

use crate::client::test_support::prelude::*;
const SESS: &str = "/v1/sessions/conv_a";
const EV: &str = "/v1/sessions/conv_a/events";
const OWNED: &str = r#"{"id":"conv_a","status":"running","created_at":1,"permission_level":4,"host_id":"host-1","runner_id":"runner-1"}"#;

#[test]
fn stop_leave_and_delete_session_requests_and_guards() {
    let t = RouteTransport::local();
    t.on("POST", EV, 202, "{}")
        .on("DELETE", "/v1/sessions/conv_a/permissions/local", 204, "");
    let c = connected(t);
    let rec = record(&c);
    run(c.stop_session("conv_a")).unwrap();
    let stop_b = c.transport().last_body();
    run(c.leave_session("conv_a")).unwrap();
    let t2 = RouteTransport::local();
    t2.on("POST", EV, 409, r#"{"error":{"message":"runner offline"}}"#)
        .queue("DELETE", SESS, [(204, "{}"), (200, "{}"), (200, "{}")]);
    let c2 = connected(t2);
    cache_row(&c2, OWNED);
    let rec2 = record(&c2);
    run(c2.delete_session("conv_a")).unwrap();
    let del_lines = lines_after_connect(&c2);
    let (ev2, gone) = (rec2.take(), c2.cached_summary("conv_a"));
    run(c2.delete_session("conv_a")).unwrap();
    run(c2.delete_session_with_branch("conv_a", true)).unwrap();
    let writes = c2.transport().writes();
    for (lvl, delete) in [(1, false), (2, true)] {
        let g = core_local();
        cache_row(
            &g,
            &format!(
                r#"{{"id":"conv_a","status":"running","created_at":1,"permission_level":{lvl}}}"#
            ),
        );
        let res = if delete {
            run(g.delete_session("conv_a"))
        } else {
            run(g.stop_session("conv_a"))
        };
        assert_eq!(
            (res, lines_after_connect(&g).len()),
            (Err(SessionError::ReadOnly), 0)
        );
    }
    asserts! {
        rec.take().iter().any(|e| matches!(e, ClientEvent::SessionsRemoved { .. }));
        ev2.iter().any(|e| matches!(e, ClientEvent::SessionsRemoved { ids } if *ids == ["conv_a"]));
    }
    eqs! {
        (stop_b, del_lines, gone) => (json!({"type": "stop_session", "data": {}}), vec![format!("POST {EV}"), format!("DELETE {SESS}")], None);
        (query_value(&writes[2], "delete_branch"), query_value(&writes[3], "delete_branch").as_deref()) => (None, Some("true"));
    }
}
