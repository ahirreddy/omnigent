//! Session sharing: the grants on a session, `GET`, `PUT` and `DELETE
//! /v1/sessions/{id}/permissions` (`omnigent/server/routes/sessions/routes_permissions.py`).
//!
//! Levels are the server's: 1 read, 2 edit, 3 manage, 4 owner. `__public__` is anyone with the
//! link, capped by the server's public ceiling. Grants are writes: never retried.

use std::collections::BTreeSet;

use serde_json::{Value, json};

use super::json::{as_object, opt_array, opt_str, opt_u64, req_str};
use super::requests::validate_identifier;
use super::sessions::decode_snapshot_value;
use super::{ClientCore, SessionError};
use crate::http::HttpTransport;

/// The grantee that means anyone with the link.
pub const PUBLIC_GRANTEE: &str = "__public__";

const MAX_GRANTEE_ID_CHARS: usize = 128;

/// The most grants read from one session.
const MAX_GRANT_PAGES: usize = 10;

/// Whether `workspace` is a home or root folder, which a `restricted_read_only` server refuses
/// to share (the web's `workspaceSharingBlocked`).
///
/// Those are `/`, `/root`, or a direct child of `/home`, `/Users` or `/var/home`, after `.` and
/// `..` resolve. A relative path is not blocked.
#[must_use]
#[cfg_attr(feature = "uniffi", uniffi::export)]
pub fn workspace_sharing_blocked(workspace: &str) -> bool {
    if !workspace.starts_with('/') {
        return false;
    }
    let mut parts: Vec<&str> = Vec::new();
    for part in workspace.split('/') {
        match part {
            "" | "." => {}
            ".." => {
                parts.pop();
            }
            part => parts.push(part),
        }
    }
    matches!(
        parts.as_slice(),
        [] | ["root"] | ["home" | "Users", _] | ["var", "home", _]
    )
}

/// One grant on a session.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct SessionGrant {
    /// The grantee: a user id or email, or [`PUBLIC_GRANTEE`].
    pub user_id: String,
    /// 1 read, 2 edit, 3 manage, 4 owner.
    pub level: u8,
}

/// The automation that keeps a session's shares (`managed_by_automation`): each of its runs,
/// and each change to its sharing, replaces them with its own list.
#[derive(Debug, Clone, PartialEq, Eq, Hash)]
#[cfg_attr(feature = "uniffi", derive(uniffi::Record))]
pub struct ManagingAutomation {
    /// Its id.
    pub id: String,
    /// Its name.
    pub name: String,
}

/// A session's sharing as its permissions page reads.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct SessionPermissions {
    /// Every grant, the owner's included.
    pub grants: Vec<SessionGrant>,
    /// The automation that keeps the shares, when one does.
    pub managed_by: Option<ManagingAutomation>,
}

/// Whether people with read access may browse a session's files (`share_workspace_files`), and
/// the folder they would browse.
#[derive(Debug, Clone, PartialEq, Eq, Hash)]
#[cfg_attr(feature = "uniffi", derive(uniffi::Record))]
pub struct WorkspaceSharing {
    /// Read access includes the session's files and changes.
    pub enabled: bool,
    /// The session's working directory; `None` when it has none, so there is nothing to share.
    pub workspace: Option<String>,
}

impl WorkspaceSharing {
    fn from_snapshot(path: &str, value: Value) -> Result<Self, SessionError> {
        let decoded =
            decode_snapshot_value(value).map_err(|detail| SessionError::MalformedResponse {
                detail: format!("{path}: {detail}"),
            })?;
        Ok(Self {
            enabled: decoded
                .snapshot
                .share_workspace_files
                .value()
                .copied()
                .unwrap_or(false),
            workspace: decoded
                .snapshot
                .workspace
                .value()
                .filter(|workspace| !workspace.trim().is_empty())
                .cloned(),
        })
    }
}

impl SessionGrant {
    /// The owner's own grant, which cannot be changed here.
    #[must_use]
    pub const fn is_owner(&self) -> bool {
        self.level >= 4
    }
}

/// Trims a recipient for the wire. Public access requires the exact reserved ID.
pub(super) fn grantee_id(value: &str) -> Result<&str, SessionError> {
    let trimmed = value.trim();
    if trimmed.is_empty()
        || trimmed.chars().count() > MAX_GRANTEE_ID_CHARS
        || (trimmed == PUBLIC_GRANTEE && trimmed != value)
        || trimmed.contains(['/', '?', '#', '%', '\\'])
        || trimmed.chars().any(char::is_whitespace)
        || trimmed == "."
        || trimmed == ".."
    {
        return Err(SessionError::InvalidIdentifier {
            value: value.to_owned(),
        });
    }
    Ok(trimmed)
}

/// The first permissions page's `managed_by_automation`: `{id, name}` or `null`.
fn managing_automation(
    object: &serde_json::Map<String, Value>,
) -> Result<Option<ManagingAutomation>, String> {
    match object.get("managed_by_automation") {
        None | Some(Value::Null) => Ok(None),
        Some(value) => {
            let automation = as_object(value, "managed_by_automation")?;
            Ok(Some(ManagingAutomation {
                id: req_str(automation, "id")?,
                name: opt_str(automation, "name")?.unwrap_or_default(),
            }))
        }
    }
}

fn decode_grant(value: &Value) -> Result<SessionGrant, String> {
    let object = as_object(value, "permission")?;
    let level = opt_u64(object, "level")?.ok_or("`level` is missing")?;
    Ok(SessionGrant {
        user_id: req_str(object, "user_id")?,
        level: u8::try_from(level).map_err(|_| "`level` is out of range".to_owned())?,
    })
}

impl<T: HttpTransport> ClientCore<T> {
    /// Every grant on `session_id`, following `next_cursor` (needs manage access).
    ///
    /// # Errors
    ///
    /// [`SessionError::InvalidIdentifier`] before any request, the read errors (`Forbidden`
    /// below manage access), [`SessionError::MalformedResponse`] and
    /// [`SessionError::InvalidPagination`].
    #[allow(
        clippy::future_not_send,
        reason = "Send-ness follows the host transport; WASM transports are !Send by design"
    )]
    pub async fn session_grants(
        &self,
        session_id: &str,
    ) -> Result<Vec<SessionGrant>, SessionError> {
        self.session_permissions(session_id)
            .await
            .map(|permissions| permissions.grants)
    }

    /// Whether people with read access may browse `session_id`'s files, and its folder
    /// (`GET /v1/sessions/{id}`).
    ///
    /// # Errors
    ///
    /// `InvalidIdentifier`; the read errors; [`SessionError::MalformedResponse`].
    #[allow(
        clippy::future_not_send,
        reason = "Send-ness follows the host transport; WASM transports are !Send by design"
    )]
    pub async fn workspace_sharing(
        &self,
        session_id: &str,
    ) -> Result<WorkspaceSharing, SessionError> {
        let result = async {
            validate_identifier(session_id)?;
            let path = format!("/v1/sessions/{session_id}");
            let value = self.get_json(&path, &[]).await?;
            WorkspaceSharing::from_snapshot(&path, value)
        }
        .await;
        self.dispatch();
        result
    }

    /// Lets people with read access browse `session_id`'s files, or stops it (needs manage
    /// access). Never retried.
    ///
    /// # Errors
    ///
    /// `InvalidIdentifier`; the write errors; [`SessionError::MalformedResponse`] for an
    /// unreadable answer.
    #[allow(
        clippy::future_not_send,
        reason = "Send-ness follows the host transport; WASM transports are !Send by design"
    )]
    pub async fn set_workspace_sharing(
        &self,
        session_id: &str,
        enabled: bool,
    ) -> Result<WorkspaceSharing, SessionError> {
        let result = async {
            validate_identifier(session_id)?;
            let path = format!("/v1/sessions/{session_id}");
            let value = self
                .write_json("PATCH", &path, &json!({"share_workspace_files": enabled}))
                .await?;
            WorkspaceSharing::from_snapshot(&path, value)
        }
        .await;
        self.dispatch();
        result
    }

    /// Every grant on `session_id`, following `next_cursor`, and the automation that keeps
    /// them, which the first page names (needs manage access).
    ///
    /// # Errors
    ///
    /// As [`Self::session_grants`].
    #[allow(
        clippy::future_not_send,
        reason = "Send-ness follows the host transport; WASM transports are !Send by design"
    )]
    pub async fn session_permissions(
        &self,
        session_id: &str,
    ) -> Result<SessionPermissions, SessionError> {
        let result = async {
            validate_identifier(session_id)?;
            let path = format!("/v1/sessions/{session_id}/permissions");
            let malformed = |detail: String| SessionError::MalformedResponse {
                detail: format!("{path}: {detail}"),
            };
            let mut grants = Vec::new();
            let mut managed_by = None;
            let mut cursors = BTreeSet::new();
            let mut after: Option<String> = None;
            for _ in 0..MAX_GRANT_PAGES {
                let mut query = vec![("limit", "100".to_owned())];
                if let Some(cursor) = &after {
                    query.push(("after", cursor.clone()));
                }
                let value = self.get_json(&path, &query).await?;
                let object = as_object(&value, "permissions").map_err(malformed)?;
                if after.is_none() {
                    managed_by = managing_automation(object).map_err(malformed)?;
                }
                for row in opt_array(object, "permissions")
                    .map_err(malformed)?
                    .ok_or_else(|| malformed("`permissions` is missing".into()))?
                {
                    grants.push(decode_grant(row).map_err(malformed)?);
                }
                match opt_str(object, "next_cursor").map_err(malformed)? {
                    None => break,
                    Some(cursor) if cursors.insert(cursor.clone()) => after = Some(cursor),
                    Some(_) => return Err(SessionError::InvalidPagination),
                }
            }
            Ok(SessionPermissions { grants, managed_by })
        }
        .await;
        self.dispatch();
        result
    }

    /// Grants `user_id` `level` (1 read, 2 edit, 3 manage) on `session_id`, or changes it.
    ///
    /// # Errors
    ///
    /// [`SessionError::InvalidIdentifier`] before any request (also for a level outside 1 to 3),
    /// and the write errors: `Rejected` with the server's reason (sharing off, a home-folder
    /// workspace), `Forbidden`, `DeliveryUncertain`.
    #[allow(
        clippy::future_not_send,
        reason = "Send-ness follows the host transport; WASM transports are !Send by design"
    )]
    pub async fn grant_session_access(
        &self,
        session_id: &str,
        user_id: &str,
        level: u8,
    ) -> Result<SessionGrant, SessionError> {
        let result = async {
            validate_identifier(session_id)?;
            let user_id = grantee_id(user_id)?;
            if !(1..=3).contains(&level) {
                return Err(SessionError::InvalidIdentifier {
                    value: level.to_string(),
                });
            }
            let path = format!("/v1/sessions/{session_id}/permissions");
            let body = json!({"user_id": user_id, "level": level});
            let value = self.write_json("PUT", &path, &body).await?;
            decode_grant(&value).map_err(|detail| SessionError::DeliveryUncertain {
                detail: format!("unreadable acknowledgement from {path}: {detail}"),
            })
        }
        .await;
        self.dispatch();
        result
    }

    /// Removes `user_id`'s grant on `session_id` (your own leaves the session).
    ///
    /// # Errors
    ///
    /// [`SessionError::InvalidIdentifier`] before any request, and the write errors.
    #[allow(
        clippy::future_not_send,
        reason = "Send-ness follows the host transport; WASM transports are !Send by design"
    )]
    pub async fn revoke_session_access(
        &self,
        session_id: &str,
        user_id: &str,
    ) -> Result<(), SessionError> {
        let result = async {
            validate_identifier(session_id)?;
            let user_id = grantee_id(user_id)?;
            let path = format!("/v1/sessions/{session_id}/permissions/{user_id}");
            self.write(self.prepare("DELETE", &path, &[], None)?)
                .await
                .map(|_| ())
        }
        .await;
        self.dispatch();
        result
    }
}

#[cfg(test)]
mod tests {
    use futures::executor::block_on;

    use super::super::test_support::{Reply, RouteTransport, body_json, connected, path_of};
    use super::*;

    #[test]
    fn folder_policy_and_grantee_validation() {
        use SessionError as E;
        for b in "/ /root /Users/bob /home/alice/ /var/home/carol /home/alice/proj/..".split(' ') {
            assert!(workspace_sharing_blocked(b), "{b}");
        }
        for o in "/home/alice/proj /Users /srv/app relative/path".split(' ') {
            assert!(!workspace_sharing_blocked(o), "{o}");
        }
        assert!(!workspace_sharing_blocked(""));
        let max = "界".repeat(128);
        assert_eq!(grantee_id(&format!(" {max} ")).unwrap(), max);
        assert!(grantee_id(&format!("{max}a")).is_err());
        assert_eq!(grantee_id(PUBLIC_GRANTEE).unwrap(), PUBLIC_GRANTEE);
        let core = connected(RouteTransport::local());
        let bad = [
            ("", 1),
            ("a/b", 1),
            ("ok", 4),
            ("ok", 0),
            (" __public__", 1),
        ];
        for (u, lvl) in bad {
            let err = block_on(core.grant_session_access("conv_a", u, lvl)).unwrap_err();
            assert!(matches!(err, E::InvalidIdentifier { .. }));
        }
        assert_eq!(core.transport().writes(), []);
    }

    #[test]
    fn grants_pagination_writes_and_errors() {
        use SessionError as E;
        const PERMS: &str = "/v1/sessions/conv_a/permissions";
        let t = RouteTransport::local();
        let p1 = r#"{"permissions":[{"user_id":"owner@x.com","conversation_id":"conv_a","level":4}],"next_cursor":"o"}"#;
        let p2 = r#"{"permissions":[{"user_id":"__public__","conversation_id":"conv_a","level":1}],"next_cursor":null}"#;
        let pair = vec![Reply::json(200, p1), Reply::json(200, p2)];
        t.enqueue("GET", PERMS, pair);
        let bob = r#"{"user_id":"bob@x.com","conversation_id":"conv_a","level":2}"#;
        t.ok(PERMS, bob);
        let del = "/v1/sessions/conv_a/permissions/bob@x.com";
        t.respond(Some("DELETE"), del, None, Reply::json(204, ""));
        let core = connected(t);
        let grants = block_on(core.session_grants("conv_a")).unwrap();
        assert_eq!(grants.len(), 2);
        assert!(grants[0].is_owner());
        assert_eq!(grants[1].user_id, PUBLIC_GRANTEE);
        let g = block_on(core.grant_session_access("conv_a", " bob@x.com ", 2)).unwrap();
        assert_eq!(g.level, 2);
        block_on(core.revoke_session_access("conv_a", "bob@x.com")).unwrap();
        let body = body_json(&core.transport().writes()[0]);
        assert_eq!(body, json!({"user_id": "bob@x.com", "level": 2}));

        core.transport()
            .ok("/v1/sessions/s1/permissions", r#"{"user_id":5}"#);
        let unc = block_on(core.grant_session_access("s1", "ada", 2)).unwrap_err();
        assert!(matches!(unc, E::DeliveryUncertain { .. }));
        core.transport().ok("/v1/sessions/conv_b/permissions", "[]");
        let mal = block_on(core.session_grants("conv_b")).unwrap_err();
        assert!(matches!(mal, E::MalformedResponse { .. }));

        let page =
            |c: &str| Reply::json(200, format!(r#"{{"permissions":[],"next_cursor":"{c}"}}"#));
        core.transport()
            .enqueue("GET", PERMS, vec![page("a"), page("a")]);
        let cyc = block_on(core.session_grants("conv_a"));
        assert_eq!(cyc, Err(E::InvalidPagination));
        let capped = connected(RouteTransport::local());
        let pages = (0..=MAX_GRANT_PAGES)
            .map(|i| page(&format!("c{i}")))
            .collect();
        capped.transport().enqueue("GET", PERMS, pages);
        assert_eq!(block_on(capped.session_grants("conv_a")).unwrap(), []);
        let taken = capped.transport().taken();
        let reads = taken
            .iter()
            .filter(|r| path_of(r).ends_with("/permissions"))
            .count();
        assert_eq!(reads, MAX_GRANT_PAGES);
    }
}

#[cfg(test)]
#[path = "share_tests.rs"]
mod permission_tests;
