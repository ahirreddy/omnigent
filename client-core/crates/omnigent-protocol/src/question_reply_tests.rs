//! Codex async question reply parsing, whitespace handling, and question-ID validation tests.

use serde_json::json;

use super::*;

fn item(index: i64) -> String {
    json!(["request_user_input_async", "call_abc", index]).to_string()
}

fn reply(entries: &Value) -> String {
    format!("{OPEN}\n{entries}\n{CLOSE}")
}

fn answered(question: Option<&str>, answer: &str) -> QuestionReply {
    QuestionReply {
        question: question.map(str::to_owned),
        answer: answer.to_owned(),
    }
}

fn shown(text: &str) -> String {
    parse_question_replies(text).map_or_else(|| text.to_owned(), |r| question_reply_text(&r))
}

#[test]
fn well_formed_replies_parse_preserve_whitespace_and_handle_embedded_closing_tags() {
    let multi = reply(&json!([
        {"answer": "", "question": "Skipped?", "questionItemId": item(0)},
        {"answer": "  two\nlines ", "question": " Why? ", "questionItemId": item(1)},
        {"answer": "No question", "question": "", "questionItemId": item(2)},
    ]));
    assert_eq!(
        parse_question_replies(&multi),
        Some(vec![
            answered(Some(" Why? "), "  two\nlines "),
            answered(None, "No question")
        ])
    );
    assert_eq!(
        shown(&multi),
        "\u{21AA} Re:  Why? \n  two\nlines \n\nNo question"
    );

    let entries = json!([{"answer": "Blue", "question": "Color?", "questionItemId": item(0)}]);
    let expected = Some(vec![answered(Some("Color?"), "Blue")]);
    for text in [
        format!("{OPEN}{entries}{CLOSE}"),
        format!("  \n{OPEN}\t {entries} \r\n{CLOSE}\n\n"),
        format!("\u{FEFF}{OPEN}\u{A0}{entries}\u{3000}{CLOSE}\u{2028}"),
    ] {
        assert_eq!(parse_question_replies(&text), expected, "{text:?}");
    }
    assert_eq!(
        parse_question_replies(&format!("{}\u{85}", reply(&entries))),
        None
    );

    let embedded_close = reply(&json!([{"answer": CLOSE, "questionItemId": item(0)}]));
    assert_eq!(
        parse_question_replies(&embedded_close),
        Some(vec![answered(None, CLOSE)])
    );
}

#[test]
fn malformed_replies_and_non_async_question_ids_fail_closed() {
    let other_tool = r#"["other","call_abc",0]"#;
    let broken_id = r#"["request_user_input_async",broken"#;
    for raw in [
        "Use Blue".to_owned(),
        format!(
            "Explain this: {}",
            reply(&json!([{"answer": "Blue", "questionItemId": item(0)}]))
        ),
        format!("{OPEN}\n[{{ {CLOSE}"),
        reply(&json!([{"answer": "Blue", "questionItemId": other_tool}])),
        reply(&json!([{"answer": "Blue", "questionItemId": broken_id}])),
        reply(&json!([{"answer": {"text": "Large"}, "questionItemId": item(0)}])),
        reply(&json!([{"answer": "", "questionItemId": item(0)}])),
        reply(&json!([{"answer": "Blue", "question": null, "questionItemId": item(0)}])),
        reply(&json!([{"answer": "Blue", "question": 3, "questionItemId": item(0)}])),
        reply(&json!([])),
        reply(&json!({"answer": "Blue", "questionItemId": item(0)})),
    ] {
        assert_eq!(parse_question_replies(&raw), None, "{raw}");
        assert_eq!(shown(&raw), raw);
    }

    for valid in [
        r#"["request_user_input_async","call_abc",0]"#,
        r#"["request_user_input_async","call_abc",-1]"#,
        r#"["request_user_input_async","call_abc",2.0]"#,
        r#"["request_user_input_async","call_abc",1e2]"#,
    ] {
        assert!(is_async_question_item_id(&json!(valid)), "{valid}");
    }
    for invalid in [
        json!(r#"["other","call_abc",0]"#),
        json!(r#"["request_user_input_async","",0]"#),
        json!(r#"["request_user_input_async","call_abc",0.5]"#),
        json!(r#"["request_user_input_async","call_abc","0"]"#),
        json!(["request_user_input_async", "call_abc", 0]),
    ] {
        assert!(!is_async_question_item_id(&invalid), "{invalid}");
    }
}
