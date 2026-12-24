//! System notice parsing, peer/agent envelope filtering, task notifications,
//! automation context stripping, and session-origin splitting tests.

use super::*;
use crate::content::AttachmentPart;

fn text(value: &str) -> Vec<ContentPart> {
    vec![ContentPart::Text {
        kind: TextPartKind::InputText,
        text: value.into(),
    }]
}
fn image() -> ContentPart {
    let p = AttachmentPart {
        part_type: "input_image".into(),
        kind: crate::content::AttachmentKind::Image,
        file_id: Some("f1".into()),
        url: None,
        filename: None,
        mime_type: None,
        embedded: false,
    };
    ContentPart::Attachment(p)
}

#[test]
fn system_notices_classify_tasks_timers_terminals_wakes_resumed_and_interrupts() {
    use SystemMessageKind as K;
    fn check(raw: &str, kind: SystemMessageKind, label: &str, body: &str) {
        let want = SystemMessage {
            kind,
            label: label.into(),
            body: body.into(),
        };
        assert_eq!(parse_system_message(raw), Some(want), "{raw}");
    }
    macro_rules! sys {
        ($raw:literal => $k:ident, $l:literal) => {
            check($raw, K::$k, $l, "")
        };
        ($hdr:literal | $k:ident, $l:literal) => {
            check(concat!("[System: ", $hdr, "]"), K::$k, $l, "")
        };
        ($hdr:literal => $b:literal | $k:ident, $l:literal) => {
            check(concat!("[System: ", $hdr, "]\n", $b), K::$k, $l, $b)
        };
        ($hdr:literal => $b:literal | $k:ident, $l:literal, $w:literal) => {
            check(concat!("[System: ", $hdr, "]\n", $b), K::$k, $l, $w)
        };
    }
    let bad = "hello world|[note: not a system message]|can you handle [Request interrupted by user]?|[System: ]|[System: timer t1 fired]\r";
    for raw in bad.split('|') {
        assert_eq!(parse_system_message(raw), None, "{raw}");
    }
    sys!("task t_abc (sub_agent) completed" => "final answer" | TaskCompleted, "Sub-agent t_abc completed");
    sys!("task t_99 (client_tool) completed" => "result" | TaskCompleted, "Client tool t_99 completed");
    sys!("task t_abc (tool) failed" => "Boom" | TaskFailed, "Tool t_abc failed");
    sys!("task t_abc (sub_agent) cancelled" => "ignored" | TaskCancelled, "Sub-agent t_abc cancelled", "");
    sys!("timer my_timer fired" => "note: 'check'" | TimerFired, "Timer my_timer fired");
    sys!("terminal shell:s1 is idle" => "ignored" | TerminalIdle, "Terminal shell:s1 idle", "");
    sys!("background task b3f9 completed" => "Build done" | TaskCompleted, "Background task completed");
    sys!("something brand new" | Generic, "something brand new");
    sys!(
        "sub-agent a/b finished (completed) \u{2014} 3 results waiting in inbox. Call sys_read_inbox to collect."
            | SubagentWake,
        "Sub-agent result ready"
    );
    sys!("session resumed" => "Continue." | SessionResumed, "Session resumed");
    sys!("session resumed early" | Generic, "session resumed early");
    sys!("interrupted" => "Incomplete." | Interrupted, "Interrupted");
    sys!("[Request interrupted by user]" => Interrupted, "Interrupted");
    sys!("[Request interrupted by user for tool use]" => Interrupted, "Interrupted");
    let s = without_attached_markers;
    let a = s("[Attached: foo.txt] [System: timer t1 fired]");
    let b = s("[Attached file: /tmp/a.png]\n\nhello [Attachedness]");
    assert!(a == "[System: timer t1 fired]" && b == "hello [Attachedness]");
}

const MSG: &str =
    r#"<teammate-message teammate_id="researcher" color="blue">Report</teammate-message>"#;
const HANDBACK: &str = r#"<agent-message from="researcher">Report</agent-message>"#;
const RESULT: &str =
    "<task-notification><task-id>agent-1</task-id><result>Report</result></task-notification>";

#[test]
fn peer_envelopes_and_agent_results_are_distinguished_from_discussion() {
    for hidden in [
        MSG.to_owned(), HANDBACK.to_owned(), RESULT.to_owned(), format!("{MSG}\n{HANDBACK}"),
        format!("Another Claude session sent a message:\n{MSG}"),
        format!("A peer session sent a message while you were working:\n{MSG}"),
        format!("Another Claude session sent a message:\n{MSG}\n\nThat \"other Claude session\" is an agent working inside this same session \u{2014} a subagent or teammate."),
        "<task-notification><task-id>task-1</task-id><summary>Agent reviewer finished</summary></task-notification>".into(),
    ] {
        assert!(is_agent_message_content(&text(&hidden)), "{hidden}");
    }
    for visible in [
        "hello".to_owned(), format!("Can you explain {MSG}?"), format!("{MSG}\nWhat does this mean?"),
        r#"<teammate-message teammate_id="researcher">incomplete"#.into(),
        r#"<agent-message from="">empty</agent-message>"#.into(),
        "<task-notification><task-id>task-1</task-id><summary>Background command completed</summary></task-notification>".into(),
    ] {
        assert!(!is_agent_message_content(&text(&visible)), "{visible}");
    }
    let mut with_img = text(MSG);
    with_img.push(image());
    assert!(!is_agent_message_content(&with_img) && !is_agent_message_content(&[]));
}

#[test]
fn task_notifications_automation_notes_and_session_origin_parsing() {
    let notif = "<task-notification>\n<task-id>b3f9a2c1d</task-id>\n<status>completed</status>\n<summary>Background command \"air run\" completed</summary>\n</task-notification>";
    let marker = task_notification_marker(notif).unwrap();
    let want =
        "[System: background task b3f9a2c1d completed]\nBackground command \"air run\" completed";
    let from_parts = task_notification_marker_content(&text(notif));
    assert!(marker == want && from_parts.as_deref() == Some(want));
    let weird =
        "<task-notification><task-id>two words</task-id><status>Weird</status></task-notification>";
    let fb = task_notification_marker(weird);
    assert_eq!(
        fb.as_deref(),
        Some("[System: background task unknown finished]")
    );
    let mut with_img = text(notif);
    with_img.push(image());
    assert_eq!(task_notification_marker_content(&with_img), None);
    assert_eq!(task_notification_marker_content(&text(RESULT)), None);
    let sent = |prompt: &str, note: &str, run_time: Option<&str>| {
        let body = note.strip_prefix(AUTOMATION_CONTEXT_OPEN).unwrap();
        let rt = run_time.map_or(String::new(), |l| format!("{l}\n"));
        format!("{prompt}\n\n{AUTOMATION_CONTEXT_OPEN}{rt}{body}")
    };
    let strip = strip_automation_context;
    let rt = Some("Run time: 2026-11-18T09:30:00Z (Unix time 1795080600).");
    assert_eq!(
        strip(&sent("Summarise.", AUTOMATION_CONTEXT_NOTE, rt)),
        "Summarise."
    );
    let old = EARLIER_AUTOMATION_CONTEXT_NOTES[0];
    assert_eq!(strip(&sent("Ship.", old, rt)), "Ship.");
    let base = sent("Ship.", AUTOMATION_CONTEXT_NOTE, None);
    let edited = base.replace("no one is watching", "someone is watching");
    let bad_rt = Some("Run time: 2026-11-18 09:30 (Unix time 1).");
    let bad = sent("Ship.", AUTOMATION_CONTEXT_NOTE, bad_rt);
    assert!(strip(&edited) == edited && strip(&bad) == bad);
    let split = split_session_message_origin;
    let orig = |source_id, body| Some(SessionMessageOrigin { source_id, body });
    let s1 = split("[Message from session 9b8b_x-1]\nhi\nthere");
    assert_eq!(s1, orig("9b8b_x-1", "hi\nthere"));
    assert_eq!(split("[Message from session abc]\r\nhi"), orig("abc", "hi"));
    for b in "[Message from session abc] hi|[Message from session ]\nhi|Re: [Message from session abc]\nhi".split('|') {
        assert_eq!(split(b), None);
    }
}
