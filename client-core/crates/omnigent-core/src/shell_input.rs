//! A leading `!` that sends a draft to a native Claude Code or Codex session as a shell command (web `composerHighlight`): which drafts it marks, and why a send of one is refused.

use crate::macros::{lut, methods, pub_consts, pub_structs};

const OWNER_LEVEL: i64 = 4;

pub_consts! {
    pub const SHELL_OWNER_REFUSAL: &str = "Only the session's owner can run shell commands here; drop the leading `!` to ask the agent." => "Why a Codex shell command from someone other than the owner is refused.";
    pub const SHELL_MENTION_REFUSAL: &str = "Shell commands can't include @mentions; remove them or drop the leading `!`." => "Why a shell command with `@` mentions is refused: they become arguments.";
    pub const SHELL_QUOTE_REFUSAL: &str = "Shell commands can't carry a reply quote; remove it or drop the leading `!`." => "Why a shell command with a reply quote is refused: the shell would run the quote.";
    pub const SHELL_REVIEW_COMMENT_REFUSAL: &str = "Shell commands can't carry review comments; remove them or drop the leading `!`." => "Why a shell command with review comments is refused.";
}
pub_structs! {
    #[derive(Debug, Clone, Copy, PartialEq, Eq, Default)] #[allow(clippy::struct_excessive_bools, reason = "independent parts of one send, each refusing a shell command")] pub struct ShellSendContext { pub mentions: bool, pub quotes: bool, pub review_comments: bool }
    #[derive(Debug, Clone, PartialEq, Eq)] #[cfg_attr(feature = "uniffi", derive(uniffi::Record))] pub struct ShellInput { pub refusal: Option<String> }
}

methods! {
    #[must_use] pub fn supports_native_shell_input(harness: &str) -> bool => "Whether `harness` runs a draft's leading `!` as a shell command." { harness == "claude-native" || harness == "codex-native" }
    const fn is_python_space(c: char) -> bool { matches!(c, '\t' | '\n' | '\u{b}' | '\u{c}' | '\r' | '\u{1c}'..='\u{20}' | '\u{85}' | '\u{a0}' | '\u{1680}' | '\u{2000}'..='\u{200a}' | '\u{2028}' | '\u{2029}' | '\u{202f}' | '\u{205f}' | '\u{3000}') }
    const fn is_dropped_by_claude(c: char) -> bool { matches!(c, '\u{0}'..='\u{8}' | '\u{b}' | '\u{c}' | '\u{e}'..='\u{1f}') }
    #[must_use] pub fn native_shell_offset(text: &str, harness: &str) -> Option<usize> => "The byte offset of the `!` that makes `text` a shell command for `harness`, or `None`." {
        lut! { harness;
            "claude-native" => {
                let mut delivered = text.char_indices().filter(|&(_, c)| !is_dropped_by_claude(c));
                let (offset, '!') = delivered.next()? else { return None; };
                delivered.any(|(_, c)| !c.is_whitespace()).then_some(offset)
            };
            "codex-native" => {
                let rest = text.trim_start_matches(is_python_space);
                let start = text.len() - rest.len();
                let rest = rest.strip_prefix('!')?;
                (!rest.starts_with('!') && !rest.chars().all(is_python_space)).then_some(start)
            };
            _ => None;
        }
    }
    #[must_use] pub fn shell_input(text: &str, harness: Option<&str>, permission_level: Option<i64>, context: ShellSendContext) -> Option<ShellInput> => "Whether `text` is a shell command in a session of `harness` that the viewer at `permission_level` (`None` when unknown, read as the owner, as the web does) sends with `context`, and why such a send is refused." {
        let harness = harness.filter(|h| supports_native_shell_input(h))?;
        let _offset = native_shell_offset(text, harness)?;
        let owner = permission_level.is_none_or(|l| l >= OWNER_LEVEL);
        let refusal = [(harness == "codex-native" && !owner, SHELL_OWNER_REFUSAL), (context.mentions, SHELL_MENTION_REFUSAL), (context.quotes, SHELL_QUOTE_REFUSAL), (context.review_comments, SHELL_REVIEW_COMMENT_REFUSAL)].into_iter().find_map(|(cond, msg)| cond.then_some(msg));
        Some(ShellInput { refusal: refusal.map(str::to_owned) })
    }
}

#[cfg(test)]
#[path = "shell_input_tests.rs"]
mod tests;
