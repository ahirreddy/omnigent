//! Attention tracking and unread badge rules.

use super::*;
use crate::testing::{asserts, eqs, for_cases};
use omnigent_protocol::SessionListItem;
use serde_json::json;

type NKind = NotificationKind;

fn view(active: Option<&str>, window_focused: bool) -> ViewContext {
    ViewContext {
        active_session_id: active.map(str::to_owned),
        window_focused,
    }
}

fn row(spec: &str) -> SessionListItem {
    let mut parts = spec.split_whitespace();
    let (id, st) = (parts.next().unwrap(), parts.next().unwrap());
    let mut item = json!({"id": id, "status": st, "created_at": 1, "title": format!("Title {id}")});
    for flag in parts {
        match flag.split_once('=') {
            Some(("t", num)) => item["turns_started"] = json!(num.parse::<u64>().unwrap()),
            Some((_, num)) => {
                item["pending_elicitations_count"] = json!(num.parse::<u64>().unwrap());
            }
            None if flag == "offline" => item["runner_online"] = json!(false),
            None => item["archived"] = json!(true),
        }
    }
    serde_json::from_value(item).unwrap()
}

fn play(tr: &mut AttentionTracker, vw: &ViewContext, script: &str) -> Vec<AttentionNotification> {
    let mut last = Vec::new();
    for step in script.split(';').map(str::trim) {
        let (spec, at) = step.rsplit_once('@').unwrap();
        let rows: Vec<_> = (spec != "-").then(|| row(spec)).into_iter().collect();
        last = tr.observe(&rows, vw, at.parse().unwrap(), true);
    }
    last
}

#[test]
fn attention_tracker_suppression_and_unread_badge_rules() {
    let (vw, vw_a) = (view(Some("viewed"), true), view(Some("a"), true));
    let mut tr = AttentionTracker::new();
    play(&mut tr, &vw, "a running@0; a idle@1000");
    let (early, k1) = (
        tr.due(&vw, 1_000 + IDLE_SETTLE_MS - 1),
        tr.due(&vw, 1_000 + IDLE_SETTLE_MS)[0].kind,
    );
    play(&mut tr, &vw, "a running@20000; a failed@21000");
    let dl1 = tr.next_deadline_ms();
    play(&mut tr, &vw_a, "a failed@22000");
    play(&mut tr, &vw, "a running@23000; a failed@24000");
    let k2 = tr.due(&vw, 24_000 + IDLE_SETTLE_MS)[0].kind;
    play(
        &mut tr,
        &vw,
        "b running@40000; b idle@41000; b running@42000",
    );
    let mut unseen = AttentionTracker::new();
    play(&mut unseen, &vw, "a idle t=3@0; a idle t=4@4000");
    let mut elicit = AttentionTracker::new();
    let e0 = play(&mut elicit, &vw, "e running e=1@0");
    let alert = play(
        &mut elicit,
        &vw,
        "e running e=0@1000; e idle e=0@2000; e idle e=1@3000",
    );
    for_cases! { (id, flag, notify) in {
        ("viewed", "", true); ("offline", "offline", true); ("archived", "archived", true); ("muted", "", false);
    } {
        let mut t = AttentionTracker::new();
        t.observe(&[row(&format!("{id} running {flag} e=0"))], &vw, 0, notify);
        t.observe(&[row(&format!("{id} idle {flag}"))], &vw, 1_000, notify);
        assert!(t.due(&vw, 60_000).is_empty() && t.observe(&[row(&format!("{id} idle {flag} e=1"))], &vw, 61_000, notify).is_empty());
    }}
    let rows: Vec<_> =
        "viewed idle e=1;waiting idle e=2;unseen idle;seen idle;archived idle archived e=1"
            .split(';')
            .map(row)
            .collect();
    asserts! { early.is_empty(); e0.is_empty(); }
    eqs! {
        (k1, dl1, k2, tr.next_deadline_ms()) => (NKind::Completed, None, NKind::Failed, None);
        (unseen.due(&vw, 4_000 + IDLE_SETTLE_MS).len(), alert.len(), alert[0].kind) => (1, 1, NKind::Approval);
        unread_badge_ids(&rows, &vw, |item| item.id == "unseen").into_iter().collect::<Vec<_>>() => ["unseen", "waiting"];
        unread_badge_ids(&rows, &view(Some("viewed"), false), |_| false).len() => 2;
    }
}
