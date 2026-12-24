//! Ported from the web's `projectHome/projectKanban.test.ts` and `leadingSentences` tests.

use std::collections::{BTreeMap, BTreeSet};

use super::*;
use crate::client::sessions::SummaryStatus;
use crate::session_families::SessionFamily;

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
fn family_cards_group_by_urgency_with_representative_first() {
    let rows = [
        row("done_a", 1),
        in_family("parent", 2),
        row("unread", 3),
        in_family("nested", 4),
        row("done_b", 5),
    ];
    let refs: Vec<&SessionSummary> = rows.iter().collect();
    let lanes = BTreeMap::from([
        ("done_a", BoardLane::Done),
        ("parent", BoardLane::Done),
        ("unread", BoardLane::Unread),
        ("nested", BoardLane::NeedsAttention),
        ("done_b", BoardLane::Done),
    ]);
    let columns = board_columns(&refs, |s| lanes[s.id.as_str()]);
    assert_eq!(
        columns.iter().map(|c| c.lane).collect::<Vec<_>>(),
        BoardLane::ALL
    );
    assert_eq!(
        member_ids(&columns, BoardLane::NeedsAttention),
        [["parent", "nested"]]
    );
    assert_eq!(member_ids(&columns, BoardLane::Unread), [["unread"]]);
    assert_eq!(
        member_ids(&columns, BoardLane::Done),
        [["done_a"], ["done_b"]]
    );
    assert_eq!(opening_lane(&columns), BoardLane::NeedsAttention);
    assert_eq!(
        opening_lane(&board_columns(&[], |_| BoardLane::Done)),
        BoardLane::Draft
    );

    let fam = [
        in_family("old", 1),
        in_family("new", 9),
        in_family("parent", 5),
    ];
    let fam_refs: Vec<&SessionSummary> = fam.iter().collect();
    assert_eq!(
        member_ids(
            &board_columns(&fam_refs, |_| BoardLane::Done),
            BoardLane::Done
        ),
        [["parent", "new", "old"]]
    );
}

#[test]
fn lane_classification_drop_actions_and_read_marks() {
    use BoardLane::{Done, Draft, NeedsAttention, Unread, Working};
    let idle = row("a", 1);
    assert_eq!(lane_of(&idle, false, false), Done);
    assert_eq!(lane_of(&idle, false, true), Draft);
    assert_eq!(lane_of(&idle, true, true), Unread);
    assert_eq!(
        lane_of(
            &SessionSummary {
                status: SummaryStatus::Running,
                ..row("b", 1)
            },
            true,
            true
        ),
        Working
    );
    assert_eq!(
        lane_of(
            &SessionSummary {
                background_work_running: true,
                ..row("c", 1)
            },
            false,
            false
        ),
        Working
    );
    assert_eq!(
        lane_of(
            &SessionSummary {
                status: SummaryStatus::NeedsResponse,
                pending_requests: 1,
                ..row("d", 1)
            },
            true,
            false
        ),
        NeedsAttention
    );
    assert_eq!(
        lane_of(
            &SessionSummary {
                failure_message: Some("boom".into()),
                ..row("e", 1)
            },
            false,
            false
        ),
        NeedsAttention
    );
    assert_eq!(
        lane_of(
            &SessionSummary {
                status: SummaryStatus::NeedsResponse,
                blocked_on: Some("prompt".into()),
                ..row("f", 1)
            },
            false,
            false
        ),
        NeedsAttention
    );

    assert_eq!(drop_action(Unread, Done), Some(BoardDropAction::MarkRead));
    assert_eq!(drop_action(Done, Unread), Some(BoardDropAction::MarkUnread));
    assert_eq!(drop_action(Unread, Working), None);
    assert_eq!(drop_action(NeedsAttention, Done), None);

    let card = BoardCard {
        session_id: "parent".into(),
        member_ids: vec!["parent".into(), "nested".into(), "other".into()],
        lane: Unread,
    };
    assert_eq!(
        read_marks(&card, BoardDropAction::MarkRead, |id| id != "parent"),
        ["nested", "other"]
    );
    assert_eq!(
        read_marks(&card, BoardDropAction::MarkUnread, |id| id != "parent"),
        ["parent"]
    );
}

#[test]
#[allow(clippy::too_many_lines, reason = "consolidated scenario test")]
fn board_selection_filtering_arrivals_and_markdown_previews() {
    let filed = |id: &str, updated_at: i64| SessionSummary {
        project_id: Some("p1".into()),
        owner: Some("viewer".into()),
        updated_at,
        ..SessionSummary::new(id, id, "")
    };
    let sessions = [
        filed("older", 1),
        SessionSummary {
            project_label: Some("Docs".into()),
            project_id: None,
            ..filed("labelled", 5)
        },
        SessionSummary {
            is_archived: true,
            ..filed("archived", 9)
        },
        SessionSummary {
            owner: Some("teammate".into()),
            ..filed("teammates", 8)
        },
        SessionSummary {
            project_id: Some("p2".into()),
            ..filed("elsewhere", 7)
        },
        filed("newer", 3),
        filed("older", 1),
    ];
    let project = ProjectSummary {
        id: Some("p1".into()),
        name: "Docs".into(),
        icon: None,
        muted: false,
    };
    assert_eq!(
        board_sessions(&project, &sessions, Some("viewer"))
            .into_iter()
            .map(|r| r.id.clone())
            .collect::<Vec<_>>(),
        ["labelled", "newer", "older"]
    );

    let map = BTreeMap::from([
        ("a", SessionSummary::new("a", "Fix login bug", "")),
        ("b", SessionSummary::new("b", "Refactor", "")),
        ("c", SessionSummary::new("c", "Add LOGIN test", "")),
        ("conv_9", SessionSummary::new("conv_9", "Untitled", "")),
    ]);
    let card = |ids: &[&str]| BoardCard {
        session_id: ids[0].to_owned(),
        member_ids: ids.iter().map(|s| (*s).to_owned()).collect(),
        lane: BoardLane::Done,
    };
    let cols = || {
        vec![BoardColumn {
            lane: BoardLane::Done,
            cards: vec![card(&["a"]), card(&["b", "c"]), card(&["conv_9"])],
        }]
    };
    let heads = |c: Vec<BoardColumn>| {
        c[0].cards
            .iter()
            .map(|card| card.session_id.clone())
            .collect::<Vec<_>>()
    };
    assert_eq!(
        heads(filter_columns(cols(), "  login ", |id| map
            .get(id)
            .cloned())),
        ["a", "b"]
    );
    assert_eq!(
        heads(filter_columns(cols(), "CONV_", |id| map.get(id).cloned())),
        ["conv_9"]
    );

    let known = BTreeSet::from(["seen".to_owned()]);
    assert_eq!(
        arrivals(
            &[row("seen", 990), row("new", 990), row("old", 100)],
            &known,
            1_000
        ),
        ["new"]
    );

    let text = "## Summary\nI reviewed **three** items. Renews on `May 2`! Unused.\n```ts\nconst x = 1.\n```";
    assert_eq!(
        leading_sentences(text, 2),
        "I reviewed three items. Renews on May 2!"
    );
    assert_eq!(
        leading_sentences("> Quoted. 1) Numbered e.g. here. Third.", 2),
        "Quoted. 1) Numbered e.g. here."
    );
    assert_eq!(
        leading_sentences("Version 3.5 shipped (finally). Next up.", 1),
        "Version 3.5 shipped (finally)."
    );
    assert_eq!(leading_sentences("完了。次へ", 1), "完了。");
}
