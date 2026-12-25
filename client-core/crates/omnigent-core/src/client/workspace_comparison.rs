//! Read immutable comparison listings and their file sides from the authorized session host.
use std::collections::BTreeMap;

use base64::Engine as _;
use serde_json::{Value, json};

use super::workspace_connect::{malformed, refused};
use super::{ClientCore, SessionError, lock};
use crate::http::HttpTransport;
use crate::macros::pub_structs;
use crate::workspace::{
    ChangeStatus, ChangedFileEntry, ChangesList, FileDiffContent, WorkspacePath,
};

pub_structs! {
    #[derive(Clone, Debug, Default, PartialEq, Eq)] #[cfg_attr(feature = "uniffi", derive(uniffi::Record))] #[cfg_attr(feature = "uniffi", uniffi(name = "WorkspaceComparisonCapabilities"))] pub struct ComparisonCapabilities => "Comparison and suggestion capabilities served by the host." {
        pub branch_point: bool, pub revisions: bool, pub suggestions: RevisionSources,
    }
    #[derive(Clone, Debug, Default, PartialEq, Eq)] #[cfg_attr(feature = "uniffi", derive(uniffi::Record))] #[cfg_attr(feature = "uniffi", uniffi(name = "WorkspaceRevisionSources"))] pub struct RevisionSources => "Sources of Git revision suggestions." {
        pub refs: bool, pub commits: bool,
    }
    #[derive(Clone, Debug, PartialEq, Eq)] #[cfg_attr(feature = "uniffi", derive(uniffi::Record))] #[cfg_attr(feature = "uniffi", uniffi(name = "WorkspaceRevisionSuggestion"))] pub struct RevisionSuggestion => "Branch, tag, or commit suggestion." {
        pub revision: String, pub subject: String,
    }
    #[derive(Debug)] pub struct ComparisonSnapshot => "The host's immutable listing." {
        epoch: u64, session: String, base: String, head: String,
        pub title: String, pub working_copy: bool, pub changes: ChangesList,
        files: BTreeMap<String, ComparedFile>,
    }
}

#[derive(Debug)]
struct ComparedFile {
    base_object: String,
    head_object: String,
    deleted: bool,
    symlink: bool,
    refusal: Option<String>,
}

pub(super) fn wire_count(value: Option<&Value>) -> Result<Option<u64>, SessionError> {
    value
        .map(|v| {
            v.as_u64()
                .or_else(|| v.as_str()?.parse().ok())
                .ok_or_else(|| malformed("Invalid host file count"))
        })
        .transpose()
}

fn value<'a>(input: &'a Value, key: &str) -> &'a Value {
    input.get(key).unwrap_or(&Value::Null)
}

fn field<'a>(v: &'a Value, key: &str) -> &'a str {
    v.get(key).and_then(Value::as_str).unwrap_or_default()
}

fn enum_value(value: &Value, name: &str, ordinal: u64) -> bool {
    value.as_str() == Some(name) || value.as_u64() == Some(ordinal)
}

fn detail(value: &Value, key: &str, prefix: &str) -> String {
    let detail = field(value, "detail");
    if !detail.is_empty() {
        return detail.to_owned();
    }
    let raw = value[key]
        .as_str()
        .map_or_else(|| value[key].to_string(), str::to_owned);
    raw.strip_prefix(prefix)
        .unwrap_or(&raw)
        .to_lowercase()
        .replace('_', " ")
}

fn valid_revision(revision: &str) -> bool {
    revision.len() <= 1024 && !revision.starts_with('-') && !revision.chars().any(char::is_control)
}

impl ComparedFile {
    fn decode(row: &Value, working_copy: bool) -> Result<(ChangedFileEntry, Self), SessionError> {
        let path =
            WorkspacePath::parse_file(field(row, "path")).map_err(|e| malformed(e.to_string()))?;
        if path.as_str() != field(row, "path") {
            return Err(malformed("Invalid comparison path"));
        }
        let status = value(row, "status");
        let deleted = enum_value(status, "CHANGE_STATUS_DELETED", 3);
        let added = enum_value(status, "CHANGE_STATUS_ADDED", 1);
        let change = if added {
            ChangeStatus::Created
        } else if deleted {
            ChangeStatus::Deleted
        } else if enum_value(status, "CHANGE_STATUS_MODIFIED", 2) {
            ChangeStatus::Modified
        } else {
            ChangeStatus::Unknown {
                value: detail(row, "status", "CHANGE_STATUS_"),
            }
        };
        let problem = value(row, "problem");
        let refusal =
            if !problem.is_null() && !enum_value(problem, "CHANGED_FILE_PROBLEM_UNSPECIFIED", 0) {
                Some(format!(
                    "This file cannot be compared: {}.",
                    detail(row, "problem", "CHANGED_FILE_PROBLEM_")
                ))
            } else if row.get("binary").and_then(Value::as_bool) == Some(true) {
                Some("This binary file has no text diff.".into())
            } else if [value(row, "baseKind"), value(row, "workingKind")]
                .into_iter()
                .any(|v| enum_value(v, "GIT_ENTRY_KIND_SUBMODULE", 3))
            {
                Some("A submodule has no text diff.".into())
            } else {
                None
            };
        let base_object = field(row, "baseObject").to_owned();
        let head_object = field(value(row, "committed"), "object").to_owned();
        if refusal.is_none()
            && ((!added && base_object.is_empty())
                || (!working_copy && !deleted && head_object.is_empty()))
        {
            return Err(malformed(
                "The host omitted an object in the comparison listing",
            ));
        }
        let compared = Self {
            base_object,
            head_object,
            deleted,
            refusal,
            symlink: enum_value(value(row, "workingKind"), "GIT_ENTRY_KIND_SYMLINK", 2),
        };
        let entry = ChangedFileEntry {
            path,
            status: change,
            modified_at: None,
            size: wire_count(row.pointer("/working/size"))?,
            lines_added: wire_count(row.get("linesAdded"))?,
            lines_removed: wire_count(row.get("linesRemoved"))?,
        };
        Ok((entry, compared))
    }
}

impl ComparisonSnapshot {
    fn decode(
        epoch: u64,
        session: &str,
        response: &Value,
        custom: bool,
        working_copy: bool,
    ) -> Result<Self, SessionError> {
        let baseline = response
            .get("base")
            .filter(|v| v.is_object())
            .ok_or_else(|| malformed("Missing comparison base"))?;
        if let Some(problem) = baseline.get("unavailable") {
            return Err(refused(format!(
                "Comparison unavailable: {}.",
                detail(problem, "problem", "COMPARISON_PROBLEM_")
            )));
        }
        let kind = value(baseline, "kind");
        if !(if custom {
            enum_value(kind, "COMPARISON_KIND_REVISIONS", 3)
        } else {
            enum_value(kind, "COMPARISON_KIND_BRANCH_POINT", 2)
        }) {
            return Err(malformed("The host answered for a different comparison."));
        }
        let base = field(baseline, "base").to_owned();
        let head = field(baseline, "head").to_owned();
        if base.is_empty()
            || head.is_empty()
            || (custom
                && baseline
                    .get("headIsWorkingCopy")
                    .and_then(Value::as_bool)
                    .unwrap_or(false)
                    != working_copy)
        {
            return Err(malformed("Missing or inconsistent comparison commits"));
        }
        let display = |key, commit: &str| {
            let name = field(baseline, key);
            if name.is_empty() {
                commit.chars().take(8).collect()
            } else {
                name.to_owned()
            }
        };
        let reference = display(if custom { "baseDisplay" } else { "reference" }, &base);
        let head_label = if working_copy {
            "Working Copy".into()
        } else {
            display("headDisplay", &head)
        };
        let mut files = BTreeMap::new();
        let mut entries = Vec::new();
        for row in serde_json::from_value::<Vec<Value>>(
            response.get("files").cloned().unwrap_or_else(|| json!([])),
        )
        .map_err(|e| malformed(e.to_string()))?
        {
            let (entry, file) = ComparedFile::decode(&row, working_copy)?;
            if files.insert(entry.path.as_str().to_owned(), file).is_some() {
                return Err(malformed("Duplicate comparison path"));
            }
            entries.push(entry);
        }
        Ok(Self {
            epoch,
            session: session.to_owned(),
            base,
            head,
            working_copy,
            files,
            title: format!("{reference} → {head_label}"),
            changes: ChangesList {
                entries,
                has_more: wire_count(response.get("unrepresentableNames"))?.unwrap_or(0) > 0,
            },
        })
    }
}

impl<T: HttpTransport> ClientCore<T> {
    /// Methods this user's session is authorized to use.
    pub async fn comparison_capabilities(
        &self,
        session: &str,
    ) -> Result<ComparisonCapabilities, SessionError> {
        super::requests::validate_identifier(session)?;
        let info = self
            .server_info(super::requests::InfoReadMode::Share)
            .await?;
        if info
            .pointer("/features/workspace_api_server_access")
            .and_then(Value::as_bool)
            != Some(true)
        {
            return Ok(ComparisonCapabilities::default());
        }
        let names = self.workspace_capabilities(session, None).await?;
        let branch_point = ["ListWorkingCopyChanges", "ReadBaseFile", "ReadFile"]
            .iter()
            .all(|n| names.contains(*n));
        let revisions = branch_point && names.contains("revision_comparison");
        Ok(ComparisonCapabilities {
            branch_point,
            revisions,
            suggestions: RevisionSources {
                refs: revisions && names.contains("ListRepositoryRefs"),
                commits: revisions
                    && names.contains("ListBranchCommits")
                    && names.contains("branch_commits"),
            },
        })
    }

    /// A comparison at the default branch point, or an explicitly chosen base and head.
    pub async fn workspace_comparison(
        &self,
        session: &str,
        revisions: Option<(&str, &str)>,
    ) -> Result<ComparisonSnapshot, SessionError> {
        let epoch = lock(&self.state).epoch;
        let spec = if let Some((base, head)) = revisions {
            if base.trim().is_empty() || !valid_revision(base) || !valid_revision(head) {
                return Err(refused("Enter a valid branch, tag or commit."));
            }
            json!({"kind":"COMPARISON_KIND_REVISIONS","baseRevision":base,"headRevision":head})
        } else {
            json!({"kind":"COMPARISON_KIND_BRANCH_POINT"})
        };
        let result = self
            .workspace_unary_read(
                session,
                "ListWorkingCopyChanges",
                &json!({"comparison":spec}),
            )
            .await?;
        ComparisonSnapshot::decode(
            epoch,
            session,
            &result,
            revisions.is_some(),
            revisions.is_none_or(|(_, h)| h.is_empty()),
        )
    }

    /// Branches, tags and optionally commits available from this session's host.
    pub async fn comparison_suggestions(
        &self,
        session: &str,
        commits: bool,
    ) -> Result<Vec<RevisionSuggestion>, SessionError> {
        let method = if commits {
            "ListBranchCommits"
        } else {
            "ListRepositoryRefs"
        };
        let result = self
            .workspace_unary_read(session, method, &json!({}))
            .await?;
        if let Some(problem) = result.pointer("/base/unavailable") {
            return Err(refused(detail(problem, "problem", "COMPARISON_PROBLEM_")));
        }
        let rows = result
            .get(if commits { "commits" } else { "refs" })
            .cloned()
            .unwrap_or_else(|| json!([]));
        let rows: Vec<Value> =
            serde_json::from_value(rows).map_err(|e| malformed(e.to_string()))?;
        rows.into_iter()
            .map(|v| {
                let revision = if commits {
                    v.get("object").and_then(Value::as_str)
                } else {
                    v.as_str()
                }
                .filter(|v| !v.is_empty())
                .ok_or_else(|| malformed("Missing revision suggestion"))?;
                Ok(RevisionSuggestion {
                    revision: revision.into(),
                    subject: field(&v, "subject").into(),
                })
            })
            .collect()
    }

    /// The before/after text from the exact snapshot, never from an unrelated session diff.
    pub async fn comparison_file(
        &self,
        session: &str,
        snapshot: &ComparisonSnapshot,
        raw_path: &str,
    ) -> Result<FileDiffContent, SessionError> {
        if lock(&self.state).epoch != snapshot.epoch {
            return Err(SessionError::NotConnected);
        }
        if session != snapshot.session {
            return Err(refused("This comparison belongs to another session."));
        }
        let f = snapshot
            .files
            .get(raw_path)
            .ok_or_else(|| refused("This file is not in the selected comparison."))?;
        if let Some(message) = &f.refusal {
            return Err(refused(message));
        }
        let read_base = |commit: &str, object: &str| {
            let body = json!({"path": raw_path, "commit": commit, "object": object});
            async move {
                self.workspace_text_stream(session, "ReadBaseFile", &body)
                    .await
            }
        };
        let before = if f.base_object.is_empty() {
            None
        } else {
            Some(read_base(&snapshot.base, &f.base_object).await?)
        };
        let after = if f.deleted {
            None
        } else if !snapshot.working_copy {
            Some(read_base(&snapshot.head, &f.head_object).await?)
        } else if f.symlink {
            let value = self
                .workspace_unary_read(session, "ReadLinkText", &json!({"path":raw_path}))
                .await?;
            let bytes = base64::engine::general_purpose::STANDARD
                .decode(
                    value
                        .get("target")
                        .and_then(Value::as_str)
                        .ok_or_else(|| malformed("Missing link target"))?,
                )
                .map_err(|e| malformed(e.to_string()))?;
            Some(
                String::from_utf8(bytes)
                    .map_err(|_| refused("This link target cannot be shown as text."))?,
            )
        } else {
            Some(
                self.workspace_text_stream(session, "ReadFile", &json!({"path":raw_path}))
                    .await?,
            )
        };
        Ok(FileDiffContent {
            path: WorkspacePath::parse_file(raw_path).map_err(|e| malformed(e.to_string()))?,
            before,
            after,
        })
    }
}
