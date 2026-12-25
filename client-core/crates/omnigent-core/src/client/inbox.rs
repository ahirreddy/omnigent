//! The Inbox's preview of an unread session: its latest agent output.

use omnigent_protocol::items::{ErrorLevel, ItemData, MessageRole};
use omnigent_protocol::{ConversationItem, content::ContentPart, content::TextPartKind};

const SCAN_ITEMS: u32 = 12;
const PREVIEW_CHARS: usize = 280;
const PREVIEW_LINES: usize = 3;

client_records! {
    uniffi pub struct LatestOutput { item_id: String, preview: String, full_text: Option<String> }
}

fns! {
    fn reply_text(data: &ItemData) -> Option<String> => match data {
        ItemData::Message(m) if m.role == MessageRole::Assistant => {
            let text: String = m.content.iter().filter_map(|p| match p {
                ContentPart::Text { kind: TextPartKind::OutputText, text } => Some(text.as_str()),
                _ => None,
            }).collect();
            let text = text.trim();
            (!text.is_empty()).then(|| text.to_owned())
        }
        _ => None,
    };
    fn assistant_text(data: &ItemData) -> Option<String> => match data {
        ItemData::Message(_) => reply_text(data),
        ItemData::Error(e) if e.level != Some(ErrorLevel::Info) =>
            [e.title.as_deref(), Some(e.message.as_str())].into_iter().flatten().map(str::trim).find(|t| !t.is_empty()).map(str::to_owned),
        _ => None,
    };
    #[must_use]
    pub fn preview_text(text: &str, chars: usize, lines: usize) -> String => {
        let joined = text.lines().map(str::trim).filter(|l| !l.is_empty()).take(lines).collect::<Vec<_>>().join("\n");
        if joined.chars().count() <= chars { return joined; }
        let cut: String = joined.chars().take(chars.saturating_sub(1)).collect();
        format!("{}\u{2026}", cut.trim_end())
    };
    #[must_use]
    pub fn latest_output(items: &[ConversationItem]) -> Option<LatestOutput> => items.iter().rev().find_map(|item| {
        let text = assistant_text(&item.data)?;
        let preview = preview_text(&text, PREVIEW_CHARS, PREVIEW_LINES);
        let whole = preview_text(&text, usize::MAX, usize::MAX);
        Some(LatestOutput { item_id: item.id.clone(), full_text: (preview != whole).then_some(text), preview })
    });
    #[must_use]
    pub fn last_reply(items: &[ConversationItem]) -> Option<String> =>
        items.iter().rev().find_map(|item| reply_text(&item.data));
}

client_methods! {
    pub async fn last_reply(&self, session_id: &str) -> Option<String> =>
        Ok(last_reply(&self.history_page(session_id, None, SCAN_ITEMS).await?.items));
    pub async fn latest_output(&self, session_id: &str) -> Option<LatestOutput> =>
        Ok(latest_output(&self.history_page(session_id, None, SCAN_ITEMS).await?.items));
}

#[cfg(test)]
mod tests {
    use super::super::test_support::prelude::*;
    use super::*;

    #[test]
    fn previews_last_reply_and_latest_output() {
        let item: ConversationItem = serde_json::from_value(json!({
            "id": "a", "type": "message", "role": "assistant",
            "content": [{"type": "input_text", "text": "typed"}, {"type": "output_text", "text": "said"}]
        })).unwrap();
        let items: Vec<ConversationItem> = serde_json::from_value(json!([
            {"id": "a", "type": "message", "role": "assistant", "content": [{"type": "output_text", "text": " Fixed it. "}]},
            {"id": "b", "type": "error", "code": "x", "message": "Runner exited", "level": "error"},
            {"id": "c", "type": "function_call", "name": "ls", "call_id": "c1", "arguments": "{}"}
        ])).unwrap();
        let t = RouteTransport::local();
        t.ok("/v1/sessions/s1/items", r#"{"data":[{"id":"i4","type":"function_call","name":"ls","call_id":"c","arguments":"{}"},{"id":"i3","type":"message","role":"assistant","content":[{"type":"output_text","text":"Done.\nAll 24 tests pass."}]},{"id":"i2","type":"message","role":"user","content":[{"type":"input_text","text":"go"}]}],"has_more":false}"#)
            .ok("/v1/sessions/s2/items", r#"{"data":[{"id":"e1","type":"error","code":"x","message":"Runner exited","level":"error"},{"id":"e0","type":"error","code":"y","message":"FYI","level":"info"}],"has_more":false}"#)
            .ok("/v1/sessions/s3/items", r#"{"data":[{"id":"u1","type":"message","role":"user","content":[{"type":"input_text","text":"hi"}]}],"has_more":false}"#);
        let core = connected(t);
        let reply = run(core.latest_output("s1")).unwrap().unwrap();
        eqs! {
            (preview_text("\n a \n\n b \n c \n d", 100, 3), preview_text("abcdef", 4, 3), preview_text("abc", 3, 3)) => ("a\nb\nc".into(), "abc\u{2026}".into(), "abc".into());
            (latest_output(&[item]).unwrap().preview.as_str(), last_reply(&items).as_deref(), last_reply(&items[1..])) => ("said", Some("Fixed it."), None);
            (reply.item_id.as_str(), reply.preview.as_str(), reply.full_text) => ("i3", "Done.\nAll 24 tests pass.", None);
            (run(core.latest_output("s2")).unwrap().unwrap().preview.as_str(), run(core.latest_output("s3"))) => ("Runner exited", Ok(None));
        }
    }
}
