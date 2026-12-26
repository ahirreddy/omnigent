//! Workflow reads used by Chat's Composer.

use super::super::test_support::prelude::*;

const ID: &str = "0123456789abcdef0123456789abcdef";

fn workflow(name: &str) -> String {
    format!(
        r#"{{"id":"{ID}","object":"workflow","name":"{name}","description":"Rerun","created_at":1,"updated_at":2,"is_draft":false,"viewer_role":"owner"}}"#
    )
}

#[test]
fn paginated_workflow_reads() {
    let core = core_local();
    let api = core.transport();
    api.ok(
        "/v1/workflows",
        format!(
            r#"{{"data":[{}],"has_more":true,"next_cursor":"n"}}"#,
            workflow("A")
        ),
    )
    .ok(
        "/v1/workflows/shared",
        format!(r#"{{"data":[{}],"next_cursor":null}}"#, workflow("B")),
    );
    let wf_cur = run(core.workflows(Some("c1"))).unwrap().next_cursor;
    assert!(run(core.shared_workflows(None)).unwrap().workflows[0].shared_with_me);
    eqs! { wf_cur.as_deref() => Some("n"); }
}
