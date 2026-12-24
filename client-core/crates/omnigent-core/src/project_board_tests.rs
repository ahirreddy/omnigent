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
    let f = SessionFamily {
        id: "family".into(),
        representative_id: Some("parent".into()),
        representative_title: None,
        pinned: false,
        pinned_at: None,
    };
    SessionSummary {
        family: Some(f),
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
#[allow(clippy::too_many_lines, reason = "consolidated table-driven test")]
fn family_cards_lanes_drop_actions_and_read_marks() {
    use BoardLane::{Done, Draft, NeedsAttention, Unread, Working};
    let rows = [
        row("done_a", 1),
        in_family("parent", 2),
        row("unread", 3),
        in_family("nested", 4),
        row("done_b", 5),
    ];
    let refs: Vec<&SessionSummary> = rows.iter().collect();
    let lanes = BTreeMap::from([
        ("done_a", Done),
        ("parent", Done),
        ("unread", Unread),
        ("nested", NeedsAttention),
        ("done_b", Done),
    ]);
    let cols = board_columns(&refs, |s| lanes[s.id.as_str()]);
    assert_eq!(
        cols.iter().map(|c| c.lane).collect::<Vec<_>>(),
        BoardLane::ALL
    );
    assert_eq!(member_ids(&cols, NeedsAttention), [["parent", "nested"]]);
    assert_eq!(member_ids(&cols, Unread), [["unread"]]);
    assert_eq!(member_ids(&cols, Done), [["done_a"], ["done_b"]]);
    assert_eq!(opening_lane(&cols), NeedsAttention);
    assert_eq!(opening_lane(&board_columns(&[], |_| Done)), Draft);

    let fam = [
        in_family("old", 1),
        in_family("new", 9),
        in_family("parent", 5),
    ];
    let fam_refs: Vec<&SessionSummary> = fam.iter().collect();
    let fam_cols = board_columns(&fam_refs, |_| Done);
    assert_eq!(member_ids(&fam_cols, Done), [["parent", "new", "old"]]);

    for (tag, unread, draft, want) in [
        ("idle", false, false, Done),
        ("idle", false, true, Draft),
        ("idle", true, true, Unread),
        ("run", true, true, Working),
        ("bg", false, false, Working),
        ("req", true, false, NeedsAttention),
        ("fail", false, false, NeedsAttention),
        ("block", false, false, NeedsAttention),
    ] {
        let mut s = row(tag, 1);
        match tag {
            "run" => s.status = SummaryStatus::Running,
            "bg" => s.background_work_running = true,
            "req" => {
                s.status = SummaryStatus::NeedsResponse;
                s.pending_requests = 1;
            }
            "fail" => s.failure_message = Some("boom".into()),
            "block" => {
                s.status = SummaryStatus::NeedsResponse;
                s.blocked_on = Some("prompt".into());
            }
            _ => {}
        }
        assert_eq!(lane_of(&s, unread, draft), want, "{tag}");
    }
    for (from, to, want) in [
        (Unread, Done, Some(BoardDropAction::MarkRead)),
        (Done, Unread, Some(BoardDropAction::MarkUnread)),
        (Unread, Working, None),
        (NeedsAttention, Done, None),
    ] {
        assert_eq!(drop_action(from, to), want);
    }
    let members = ["parent", "nested", "other"].map(str::to_owned).to_vec();
    let card = BoardCard {
        session_id: "parent".into(),
        member_ids: members,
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
#[allow(clippy::too_many_lines, reason = "consolidated table-driven test")]
fn board_selection_filtering_arrivals_and_previews() {
    let filed = |id: &str, updated_at: i64| {
        let mut s = SessionSummary::new(id, id, "");
        (s.project_id, s.owner, s.updated_at) =
            (Some("p1".into()), Some("viewer".into()), updated_at);
        s
    };
    let mut labelled = filed("labelled", 5);
    (labelled.project_label, labelled.project_id) = (Some("Docs".into()), None);
    let mut archived = filed("archived", 9);
    archived.is_archived = true;
    let mut team = filed("teammates", 8);
    team.owner = Some("teammate".into());
    let mut other = filed("elsewhere", 7);
    other.project_id = Some("p2".into());
    let sessions = [
        filed("older", 1),
        labelled,
        archived,
        team,
        other,
        filed("newer", 3),
        filed("older", 1),
    ];
    let proj = ProjectSummary {
        id: Some("p1".into()),
        name: "Docs".into(),
        icon: None,
        muted: false,
    };
    let picked: Vec<_> = board_sessions(&proj, &sessions, Some("viewer"))
        .into_iter()
        .map(|r| r.id.clone())
        .collect();
    assert_eq!(picked, ["labelled", "newer", "older"]);

    let map = BTreeMap::from([
        ("a", SessionSummary::new("a", "Fix login bug", "")),
        ("b", SessionSummary::new("b", "Refactor", "")),
        ("c", SessionSummary::new("c", "Add LOGIN test", "")),
        ("conv_9", SessionSummary::new("conv_9", "Untitled", "")),
    ]);
    let card = |ids: &[&str]| BoardCard {
        session_id: ids[0].into(),
        member_ids: ids.iter().map(|s| (*s).into()).collect(),
        lane: BoardLane::Done,
    };
    let heads = |q: &str| {
        let col = BoardColumn {
            lane: BoardLane::Done,
            cards: vec![card(&["a"]), card(&["b", "c"]), card(&["conv_9"])],
        };
        let out = filter_columns(vec![col], q, |id| map.get(id).cloned());
        out[0]
            .cards
            .iter()
            .map(|c| c.session_id.clone())
            .collect::<Vec<_>>()
    };
    assert_eq!(heads("  login "), ["a", "b"]);
    assert_eq!(heads("CONV_"), ["conv_9"]);

    let known = BTreeSet::from(["seen".to_owned()]);
    assert_eq!(
        arrivals(
            &[row("seen", 990), row("new", 990), row("old", 100)],
            &known,
            1_000
        ),
        ["new"]
    );

    let md = "## Summary\nI reviewed **three** items. Renews on `May 2`! Unused.\n```ts\nconst x = 1.\n```";
    assert_eq!(
        leading_sentences(md, 2),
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
