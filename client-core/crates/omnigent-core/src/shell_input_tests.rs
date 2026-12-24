//! The native `!` shell rules, matching the web's `composerHighlight` tests.

use super::{
    SHELL_MENTION_REFUSAL, SHELL_OWNER_REFUSAL, SHELL_QUOTE_REFUSAL, SHELL_REVIEW_COMMENT_REFUSAL,
    ShellSendContext, native_shell_offset, shell_input,
};

#[test]
fn detects_leading_bang_offsets_per_harness() {
    assert_eq!(native_shell_offset("!ls -la", "claude-native"), Some(0));
    assert_eq!(
        native_shell_offset("\u{1}\u{2}! \u{7}界", "claude-native"),
        Some(2)
    );
    assert_eq!(native_shell_offset("!!", "claude-native"), Some(0));
    for non_shell in [" !ls", "!", "!   \n", "say !hi", "!\u{7}\u{3000}\n"] {
        assert_eq!(
            native_shell_offset(non_shell, "claude-native"),
            None,
            "{non_shell:?}"
        );
    }

    assert_eq!(
        native_shell_offset("  !git status", "codex-native"),
        Some(2)
    );
    assert_eq!(native_shell_offset("\u{a0}!pwd", "codex-native"), Some(2));
    for non_shell in ["!!git status", "! \u{3000}", "hi !there"] {
        assert_eq!(
            native_shell_offset(non_shell, "codex-native"),
            None,
            "{non_shell:?}"
        );
    }

    assert_eq!(native_shell_offset("!ls", "claude-sdk"), None);
    assert_eq!(
        shell_input("!ls", Some("codex"), None, ShellSendContext::default()),
        None
    );
    assert_eq!(
        shell_input("!ls", None, None, ShellSendContext::default()),
        None
    );
}

#[test]
fn refuses_incompatible_context_and_enforces_codex_ownership() {
    let claude = shell_input(
        "!ls",
        Some("claude-native"),
        Some(2),
        ShellSendContext::default(),
    )
    .unwrap();
    assert_eq!((claude.offset, claude.refusal), (0, None));
    for (ctx, expected) in [
        (
            ShellSendContext {
                mentions: true,
                ..ShellSendContext::default()
            },
            SHELL_MENTION_REFUSAL,
        ),
        (
            ShellSendContext {
                quotes: true,
                ..ShellSendContext::default()
            },
            SHELL_QUOTE_REFUSAL,
        ),
        (
            ShellSendContext {
                review_comments: true,
                ..ShellSendContext::default()
            },
            SHELL_REVIEW_COMMENT_REFUSAL,
        ),
    ] {
        assert_eq!(
            shell_input("!ls", Some("claude-native"), None, ctx)
                .unwrap()
                .refusal,
            Some(expected)
        );
    }

    let codex_refusal = |level| {
        shell_input(
            "!ls",
            Some("codex-native"),
            level,
            ShellSendContext::default(),
        )
        .unwrap()
        .refusal
    };
    assert_eq!((codex_refusal(Some(4)), codex_refusal(None)), (None, None));
    assert_eq!(codex_refusal(Some(3)), Some(SHELL_OWNER_REFUSAL));
}
