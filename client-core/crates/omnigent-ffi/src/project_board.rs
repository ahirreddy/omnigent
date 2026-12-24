//! A project's kanban board: its sessions as cards in five status lanes, with the drag between
//! Unread and Done and each card's reply preview. The rules are `omnigent_core::project_board`.

use std::collections::{BTreeSet, HashMap, HashSet};

use omnigent_core::project_board as core;
pub use omnigent_core::project_board::{BoardCard, BoardColumn, BoardDropAction, BoardLane};
use omnigent_core::sessions::SessionSummary as CoreSummary;

use crate::client::ClientCore;
use crate::errors::CoreError;
use crate::sessions::{ProjectSummary, SessionSummary};

/// `project`'s board from the loaded `sessions`, its lanes left to right.
///
/// Its own unarchived sessions are cards, one per family, kept when a member's title or id
/// contains `query`. `unread_ids` and `draft_ids` are the host's read marks and unsent drafts.
#[must_use]
#[uniffi::export]
pub fn project_board(
    project: ProjectSummary,
    sessions: Vec<SessionSummary>,
    unread_ids: Vec<String>,
    draft_ids: Vec<String>,
    viewer_id: Option<String>,
    query: String,
) -> Vec<BoardColumn> {
    let unread: HashSet<String> = unread_ids.into_iter().collect();
    let drafts: HashSet<String> = draft_ids.into_iter().collect();
    let summaries: Vec<CoreSummary> = sessions.iter().map(Into::into).collect();
    let rows = core::board_sessions(&project, &summaries, viewer_id.as_deref());
    let columns = core::board_columns(&rows, |session| {
        core::lane_of(
            session,
            unread.contains(&session.id),
            drafts.contains(&session.id),
        )
    });
    let by_id: HashMap<&str, &CoreSummary> = rows
        .iter()
        .map(|session| (session.id.as_str(), *session))
        .collect();
    core::filter_columns(columns, &query, |id| {
        by_id.get(id).map(|row| (*row).clone())
    })
}

/// A lane's title ("Needs attention").
#[must_use]
#[uniffi::export]
pub fn board_lane_title(lane: BoardLane) -> String {
    lane.title().to_owned()
}

/// The sessions whose read state `action` on `card` changes; `unread_ids` are the host's marks.
#[must_use]
#[uniffi::export]
pub fn board_read_marks(
    card: BoardCard,
    action: BoardDropAction,
    unread_ids: Vec<String>,
) -> Vec<String> {
    let unread: HashSet<String> = unread_ids.into_iter().collect();
    core::read_marks(&card, action, |id| unread.contains(id))
}

/// The sessions among `sessions` that just joined the board: not in `known_ids` and created
/// within a minute of `now` (Unix seconds).
#[must_use]
#[uniffi::export]
pub fn board_arrivals(
    sessions: Vec<SessionSummary>,
    known_ids: Vec<String>,
    now: i64,
) -> Vec<String> {
    let known: BTreeSet<String> = known_ids.into_iter().collect();
    let summaries: Vec<CoreSummary> = sessions.iter().map(Into::into).collect();
    core::arrivals(&summaries, &known, now)
}

/// The lane a phone opens on: the first with cards, else the first.
#[must_use]
#[uniffi::export]
pub fn board_opening_lane(columns: Vec<BoardColumn>) -> BoardLane {
    core::opening_lane(&columns)
}

#[uniffi::export]
impl ClientCore {
    /// The opening sentences of `session_id`'s last agent reply, as plain prose, for its board
    /// card; `None` when its newest items hold no reply.
    ///
    /// # Errors
    ///
    /// [`CoreError::Session`]: the history read's errors.
    pub async fn board_reply_preview(
        &self,
        session_id: String,
    ) -> Result<Option<String>, CoreError> {
        let reply = self
            .sessions()
            .last_reply(&session_id)
            .await
            .map_err(CoreError::from)?;
        Ok(reply
            .map(|text| core::leading_sentences(&text, core::REPLY_PREVIEW_SENTENCES))
            .filter(|preview| !preview.is_empty()))
    }
}
