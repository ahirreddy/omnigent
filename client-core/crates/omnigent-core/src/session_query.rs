//! Session list search, filters and ordering.
//!
//! Port of `NativeLab`'s `SessionQuery.swift`. Pinned sessions come first, in pin order (the web's
//! `orderByPinnedTimestamp`), then the most recently updated; equal timestamps order by id so the list never reshuffles. A session that needs a
//! response stays in the attention filter even when archived.

use std::cmp::Ordering;

use crate::client::pin_order;
use crate::client::sessions::SessionSummary;
use crate::session_attention::{AttentionState, SessionAttention};

/// Which sessions a list shows.
#[derive(Debug, Clone, Copy, Default, PartialEq, Eq, Hash)]
#[cfg_attr(feature = "uniffi", derive(uniffi::Enum))]
pub enum SessionFilter {
    /// Every session that is not archived.
    #[default]
    All,
    /// Working ([`AttentionState::Working`]), not archived.
    Running,
    /// Needs you ([`AttentionState::NeedsYou`]), archived or not.
    NeedsResponse,
    /// Archived.
    Archived,
}

impl SessionFilter {
    /// Every filter, in display order.
    pub const ALL: [Self; 4] = [
        Self::All,
        Self::Running,
        Self::NeedsResponse,
        Self::Archived,
    ];

    /// The filter's display title.
    #[must_use]
    pub const fn title(self) -> &'static str {
        match self {
            Self::All => "All sessions",
            Self::Running => "Running",
            Self::NeedsResponse => "Needs you",
            Self::Archived => "Archived",
        }
    }

    pub(crate) fn includes(self, session: &SessionSummary) -> bool {
        // Harness children open from their parent; they are not independent sidebar sessions.
        if session
            .configuration
            .as_ref()
            .and_then(|config| config.parent_id.as_ref())
            .is_some()
        {
            return false;
        }
        match self {
            Self::All => !session.is_archived,
            Self::Running => {
                !session.is_archived
                    && SessionAttention::of(session, false).state == AttentionState::Working
            }
            Self::NeedsResponse => {
                SessionAttention::of(session, false).state == AttentionState::NeedsYou
            }
            Self::Archived => session.is_archived,
        }
    }
}

/// Folds case and diacritics the way Foundation's `localizedStandardContains` does for the
/// Latin text session titles use: lower case, and accented Latin letters reduced to their base.
pub(crate) fn fold(text: &str) -> String {
    text.chars()
        .flat_map(char::to_lowercase)
        .map(|character| match character {
            'à' | 'á' | 'â' | 'ã' | 'ä' | 'å' | 'ā' => 'a',
            'ç' | 'ć' | 'č' => 'c',
            'è' | 'é' | 'ê' | 'ë' | 'ē' => 'e',
            'ì' | 'í' | 'î' | 'ï' | 'ī' => 'i',
            'ñ' | 'ń' => 'n',
            'ò' | 'ó' | 'ô' | 'õ' | 'ö' | 'ø' | 'ō' => 'o',
            'ù' | 'ú' | 'û' | 'ü' | 'ū' => 'u',
            'ý' | 'ÿ' => 'y',
            'š' => 's',
            'ž' => 'z',
            other => other,
        })
        .collect()
}

pub(crate) fn order(left: &SessionSummary, right: &SessionSummary) -> Ordering {
    right
        .is_pinned
        .cmp(&left.is_pinned)
        .then_with(|| {
            if left.is_pinned && right.is_pinned {
                pin_order::compare(left, right)
            } else {
                Ordering::Equal
            }
        })
        .then_with(|| right.updated_at.cmp(&left.updated_at))
        .then_with(|| left.id.cmp(&right.id))
}

/// The sessions matching `text` (title, preview, workspace or agent; case- and
/// diacritic-insensitive; trimmed) and `filter`, pinned first in pin order, then most recent, then
/// by id.
#[must_use]
pub fn matching(
    sessions: &[SessionSummary],
    text: &str,
    filter: SessionFilter,
) -> Vec<SessionSummary> {
    let query = fold(text.trim());
    let mut result: Vec<SessionSummary> = sessions
        .iter()
        .filter(|session| matches(session, &query, filter))
        .cloned()
        .collect();
    result.sort_by(order);
    result
}

/// Whether `session` passes `filter` and its title, preview, workspace or agent contains `query`,
/// which is already trimmed and folded.
pub(crate) fn matches(session: &SessionSummary, query: &str, filter: SessionFilter) -> bool {
    filter.includes(session)
        && (query.is_empty()
            || [
                &session.title,
                &session.preview,
                &session.workspace,
                &session.agent_name,
            ]
            .iter()
            .any(|field| fold(field).contains(query)))
}

#[cfg(test)]
mod tests {
    use serde_json::{Value, json};

    use super::*;
    use crate::client::sessions::test_support::wire;
    use crate::client::sessions::{SummaryStatus, decode_list_row};

    fn session(id: &str, title: &str, preview: &str, updated_at: i64) -> SessionSummary {
        let mut s = SessionSummary::new(id, title, preview);
        s.updated_at = updated_at;
        s
    }

    fn ids(xs: &[SessionSummary]) -> Vec<&str> {
        xs.iter().map(|s| s.id.as_str()).collect()
    }

    #[test]
    fn search_folding_pins_children_and_tiebreak() {
        let mut child = session("child", "Research", "", 1);
        let cfg = child.configuration.get_or_insert_with(Default::default);
        cfg.parent_id = Some("parent".into());
        for f in SessionFilter::ALL {
            assert_eq!(matching(std::slice::from_ref(&child), "", f), []);
        }
        assert_eq!(
            fold("ÀÇÈÌÑÒÙÝŠŽ àçèìñòùýšž Straße"),
            "aceinouysz aceinouysz straße"
        );

        let mut pin = session("pin", "Café design", "Review", 1);
        (pin.workspace, pin.agent_name, pin.is_pinned) =
            ("Omni / iOS".into(), "Codex".into(), true);
        let rows = [
            session("old", "Notes", "", 2),
            session("new", "Build", "Fix keyboard", 3),
            pin,
        ];
        assert_eq!(
            ids(&matching(&rows, "", SessionFilter::All)),
            ["pin", "new", "old"]
        );
        for q in [" café ", "iOS", "Codex", "review", "cafe"] {
            assert_eq!(ids(&matching(&rows, q, SessionFilter::All)), ["pin"], "{q}");
        }
        assert_eq!(
            ids(&matching(&rows, "keyboard", SessionFilter::All)),
            ["new"]
        );
        assert_eq!(matching(&rows, "unmatched", SessionFilter::All), []);

        let tied: Vec<_> = ["z", "a", "b"]
            .into_iter()
            .map(|id| session(id, id, "", 10))
            .collect();
        assert_eq!(
            ids(&matching(&tied, "", SessionFilter::All)),
            ["a", "b", "z"]
        );
    }

    #[test]
    fn filters_archived_decisions_and_list_rows() {
        use SessionFilter as F;

        let mut archived = session("archive", "Waiting", "", 0);
        archived.status = SummaryStatus::NeedsResponse;
        (archived.pending_requests, archived.is_archived) = (1, true);
        let mut running = session("running", "Busy", "", 0);
        running.status = SummaryStatus::Running;
        let pair = [archived, running];
        for (f, want) in [
            (F::All, "running"),
            (F::Running, "running"),
            (F::NeedsResponse, "archive"),
            (F::Archived, "archive"),
        ] {
            assert_eq!(ids(&matching(&pair, "", f)), [want]);
        }
        assert_eq!(F::ALL.map(F::title)[2], "Needs you");

        let row = |v: Value| {
            decode_list_row(wire(&v, true))
                .unwrap()
                .summary(None)
                .unwrap()
        };
        let rows = [
            row(json!({"id": "turn", "status": "running"})),
            row(json!({"id": "shell", "created_at": 2, "background_work_running": true})),
            row(
                json!({"id": "prompt", "status": "running", "created_at": 3, "blocked_on": "permission prompt"}),
            ),
            row(json!({"id": "done", "created_at": 4, "background_work_running": false})),
        ];
        assert_eq!(ids(&matching(&rows, "", F::Running)), ["shell", "turn"]);
        assert_eq!(ids(&matching(&rows, "", F::NeedsResponse)), ["prompt"]);
    }
}
