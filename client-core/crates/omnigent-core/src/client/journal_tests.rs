//! The Tasks tab's journal reads, multi-page step merge and catch-up pagination.

use super::test_support::prelude::*;
use crate::http::HttpRequest;
use std::iter::repeat_n;
const PATH: &str = "/v1/sessions/conv_a/journal";
fn opt_q(s: Option<&str>) -> String {
    s.map_or_else(|| "null".to_owned(), |v| format!(r#""{v}""#))
}
fn page(entries: &str, last: Option<&str>, more: bool) -> String {
    format!(
        r#"{{"object":"list","data":[{entries}],"first_id":null,"last_id":{},"has_more":{more}}}"#,
        opt_q(last)
    )
}
fn entry(id: &str, pos: i64, kind: &str, step: Option<&str>, content: &str) -> String {
    format!(
        r#"{{"id":"{id}","position":{pos},"created_at":{},"scheduled_task_run_id":null,"step":{},"author":{{"type":"agent"}},"kind":"{kind}","content":{content},"workflow_id":null}}"#,
        1_795_080_000 + pos,
        opt_q(step)
    )
}
fn journal_ids(c: &ClientCore<RouteTransport>) -> Vec<String> {
    run(c.session_journal("conv_a"))
        .unwrap()
        .into_iter()
        .map(|e| e.id)
        .collect()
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
    let plan = entry(
        "p",
        0,
        "plan",
        None,
        r#"{"version":1,"name":"Ship","steps":[{"id":"a","name":"A","depends_on":[]},{"id":"b","name":"B","depends_on":["a"]}]}"#,
    );
    let newest = entry("n", 300, "note", None, r#"{"body":"busy"}"#);
    let a_done = entry("sa", 3, "status", Some("a"), r#"{"status":"done"}"#);
    let bound = r#"{"id":"r","position":1,"created_at":1,"scheduled_task_run_id":null,"step":null,"author":{"type":"omnigent"},"kind":"plan_status","content":{"status":"started"},"workflow_id":"wf_1"}"#;
    let c1 = core_queue_ok(
        "GET",
        PATH,
        [
            page(&newest, Some("n"), true),
            page(&plan, Some("p"), true),
            page(&a_done, Some("sa"), false),
            page("", None, false),
            page(bound, Some("r"), false),
            page(&plan, Some("p"), false),
        ],
    );
    let ids1 = journal_ids(&c1);
    let qs = jreqs(&c1)
        .iter()
        .map(|r| {
            format!(
                "{}/{}/{}",
                query_value(r, "kind").unwrap_or_default(),
                query_value(r, "step").unwrap_or_default(),
                query_value(r, "after").unwrap_or_default()
            )
        })
        .collect::<Vec<_>>()
        .join(" ");
    let plan2 = entry(
        "p",
        0,
        "plan",
        None,
        r#"{"version":1,"name":"Ship","steps":[{"id":"a","name":"A","depends_on":[]}]}"#,
    );
    let status = entry("s", 1, "status", Some("a"), r#"{"status":"started"}"#);
    let (one, two) = (
        entry("e1", 1, "note", None, r#"{"body":"x"}"#),
        entry("e2", 2, "note", None, r#"{"body":"y"}"#),
    );
    let head = [
        page(&format!("{status},{plan2}"), Some("p"), false),
        page("", None, false),
        page(&one, Some("e1"), true),
        page(&two, Some("e2"), false),
    ];
    let c2 = core_queue_ok(
        "GET",
        PATH,
        head.into_iter()
            .chain(repeat_n(page(&one, Some("e1"), true), 5)),
    );
    let ids2 = journal_ids(&c2);
    let (s1, s2) = (
        run(c2.session_journal_since("conv_a", "e0"))
            .unwrap()
            .unwrap()
            .len(),
        run(c2.session_journal_since("conv_a", "e0")),
    );
    let jr = jreqs(&c2);
    eqs! {
        (ids1, qs.as_str(), ids2) => (vec!["p".into(), "r".into(), "sa".into(), "n".into()], "// plan// status/a/ status/b/ plan_status// plan//r", vec!["p".into(), "s".into()]);
        (s1, s2, query_value(&jr[2], "after").as_deref(), query_value(&jr[3], "after").as_deref()) => (2, Ok(None), Some("e0"), Some("e1"));
    }
}
