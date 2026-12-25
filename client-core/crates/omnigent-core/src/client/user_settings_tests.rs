//! Session title instructions: reads, defaults, trimmed saves and clears.

use super::DEFAULT_TITLE_INSTRUCTIONS_MAX_CHARS as DEFAULT_MAX;
use crate::client::test_support::prelude::*;
const PATH: &str = "/v1/settings/session-title-instructions";

#[test]
fn reads_defaults_saves_trimmed_and_clears_with_null() {
    let clr = r#"{"instructions":null,"max_chars":4000}"#;
    let c = core_queue_ok(
        "GET",
        PATH,
        [
            r#"{"instructions":"Start with the ticket id.","max_chars":4000}"#,
            r#"{"instructions":null}"#,
        ],
    );
    c.transport().queue_ok(
        "PUT",
        PATH,
        [
            r#"{"instructions":"Use French.","max_chars":4000}"#,
            clr,
            clr,
        ],
    );
    let (loaded, defaults) = (
        run(c.session_title_instructions()).unwrap(),
        run(c.session_title_instructions()).unwrap(),
    );
    let save = |v| {
        run(c.save_session_title_instructions(v))
            .unwrap()
            .instructions
    };
    eqs! {
        (loaded.instructions.as_deref(), loaded.max_chars, defaults.instructions.as_deref(), defaults.max_chars) => (Some("Start with the ticket id."), 4000, None, DEFAULT_MAX);
        (save(Some("  Use French.\n")).as_deref(), save(Some("   ")), save(None)) => (Some("Use French."), None, None);
        Value::Array(c.transport().write_bodies()) => json!([{"instructions":"Use French."},{"instructions":null},{"instructions":null}]);
    }
}
