//! Codex async question reply parsing, whitespace handling, and question-ID validation tests.

use super::*;

const ID0: &str = r#""[\"request_user_input_async\",\"call_abc\",0]""#;

fn wrap(body: &str) -> String {
    format!("{OPEN}\n{body}\n{CLOSE}")
}
fn entry(fields: &str) -> String {
    wrap(&format!(r#"[{{{fields},"questionItemId":{ID0}}}]"#))
}
fn answered(q: Option<&str>, a: &str) -> QuestionReply {
    QuestionReply {
        question: q.map(str::to_owned),
        answer: a.into(),
    }
}
fn shown(text: &str) -> String {
    parse_question_replies(text).map_or_else(|| text.into(), |r| question_reply_text(&r))
}

#[test]
fn well_formed_replies_parse_preserve_whitespace_and_handle_embedded_closing_tags() {
    let parse = parse_question_replies;
    let body = r#"[{"answer":"","question":"Skipped?","questionItemId":"[\"request_user_input_async\",\"call_abc\",0]"},{"answer":"  two\nlines ","question":" Why? ","questionItemId":"[\"request_user_input_async\",\"call_abc\",1]"},{"answer":"No question","question":"","questionItemId":"[\"request_user_input_async\",\"call_abc\",2]"}]"#;
    let multi = wrap(body);
    let want = [
        answered(Some(" Why? "), "  two\nlines "),
        answered(None, "No question"),
    ];
    assert_eq!(parse(&multi).as_deref(), Some(want.as_slice()));
    let want_shown = "\u{21AA} Re:  Why? \n  two\nlines \n\nNo question";
    assert_eq!(shown(&multi), want_shown);
    let one = format!(r#"[{{"answer":"Blue","question":"Color?","questionItemId":{ID0}}}]"#);
    let blue = [answered(Some("Color?"), "Blue")];
    for text in [
        format!("{OPEN}{one}{CLOSE}"),
        format!("  \n{OPEN}\t {one} \r\n{CLOSE}\n\n"),
        format!("\u{FEFF}{OPEN}\u{A0}{one}\u{3000}{CLOSE}\u{2028}"),
    ] {
        assert_eq!(parse(&text).as_deref(), Some(blue.as_slice()), "{text:?}");
    }
    let emb = entry(&format!(r#""answer":"{CLOSE}""#));
    assert!(parse(&format!("{}\u{85}", wrap(&one))).is_none());
    assert_eq!(parse(&emb).as_deref(), Some(&[answered(None, CLOSE)][..]));
}

#[test]
fn malformed_replies_and_non_async_question_ids_fail_closed() {
    let (parse, valid_id) = (parse_question_replies, is_async_question_item_id);
    let valid_one = entry(r#""answer":"Blue""#);
    for raw in [
        "Use Blue".to_owned(),
        format!("Explain this: {valid_one}"),
        format!("{OPEN}\n[{{ {CLOSE}"),
        wrap(r#"[{"answer":"Blue","questionItemId":"[\"other\",\"call_abc\",0]"}]"#),
        wrap(r#"[{"answer":"Blue","questionItemId":"[\"request_user_input_async\",broken"}]"#),
        entry(r#""answer":{"text":"Large"}"#),
        entry(r#""answer":"""#),
        entry(r#""answer":"Blue","question":null"#),
        entry(r#""answer":"Blue","question":3"#),
        wrap("[]"),
        wrap(&format!(r#"{{"answer":"Blue","questionItemId":{ID0}}}"#)),
    ] {
        assert!(parse(&raw).is_none() && shown(&raw) == raw, "{raw}");
    }
    for v in [
        r#"["request_user_input_async","call_abc",0]"#,
        r#"["request_user_input_async","call_abc",-1]"#,
        r#"["request_user_input_async","call_abc",2.0]"#,
        r#"["request_user_input_async","call_abc",1e2]"#,
    ] {
        assert!(valid_id(&Value::String(v.into())), "{v}");
    }
    for s in [
        r#""[\"other\",\"call_abc\",0]""#,
        r#""[\"request_user_input_async\",\"\",0]""#,
        r#""[\"request_user_input_async\",\"call_abc\",0.5]""#,
        r#""[\"request_user_input_async\",\"call_abc\",\"0\"]""#,
        r#"["request_user_input_async","call_abc",0]"#,
    ] {
        assert!(!valid_id(&serde_json::from_str::<Value>(s).unwrap()), "{s}");
    }
}
