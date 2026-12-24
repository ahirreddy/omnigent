//! System notice parsing, peer/agent envelope filtering, task notifications,
//! automation context stripping, and session-origin splitting tests.

use super::*;
use crate::content::AttachmentPart;

fn notice(kind: SystemMessageKind, label: &str, body: &str) -> SystemMessage {
    SystemMessage {
        kind,
        label: label.to_owned(),
        body: body.to_owned(),
    }
}

fn text(value: &str) -> Vec<ContentPart> {
    vec![ContentPart::Text {
        kind: TextPartKind::InputText,
        text: value.to_owned(),
    }]
}

fn image() -> ContentPart {
    ContentPart::Attachment(AttachmentPart {
        part_type: "input_image".to_owned(),
        kind: crate::content::AttachmentKind::Image,
        file_id: Some("f1".to_owned()),
        url: None,
        filename: None,
        mime_type: None,
        embedded: false,
    })
}

#[test]
#[allow(
    clippy::too_many_lines,
    reason = "consolidated system notice fixture matrix"
)]
fn system_notices_classify_tasks_timers_terminals_wakes_resumed_and_interrupts() {
    use SystemMessageKind as K;

    for non_notice in [
        "hello world",
        "[note: not a system message]",
        "can you handle [Request interrupted by user]?",
        "[System: ]",
        "[System: timer t1 fired]\r",
    ] {
        assert_eq!(parse_system_message(non_notice), None, "{non_notice}");
    }

    for (raw, expected) in [
        (
            "[System: task t_abc (sub_agent) completed]\nfinal answer",
            notice(
                K::TaskCompleted,
                "Sub-agent t_abc completed",
                "final answer",
            ),
        ),
        (
            "[System: task t_99 (client_tool) completed]\nresult",
            notice(K::TaskCompleted, "Client tool t_99 completed", "result"),
        ),
        (
            "[System: task t_abc (tool) failed]\nBoom",
            notice(K::TaskFailed, "Tool t_abc failed", "Boom"),
        ),
        (
            "[System: task t_abc (sub_agent) cancelled]\nignored",
            notice(K::TaskCancelled, "Sub-agent t_abc cancelled", ""),
        ),
        (
            "[System: timer my_timer fired]\nnote: 'check'",
            notice(K::TimerFired, "Timer my_timer fired", "note: 'check'"),
        ),
        (
            "[System: terminal shell:s1 is idle]\nignored",
            notice(K::TerminalIdle, "Terminal shell:s1 idle", ""),
        ),
        (
            "[System: background task b3f9 completed]\nBuild done",
            notice(K::TaskCompleted, "Background task completed", "Build done"),
        ),
        (
            "[System: something brand new]",
            notice(K::Generic, "something brand new", ""),
        ),
        (
            "[System: sub-agent a/b finished (completed) \u{2014} 3 results waiting in inbox. Call sys_read_inbox to collect.]",
            notice(K::SubagentWake, "Sub-agent result ready", ""),
        ),
        (
            "[System: session resumed]\nContinue.",
            notice(K::SessionResumed, "Session resumed", "Continue."),
        ),
        (
            "[System: session resumed early]",
            notice(K::Generic, "session resumed early", ""),
        ),
        (
            "[Request interrupted by user]",
            notice(K::Interrupted, "Interrupted", ""),
        ),
        (
            "[Request interrupted by user for tool use]",
            notice(K::Interrupted, "Interrupted", ""),
        ),
        (
            "[System: interrupted]\nIncomplete.",
            notice(K::Interrupted, "Interrupted", "Incomplete."),
        ),
    ] {
        assert_eq!(parse_system_message(raw), Some(expected), "{raw}");
    }

    assert_eq!(
        without_attached_markers("[Attached: foo.txt] [System: timer t1 fired]"),
        "[System: timer t1 fired]"
    );
    assert_eq!(
        without_attached_markers("[Attached file: /tmp/a.png]\n\nhello [Attachedness]"),
        "hello [Attachedness]"
    );
}

const MESSAGE: &str =
    "<teammate-message teammate_id=\"researcher\" color=\"blue\">Report</teammate-message>";
const HANDBACK: &str = "<agent-message from=\"researcher\">Report</agent-message>";
const RESULT: &str =
    "<task-notification><task-id>agent-1</task-id><result>Report</result></task-notification>";

#[test]
fn peer_envelopes_and_agent_results_are_distinguished_from_discussion() {
    for hidden in [
        MESSAGE.to_owned(),
        HANDBACK.to_owned(),
        RESULT.to_owned(),
        format!("{MESSAGE}\n{HANDBACK}"),
        format!("Another Claude session sent a message:\n{MESSAGE}"),
        format!("A peer session sent a message while you were working:\n{MESSAGE}"),
        format!("Another Claude session sent a message:\n{MESSAGE}\n\nThat \"other Claude session\" is an agent working inside this same session \u{2014} a subagent or teammate."),
        "<task-notification><task-id>task-1</task-id><summary>Agent reviewer finished</summary></task-notification>".to_owned(),
    ] {
        assert!(is_agent_message_content(&text(&hidden)), "{hidden}");
    }

    for visible in [
        "hello".to_owned(),
        format!("Can you explain {MESSAGE}?"),
        format!("{MESSAGE}\nWhat does this mean?"),
        "<teammate-message teammate_id=\"researcher\">incomplete".to_owned(),
        "<agent-message from=\"\">empty</agent-message>".to_owned(),
        "<task-notification><task-id>task-1</task-id><summary>Background command completed</summary></task-notification>".to_owned(),
    ] {
        assert!(!is_agent_message_content(&text(&visible)), "{visible}");
    }
    let mut with_image = text(MESSAGE);
    with_image.push(image());
    assert!(!is_agent_message_content(&with_image) && !is_agent_message_content(&[]));
}

#[test]
fn task_notifications_automation_notes_and_session_origin_parsing() {
    let notif = "<task-notification>\n<task-id>b3f9a2c1d</task-id>\n<status>completed</status>\n<summary>Background command \"air run\" completed</summary>\n</task-notification>";
    let marker = task_notification_marker(notif).expect("notification");
    assert_eq!(
        marker,
        "[System: background task b3f9a2c1d completed]\nBackground command \"air run\" completed"
    );
    assert_eq!(
        task_notification_marker_content(&text(notif)).as_deref(),
        Some(marker.as_str())
    );
    assert_eq!(
        task_notification_marker("<task-notification><task-id>two words</task-id><status>Weird</status></task-notification>").as_deref(),
        Some("[System: background task unknown finished]")
    );
    let mut with_image = text(notif);
    with_image.push(image());
    assert_eq!(task_notification_marker_content(&with_image), None);
    assert_eq!(task_notification_marker_content(&text(RESULT)), None);

    let sent = |prompt: &str, note: &str, run_time: Option<&str>| {
        let body = note.strip_prefix(AUTOMATION_CONTEXT_OPEN).unwrap();
        let rt = run_time.map(|l| format!("{l}\n")).unwrap_or_default();
        format!("{prompt}\n\n{AUTOMATION_CONTEXT_OPEN}{rt}{body}")
    };
    let rt = "Run time: 2026-11-18T09:30:00Z (Unix time 1795080600).";
    assert_eq!(
        strip_automation_context(&sent("Summarise.", AUTOMATION_CONTEXT_NOTE, Some(rt))),
        "Summarise."
    );
    assert_eq!(
        strip_automation_context(&sent(
            "Ship.",
            EARLIER_AUTOMATION_CONTEXT_NOTES[0],
            Some(rt)
        )),
        "Ship."
    );
    let edited = sent("Ship.", AUTOMATION_CONTEXT_NOTE, None)
        .replace("no one is watching", "someone is watching");
    assert_eq!(strip_automation_context(&edited), edited);
    let bad_time = sent(
        "Ship.",
        AUTOMATION_CONTEXT_NOTE,
        Some("Run time: 2026-11-18 09:30 (Unix time 1)."),
    );
    assert_eq!(strip_automation_context(&bad_time), bad_time);

    assert_eq!(
        split_session_message_origin("[Message from session 9b8b_x-1]\nhi\nthere"),
        Some(SessionMessageOrigin {
            source_id: "9b8b_x-1",
            body: "hi\nthere"
        })
    );
    assert_eq!(
        split_session_message_origin("[Message from session abc]\r\nhi"),
        Some(SessionMessageOrigin {
            source_id: "abc",
            body: "hi"
        })
    );
    for bad in [
        "[Message from session abc] hi",
        "[Message from session ]\nhi",
        "Re: [Message from session abc]\nhi",
    ] {
        assert_eq!(split_session_message_origin(bad), None);
    }
}
