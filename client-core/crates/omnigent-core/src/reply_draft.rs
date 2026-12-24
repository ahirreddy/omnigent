//! A composer draft that quotes transcript text (the web's `replyDraft`): quote blocks, each
//! after the text typed before it, then the reply. It is sent as Markdown block quotes.

/// One quoted selection and the text typed before it.
#[derive(Debug, Clone, Default, PartialEq, Eq, Hash)]
#[cfg_attr(feature = "uniffi", derive(uniffi::Record))]
pub struct ReplyQuote {
    /// The text typed before the quote.
    pub before: String,
    /// The quoted text, with `\n` line breaks.
    pub text: String,
}

/// A draft with quote blocks.
#[derive(Debug, Clone, Default, PartialEq, Eq, Hash)]
#[cfg_attr(feature = "uniffi", derive(uniffi::Record))]
pub struct ReplyDraft {
    /// The quotes, in order.
    pub quotes: Vec<ReplyQuote>,
    /// The text after the last quote.
    pub text: String,
}

impl ReplyDraft {
    /// The message text: each quote's leading text, then the quote as a Markdown block quote,
    /// then the reply, a blank line apart (web `serializeReplyDraft`).
    #[must_use]
    pub fn message(&self) -> String {
        if self.quotes.is_empty() {
            return self.text.clone();
        }
        let mut parts: Vec<String> = Vec::with_capacity(self.quotes.len() * 2 + 1);
        for quote in &self.quotes {
            parts.push(quote.before.clone());
            parts.push(
                quote
                    .text
                    .split('\n')
                    .map(|line| format!("> {line}"))
                    .collect::<Vec<_>>()
                    .join("\n"),
            );
        }
        parts.push(self.text.clone());
        join_paragraphs(&parts)
    }

    /// The draft with `selection` quoted after its text, which moves before the quote; the reply
    /// starts empty (web `appendReplyQuote`). A blank selection changes nothing.
    #[must_use]
    pub fn quoting(&self, selection: &str) -> Self {
        let selection = selection.replace("\r\n", "\n").replace('\r', "\n");
        let selection = selection.trim_matches('\n');
        if selection.trim().is_empty() {
            return self.clone();
        }
        let mut quotes = self.quotes.clone();
        quotes.push(ReplyQuote {
            before: self.text.clone(),
            text: selection.to_owned(),
        });
        Self {
            quotes,
            text: String::new(),
        }
    }

    /// The draft without quote `index`; its leading text joins the text after it (web
    /// `removeReplyQuote`). An index past the end changes nothing.
    #[must_use]
    pub fn removing(&self, index: usize) -> Self {
        if index >= self.quotes.len() {
            return self.clone();
        }
        let mut draft = self.clone();
        let removed = draft.quotes.remove(index);
        if let Some(next) = draft.quotes.get_mut(index) {
            next.before = join_paragraphs(&[removed.before, std::mem::take(&mut next.before)]);
        } else {
            draft.text = join_paragraphs(&[removed.before, draft.text]);
        }
        draft
    }
}

/// `parts` joined so each starts a new paragraph: a blank line between non-empty parts,
/// counting the line breaks they already end or start with (web `joinParagraphs`).
fn join_paragraphs(parts: &[String]) -> String {
    let mut joined = String::new();
    for part in parts {
        if joined.is_empty() || part.is_empty() {
            joined.push_str(part);
            continue;
        }
        let breaks = edge_breaks(joined.chars().rev()) + edge_breaks(part.chars());
        joined.push_str(&"\n".repeat(2usize.saturating_sub(breaks)));
        joined.push_str(part);
    }
    joined
}

/// The line breaks (at most two, `\r\n` counting once) at the edge `chars` walks from.
fn edge_breaks(chars: impl Iterator<Item = char>) -> usize {
    let mut breaks = 0;
    for character in chars {
        match character {
            '\n' if breaks < 2 => breaks += 1,
            '\r' => {}
            _ => break,
        }
        if breaks == 2 {
            break;
        }
    }
    breaks
}

#[cfg(test)]
mod tests {
    use super::*;

    fn quote(before: &str, text: &str) -> ReplyQuote {
        ReplyQuote {
            before: before.into(),
            text: text.into(),
        }
    }

    #[test]
    fn quoting_and_removal_preserve_paragraphs() {
        let quoted = ReplyDraft::default().quoting("one\r\ntwo\n");
        assert_eq!(quoted.message(), "> one\n> two");
        assert_eq!(
            ReplyDraft {
                text: "Why?".into(),
                ..quoted
            }
            .message(),
            "> one\n> two\n\nWhy?"
        );

        let moved = ReplyDraft {
            quotes: Vec::new(),
            text: "Look:\n".into(),
        }
        .quoting("x");
        assert_eq!(moved.message(), "Look:\n\n> x");
        assert_eq!(moved.quoting("y").message(), "Look:\n\n> x\n\n> y");
        assert_eq!(moved.quoting(" \n "), moved);

        let draft = ReplyDraft {
            quotes: vec![quote("first", "a"), quote("second", "b")],
            text: "reply".into(),
        };
        assert_eq!(draft.removing(0).quotes, [quote("first\n\nsecond", "b")]);
        assert_eq!(draft.removing(1).text, "second\n\nreply");
        assert_eq!(draft.removing(5), draft);
        assert_eq!(
            draft.removing(0).removing(0).message(),
            "first\n\nsecond\n\nreply"
        );
    }
}
