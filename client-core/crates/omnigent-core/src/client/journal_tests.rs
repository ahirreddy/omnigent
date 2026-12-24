//! The Tasks tab's journal reads, multi-page step merge and catch-up pagination.

use futures::executor::block_on;

use super::test_support::{Reply, RouteTransport, connected, query_value};

const PATH: &str = "/v1/sessions/conv_a/journal";

fn page(entries: &str, last: Option<&str>, has_more: bool) -> Reply {
    let last = last.map_or_else(|| "null".to_owned(), |id| format!("\"{id}\""));
    Reply::json(
        200,
        format!(
            r#"{{"object":"list","data":[{entries}],"first_id":null,"last_id":{last},"has_more":{has_more}}}"#
        ),
    )
}

fn entry(id: &str, position: i64, kind: &str, step: Option<&str>, content: &str) -> String {
    let step = step.map_or_else(|| "null".to_owned(), |s| format!("\"{s}\""));
    format!(
        r#"{{"id":"{id}","position":{position},"created_at":{},"scheduled_task_run_id":null,"step":{step},"author":{{"type":"agent"}},"kind":"{kind}","content":{content},"workflow_id":null}}"#,
        1_795_080_000 + position
    )
}

#[test]
fn multi_page_journal_fetches_plan_steps_and_boundary_in_order() {
    let core = connected(RouteTransport::local());
    let plan = entry(
        "p",
        0,
        "plan",
        None,
        r#"{"version":1,"name":"Ship","steps":[{"id":"a","name":"A","depends_on":[]},{"id":"b","name":"B","depends_on":["a"]}]}"#,
    );
    let newest = entry("n", 300, "note", None, r#"{"body":"busy"}"#);
    let a_done = entry("sa", 3, "status", Some("a"), r#"{"status":"done"}"#);
    let boundary = r#"{"id":"r","position":1,"created_at":1,"scheduled_task_run_id":null,"step":null,"author":{"type":"omnigent"},"kind":"plan_status","content":{"status":"started"},"workflow_id":"wf_1"}"#;
    core.transport().enqueue(
        "GET",
        PATH,
        vec![
            page(&newest, Some("n"), true),
            page(&plan, Some("p"), true),
            page(&a_done, Some("sa"), false),
            page("", None, false),
            page(boundary, Some("r"), false),
            page(&plan, Some("p"), false),
        ],
    );
    let ids: Vec<_> = block_on(core.session_journal("conv_a"))
        .unwrap()
        .into_iter()
        .map(|e| e.id)
        .collect();
    assert_eq!(ids, ["p", "r", "sa", "n"]);
    let sent = core.transport().taken();
    let queries: Vec<_> = sent
        .iter()
        .filter(|r| r.url.contains("/journal"))
        .map(|r| {
            (
                query_value(r, "kind"),
                query_value(r, "step"),
                query_value(r, "after"),
            )
        })
        .collect();
    assert_eq!(
        queries,
        [
            (None, None, None),
            (Some("plan".into()), None, None),
            (Some("status".into()), Some("a".into()), None),
            (Some("status".into()), Some("b".into()), None),
            (Some("plan_status".into()), None, None),
            (Some("plan".into()), None, Some("r".into())),
        ]
    );
}

#[test]
fn short_journal_and_catch_up_pagination() {
    let core = connected(RouteTransport::local());
    let plan = entry(
        "p",
        0,
        "plan",
        None,
        r#"{"version":1,"name":"Ship","steps":[{"id":"a","name":"A","depends_on":[]}]}"#,
    );
    let status = entry("s", 1, "status", Some("a"), r#"{"status":"started"}"#);
    let one = entry("e1", 1, "note", None, r#"{"body":"x"}"#);
    let two = entry("e2", 2, "note", None, r#"{"body":"y"}"#);
    let mut replies = vec![
        page(&format!("{status},{plan}"), Some("p"), false),
        page("", None, false),
        page(&one, Some("e1"), true),
        page(&two, Some("e2"), false),
    ];
    replies.extend((0..5).map(|_| page(&one, Some("e1"), true)));
    core.transport().enqueue("GET", PATH, replies);

    let short: Vec<_> = block_on(core.session_journal("conv_a"))
        .unwrap()
        .into_iter()
        .map(|e| e.id)
        .collect();
    assert_eq!(short, ["p", "s"]);
    assert_eq!(
        block_on(core.session_journal_since("conv_a", "e0"))
            .unwrap()
            .unwrap()
            .len(),
        2
    );
    assert_eq!(
        block_on(core.session_journal_since("conv_a", "e0")),
        Ok(None)
    );
    let sent = core.transport().taken();
    let afters: Vec<_> = sent
        .iter()
        .filter(|r| r.url.contains("/journal"))
        .skip(2)
        .take(2)
        .map(|r| query_value(r, "after"))
        .collect();
    assert_eq!(afters, [Some("e0".into()), Some("e1".into())]);
}
