//! Which sessions have activity the caller has not seen, and the `mark seen` write.
//!
//! The server keeps a per-viewer read state: list and update rows carry `viewer_last_seen` (Unix
//! seconds, `null` when never seen) and `viewer_unread` (an explicit "marked unread"), and
//! `PUT /v1/sessions/{id}/read-state` with `{last_seen, unread}` sets it (`204`). The rules match
//! the web's `useUnseenConversations`:
//! - A session is **unseen** when it is not running and its `updated_at` is past the baseline:
//!   the newest of the server's `viewer_last_seen`, this device's own marks, and, when neither
//!   exists, the `updated_at` it had when this device first saw it ("read as of first sight", so
//!   a server that lost its state never lights up every row).
//! - It is **unread** when unseen or explicitly marked unread.
//! - **Mark seen** applies to an unread session and sets the baseline to the later of now and
//!   `updated_at`. While the user only keeps looking ([`SeenReason::Viewing`]) an explicit unread
//!   stays; opening the session ([`SeenReason::Opened`]) clears it.
//!
//! The write is [`crate::ClientCore::put_read_state`].
//!
//! **A muted session is never unread** for the caller: no dot, badge or Unread entry. It can still
//! be marked seen (so unmuting doesn't light up what was read meanwhile), but not marked unread.
//!
//! **The server is authoritative.** Its baseline always counts, and its explicit flag wins once
//! this device's last mark is settled: the server reported it back, or the write succeeded
//! ([`ReadState::mark_written`]) and a later row arrived. Until then (the write is in flight,
//! failed, or the row came from before it) the mark stands. Device-local marks are only a
//! fallback for older servers, which receive no write, and for a server that lost its state.
//! The host can save these marks per account and restore them before observing rows.

use std::collections::{BTreeMap, BTreeSet};

use crate::client::projects::ProjectSummary;
use crate::client::sessions::{SessionSummary, SummaryStatus};

/// Why a session is being marked seen.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum SeenReason {
    /// The user opened it: reading it clears an explicit unread.
    Opened,
    /// It stays open and focused while it changes, or focus returned to it: an explicit unread
    /// stays.
    Viewing,
}

/// The `PUT /v1/sessions/{id}/read-state` body for one session.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct ReadMark {
    /// The session.
    pub session_id: String,
    /// The new baseline, Unix seconds.
    pub last_seen: i64,
    /// The explicit unread flag to store.
    pub unread: bool,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, serde::Serialize, serde::Deserialize)]
enum Delivery {
    /// No write was attempted because this server had no viewer read state.
    Local,
    /// A write is in flight, failed, or could not be sent while offline.
    Pending,
    Written,
    /// A live viewer row settled this write. Later cached rows are authoritative too.
    Observed,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, serde::Serialize, serde::Deserialize)]
struct Pending {
    last_seen: i64,
    /// The explicit unread flag the mark stores.
    unread: bool,
    delivery: Delivery,
}

/// The device's last deliberate change, with its seen baseline and delivery status.
#[derive(Debug, Clone, Copy, PartialEq, Eq, serde::Serialize, serde::Deserialize)]
pub struct DeviceReadMark {
    baseline: Option<i64>,
    pending: Pending,
}

impl DeviceReadMark {
    /// A receipt can settle only the exact intent still stored for this session.
    pub const fn confirm(&mut self, mark: &ReadMark, observed: bool) -> bool {
        if self.pending.last_seen != mark.last_seen || self.pending.unread != mark.unread {
            return false;
        }
        match (self.pending.delivery, observed) {
            (Delivery::Observed, _) | (Delivery::Written, false) => false,
            _ => {
                self.pending.delivery = if observed {
                    Delivery::Observed
                } else {
                    Delivery::Written
                };
                true
            }
        }
    }
}

#[derive(Debug, Clone, Copy, Default, PartialEq, Eq)]
struct Mute {
    session: bool,
    project: bool,
}

#[derive(Debug, Clone, Default, PartialEq, Eq)]
struct Entry {
    updated_at: i64,
    running: bool,
    /// The server's report, when a row carried one.
    server_last_seen: Option<i64>,
    server_unread: bool,
    /// This device's newest mark.
    local_mark: Option<i64>,
    /// The last mark until the server settles it.
    pending: Option<Pending>,
    /// `updated_at` at first sight, when no baseline existed anywhere.
    first_sight: Option<i64>,
    mute: Mute,
    /// A filing can outlive the current page and needs rechecking when a project changes.
    owner: Option<String>,
    project_id: Option<String>,
    project_label: Option<String>,
}

impl Entry {
    const fn is_muted(&self) -> bool {
        self.mute.session || self.mute.project
    }

    fn baseline(&self) -> Option<i64> {
        [self.server_last_seen, self.local_mark, self.first_sight]
            .into_iter()
            .flatten()
            .max()
    }

    /// The server's explicit unread, unless this device's mark is not settled yet: then the
    /// mark's.
    const fn explicitly_unread(&self) -> bool {
        match self.pending {
            Some(pending) => pending.unread,
            None => self.server_unread,
        }
    }

    /// Unread as the read state alone has it, muted or not.
    fn is_unread(&self) -> bool {
        unseen(
            self.explicitly_unread(),
            self.running,
            self.updated_at,
            self.baseline(),
        )
    }

    /// Unread as the caller sees it: never while muted.
    fn shows_unread(&self) -> bool {
        !self.is_muted() && self.is_unread()
    }
}

fn unseen(explicit: bool, running: bool, updated_at: i64, baseline: Option<i64>) -> bool {
    explicit || (!running && baseline.is_some_and(|seen| updated_at > seen))
}

/// Whether a search result reports activity unseen by its viewer, before project or session mutes.
#[must_use]
pub fn reported_unseen(summary: &SessionSummary) -> bool {
    summary.viewer_read.is_some_and(|read| {
        unseen(
            read.unread,
            summary.status == SummaryStatus::Running,
            summary.updated_at,
            read.last_seen,
        )
    })
}

/// The read state of every known session on one connection.
#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct ReadState {
    sessions: BTreeMap<String, Entry>,
    restored: BTreeMap<String, DeviceReadMark>,
    server_tracks_reads: bool,
    muted_projects: Vec<ProjectSummary>,
    viewer_id: Option<String>,
}

impl ReadState {
    /// An empty state.
    #[must_use]
    pub fn new() -> Self {
        Self::default()
    }

    /// Restores a scoped fallback. Unlisted sessions never publish badges just because they were saved.
    pub fn restore_marks(&mut self, marks: BTreeMap<String, DeviceReadMark>) {
        self.restored = marks;
    }

    fn entry(&mut self, id: &str) -> &mut Entry {
        let entry = self.sessions.entry(id.to_owned()).or_default();
        if let Some(saved) = self.restored.remove(id) {
            entry.local_mark = saved.baseline;
            entry.pending = Some(saved.pending);
        }
        entry
    }

    /// The new device mark to save after marking a session read or unread.
    #[must_use]
    pub fn device_mark(&self, id: &str) -> Option<DeviceReadMark> {
        let entry = self.sessions.get(id)?;
        Some(DeviceReadMark {
            baseline: entry.local_mark,
            pending: entry.pending?,
        })
    }

    /// Records the latest summary of a session.
    pub fn observe(&mut self, summary: &SessionSummary) {
        self.observe_row(summary, true);
    }

    /// Records a live or cached summary; only live read state can settle a device write.
    pub fn observe_row(&mut self, summary: &SessionSummary, live: bool) -> Option<ReadMark> {
        let mut receipt = None;
        let project_muted = self.mutes_filing(
            summary.owner.as_deref(),
            summary.project_id.as_deref(),
            summary.project_label.as_deref(),
        );
        self.server_tracks_reads |= live && summary.viewer_read.is_some();
        let entry = self.entry(&summary.id);
        entry.mute.project = project_muted;
        entry.owner.clone_from(&summary.owner);
        entry.project_id.clone_from(&summary.project_id);
        entry.project_label.clone_from(&summary.project_label);
        entry.updated_at = summary.updated_at;
        entry.running = summary.status == SummaryStatus::Running;
        entry.mute.session = summary.is_muted;
        if let Some(read) = summary.viewer_read {
            entry.server_last_seen = read.last_seen;
            entry.server_unread = read.unread;
            if let Some(pending) = entry.pending {
                let matches =
                    read.last_seen == Some(pending.last_seen) && read.unread == pending.unread;
                if live && (matches || pending.delivery != Delivery::Pending) {
                    if pending.delivery != Delivery::Observed {
                        receipt = Some(ReadMark {
                            session_id: summary.id.clone(),
                            last_seen: pending.last_seen,
                            unread: pending.unread,
                        });
                    }
                    entry.pending = None;
                } else if pending.delivery == Delivery::Observed {
                    entry.pending = None;
                }
            }
        }
        if entry.baseline().is_none() {
            entry.first_sight = Some(summary.updated_at);
        }
        receipt
    }

    /// Applies the viewer's saved project mutes to current and future sessions.
    pub fn set_projects(&mut self, projects: &[ProjectSummary], viewer_id: Option<&str>) {
        let muted: Vec<_> = projects
            .iter()
            .filter(|project| project.muted && project.id.is_some())
            .cloned()
            .collect();
        if muted == self.muted_projects && viewer_id == self.viewer_id.as_deref() {
            return;
        }
        self.viewer_id = viewer_id.map(str::to_owned);
        self.muted_projects = muted;
        for entry in self.sessions.values_mut() {
            entry.mute.project = self.muted_projects.iter().any(|project| {
                project.contains_filing(
                    entry.owner.as_deref(),
                    entry.project_id.as_deref(),
                    entry.project_label.as_deref(),
                    viewer_id,
                )
            });
        }
    }

    /// Whether a wire row's filing is muted before its full summary arrives.
    #[must_use]
    pub fn mutes_filing(
        &self,
        owner: Option<&str>,
        project_id: Option<&str>,
        label: Option<&str>,
    ) -> bool {
        self.muted_projects.iter().any(|project| {
            project.contains_filing(owner, project_id, label, self.viewer_id.as_deref())
        })
    }

    /// Forgets sessions that were deleted or lost access.
    pub fn remove(&mut self, ids: &[String]) {
        for id in ids {
            self.sessions.remove(id);
            self.restored.remove(id);
        }
    }

    /// Forgets everything (sign-out or another server).
    pub fn clear(&mut self) {
        *self = Self::default();
    }

    /// Whether any row reported the server's read state, so marks should be written to it.
    #[must_use]
    pub const fn server_tracks_reads(&self) -> bool {
        self.server_tracks_reads
    }

    /// Whether `session_id` has activity the caller has not seen (false for an unknown or muted
    /// session).
    #[must_use]
    pub fn is_unread(&self, session_id: &str) -> bool {
        self.sessions
            .get(session_id)
            .is_some_and(Entry::shows_unread)
    }

    /// Whether the caller muted `session_id`, as its latest summary says.
    #[must_use]
    pub fn is_muted(&self, session_id: &str) -> bool {
        self.sessions.get(session_id).is_some_and(Entry::is_muted)
    }

    /// Every unread session, muted ones left out.
    #[must_use]
    pub fn unread_ids(&self) -> BTreeSet<String> {
        self.sessions
            .iter()
            .filter(|(_, entry)| entry.shows_unread())
            .map(|(id, _)| id.clone())
            .collect()
    }

    /// Every muted session with activity the caller has not seen: it shows no unread, but can
    /// still be marked read.
    #[must_use]
    pub fn muted_unseen_ids(&self) -> BTreeSet<String> {
        self.sessions
            .iter()
            .filter(|(_, entry)| entry.is_muted() && entry.is_unread())
            .map(|(id, _)| id.clone())
            .collect()
    }

    /// The server accepted `mark`: the next row it reports for the session is authoritative.
    pub fn mark_written(&mut self, mark: &ReadMark) {
        self.mark_delivery(mark, Delivery::Written);
    }

    /// A mark made against a live legacy server yields to a later authoritative server row.
    pub fn mark_device_only(&mut self, mark: &ReadMark) {
        self.mark_delivery(mark, Delivery::Local);
    }

    fn mark_delivery(&mut self, mark: &ReadMark, delivery: Delivery) {
        if let Some(pending) = self
            .sessions
            .get_mut(&mark.session_id)
            .and_then(|entry| entry.pending.as_mut())
            .filter(|pending| pending.last_seen == mark.last_seen && pending.unread == mark.unread)
        {
            pending.delivery = delivery;
        }
    }

    /// Marks `session_id` seen at `now_seconds` and returns the write to send, or `None` when
    /// nothing changes: it is not unread, or it is explicitly unread and only being viewed.
    pub fn mark_seen(
        &mut self,
        session_id: &str,
        now_seconds: i64,
        reason: SeenReason,
    ) -> Option<ReadMark> {
        let entry = self.entry(session_id);
        let explicit = entry.explicitly_unread();
        if explicit && reason == SeenReason::Viewing {
            return None;
        }
        // Only unread activity needs a write; a running session is marked when its turn ends.
        if !entry.is_unread() {
            return None;
        }
        let target = now_seconds.max(entry.updated_at);
        // Never lower a baseline another device set later.
        let last_seen = entry
            .server_last_seen
            .map_or(target, |seen| seen.max(target));
        entry.local_mark = Some(
            entry
                .local_mark
                .map_or(last_seen, |mark| mark.max(last_seen)),
        );
        entry.pending = Some(Pending {
            last_seen,
            unread: false,
            delivery: Delivery::Pending,
        });
        Some(ReadMark {
            session_id: session_id.to_owned(),
            last_seen,
            unread: false,
        })
    }

    /// Marks `session_id` unread explicitly (the row menu's "Mark as unread") and returns the
    /// write, or `None` when it is already explicitly unread or muted. The baseline stays, so a
    /// later "Mark as read" or opening the session clears it.
    pub fn mark_unread(&mut self, session_id: &str) -> Option<ReadMark> {
        let entry = self.entry(session_id);
        if entry.explicitly_unread() || entry.is_muted() {
            return None;
        }
        // The server needs a baseline; just below the last activity reads as unseen too.
        let last_seen = entry
            .baseline()
            .unwrap_or(entry.updated_at)
            .min(entry.updated_at.saturating_sub(1));
        entry.pending = Some(Pending {
            last_seen,
            unread: true,
            delivery: Delivery::Pending,
        });
        Some(ReadMark {
            session_id: session_id.to_owned(),
            last_seen,
            unread: true,
        })
    }
}

#[cfg(test)]
mod tests;
