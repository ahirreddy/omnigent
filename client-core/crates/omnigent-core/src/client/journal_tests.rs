//! The Tasks tab's journal reads, multi-page step merge and catch-up pagination.

use std::iter::repeat_n;

use super::ClientCore;
use super::test_support::{RouteTransport, connected, query_value, run};
use crate::http::HttpRequest;

const PATH: &str = "/v1/sessions/conv_a/journal";

fn opt_q(s: Option<&str>) -> String {
    s.map_or_else(|| "null".to_owned(), |v| format!(r#""{v}""#))
}
fn page(entries: &str, last: Option<&str>, more: bool) -> String {
    let l = opt_q(last);
    format!(
        r#"{{"object":"list","data":[{entries}],"first_id":null,"last_id":{l},"has_more":{more}}}"#
    )
}
fn entry(id: &str, pos: i64, kind: &str, step: Option<&str>, content: &str) -> String {
    let (s, ts) = (opt_q(step), 1_795_080_000 + pos);
    format!(
        r#"{{"id":"{id}","position":{pos},"created_at":{ts},"scheduled_task_run_id":null,"step":{s},"author":{{"type":"agent"}},"kind":"{kind}","content":{content},"workflow_id":null}}"#
    )
}
fn journal_ids(c: &ClientCore<RouteTransport>) -> Vec<String> {
    let list = run(c.session_journal("conv_a")).unwrap();
    list.into_iter().map(|e| e.id).collect()
}
fn jreqs(c: &ClientCore<RouteTransport>) -> Vec<HttpRequest> {
    c.transport()
        .taken()
        .into_iter()
        .filter(|r| r.url.contains("/journal"))
        .collect()
}

#[test]
fn multi_page_short_and_catch_up_journal_pagination() {
    let c = connected(RouteTransport::local());
    let plan_c = r#"{"version":1,"name":"Ship","steps":[{"id":"a","name":"A","depends_on":[]},{"id":"b","name":"B","depends_on":["a"]}]}"#;
    let plan = entry("p", 0, "plan", None, plan_c);
    let newest = entry("n", 300, "note", None, r#"{"body":"busy"}"#);
    let a_done = entry("sa", 3, "status", Some("a"), r#"{"status":"done"}"#);
    let bound = r#"{"id":"r","position":1,"created_at":1,"scheduled_task_run_id":null,"step":null,"author":{"type":"omnigent"},"kind":"plan_status","content":{"status":"started"},"workflow_id":"wf_1"}"#;
    let pages = [
        page(&newest, Some("n"), true),
        page(&plan, Some("p"), true),
        page(&a_done, Some("sa"), false),
        page("", None, false),
        page(bound, Some("r"), false),
        page(&plan, Some("p"), false),
    ];
    c.transport().queue_ok("GET", PATH, pages);
    assert_eq!(journal_ids(&c), ["p", "r", "sa", "n"]);
    let q = |r: &HttpRequest| {
        let g = |k| query_value(r, k).unwrap_or_default();
        format!("{}/{}/{}", g("kind"), g("step"), g("after"))
    };
    let qs = jreqs(&c).iter().map(q).collect::<Vec<_>>().join(" ");
    assert_eq!(qs, "// plan// status/a/ status/b/ plan_status// plan//r");
    let c = connected(RouteTransport::local());
    let plan1 = r#"{"version":1,"name":"Ship","steps":[{"id":"a","name":"A","depends_on":[]}]}"#;
    let plan = entry("p", 0, "plan", None, plan1);
    let status = entry("s", 1, "status", Some("a"), r#"{"status":"started"}"#);
    let one = entry("e1", 1, "note", None, r#"{"body":"x"}"#);
    let two = entry("e2", 2, "note", None, r#"{"body":"y"}"#);
    let head = [
        page(&format!("{status},{plan}"), Some("p"), false),
        page("", None, false),
        page(&one, Some("e1"), true),
        page(&two, Some("e2"), false),
    ];
    let tail = repeat_n(page(&one, Some("e1"), true), 5);
    c.transport()
        .queue_ok("GET", PATH, head.into_iter().chain(tail));
    assert_eq!(journal_ids(&c), ["p", "s"]);
    let since = |cur| run(c.session_journal_since("conv_a", cur));
    assert!(since("e0").unwrap().unwrap().len() == 2 && since("e0") == Ok(None));
    let jr = jreqs(&c);
    assert_eq!(query_value(&jr[2], "after").as_deref(), Some("e0"));
    assert_eq!(query_value(&jr[3], "after").as_deref(), Some("e1"));
}
