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
    fn home_and_root_folders_are_blocked_as_the_web_blocks_them() {
        for blocked in [
            "/",
            "/root",
            "/Users/bob",
            "/home/alice/",
            "/var/home/carol",
            "/home/alice/proj/..",
            "/./Users//bob",
        ] {
            assert!(workspace_sharing_blocked(blocked), "{blocked}");
        }
        for open in [
            "/home/alice/proj",
            "/Users",
            "/srv/app",
            "relative/path",
            "",
            "/rootish",
        ] {
            assert!(!workspace_sharing_blocked(open), "{open}");
        }
    }

    #[test]
    fn an_unreadable_grant_acknowledgement_is_uncertain() {
        let transport = RouteTransport::local();
        transport.ok("/v1/sessions/s1/permissions", r#"{"user_id":5}"#);
        let core = connected(transport);
        assert!(matches!(
            block_on(core.grant_session_access("s1", "ada", 2)),
            Err(SessionError::DeliveryUncertain { detail }) if detail.contains("unreadable")
        ));
    }

    #[test]
    fn a_repeated_cursor_is_refused_and_a_runaway_listing_stops_at_its_cap() {
        let page = |cursor: &str| {
            Reply::json(
                200,
                format!(r#"{{"permissions":[],"next_cursor":"{cursor}"}}"#),
            )
        };
        let transport = RouteTransport::local();
        transport.enqueue(
            "GET",
            "/v1/sessions/conv_a/permissions",
            vec![page("a"), page("a")],
        );
        let core = connected(transport);
        assert_eq!(
            block_on(core.session_grants("conv_a")),
            Err(SessionError::InvalidPagination)
        );

        let transport = RouteTransport::local();
        transport.enqueue(
            "GET",
            "/v1/sessions/conv_a/permissions",
            (0..=MAX_GRANT_PAGES)
                .map(|index| page(&format!("c{index}")))
                .collect(),
        );
        let core = connected(transport);
        assert_eq!(block_on(core.session_grants("conv_a")).unwrap().len(), 0);
        let reads = core
            .transport()
            .taken()
            .iter()
            .filter(|request| path_of(request).ends_with("/permissions"))
            .count();
        assert_eq!(reads, MAX_GRANT_PAGES);
    }

    #[test]
    fn unreadable_grant_replies_are_reported_by_route() {
        let transport = RouteTransport::local();
        transport.ok("/v1/sessions/conv_a/permissions", "[]");
        let core = connected(transport);
        assert!(matches!(
            block_on(core.session_grants("conv_a")),
            Err(SessionError::MalformedResponse { detail }) if detail.contains("/permissions")
        ));
    }

    #[test]
    fn grants_page_and_writes_send_the_servers_shape() {
        let transport = RouteTransport::local();
        transport.enqueue(
            "GET",
            "/v1/sessions/conv_a/permissions",
            vec![
                Reply::json(
                    200,
                    r#"{"permissions":[{"user_id":"owner@x.com","conversation_id":"conv_a","level":4}],
                        "next_cursor":"owner@x.com"}"#,
                ),
                Reply::json(
                    200,
                    r#"{"permissions":[{"user_id":"__public__","conversation_id":"conv_a","level":1}],
                        "next_cursor":null}"#,
                ),
            ],
        );
        transport.ok(
            "/v1/sessions/conv_a/permissions",
            r#"{"user_id":"bob@x.com","conversation_id":"conv_a","level":2}"#,
        );
        transport.respond(
            Some("DELETE"),
            "/v1/sessions/conv_a/permissions/bob@x.com",
            None,
            Reply::json(204, ""),
        );
        let core = connected(transport);
        let grants = block_on(core.session_grants("conv_a")).unwrap();
        assert_eq!(grants.len(), 2);
        assert!(grants[0].is_owner());
        assert_eq!(grants[1].user_id, PUBLIC_GRANTEE);
        let granted = block_on(core.grant_session_access("conv_a", " bob@x.com ", 2)).unwrap();
        assert_eq!(granted.level, 2);
        block_on(core.revoke_session_access("conv_a", "bob@x.com")).unwrap();
        let writes = core.transport().writes();
        assert_eq!(
            body_json(&writes[0]),
            json!({"user_id": "bob@x.com", "level": 2})
        );
        assert_eq!(writes[1].method, "DELETE");
        assert_eq!(
            path_of(&writes[1]),
            "/v1/sessions/conv_a/permissions/bob@x.com"
        );
    }

    #[test]
    fn recipient_length_counts_unicode_scalars_and_preserves_identity() {
        let name = "界".repeat(128);
        let padded = format!(" {name} ");
        assert_eq!(grantee_id(&padded).unwrap(), name);
        assert!(grantee_id(&format!("{name}a")).is_err());
        assert_eq!(grantee_id(PUBLIC_GRANTEE).unwrap(), PUBLIC_GRANTEE);
        assert_eq!(grantee_id(" Alice ").unwrap(), "Alice");
        assert_eq!(grantee_id("__PUBLIC__").unwrap(), "__PUBLIC__");
    }

    #[test]
    fn bad_grantees_and_levels_send_nothing() {
        let core = connected(RouteTransport::local());
        let too_long = "a".repeat(129);
        for (user, level) in [
            ("", 1),
            ("a/b", 1),
            ("a b", 1),
            ("ok", 4),
            ("ok", 0),
            (&too_long, 1),
            (" __public__", 1),
            ("__public__\u{a0}", 2),
        ] {
            assert!(matches!(
                block_on(core.grant_session_access("conv_a", user, level)),
                Err(SessionError::InvalidIdentifier { .. })
            ));
        }
        assert_eq!(core.transport().writes().len(), 0);
    }
}

#[cfg(test)]
#[path = "share_tests.rs"]
mod permission_tests;
