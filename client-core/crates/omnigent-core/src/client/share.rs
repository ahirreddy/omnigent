//! Session sharing: the grants on a session, `GET`, `PUT` and `DELETE /v1/sessions/{id}/permissions` (`omnigent/server/routes/sessions/routes_permissions.py`).

use serde_json::{Value, json};

use super::json::{as_object, opt_str, req_array, req_str, req_u64};
use super::requests::{invalid_identifier, malformed, session_path};
use super::sessions::decode_snapshot_value;
use super::{ClientCore, SessionError};
use crate::http::HttpTransport;
use crate::macros::pub_structs;

/// The grantee that means anyone with the link.
pub const PUBLIC_GRANTEE: &str = "__public__";

const MAX_GRANTEE_ID_CHARS: usize = 128;

const MAX_GRANT_PAGES: usize = 10;

/// Whether `workspace` is a home or root folder, which a `restricted_read_only` server refuses to share (the web's `workspaceSharingBlocked`).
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

pub_structs! {
    #[derive(Debug, Clone, PartialEq, Eq)] pub struct SessionGrant => "One grant on a session." {
        pub user_id: String => "The grantee: a user id or email, or [`PUBLIC_GRANTEE`].",
        pub level: u8 => "1 read, 2 edit, 3 manage, 4 owner.",
    }
    #[derive(Debug, Clone, PartialEq, Eq, Hash)] #[cfg_attr(feature = "uniffi", derive(uniffi::Record))] pub struct ManagingAutomation => "The automation that keeps a session's shares (`managed_by_automation`): each of its runs, and each change to its sharing, replaces them with its own list." {
        pub id: String => "Its id.",
        pub name: String => "Its name.",
    }
    #[derive(Debug, Clone, PartialEq, Eq)] pub struct SessionPermissions => "A session's sharing as its permissions page reads." {
        pub grants: Vec<SessionGrant> => "Every grant, the owner's included.",
        pub managed_by: Option<ManagingAutomation> => "The automation that keeps the shares, when one does.",
    }
    #[derive(Debug, Clone, PartialEq, Eq, Hash)] #[cfg_attr(feature = "uniffi", derive(uniffi::Record))] pub struct WorkspaceSharing => "Whether people with read access may browse a session's files (`share_workspace_files`), and the folder they would browse." {
        pub enabled: bool => "Read access includes the session's files and changes.",
        pub workspace: Option<String> => "The session's working directory; `None` when it has none, so there is nothing to share.",
    }
}

impl WorkspaceSharing {
    fn from_snapshot(path: &str, value: Value) -> Result<Self, SessionError> {
        let decoded = decode_snapshot_value(value).map_err(malformed(path))?;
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
        return Err(invalid_identifier(value));
    }
    Ok(trimmed)
}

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
    let level = req_u64(object, "level")?;
    Ok(SessionGrant {
        user_id: req_str(object, "user_id")?,
        level: u8::try_from(level).map_err(|_| "`level` is out of range".to_owned())?,
    })
}

impl<T: HttpTransport> ClientCore<T> {
    /// Every grant on `session_id`, following `next_cursor` (needs manage access).
    /// # Errors
    /// [`SessionError::InvalidIdentifier`] before any request, the read errors (`Forbidden` below manage access), [`SessionError::MalformedResponse`] and [`SessionError::InvalidPagination`].
    pub async fn session_grants(
        &self,
        session_id: &str,
    ) -> Result<Vec<SessionGrant>, SessionError> {
        self.session_permissions(session_id)
            .await
            .map(|permissions| permissions.grants)
    }

    /// Whether people with read access may browse `session_id`'s files, and its folder (`GET /v1/sessions/{id}`).
    /// # Errors
    /// `InvalidIdentifier`; the read errors; [`SessionError::MalformedResponse`].
    pub async fn workspace_sharing(
        &self,
        session_id: &str,
    ) -> Result<WorkspaceSharing, SessionError> {
        let path = session_path(session_id, "")?;
        let result = self.get_json(&path, &[]).await;
        self.dispatch();
        WorkspaceSharing::from_snapshot(&path, result?)
    }

    /// Lets people with read access browse `session_id`'s files, or stops it (needs manage access).
    /// # Errors
    /// `InvalidIdentifier`; the write errors; [`SessionError::MalformedResponse`] for an unreadable answer.
    pub async fn set_workspace_sharing(
        &self,
        session_id: &str,
        enabled: bool,
    ) -> Result<WorkspaceSharing, SessionError> {
        let path = session_path(session_id, "")?;
        let result = self
            .write_json("PATCH", &path, &json!({"share_workspace_files": enabled}))
            .await;
        self.dispatch();
        WorkspaceSharing::from_snapshot(&path, result?)
    }

    /// Every grant on `session_id`, following `next_cursor`, and the automation that keeps them, which the first page names (needs manage access).
    /// # Errors
    /// As [`Self::session_grants`].
    pub async fn session_permissions(
        &self,
        session_id: &str,
    ) -> Result<SessionPermissions, SessionError> {
        dispatched!(self, {
            let path = session_path(session_id, "/permissions")?;
            let err = malformed(&path);
            let mut managed_by = None;
            let query = [("limit", "100".to_owned())];
            let grants = self
                .collect_pages(&path, &query, MAX_GRANT_PAGES, |value, after| {
                    let object = as_object(value, "permissions").map_err(&err)?;
                    if after.is_none() {
                        managed_by = managing_automation(object).map_err(&err)?;
                    }
                    let rows = req_array(object, "permissions")
                        .map_err(&err)?
                        .iter()
                        .map(decode_grant)
                        .collect::<Result<Vec<_>, _>>()
                        .map_err(&err)?;
                    Ok((rows, opt_str(object, "next_cursor").map_err(&err)?))
                })
                .await?;
            Ok(SessionPermissions { grants, managed_by })
        })
    }

    /// Grants `user_id` `level` (1 read, 2 edit, 3 manage) on `session_id`, or changes it.
    /// # Errors
    /// [`SessionError::InvalidIdentifier`] before any request (also for a level outside 1 to 3), and the write errors: `Rejected` with the server's reason (sharing off, a home-folder workspace), `Forbidden`, `DeliveryUncertain`.
    pub async fn grant_session_access(
        &self,
        session_id: &str,
        user_id: &str,
        level: u8,
    ) -> Result<SessionGrant, SessionError> {
        let path = session_path(session_id, "/permissions")?;
        let user_id = grantee_id(user_id)?;
        if !(1..=3).contains(&level) {
            return Err(invalid_identifier(level.to_string()));
        }
        let body = json!({"user_id": user_id, "level": level});
        self.write_acked("PUT", &path, &body, decode_grant).await
    }

    /// Removes `user_id`'s grant on `session_id` (your own leaves the session).
    /// # Errors
    /// [`SessionError::InvalidIdentifier`] before any request, and the write errors.
    pub async fn revoke_session_access(
        &self,
        session_id: &str,
        user_id: &str,
    ) -> Result<(), SessionError> {
        let path = session_path(session_id, "/permissions")?;
        let user_id = grantee_id(user_id)?;
        self.write_empty("DELETE", &format!("{path}/{user_id}"), None)
            .await
    }
}

#[cfg(test)]
mod tests {
    use super::super::test_support::{RouteTransport, body_json, connected, path_of};
    use super::*;
    use futures::executor::block_on;
    const PERMS: &str = "/v1/sessions/conv_a/permissions";

    #[test]
    fn policy_validation_and_grant_crud() {
        use SessionError as E;
        for b in "/ /root /Users/bob /home/alice/ /var/home/carol /home/alice/proj/..".split(' ') {
            assert!(workspace_sharing_blocked(b), "{b}");
        }
        for o in [
            "",
            "/home/alice/proj",
            "/Users",
            "/srv/app",
            "relative/path",
        ] {
            assert!(!workspace_sharing_blocked(o), "{o}");
        }
        let max = "界".repeat(128);
        assert_eq!(grantee_id(&format!(" {max} ")).unwrap(), max);
        assert!(grantee_id(&format!("{max}a")).is_err() && grantee_id(PUBLIC_GRANTEE).is_ok());
        let t = RouteTransport::local();
        t.queue_ok("GET", PERMS, [
            r#"{"permissions":[{"user_id":"owner@x.com","conversation_id":"conv_a","level":4}],"next_cursor":"o"}"#,
            r#"{"permissions":[{"user_id":"__public__","conversation_id":"conv_a","level":1}],"next_cursor":null}"#,
        ]);
        t.ok(
            PERMS,
            r#"{"user_id":"bob@x.com","conversation_id":"conv_a","level":2}"#,
        );
        t.on(
            "DELETE",
            "/v1/sessions/conv_a/permissions/bob@x.com",
            204,
            "",
        );
        let core = connected(t);
        for (u, lvl) in [
            ("", 1),
            ("a/b", 1),
            ("ok", 4),
            ("ok", 0),
            (" __public__", 1),
        ] {
            assert!(matches!(
                block_on(core.grant_session_access("conv_a", u, lvl)),
                Err(E::InvalidIdentifier { .. })
            ));
        }
        assert_eq!(core.transport().writes().len(), 0);
        let grants = block_on(core.session_grants("conv_a")).unwrap();
        assert!(grants.len() == 2 && grants[0].is_owner() && grants[1].user_id == PUBLIC_GRANTEE);
        assert_eq!(
            block_on(core.grant_session_access("conv_a", " bob@x.com ", 2))
                .unwrap()
                .level,
            2
        );
        block_on(core.revoke_session_access("conv_a", "bob@x.com")).unwrap();
        assert_eq!(
            body_json(&core.transport().writes()[0]),
            json!({"user_id": "bob@x.com", "level": 2})
        );
    }

    #[test]
    fn grant_errors_and_pagination_guards() {
        use SessionError as E;
        let core = connected(RouteTransport::local());
        core.transport()
            .ok("/v1/sessions/s1/permissions", r#"{"user_id":5}"#);
        assert!(matches!(
            block_on(core.grant_session_access("s1", "ada", 2)),
            Err(E::DeliveryUncertain { .. })
        ));
        core.transport().ok("/v1/sessions/conv_b/permissions", "[]");
        assert!(matches!(
            block_on(core.session_grants("conv_b")),
            Err(E::MalformedResponse { .. })
        ));
        let page = |c: &str| format!(r#"{{"permissions":[],"next_cursor":"{c}"}}"#);
        core.transport()
            .queue_ok("GET", PERMS, [page("a"), page("a")]);
        assert_eq!(
            block_on(core.session_grants("conv_a")),
            Err(E::InvalidPagination)
        );
        let capped = connected(RouteTransport::local());
        capped.transport().queue_ok(
            "GET",
            PERMS,
            (0..=MAX_GRANT_PAGES).map(|i| page(&format!("c{i}"))),
        );
        assert_eq!(block_on(capped.session_grants("conv_a")).unwrap(), []);
        assert_eq!(
            capped
                .transport()
                .taken()
                .iter()
                .filter(|r| path_of(r).ends_with("/permissions"))
                .count(),
            MAX_GRANT_PAGES
        );
    }
}
#[cfg(test)]
#[path = "share_tests.rs"]
mod permission_tests;
