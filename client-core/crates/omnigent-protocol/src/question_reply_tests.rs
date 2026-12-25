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
fn question_replies_parse_and_fail_closed() {
    let body = r#"[{"answer":"","question":"Skip?","questionItemId":"[\"request_user_input_async\",\"call_abc\",0]"},{"answer":"  two\nlines ","question":" Why? ","questionItemId":"[\"request_user_input_async\",\"call_abc\",1]"},{"answer":"No q","question":"","questionItemId":"[\"request_user_input_async\",\"call_abc\",2]"}]"#;
    let multi = wrap(body);
    let want = [
        answered(Some(" Why? "), "  two\nlines "),
        answered(None, "No q"),
    ];
    assert_eq!(
        parse_question_replies(&multi).as_deref(),
        Some(want.as_slice())
    );
    assert_eq!(shown(&multi), "\u{21AA} Re:  Why? \n  two\nlines \n\nNo q");
    let one = format!(r#"[{{"answer":"Blue","question":"Color?","questionItemId":{ID0}}}]"#);
    let spaced = format!("\u{FEFF}{OPEN}\u{A0}{one}\u{3000}{CLOSE}\u{2028}");
    assert_eq!(
        parse_question_replies(&spaced).as_deref(),
        Some(&[answered(Some("Color?"), "Blue")][..])
    );
    let emb = entry(&format!(r#""answer":"{CLOSE}""#));
    assert_eq!(
        parse_question_replies(&emb).as_deref(),
        Some(&[answered(None, CLOSE)][..])
    );
    for raw in [
        "Use Blue".to_owned(),
        format!("Explain: {}", entry(r#""answer":"Blue""#)),
        wrap(r#"[{"answer":"Blue","questionItemId":"[\"other\",\"call_abc\",0]"}]"#),
        entry(r#""answer":"""#),
        entry(r#""answer":"Blue","question":3"#),
        wrap("[]"),
    ] {
        assert!(
            parse_question_replies(&raw).is_none() && shown(&raw) == raw,
            "{raw}"
        );
    }
    assert!(is_async_question_item_id(&Value::String(
        r#"["request_user_input_async","call_abc",2.0]"#.into()
    )));
    for s in [
        r#""[\"other\",\"call_abc\",0]""#,
        r#""[\"request_user_input_async\",\"call_abc\",0.5]""#,
    ] {
        assert!(
            !is_async_question_item_id(&serde_json::from_str::<Value>(s).unwrap()),
            "{s}"
        );
    }
}
