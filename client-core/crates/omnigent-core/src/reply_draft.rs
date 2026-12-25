//! A composer draft that quotes transcript text (the web's `replyDraft`): quote blocks, each after the text typed before it, then the reply.

use crate::macros::{build, fmt, methods, pub_structs};

pub_structs! {
    #[derive(Debug, Clone, Default, PartialEq, Eq, Hash)] #[cfg_attr(feature = "uniffi", derive(uniffi::Record))] pub struct ReplyQuote { pub before: String, pub text: String }
    #[derive(Debug, Clone, Default, PartialEq, Eq, Hash)] #[cfg_attr(feature = "uniffi", derive(uniffi::Record))] pub struct ReplyDraft { pub quotes: Vec<ReplyQuote>, pub text: String }
}

impl ReplyDraft {
    methods! {
        #[must_use] pub fn message(&self) -> String => "The message text: each quote's leading text, then the quote as a Markdown block quote, then the reply, a blank line apart (web `serializeReplyDraft`)." {
            if self.quotes.is_empty() { return self.text.clone(); }
            let mut parts = Vec::with_capacity(self.quotes.len() * 2 + 1);
            for q in &self.quotes {
                parts.push(q.before.clone());
                parts.push(q.text.split('\n').map(|l| fmt! { "> {l}" }).collect::<Vec<_>>().join("\n"));
            }
            parts.push(self.text.clone());
            join_paragraphs(&parts)
        }
        #[must_use] pub fn quoting(&self, selection: &str) -> Self => "The draft with `selection` quoted after its text, which moves before the quote; the reply starts empty (web `appendReplyQuote`)." {
            let norm = selection.replace("\r\n", "\n").replace('\r', "\n");
            let trimmed = norm.trim_matches('\n');
            if trimmed.trim().is_empty() { return self.clone(); }
            let mut quotes = self.quotes.clone();
            quotes.push(build! { ReplyQuote { before: self.text.clone(), text: trimmed.to_owned() } });
            Self { quotes, text: String::new() }
        }
        #[must_use] pub fn removing(&self, index: usize) -> Self => "The draft without quote `index`; its leading text joins the text after it (web `removeReplyQuote`)." {
            if index >= self.quotes.len() { return self.clone(); }
            let mut draft = self.clone();
            let removed = draft.quotes.remove(index);
            if let Some(next) = draft.quotes.get_mut(index) { next.before = join_paragraphs(&[removed.before, std::mem::take(&mut next.before)]); }
            else { draft.text = join_paragraphs(&[removed.before, draft.text]); }
            draft
        }
    }
}

methods! {
    fn join_paragraphs(parts: &[String]) -> String {
        let mut joined = String::new();
        for part in parts {
            if joined.is_empty() || part.is_empty() { joined.push_str(part); continue; }
            let breaks = edge_breaks(joined.chars().rev()) + edge_breaks(part.chars());
            joined.push_str(&"\n".repeat(2usize.saturating_sub(breaks)));
            joined.push_str(part);
        }
        joined
    }
    fn edge_breaks(chars: impl Iterator<Item = char>) -> usize {
        let mut breaks = 0;
        for c in chars {
            match c { '\n' if breaks < 2 => breaks += 1, '\r' => {} _ => break }
            if breaks == 2 { break; }
        }
        breaks
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::testing::eqs;

    #[test]
    fn quoting_and_removal_preserve_paragraphs() {
        let quote = |b: &str, t: &str| ReplyQuote {
            before: b.into(),
            text: t.into(),
        };
        let mut quoted = ReplyDraft::default().quoting("one\r\ntwo\n");
        let first = quoted.message();
        quoted.text = "Why?".into();
        let moved = ReplyDraft {
            quotes: Vec::new(),
            text: "Look:\n".into(),
        }
        .quoting("x");
        let draft = ReplyDraft {
            quotes: vec![quote("first", "a"), quote("second", "b")],
            text: "reply".into(),
        };
        eqs! {
            first => "> one\n> two"; quoted.message() => "> one\n> two\n\nWhy?";
            moved.message() => "Look:\n\n> x"; moved.quoting("y").message() => "Look:\n\n> x\n\n> y"; moved.quoting(" \n ") => moved;
            draft.removing(0).quotes => [quote("first\n\nsecond", "b")];
            draft.removing(1).text => "second\n\nreply"; draft.removing(5) => draft;
            draft.removing(0).removing(0).message() => "first\n\nsecond\n\nreply";
        }
    }
}
