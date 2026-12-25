//! Which sessions have activity the caller has not seen, and the `mark seen` write.

use std::collections::{BTreeMap, BTreeSet};

use crate::client::projects::ProjectSummary;
use crate::client::sessions::{SessionSummary, SummaryStatus};
use crate::macros::{build, choose, lut, methods, pub_enums, pub_structs};

pub_enums! {
    #[derive(Debug, Clone, Copy, PartialEq, Eq)] pub enum SeenReason { Opened, Viewing }
    #[derive(Debug, Clone, Copy, PartialEq, Eq, serde::Serialize, serde::Deserialize)] enum Delivery { Local, Pending, Written, Observed }
}

pub_structs! {
    #[derive(Debug, Clone, PartialEq, Eq)] pub struct ReadMark { pub session_id: String, pub last_seen: i64, pub unread: bool }
    #[derive(Debug, Clone, Copy, PartialEq, Eq, serde::Serialize, serde::Deserialize)] struct Pending { last_seen: i64, unread: bool, delivery: Delivery }
    /// The device's last deliberate change, with its seen baseline and delivery status.
    #[derive(Debug, Clone, Copy, PartialEq, Eq, serde::Serialize, serde::Deserialize)] pub struct DeviceReadMark { baseline: Option<i64>, pending: Pending }
    #[derive(Debug, Clone, Copy, Default, PartialEq, Eq)] struct Mute { session: bool, project: bool }
    #[derive(Debug, Clone, Default, PartialEq, Eq)] struct Entry {
        updated_at: i64, running: bool, server_last_seen: Option<i64>, server_unread: bool,
        local_mark: Option<i64>, pending: Option<Pending>, first_sight: Option<i64>, mute: Mute,
        owner: Option<String>, project_id: Option<String>, project_label: Option<String>,
    }
    /// The read state of every known session on one connection.
    #[derive(Debug, Clone, Default, PartialEq, Eq)] pub struct ReadState {
        sessions: BTreeMap<String, Entry>, restored: BTreeMap<String, DeviceReadMark>,
        server_tracks_reads: bool, muted_projects: Vec<ProjectSummary>, viewer_id: Option<String>,
    }
}

impl DeviceReadMark {
    methods! {
        pub const fn confirm(&mut self, mark: &ReadMark, observed: bool) -> bool => "Settles only the exact intent still stored for this session." {
            if self.pending.last_seen != mark.last_seen || self.pending.unread != mark.unread { return false; }
            lut! { (self.pending.delivery, observed);
                (Delivery::Observed, _) | (Delivery::Written, false) => false;
                _ => { self.pending.delivery = choose! { observed => Delivery::Observed; Delivery::Written }; true };
            }
        }
    }
}

impl Entry {
    methods! {
        const fn is_muted(&self) -> bool { self.mute.session || self.mute.project }
        fn baseline(&self) -> Option<i64> { [self.server_last_seen, self.local_mark, self.first_sight].into_iter().flatten().max() }
        const fn explicitly_unread(&self) -> bool { choose! { let Some(p) = self.pending => p.unread; self.server_unread } }
        fn is_unread(&self) -> bool { unseen(self.explicitly_unread(), self.running, self.updated_at, self.baseline()) }
        fn shows_unread(&self) -> bool { !self.is_muted() && self.is_unread() }
    }
}

methods! {
    fn unseen(explicit: bool, running: bool, updated_at: i64, baseline: Option<i64>) -> bool {
        explicit || (!running && baseline.is_some_and(|seen| updated_at > seen))
    }
    #[must_use] pub fn reported_unseen(summary: &SessionSummary) -> bool => "Whether a search result reports unseen activity before mutes." {
        summary.viewer_read.is_some_and(|r| unseen(r.unread, summary.status == SummaryStatus::Running, summary.updated_at, r.last_seen))
    }
}

impl ReadState {
    methods! {
        #[must_use] pub fn new() -> Self => "An empty state." { Self::default() }
        pub fn restore_marks(&mut self, marks: BTreeMap<String, DeviceReadMark>) => "Restores a scoped fallback." { self.restored = marks; }
        fn entry(&mut self, id: &str) -> &mut Entry {
            let entry = self.sessions.entry(id.to_owned()).or_default();
            if let Some(saved) = self.restored.remove(id) { (entry.local_mark, entry.pending) = (saved.baseline, Some(saved.pending)); }
            entry
        }
        #[must_use] pub fn device_mark(&self, id: &str) -> Option<DeviceReadMark> => "Device mark to save after marking read or unread." {
            let e = self.sessions.get(id)?;
            Some(build! { DeviceReadMark { baseline: e.local_mark, pending: e.pending? } })
        }
        pub fn observe(&mut self, summary: &SessionSummary) => "Records the latest summary of a session." { self.observe_row(summary, true); }
        pub fn observe_row(&mut self, summary: &SessionSummary, live: bool) -> Option<ReadMark> => "Records a live or cached summary." {
            let mut receipt = None;
            let project_muted = self.mutes_filing(summary.owner.as_deref(), summary.project_id.as_deref(), summary.project_label.as_deref());
            self.server_tracks_reads |= live && summary.viewer_read.is_some();
            let entry = self.entry(&summary.id);
            entry.mute.project = project_muted;
            entry.owner.clone_from(&summary.owner);
            entry.project_id.clone_from(&summary.project_id);
            entry.project_label.clone_from(&summary.project_label);
            (entry.updated_at, entry.running, entry.mute.session) = (summary.updated_at, summary.status == SummaryStatus::Running, summary.is_muted);
            if let Some(read) = summary.viewer_read {
                (entry.server_last_seen, entry.server_unread) = (read.last_seen, read.unread);
                if let Some(p) = entry.pending {
                    let matches = read.last_seen == Some(p.last_seen) && read.unread == p.unread;
                    if live && (matches || p.delivery != Delivery::Pending) {
                        if p.delivery != Delivery::Observed { receipt = Some(build! { ReadMark { session_id: summary.id.clone(), last_seen: p.last_seen, unread: p.unread } }); }
                        entry.pending = None;
                    } else if p.delivery == Delivery::Observed { entry.pending = None; }
                }
            }
            if entry.baseline().is_none() { entry.first_sight = Some(summary.updated_at); }
            receipt
        }
        pub fn set_projects(&mut self, projects: &[ProjectSummary], viewer_id: Option<&str>) => "Applies saved project mutes to current and future sessions." {
            let muted: Vec<_> = projects.iter().filter(|p| p.muted && p.id.is_some()).cloned().collect();
            if muted == self.muted_projects && viewer_id == self.viewer_id.as_deref() { return; }
            (self.viewer_id, self.muted_projects) = (viewer_id.map(str::to_owned), muted);
            for entry in self.sessions.values_mut() {
                entry.mute.project = self.muted_projects.iter().any(|p| p.contains_filing(entry.owner.as_deref(), entry.project_id.as_deref(), entry.project_label.as_deref(), viewer_id));
            }
        }
        #[must_use] pub fn mutes_filing(&self, owner: Option<&str>, project_id: Option<&str>, label: Option<&str>) -> bool => "Whether a wire row's filing is muted." {
            self.muted_projects.iter().any(|p| p.contains_filing(owner, project_id, label, self.viewer_id.as_deref()))
        }
        pub fn remove(&mut self, ids: &[String]) => "Forgets deleted or inaccessible sessions." { for id in ids { self.sessions.remove(id); self.restored.remove(id); } }
        pub fn clear(&mut self) => "Forgets everything." { *self = Self::default(); }
        #[must_use] pub const fn server_tracks_reads(&self) -> bool => "Whether any row reported server read state." { self.server_tracks_reads }
        #[must_use] pub fn is_unread(&self, session_id: &str) -> bool => "Whether `session_id` has unseen activity and is not muted." { self.sessions.get(session_id).is_some_and(Entry::shows_unread) }
        #[must_use] pub fn is_muted(&self, session_id: &str) -> bool => "Whether `session_id` is muted." { self.sessions.get(session_id).is_some_and(Entry::is_muted) }
        fn ids_where(&self, pred: impl Fn(&Entry) -> bool) -> BTreeSet<String> {
            self.sessions.iter().filter(|(_, e)| pred(e)).map(|(id, _)| id.clone()).collect()
        }
        #[must_use] pub fn unread_ids(&self) -> BTreeSet<String> => "Every unread session, muted ones omitted." { self.ids_where(Entry::shows_unread) }
        #[must_use] pub fn muted_unseen_ids(&self) -> BTreeSet<String> => "Every muted session with unseen activity." { self.ids_where(|e| e.is_muted() && e.is_unread()) }
        pub fn mark_written(&mut self, mark: &ReadMark) => "Server accepted `mark`." { self.mark_delivery(mark, Delivery::Written); }
        pub fn mark_device_only(&mut self, mark: &ReadMark) => "Mark against a live legacy server." { self.mark_delivery(mark, Delivery::Local); }
        fn mark_delivery(&mut self, mark: &ReadMark, delivery: Delivery) {
            if let Some(p) = self.sessions.get_mut(&mark.session_id).and_then(|e| e.pending.as_mut()).filter(|p| p.last_seen == mark.last_seen && p.unread == mark.unread) {
                p.delivery = delivery;
            }
        }
        pub fn mark_seen(&mut self, session_id: &str, now_seconds: i64, reason: SeenReason) -> Option<ReadMark> => "Marks `session_id` seen at `now_seconds`." {
            let entry = self.entry(session_id);
            if (entry.explicitly_unread() && reason == SeenReason::Viewing) || !entry.is_unread() { return None; }
            let target = now_seconds.max(entry.updated_at);
            let last_seen = entry.server_last_seen.map_or(target, |s| s.max(target));
            entry.local_mark = Some(entry.local_mark.map_or(last_seen, |m| m.max(last_seen)));
            entry.pending = Some(build! { Pending { last_seen, unread: false, delivery: Delivery::Pending } });
            Some(build! { ReadMark { session_id: session_id.to_owned(), last_seen, unread: false } })
        }
        pub fn mark_unread(&mut self, session_id: &str) -> Option<ReadMark> => "Marks `session_id` unread explicitly." {
            let entry = self.entry(session_id);
            if entry.explicitly_unread() || entry.is_muted() { return None; }
            let last_seen = entry.baseline().unwrap_or(entry.updated_at).min(entry.updated_at.saturating_sub(1));
            entry.pending = Some(build! { Pending { last_seen, unread: true, delivery: Delivery::Pending } });
            Some(build! { ReadMark { session_id: session_id.to_owned(), last_seen, unread: true } })
        }
    }
}

#[cfg(test)]
mod tests;
