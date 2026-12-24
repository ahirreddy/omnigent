//! The Canvas page: the caller's sessions as cards on one board per project plus Main. The
//! rules are `omnigent_core::canvas`.

use std::collections::{BTreeMap, HashMap};
use std::sync::Arc;

use omnigent_core::canvas as core;
pub use omnigent_core::canvas::{CanvasPosition, snap as snap_canvas_position};
use omnigent_core::sessions::SessionSummary as CoreSummary;

use crate::client::ClientCore;
use crate::errors::CoreError;
use crate::sessions::{ProjectSummary, SessionSummary};

fn core_inputs(
    sessions: &[SessionSummary],
    projects: Vec<ProjectSummary>,
    saved: HashMap<String, CanvasPosition>,
) -> (
    Vec<CoreSummary>,
    Vec<ProjectSummary>,
    BTreeMap<String, CanvasPosition>,
) {
    (
        sessions.iter().map(Into::into).collect(),
        projects,
        saved.into_iter().collect(),
    )
}

fn positions(map: BTreeMap<String, CanvasPosition>) -> HashMap<String, CanvasPosition> {
    map.into_iter().collect()
}

/// The board of sessions outside any project.
#[must_use]
#[uniffi::export]
pub fn main_canvas_id() -> String {
    core::MAIN_CANVAS_ID.to_owned()
}

/// A project's board id.
#[must_use]
#[uniffi::export]
pub fn project_canvas_id(project: ProjectSummary) -> String {
    core::project_canvas_id(&project)
}

/// The board `session` is on: its project's, else Main.
#[must_use]
#[uniffi::export]
pub fn canvas_id_for(
    session: SessionSummary,
    projects: Vec<ProjectSummary>,
    viewer_id: Option<String>,
) -> String {
    core::canvas_id_for(&(&session).into(), &projects, viewer_id.as_deref())
}

/// Whether the Canvas shows `session`: the viewer's own, top-level and not archived.
#[must_use]
#[uniffi::export]
pub fn is_canvas_session(session: SessionSummary, viewer_id: Option<String>) -> bool {
    core::is_canvas_session(&(&session).into(), viewer_id.as_deref())
}

/// Every card's position: saved spots for live sessions, the rest on each board's grid.
#[allow(
    clippy::implicit_hasher,
    reason = "UniFFI maps records to HashMap with the default hasher"
)]
#[must_use]
#[uniffi::export]
pub fn canvas_positions(
    sessions: Vec<SessionSummary>,
    projects: Vec<ProjectSummary>,
    saved: HashMap<String, CanvasPosition>,
    viewer_id: Option<String>,
) -> HashMap<String, CanvasPosition> {
    let (sessions, projects, saved) = core_inputs(&sessions, projects, saved);
    positions(core::merge_canvas_positions(
        &sessions,
        &projects,
        &saved,
        viewer_id.as_deref(),
    ))
}

/// `saved` with `canvas_id`'s cards laid out afresh ("Reset layout").
#[allow(
    clippy::implicit_hasher,
    reason = "UniFFI maps records to HashMap with the default hasher"
)]
#[must_use]
#[uniffi::export]
pub fn reset_canvas_positions(
    sessions: Vec<SessionSummary>,
    projects: Vec<ProjectSummary>,
    saved: HashMap<String, CanvasPosition>,
    viewer_id: Option<String>,
    canvas_id: String,
) -> HashMap<String, CanvasPosition> {
    let (sessions, projects, saved) = core_inputs(&sessions, projects, saved);
    positions(core::reset_canvas_positions(
        &sessions,
        &projects,
        &saved,
        viewer_id.as_deref(),
        &canvas_id,
    ))
}

/// Preview rows available before the next Canvas page arrives.
#[uniffi::export(with_foreign)]
pub trait CanvasPageListener: Send + Sync {
    /// The accumulated visible rows in server order.
    fn on_page(&self, sessions: Vec<SessionSummary>);
}

#[uniffi::export]
impl ClientCore {
    /// Reads the full board and reports intermediate pages while loading.
    ///
    /// # Errors
    ///
    /// Returns the same errors as [`Self::canvas_sessions`].
    pub async fn canvas_sessions_with_progress(
        &self,
        viewer_id: Option<String>,
        listener: Arc<dyn CanvasPageListener>,
    ) -> Result<Vec<SessionSummary>, CoreError> {
        self.sessions()
            .canvas_sessions_with_progress(viewer_id.as_deref(), |rows| {
                listener.on_page(rows.iter().cloned().map(Into::into).collect());
            })
            .await
            .map(|sessions| sessions.into_iter().map(Into::into).collect())
            .map_err(CoreError::from)
    }

    /// The Canvas's sessions: `viewer_id`'s own top-level, unarchived sessions, newest first.
    ///
    /// # Errors
    ///
    /// [`CoreError::Session`]: `InvalidPagination`; the read errors; `MalformedResponse`.
    pub async fn canvas_sessions(
        &self,
        viewer_id: Option<String>,
    ) -> Result<Vec<SessionSummary>, CoreError> {
        self.sessions()
            .canvas_sessions(viewer_id.as_deref())
            .await
            .map(|sessions| sessions.into_iter().map(Into::into).collect())
            .map_err(CoreError::from)
    }
}
