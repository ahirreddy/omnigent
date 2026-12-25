//! Decoded workspace listings: directory pages, path search, changed files, environments and session files.

use serde_json::{Map, Value};

use super::error::WorkspaceError;
use super::path::WorkspacePath;
use crate::client::json::{as_object, opt_array, opt_bool, opt_object, opt_str, opt_u64, req_str};
use crate::macros::{build, lut, methods, pub_enums, pub_structs};

pub_enums! {
    #[derive(Debug, Clone, PartialEq, Eq, Hash)] #[cfg_attr(feature = "uniffi", derive(uniffi::Enum), uniffi(name = "WorkspaceEntryKind"))] pub enum EntryKind { File, Directory, Symlink, Other, Unknown { value: String } }
    #[derive(Debug, Clone, PartialEq, Eq, Hash)] #[cfg_attr(feature = "uniffi", derive(uniffi::Enum), uniffi(name = "WorkspaceChangeStatus"))] pub enum ChangeStatus { Created, Modified, Deleted, Unknown { value: String } }
    #[derive(Debug, Clone, PartialEq, Eq)] pub enum FileSave { Saved(FileWritten), Conflict { latest: Option<String> } }
    #[derive(Debug, Clone, Copy, PartialEq, Eq)] pub(super) enum Rooting { Listing, Search }
}

pub_structs! {
    #[derive(Debug, Clone, PartialEq, Eq, Hash)] #[cfg_attr(feature = "uniffi", derive(uniffi::Record))] pub struct WorkspaceEntry { pub path: WorkspacePath, pub name: String, pub kind: EntryKind, pub size: Option<u64>, pub modified_at: Option<i64> }
    #[derive(Debug, Clone, PartialEq, Eq, Hash)] #[cfg_attr(feature = "uniffi", derive(uniffi::Record), uniffi(name = "WorkspaceDirectoryPage"))] pub struct DirectoryPage { pub directory: WorkspacePath, pub entries: Vec<WorkspaceEntry>, pub next_cursor: Option<String> }
    #[derive(Debug, Clone, PartialEq, Eq, Hash)] #[cfg_attr(feature = "uniffi", derive(uniffi::Record), uniffi(name = "WorkspacePathSearchResult"))] pub struct PathSearchResult { pub directory: WorkspacePath, pub entries: Vec<WorkspaceEntry>, pub has_more: bool, pub truncated: bool }
    #[derive(Debug, Clone, PartialEq, Eq, Hash)] #[cfg_attr(feature = "uniffi", derive(uniffi::Record), uniffi(name = "WorkspaceChangedFile"))] pub struct ChangedFileEntry { pub path: WorkspacePath, pub status: ChangeStatus, pub size: Option<u64>, pub modified_at: Option<i64>, pub lines_added: Option<u64>, pub lines_removed: Option<u64> }
    #[derive(Debug, Clone, PartialEq, Eq)] pub struct ChangesList { pub entries: Vec<ChangedFileEntry>, pub has_more: bool }
    #[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, Default)] #[cfg_attr(feature = "uniffi", derive(uniffi::Record), uniffi(name = "WorkspaceChangeTotals"))] pub struct ChangeTotals { pub created: u64, pub modified: u64, pub deleted: u64, pub lines_added: u64, pub lines_removed: u64 }
    #[derive(Debug, Clone, PartialEq, Eq)] pub struct FileDiffContent { pub path: WorkspacePath, pub before: Option<String>, pub after: Option<String> }
    #[derive(Debug, Clone, PartialEq, Eq)] pub struct WorkspaceEnvironment { pub id: String, pub name: Option<String>, pub role: Option<String>, pub environment_type: Option<String>, pub root: Option<String>, pub home: Option<String>, pub unconfined: Option<bool> }
    #[derive(Debug, Clone, PartialEq, Eq)] pub struct SessionFile { pub id: String, pub filename: String, pub size: Option<u64>, pub created_at: Option<i64> }
    #[derive(Debug, Clone, PartialEq, Eq)] pub struct SessionFilesPage { pub files: Vec<SessionFile>, pub next_cursor: Option<String> }
    #[derive(Debug, Clone, PartialEq, Eq)] pub struct FileWritten { pub path: WorkspacePath, pub created: bool, pub bytes_written: Option<u64> }
}

impl EntryKind {
    methods! {
        fn parse(raw: &str) -> Self { lut! { raw; "file" => Self::File; "directory" => Self::Directory; "symlink" => Self::Symlink; "other" => Self::Other; other => Self::Unknown { value: other.to_owned() }; } }
        #[must_use] pub const fn is_directory(&self) -> bool => "Whether the entry can be expanded in a tree." { matches!(self, Self::Directory) }
    }
}
impl DirectoryPage {
    methods! { #[must_use] pub const fn has_more(&self) -> bool => "Whether more entries follow." { self.next_cursor.is_some() } }
}
impl ChangeStatus {
    methods! { fn parse(raw: &str) -> Self { lut! { raw; "created" | "added" => Self::Created; "modified" => Self::Modified; "deleted" => Self::Deleted; other => Self::Unknown { value: other.to_owned() }; } } }
}
impl ChangesList {
    methods! {
        #[must_use] pub fn totals(&self) -> ChangeTotals => "Totals across entries; unknown counts are skipped." {
            let mut totals = ChangeTotals::default();
            for e in &self.entries {
                match e.status { ChangeStatus::Created => totals.created += 1, ChangeStatus::Modified | ChangeStatus::Unknown { .. } => totals.modified += 1, ChangeStatus::Deleted => totals.deleted += 1 }
                totals.lines_added = totals.lines_added.saturating_add(e.lines_added.unwrap_or(0));
                totals.lines_removed = totals.lines_removed.saturating_add(e.lines_removed.unwrap_or(0));
            }
            totals
        }
        #[must_use] pub fn sorted_by_path(&self) -> Vec<ChangedFileEntry> => "Entries sorted by path." {
            let mut entries = self.entries.clone();
            entries.sort_by(|l, r| l.path.cmp(&r.path));
            entries
        }
    }
}
impl WorkspaceEnvironment {
    methods! { #[must_use] pub fn is_primary(&self) -> bool => "Whether this is the session's primary environment." { self.role.as_deref() == Some("primary") || self.id == "default" } }
}

methods! {
    pub fn sort_for_tree(entries: &mut [WorkspaceEntry]) => "Directories first, then names compared case-insensitively, then exactly." {
        entries.sort_by(|l, r| r.kind.is_directory().cmp(&l.kind.is_directory()).then_with(|| l.name.to_lowercase().cmp(&r.name.to_lowercase())).then_with(|| l.name.cmp(&r.name)));
    }
    pub(super) fn opt_i64(object: &Map<String, Value>, key: &str) -> Result<Option<i64>, String> {
        lut! { object.get(key); None | Some(Value::Null) => Ok(None); Some(v) => v.as_i64().map(Some).ok_or_else(|| format!("`{key}` is not an integer")); }
    }
    fn server_path(raw: &str) -> Result<WorkspacePath, String> { WorkspacePath::parse(raw).map_err(|e| format!("unsafe path {raw:?} from the server: {e}")) }
    pub(super) fn entry(value: &Value, directory: &WorkspacePath, rooting: Rooting) -> Result<WorkspaceEntry, String> {
        let o = as_object(value, "entry")?;
        let raw = req_str(o, "path")?;
        let relative = server_path(&raw)?;
        let path = match rooting {
            Rooting::Listing if relative.is_within(directory) => relative,
            Rooting::Listing | Rooting::Search => directory.join(relative.as_str()).map_err(|e| format!("unsafe path {raw:?}: {e}"))?,
        };
        if path.is_root() { return Err("an entry names the environment root".to_owned()); }
        let name = opt_str(o, "name")?.filter(|n| !n.is_empty()).unwrap_or_else(|| path.name().to_owned());
        Ok(build! { WorkspaceEntry { path, name, kind: EntryKind::parse(&req_str(o, "type")?), size: opt_u64(o, "bytes")?, modified_at: opt_i64(o, "modified_at")? } })
    }
    fn list_data(object: &Map<String, Value>) -> Result<&Vec<Value>, String> { opt_array(object, "data")?.ok_or_else(|| "`data` is missing".to_owned()) }
    fn require_list(object: &Map<String, Value>, path: &WorkspacePath) -> Result<(), WorkspaceError> {
        match opt_str(object, "object").map_err(|e| WorkspaceError::malformed("listing", e))? {
            Some(kind) if kind.ends_with("file_content") => Err(WorkspaceError::UnexpectedKind { path: path.to_string(), expected: "directory", actual: "file" }),
            _ => Ok(()),
        }
    }
    fn next_cursor(object: &Map<String, Value>, after: Option<&str>, has_more: bool) -> Result<Option<String>, String> {
        if !has_more { return Ok(None); }
        match opt_str(object, "last_id")? {
            Some(last) if !last.is_empty() && Some(last.as_str()) != after => Ok(Some(last)),
            _ => Err("`has_more` is true without a new `last_id` cursor".to_owned()),
        }
    }
    fn decode<T>(context: &str, f: impl FnOnce() -> Result<T, String>) -> Result<T, WorkspaceError> { f().map_err(|e| WorkspaceError::malformed(context, e)) }
    pub(super) fn directory_page(value: &Value, directory: &WorkspacePath, after: Option<&str>) -> Result<DirectoryPage, WorkspaceError> {
        let o = as_object(value, "directory listing").map_err(|e| WorkspaceError::malformed("directory listing", e))?;
        require_list(o, directory)?;
        decode("directory listing", || {
            let entries = list_data(o)?.iter().map(|v| entry(v, directory, Rooting::Listing)).collect::<Result<Vec<_>, _>>()?;
            let has_more = opt_bool(o, "has_more")?.unwrap_or(false);
            Ok(DirectoryPage { directory: directory.clone(), entries, next_cursor: next_cursor(o, after, has_more)? })
        })
    }
    pub(super) fn path_search(value: &Value, directory: &WorkspacePath) -> Result<PathSearchResult, WorkspaceError> {
        decode("path search", || {
            let o = as_object(value, "path search")?;
            let entries = list_data(o)?.iter().map(|v| entry(v, directory, Rooting::Search)).collect::<Result<Vec<_>, _>>()?;
            Ok(build! { PathSearchResult { directory: directory.clone(), entries, has_more: opt_bool(o, "has_more")?.unwrap_or(false), truncated: opt_bool(o, "truncated")?.unwrap_or(false) } })
        })
    }
    fn changed_entry(value: &Value) -> Result<ChangedFileEntry, String> {
        let o = as_object(value, "change")?;
        let path = server_path(&req_str(o, "path")?)?;
        if path.is_root() { return Err("a change names the environment root".to_owned()); }
        let status = opt_str(o, "status")?.map_or_else(|| ChangeStatus::Unknown { value: String::new() }, |s| ChangeStatus::parse(&s));
        Ok(build! { ChangedFileEntry { path, status, size: opt_u64(o, "bytes")?, modified_at: opt_i64(o, "modified_at")?, lines_added: opt_u64(o, "lines_added")?, lines_removed: opt_u64(o, "lines_removed")? } })
    }
    pub(super) fn changes(value: &Value) -> Result<ChangesList, WorkspaceError> {
        decode("changed files", || {
            let (entries, has_more) = match value {
                Value::Array(e) => (e, false),
                Value::Object(o) => (opt_array(o, "data")?.or(opt_array(o, "entries")?).ok_or("`data` is missing")?, opt_bool(o, "has_more")?.unwrap_or(false)),
                _ => return Err("changes is not an object".to_owned()),
            };
            Ok(ChangesList { entries: entries.iter().map(changed_entry).collect::<Result<Vec<_>, _>>()?, has_more })
        })
    }
    pub(super) fn file_diff(value: &Value, requested: &WorkspacePath) -> Result<FileDiffContent, WorkspaceError> {
        decode("file diff", || {
            let o = as_object(value, "file diff")?;
            let path = match opt_str(o, "path")? { Some(raw) => server_path(&raw)?, None => requested.clone() };
            if &path != requested { return Err(format!("asked for {requested}, got {path}")); }
            Ok(FileDiffContent { path, before: opt_str(o, "before")?, after: opt_str(o, "after")? })
        })
    }
    pub(super) fn file_written(value: &Value, requested: &WorkspacePath) -> Result<FileWritten, WorkspaceError> {
        decode("file save", || {
            let o = as_object(value, "file save")?;
            Ok(FileWritten { path: requested.clone(), created: opt_bool(o, "created")?.unwrap_or(false), bytes_written: opt_u64(o, "bytes_written")? })
        })
    }
    fn environment(value: &Value) -> Result<WorkspaceEnvironment, String> {
        let o = as_object(value, "environment")?;
        let empty = Map::new();
        let meta = opt_object(o, "metadata")?.unwrap_or(&empty);
        let reachable = opt_object(meta, "reachable")?;
        Ok(build! { WorkspaceEnvironment {
            id: req_str(o, "id")?, name: opt_str(o, "name")?, role: opt_str(meta, "role")?,
            environment_type: opt_str(meta, "environment_type")?, root: opt_str(meta, "root")?, home: opt_str(meta, "home")?,
            unconfined: reachable.map(|r| opt_bool(r, "unconfined")).transpose()?.flatten(),
        } })
    }
    pub(super) fn environments(value: &Value) -> Result<Vec<WorkspaceEnvironment>, WorkspaceError> {
        decode("environments", || list_data(as_object(value, "environments")?)?.iter().map(environment).collect())
    }
    pub(super) fn single_environment(value: &Value) -> Result<WorkspaceEnvironment, WorkspaceError> { decode("environment", || environment(value)) }
    fn session_file(value: &Value) -> Result<SessionFile, String> {
        let o = as_object(value, "file")?;
        let empty = Map::new();
        let meta = opt_object(o, "metadata")?.unwrap_or(&empty);
        let filename = match opt_str(meta, "filename")? { Some(n) => n, None => opt_str(o, "name")?.ok_or("`metadata.filename` is missing")? };
        Ok(SessionFile { id: req_str(o, "id")?, filename, size: opt_u64(meta, "bytes")?, created_at: opt_i64(meta, "created_at")? })
    }
    pub(super) fn session_files(value: &Value, after: Option<&str>) -> Result<SessionFilesPage, WorkspaceError> {
        decode("session files", || {
            let o = as_object(value, "session files")?;
            let files = list_data(o)?.iter().map(session_file).collect::<Result<Vec<_>, _>>()?;
            let has_more = opt_bool(o, "has_more")?.unwrap_or(false);
            Ok(SessionFilesPage { files, next_cursor: next_cursor(o, after, has_more)? })
        })
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::testing::{asserts, chk, eqs, for_cases};
    use serde_json::json;
    methods! {
        fn mk(p: &str, kind: EntryKind) -> WorkspaceEntry { build! { WorkspaceEntry { path: WorkspacePath::parse(p).unwrap(), name: p.into(), kind, size: None, modified_at: None } } }
        fn ch(lines_added: Option<u64>, lines_removed: Option<u64>) -> ChangedFileEntry { build! { ChangedFileEntry { path: WorkspacePath::parse("a.rs").unwrap(), status: ChangeStatus::Modified, size: None, modified_at: None, lines_added, lines_removed } } }
        #[test] fn tree_sort_totals_rooting_and_decoders() {
            let mut entries = vec![mk("b.rs", EntryKind::File), mk("Zeta", EntryKind::Directory), mk("A.md", EntryKind::File), mk("alpha", EntryKind::Directory), mk("a.md", EntryKind::File)];
            sort_for_tree(&mut entries);
            let tot = ChangesList { entries: vec![ch(Some(u64::MAX), Some(u64::MAX)), ch(Some(1), Some(1)), ch(None, None)], has_more: false }.totals();
            let (src, root) = (WorkspacePath::parse("src").unwrap(), WorkspacePath::root());
            let (echoed, bare) = (json!({"path": "src/lib.rs", "type": "file"}), json!({"path": "lib.rs", "type": "file"}));
            for_cases! { (v, r, want) in {
                (&echoed, Rooting::Listing, "src/lib.rs"); (&bare, Rooting::Listing, "src/lib.rs");
                (&bare, Rooting::Search, "src/lib.rs"); (&echoed, Rooting::Search, "src/src/lib.rs");
            } { assert_eq!(entry(v, &src, r).unwrap().path.as_str(), want); }}
            let ent = |v: Value, base: &WorkspacePath| entry(&v, base, Rooting::Listing);
            let unk = ent(json!({"path": "x", "type": "fifo", "name": ""}), &root).unwrap();
            let asked = WorkspacePath::parse("a.rs").unwrap();
            let obj = json!({"object": "session.file_content"});
            let kind_err = WorkspaceError::UnexpectedKind { path: "a.rs".into(), expected: "directory", actual: "file" };
            let (no_cur, stuck) = (json!({"object": "list", "data": [], "has_more": true}), json!({"object": "list", "data": [], "has_more": true, "last_id": "a"}));
            for_cases! { v in { json!({"entries": [{"path": "Sources/App.swift", "status": "modified"}]}); json!([{"path": "Sources/App.swift", "status": "modified"}]); } {
                let l = changes(&v).unwrap();
                eqs! { (l.entries.len(), &l.entries[0].status) => (1, &ChangeStatus::Modified); }
            }}
            let cunk = changes(&json!([{"path": "a.rs"}, {"path": "b.rs", "status": "conflicted"}])).unwrap();
            asserts! {
                ent(json!({"path": "../etc/passwd", "type": "file"}), &src).is_err(); ent(json!({"path": "/etc/passwd", "type": "file"}), &root).is_err();
                directory_page(&no_cur, &root, None).is_err(); directory_page(&stuck, &root, Some("a")).is_err();
                changes(&json!({"object": "list"})).is_err(); changes(&json!({"data": [{"path": "../x", "status": "created"}]})).is_err();
            }
            chk! {
                file_diff(&json!({"path": "b.rs", "diff": "patch"}), &asked) => Err(WorkspaceError::MalformedResponse { detail }) if detail == "file diff: asked for a.rs, got b.rs";
                changes(&json!({"data": [{"path": ""}]})) => Err(WorkspaceError::MalformedResponse { detail }) if detail.contains("environment root");
                changes(&json!(5)) => Err(WorkspaceError::MalformedResponse { detail }) if detail.contains("not an object");
            }
            eqs! {
                entries.iter().map(|e| e.name.as_str()).collect::<Vec<_>>() => ["alpha", "Zeta", "A.md", "a.md", "b.rs"];
                (tot.modified, tot.lines_added, tot.lines_removed) => (3, u64::MAX, u64::MAX);
                ent(json!({"path": "", "type": "dir"}), &root) => Err("an entry names the environment root".into());
                (unk.kind, unk.name.as_str()) => (EntryKind::Unknown { value: "fifo".into() }, "x");
                file_diff(&json!({"diff": "patch"}), &asked).unwrap().path => asked;
                session_file(&json!({"id": "f", "name": "n.txt"})).unwrap().filename => "n.txt";
                session_file(&json!({"id": "f"})).unwrap_err() => "`metadata.filename` is missing";
                require_list(obj.as_object().unwrap(), &asked) => Err(kind_err);
                directory_page(&stuck, &root, None).unwrap().next_cursor.as_deref() => Some("a");
                (&cunk.entries[0].status, &cunk.entries[1].status) => (&ChangeStatus::Unknown { value: String::new() }, &ChangeStatus::Unknown { value: "conflicted".into() });
            }
        }
    }
}
