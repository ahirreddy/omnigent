//! Workspace files and folders tagged with `@` in the composer.

use crate::config::session::canonical_harness;
use crate::macros::{choose, fmt, methods, pub_structs};

pub_structs! {
    #[derive(Debug, Clone, Default, PartialEq, Eq)] #[cfg_attr(feature = "uniffi", derive(uniffi::Record))] pub struct RecalledMessage { pub mentions: Vec<String>, pub text: String }
}

methods! {
    #[must_use] pub fn mention_marker(harness: Option<&str>, path: &str) -> String => "The marker line for `path`: Codex says \"Attached file\", the others \"Attached\"." {
        choose! { canonical_harness(harness) == "codex-native" => fmt! { "[Attached file: {path}]" }; fmt! { "[Attached: {path}]" } }
    }
    #[must_use] pub fn mention_preamble(harness: Option<&str>, paths: &[String]) -> String => "The lines put ahead of a message for `paths`, ending in a blank line; empty without paths." {
        choose! { paths.is_empty() => String::new(); fmt! { "{}\n\n", paths.iter().map(|p| mention_marker(harness, p)).collect::<Vec<_>>().join("\n") } }
    }
    fn marker_path(line: &str) -> Option<&str> {
        let inner = line.strip_prefix('[')?.strip_suffix(']')?;
        let path = inner.strip_prefix("Attached file: ").or_else(|| inner.strip_prefix("Attached: "))?;
        (!path.trim().is_empty() && !path.contains(']')).then_some(path)
    }
}

/// `text`, a sent message, back as the composer takes it to edit (the web's `recallFileMentions`).
#[must_use]
#[cfg_attr(feature = "uniffi", uniffi::export)]
pub fn recall_sent_message(text: &str) -> RecalledMessage {
    let (mut mentions, mut rest) = (Vec::new(), text);
    loop {
        let (line, after) = rest.split_once('\n').unwrap_or((rest, ""));
        let Some(path) = marker_path(line.trim_end_matches('\r')) else {
            break;
        };
        if !mentions.iter().any(|k| k == path) {
            mentions.push(path.to_owned());
        }
        rest = after;
        if after.is_empty() {
            break;
        }
    }
    let body = choose! { mentions.is_empty() => text; rest.trim_start_matches(['\r', '\n']) };
    RecalledMessage {
        mentions,
        text: body.to_owned(),
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::testing::eqs;

    #[test]
    fn mention_preamble_and_recall_round_trip() {
        let (paths, body) = (
            ["src/main.rs".to_owned(), "docs/".to_owned()],
            "Explain [Attached: x] here\nand there",
        );
        eqs! {
            mention_preamble(Some("claude-native"), &paths) => "[Attached: src/main.rs]\n[Attached: docs/]\n\n";
            mention_preamble(Some("native-codex"), &paths[..1]) => "[Attached file: src/main.rs]\n\n";
            mention_preamble(None, &[]) => "";
            recall_sent_message("Just text\n[Attached: a.rs]") => RecalledMessage { mentions: Vec::new(), text: "Just text\n[Attached: a.rs]".into() };
            recall_sent_message("[Attached: a.rs]") => RecalledMessage { mentions: vec!["a.rs".into()], text: String::new() };
            recall_sent_message("[Attached: ]\nhi").mentions => Vec::<String>::new();
        }
        for h in ["claude-native", "codex-native"] {
            assert_eq!(
                recall_sent_message(&format!("{}{body}", mention_preamble(Some(h), &paths))),
                RecalledMessage {
                    mentions: paths.to_vec(),
                    text: body.into()
                },
                "{h}"
            );
        }
    }
}
