//! System notice parsing, peer/agent envelope filtering, task notifications,
//! automation context stripping, and session-origin splitting tests.

use super::*;
use crate::content::AttachmentPart;
use crate::test_support::{eqs, for_cases};
fn text(value: &str) -> Vec<ContentPart> {
    vec![ContentPart::Text {
        kind: TextPartKind::InputText,
        text: value.into(),
    }]
}
fn image() -> ContentPart {
    ContentPart::Attachment(AttachmentPart {
        part_type: "input_image".into(),
        kind: crate::content::AttachmentKind::Image,
        file_id: Some("f1".into()),
        url: None,
        filename: None,
        mime_type: None,
        embedded: false,
    })
}
const MSG: &str =
    r#"<teammate-message teammate_id="researcher" color="blue">Report</teammate-message>"#;
const HANDBACK: &str = r#"<agent-message from="researcher">Report</agent-message>"#;
const RESULT: &str =
    "<task-notification><task-id>agent-1</task-id><result>Report</result></task-notification>";

#[test]
fn system_notices_and_attached_markers() {
    use SystemMessageKind as K;
    for bad in ["hello world", "[System: ]", "[System: timer t1 fired]\r"] {
        assert_eq!(parse_system_message(bad), None, "{bad}");
    }
    for_cases! { (raw, kind, label, body) in {
        ("[System: task t_abc (sub_agent) completed]\nfinal", K::TaskCompleted, "Sub-agent t_abc completed", "final");
        ("[System: task t_abc (tool) failed]\nBoom", K::TaskFailed, "Tool t_abc failed", "Boom");
        ("[System: task t_abc (sub_agent) cancelled]\nignored", K::TaskCancelled, "Sub-agent t_abc cancelled", "");
        ("[System: timer my_timer fired]\nnote", K::TimerFired, "Timer my_timer fired", "note");
        ("[System: terminal shell:s1 is idle]\nignored", K::TerminalIdle, "Terminal shell:s1 idle", "");
        ("[System: background task b3f9 completed]\nDone", K::TaskCompleted, "Background task completed", "Done");
        ("[System: something new]", K::Generic, "something new", "");
        ("[System: sub-agent a/b finished (completed) \u{2014} 3 results waiting in inbox. Call sys_read_inbox to collect.]", K::SubagentWake, "Sub-agent result ready", "");
        ("[System: session resumed]\nContinue.", K::SessionResumed, "Session resumed", "Continue.");
        ("[Request interrupted by user]", K::Interrupted, "Interrupted", "");
    } { assert_eq!(parse_system_message(raw), Some(SystemMessage { kind, label: label.into(), body: body.into() }), "{raw}"); }}
    eqs! {
        without_attached_markers("[Attached: foo.txt] [System: timer t1 fired]") => "[System: timer t1 fired]";
        without_attached_markers("[Attached file: /tmp/a.png]\n\nhello [Attachedness]") => "hello [Attachedness]";
    }
}

#[test]
fn peer_envelopes_task_notifications_automation_and_origins() {
    for hidden in [
        MSG.to_owned(),
        HANDBACK.to_owned(),
        RESULT.to_owned(),
        format!("Another Claude session sent a message:\n{MSG}"),
    ] {
        assert!(is_agent_message_content(&text(&hidden)), "{hidden}");
    }
    for visible in [
        "hello".to_owned(),
        format!("Explain {MSG}?"),
        r#"<agent-message from="">empty</agent-message>"#.into(),
    ] {
        assert!(!is_agent_message_content(&text(&visible)), "{visible}");
    }
    let mut with_img = text(MSG);
    with_img.push(image());
    assert!(!is_agent_message_content(&with_img));
    let notif = "<task-notification>\n<task-id>b3f9a2c1d</task-id>\n<status>completed</status>\n<summary>Build done</summary>\n</task-notification>";
    let want = "[System: background task b3f9a2c1d completed]\nBuild done";
    let sent = |prompt: &str, note: &str, rt: Option<&str>| {
        format!(
            "{prompt}\n\n{AUTOMATION_CONTEXT_OPEN}{}{}",
            rt.map_or(String::new(), |l| format!("{l}\n")),
            note.strip_prefix(AUTOMATION_CONTEXT_OPEN).unwrap()
        )
    };
    let rt = Some("Run time: 2026-11-18T09:30:00Z (Unix time 1795080600).");
    let bad = sent(
        "Ship.",
        AUTOMATION_CONTEXT_NOTE,
        Some("Run time: 2026-11-18 09:30 (Unix time 1)."),
    );
    eqs! {
        (task_notification_marker(notif).as_deref(), task_notification_marker_content(&text(notif)).as_deref(), task_notification_marker_content(&text(RESULT))) => (Some(want), Some(want), None);
        (strip_automation_context(&sent("Sum.", AUTOMATION_CONTEXT_NOTE, rt)), strip_automation_context(&sent("Ship.", EARLIER_AUTOMATION_CONTEXT_NOTES[0], rt)), strip_automation_context(&bad)) => ("Sum.", "Ship.", bad.as_str());
        (split_session_message_origin("[Message from session 9b8b_x-1]\nhi\nthere"), split_session_message_origin("[Message from session abc] hi")) => (Some(SessionMessageOrigin { source_id: "9b8b_x-1", body: "hi\nthere" }), None);
    }
}
