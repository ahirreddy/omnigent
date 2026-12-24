//! The native `!` shell rules, matching the web's `composerHighlight` tests.

use super::{
    SHELL_MENTION_REFUSAL, SHELL_OWNER_REFUSAL, SHELL_QUOTE_REFUSAL, SHELL_REVIEW_COMMENT_REFUSAL,
    ShellSendContext, native_shell_offset, shell_input,
};

#[test]
fn detects_offsets_and_enforces_context_and_ownership() {
    for (input, h, want) in [
        ("!ls -la", "claude-native", Some(0)),
        ("\u{1}\u{2}! \u{7}界", "claude-native", Some(2)),
        ("!!", "claude-native", Some(0)),
        (" !ls", "claude-native", None),
        ("!", "claude-native", None),
        ("!   \n", "claude-native", None),
        ("say !hi", "claude-native", None),
        ("!\u{7}\u{3000}\n", "claude-native", None),
        ("  !git status", "codex-native", Some(2)),
        ("\u{a0}!pwd", "codex-native", Some(2)),
        ("!!git status", "codex-native", None),
        ("! \u{3000}", "codex-native", None),
        ("hi !there", "codex-native", None),
        ("!ls", "claude-sdk", None),
    ] {
        assert_eq!(native_shell_offset(input, h), want, "{h} {input:?}");
    }
    let def = ShellSendContext::default();
    assert_eq!(shell_input("!ls", Some("codex"), None, def), None);
    assert_eq!(shell_input("!ls", None, None, def), None);

    let cl = shell_input("!ls", Some("claude-native"), Some(2), def).unwrap();
    assert_eq!((cl.offset, cl.refusal), (0, None));
    for (m, q, r, want) in [
        (true, false, false, SHELL_MENTION_REFUSAL),
        (false, true, false, SHELL_QUOTE_REFUSAL),
        (false, false, true, SHELL_REVIEW_COMMENT_REFUSAL),
    ] {
        let ctx = ShellSendContext {
            mentions: m,
            quotes: q,
            review_comments: r,
        };
        assert_eq!(
            shell_input("!ls", Some("claude-native"), None, ctx)
                .unwrap()
                .refusal,
            Some(want)
        );
    }

    let cx = |lvl| {
        shell_input("!ls", Some("codex-native"), lvl, def)
            .unwrap()
            .refusal
    };
    assert_eq!(
        (cx(Some(4)), cx(None), cx(Some(3))),
        (None, None, Some(SHELL_OWNER_REFUSAL))
    );
}
