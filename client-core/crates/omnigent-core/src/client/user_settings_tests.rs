//! Session title instructions: reads, defaults, trimmed saves and clears.

use super::super::test_support::{RouteTransport, connected, json_str, run};
use super::DEFAULT_TITLE_INSTRUCTIONS_MAX_CHARS as DEFAULT_MAX;

const PATH: &str = "/v1/settings/session-title-instructions";

#[test]
fn reads_defaults_saves_trimmed_and_clears_with_null() {
    let initial = r#"{"instructions":"Start with the ticket id.","max_chars":4000}"#;
    let french = r#"{"instructions":"Use French.","max_chars":4000}"#;
    let clr = r#"{"instructions":null,"max_chars":4000}"#;
    let transport = RouteTransport::local();
    transport
        .queue_ok("GET", PATH, [initial, r#"{"instructions":null}"#])
        .queue_ok("PUT", PATH, [french, clr, clr]);
    let core = connected(transport);
    let loaded = run(core.session_title_instructions()).unwrap();
    assert!(
        loaded.instructions.as_deref() == Some("Start with the ticket id.")
            && loaded.max_chars == 4000
    );
    let defaults = run(core.session_title_instructions()).unwrap();
    assert!(defaults.instructions.is_none() && defaults.max_chars == DEFAULT_MAX);

    let save = |v| {
        run(core.save_session_title_instructions(v))
            .unwrap()
            .instructions
    };
    assert_eq!(
        save(Some("  Use French.\n")).as_deref(),
        Some("Use French.")
    );
    assert!(save(Some("   ")).is_none() && save(None).is_none());
    let want = [
        r#"{"instructions":"Use French."}"#,
        r#"{"instructions":null}"#,
        r#"{"instructions":null}"#,
    ];
    assert_eq!(core.transport().write_bodies(), want.map(json_str));
}
