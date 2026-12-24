//! Session title instructions: reads, defaults, trimmed saves and clears.

use futures::executor::block_on;
use serde_json::json;

use super::super::test_support::{Reply, RouteTransport, connected};
use super::{DEFAULT_TITLE_INSTRUCTIONS_MAX_CHARS, SessionTitleInstructions};

const PATH: &str = "/v1/settings/session-title-instructions";

#[test]
fn reads_saved_instructions_and_defaults() {
    let core = connected(RouteTransport::local());
    core.transport().enqueue(
        "GET",
        PATH,
        vec![
            Reply::json(
                200,
                r#"{"instructions":"Start with the ticket id.","max_chars":4000}"#,
            ),
            Reply::json(200, r#"{"instructions":null}"#),
        ],
    );
    assert_eq!(
        block_on(core.session_title_instructions()).unwrap(),
        SessionTitleInstructions {
            instructions: Some("Start with the ticket id.".into()),
            max_chars: 4000
        }
    );
    assert_eq!(
        block_on(core.session_title_instructions()).unwrap(),
        SessionTitleInstructions {
            instructions: None,
            max_chars: DEFAULT_TITLE_INSTRUCTIONS_MAX_CHARS
        }
    );
}

#[test]
fn saves_trimmed_and_clears_with_null() {
    let core = connected(RouteTransport::local());
    core.transport().enqueue(
        "PUT",
        PATH,
        vec![
            Reply::json(200, r#"{"instructions":"Use French.","max_chars":4000}"#),
            Reply::json(200, r#"{"instructions":null,"max_chars":4000}"#),
            Reply::json(200, r#"{"instructions":null,"max_chars":4000}"#),
        ],
    );
    assert_eq!(
        block_on(core.save_session_title_instructions(Some("  Use French.\n")))
            .unwrap()
            .instructions
            .as_deref(),
        Some("Use French.")
    );
    assert_eq!(
        block_on(core.save_session_title_instructions(Some("   ")))
            .unwrap()
            .instructions,
        None
    );
    block_on(core.save_session_title_instructions(None)).unwrap();
    assert_eq!(
        core.transport().write_bodies(),
        [
            json!({"instructions": "Use French."}),
            json!({"instructions": null}),
            json!({"instructions": null})
        ]
    );
}
