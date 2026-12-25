//! Replies to Codex async questions.
use crate::wire_enum::pub_structs;
use serde_json::{Map, Value};
pub_structs! {
    #[derive(Debug, Clone, PartialEq, Eq, Hash)] #[cfg_attr(feature = "uniffi", derive(uniffi::Record))]
    pub struct QuestionReply { question: Option<String>, answer: String }
}
const OPEN: &str = "<send_user_message_question_reply>";
const CLOSE: &str = "</send_user_message_question_reply>";
const ASYNC_QUESTION_TOOL: &str = "request_user_input_async";
const QUOTE_PREFIX: &str = "\u{21AA} Re: ";
const fn is_js_whitespace(c: char) -> bool {
    matches!(
        c,
        '\n' | '\r'
            | '\u{2028}'
            | '\u{2029}'
            | '\t'
            | '\u{B}'
            | '\u{C}'
            | ' '
            | '\u{A0}'
            | '\u{1680}'
            | '\u{2000}'..='\u{200A}' | '\u{202F}' | '\u{205F}' | '\u{3000}' | '\u{FEFF}'
    )
}
#[must_use]
pub fn parse_question_replies(text: &str) -> Option<Vec<QuestionReply>> {
    let inner = text
        .trim_matches(is_js_whitespace)
        .strip_prefix(OPEN)?
        .strip_suffix(CLOSE)?
        .trim_matches(is_js_whitespace);
    let Ok(Value::Array(entries)) = serde_json::from_str::<Value>(inner) else {
        return None;
    };
    let mut replies = Vec::new();
    for entry in &entries {
        let reply = entry_reply(entry.as_object()?)?;
        if !reply.answer.is_empty() {
            replies.push(reply);
        }
    }
    (!replies.is_empty()).then_some(replies)
}
fn entry_reply(entry: &Map<String, Value>) -> Option<QuestionReply> {
    if !entry
        .get("questionItemId")
        .is_some_and(is_async_question_item_id)
    {
        return None;
    }
    let answer = entry.get("answer")?.as_str()?.to_owned();
    let question = match entry.get("question") {
        None => None,
        Some(Value::String(q)) => (!q.is_empty()).then(|| q.clone()),
        Some(_) => return None,
    };
    Some(QuestionReply { question, answer })
}
fn is_async_question_item_id(id: &Value) -> bool {
    let Ok(Value::Array(parts)) = serde_json::from_str::<Value>(id.as_str().unwrap_or_default())
    else {
        return false;
    };
    matches!(
        parts.as_slice(),
        [Value::String(tool), Value::String(call_id), Value::Number(idx)]
            if tool == ASYNC_QUESTION_TOOL && !call_id.is_empty() && is_integer(idx)
    )
}
fn is_integer(n: &serde_json::Number) -> bool {
    n.is_i64()
        || n.is_u64()
        || n.as_f64()
            .is_some_and(|v| v.is_finite() && v.fract() == 0.0)
}
#[must_use]
pub fn question_reply_text(replies: &[QuestionReply]) -> String {
    replies
        .iter()
        .map(|r| {
            r.question.as_ref().map_or_else(
                || r.answer.clone(),
                |q| format!("{QUOTE_PREFIX}{q}\n{}", r.answer),
            )
        })
        .collect::<Vec<_>>()
        .join("\n\n")
}
#[cfg(test)]
#[path = "question_reply_tests.rs"]
mod tests;
