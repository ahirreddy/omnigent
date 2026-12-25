//! Ported from the web's `projectHome/projectKanban.test.ts` and `leadingSentences` tests.

use super::*;
use crate::{
    client::sessions::SummaryStatus,
    session_families::SessionFamily,
    testing::{eqs, for_cases},
};
use std::collections::{BTreeMap, BTreeSet};
fn row(id: &str, created_at: i64) -> SessionSummary {
    SessionSummary {
        created_at,
        updated_at: created_at,
        ..SessionSummary::new(id, id, "")
    }
}
fn in_family(id: &str, created_at: i64) -> SessionSummary {
    SessionSummary {
        family: Some(SessionFamily {
            id: "family".into(),
            representative_id: Some("parent".into()),
            representative_title: None,
            pinned: false,
            pinned_at: None,
        }),
        ..row(id, created_at)
    }
}
fn member_ids(columns: &[BoardColumn], lane: BoardLane) -> Vec<Vec<String>> {
    columns
        .iter()
        .find(|c| c.lane == lane)
        .map(|c| c.cards.iter().map(|card| card.member_ids.clone()).collect())
        .unwrap_or_default()
}

#[test]
fn family_cards_lanes_drop_actions_and_read_marks() {
    use BoardLane::{Done, Draft, NeedsAttention, Unread, Working};
    let rows = [
        row("done_a", 1),
        in_family("parent", 2),
        row("unread", 3),
        in_family("nested", 4),
    ];
    let lanes = BTreeMap::from([
        ("done_a", Done),
        ("parent", Done),
        ("unread", Unread),
        ("nested", NeedsAttention),
    ]);
    let cols = board_columns(&rows.iter().collect::<Vec<_>>(), |s| lanes[s.id.as_str()]);
    for_cases! { (tag, unread, draft, want) in {
        ("idle", false, true, Draft); ("idle", true, true, Unread); ("run", true, true, Working);
        ("req", true, false, NeedsAttention); ("fail", false, false, NeedsAttention);
    } {
        let mut s = row(tag, 1);
        match tag {
            "run" => s.status = SummaryStatus::Running,
            "req" => { s.status = SummaryStatus::NeedsResponse; s.pending_requests = 1; }
            "fail" => s.failure_message = Some("boom".into()),
            _ => {}
        }
        assert_eq!(lane_of(&s, unread, draft), want, "{tag}");
    } }
    let card = BoardCard {
        session_id: "parent".into(),
        member_ids: ["parent", "nested", "other"].map(str::to_owned).to_vec(),
        lane: Unread,
    };
    eqs! {
        (member_ids(&cols, NeedsAttention), member_ids(&cols, Unread)) => (vec![vec!["parent".into(), "nested".into()]], vec![vec!["unread".into()]]);
        (opening_lane(&cols), opening_lane(&board_columns(&[], |_| Done))) => (NeedsAttention, Draft);
        (drop_action(Unread, Done), drop_action(Done, Unread), drop_action(Unread, Working)) => (Some(BoardDropAction::MarkRead), Some(BoardDropAction::MarkUnread), None);
        read_marks(&card, BoardDropAction::MarkRead, |id| id != "parent") => ["nested", "other"];
        read_marks(&card, BoardDropAction::MarkUnread, |id| id != "parent") => ["parent"];
    }
}

#[test]
fn board_selection_filtering_arrivals_and_previews() {
    let filed = |id: &str, updated_at: i64| {
        let mut s = SessionSummary::new(id, id, "");
        (s.project_id, s.owner, s.updated_at) =
            (Some("p1".into()), Some("viewer".into()), updated_at);
        s
    };
    let (mut labelled, mut archived, mut team) = (
        filed("labelled", 5),
        filed("archived", 9),
        filed("teammates", 8),
    );
    (
        labelled.project_label,
        labelled.project_id,
        archived.is_archived,
        team.owner,
    ) = (Some("Docs".into()), None, true, Some("teammate".into()));
    let sessions = [
        filed("older", 1),
        labelled,
        archived,
        team,
        filed("newer", 3),
        filed("older", 1),
    ];
    let proj = ProjectSummary {
        id: Some("p1".into()),
        name: "Docs".into(),
        icon: None,
        muted: false,
    };
    let map = BTreeMap::from([
        ("a", SessionSummary::new("a", "Fix login bug", "")),
        ("b", SessionSummary::new("b", "Refactor", "")),
        ("c", SessionSummary::new("c", "Add LOGIN test", "")),
    ]);
    let card = |ids: &[&str]| BoardCard {
        session_id: ids[0].into(),
        member_ids: ids.iter().map(|s| (*s).into()).collect(),
        lane: BoardLane::Done,
    };
    let out = filter_columns(
        vec![BoardColumn {
            lane: BoardLane::Done,
            cards: vec![card(&["a"]), card(&["b", "c"])],
        }],
        "  login ",
        |id| map.get(id).cloned(),
    );
    let md = "## Summary\nI reviewed **three** items. Renews on `May 2`! Unused.\n```ts\nconst x = 1.\n```";
    eqs! {
        board_sessions(&proj, &sessions, Some("viewer")).into_iter().map(|r| r.id.clone()).collect::<Vec<_>>() => ["labelled", "newer", "older"];
        out[0].cards.iter().map(|c| c.session_id.as_str()).collect::<Vec<_>>() => ["a", "b"];
        arrivals(&[row("seen", 990), row("new", 990), row("old", 100)], &BTreeSet::from(["seen".to_owned()]), 1_000) => ["new"];
        leading_sentences(md, 2) => "I reviewed three items. Renews on May 2!";
        leading_sentences("Version 3.5 shipped (finally). Next up.", 1) => "Version 3.5 shipped (finally).";
        leading_sentences("完了。次へ", 1) => "完了。";
    }
}
