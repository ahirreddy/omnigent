//! Session sharing: the grants on a session, `GET`, `PUT` and `DELETE /v1/sessions/{id}/permissions` (`omnigent/server/routes/sessions/routes_permissions.py`).

use serde_json::{Value, json};

use super::json::Obj;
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
        pub user_id: String, pub level: u8,
    }
    #[derive(Debug, Clone, PartialEq, Eq, Hash)] #[cfg_attr(feature = "uniffi", derive(uniffi::Record))] pub struct ManagingAutomation => "Automation managing a session's shares." {
        pub id: String, pub name: String,
    }
    #[derive(Debug, Clone, PartialEq, Eq)] pub struct SessionPermissions => "A session's sharing grants and managing automation." {
        pub grants: Vec<SessionGrant>, pub managed_by: Option<ManagingAutomation>,
    }
    #[derive(Debug, Clone, PartialEq, Eq, Hash)] #[cfg_attr(feature = "uniffi", derive(uniffi::Record))] pub struct WorkspaceSharing => "Session workspace file-sharing state." {
        pub enabled: bool, pub workspace: Option<String>,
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

fn managing_automation(obj: Obj<'_>) -> Result<Option<ManagingAutomation>, String> {
    obj.obj("managed_by_automation")?
        .map(|a| {
            Ok(ManagingAutomation {
                id: a.req_str("id")?,
                name: a.str_or("name")?,
            })
        })
        .transpose()
}

fn decode_grant(value: &Value) -> Result<SessionGrant, String> {
    let obj = Obj::of(value, "permission")?;
    let level = obj.req_u64("level")?;
    Ok(SessionGrant {
        user_id: obj.req_str("user_id")?,
        level: u8::try_from(level).map_err(|_| "`level` is out of range".to_owned())?,
    })
}

impl<T: HttpTransport> ClientCore<T> {
    /// Every grant on `session_id`, following `next_cursor` (needs manage access).
    pub async fn session_grants(
        &self,
        session_id: &str,
    ) -> Result<Vec<SessionGrant>, SessionError> {
        self.session_permissions(session_id)
            .await
            .map(|permissions| permissions.grants)
    }

    /// Whether people with read access may browse `session_id`'s files, and its folder (`GET /v1/sessions/{id}`).
    pub async fn workspace_sharing(
        &self,
        session_id: &str,
    ) -> Result<WorkspaceSharing, SessionError> {
        let path = session_path(session_id, "")?;
        WorkspaceSharing::from_snapshot(&path, dispatch!(self, self.get_json(&path, &[]).await)?)
    }

    /// Lets people with read access browse `session_id`'s files, or stops it (needs manage access).
    pub async fn set_workspace_sharing(
        &self,
        session_id: &str,
        enabled: bool,
    ) -> Result<WorkspaceSharing, SessionError> {
        let path = session_path(session_id, "")?;
        let val = dispatch!(
            self,
            self.write_json("PATCH", &path, &json!({"share_workspace_files": enabled}))
                .await
        )?;
        WorkspaceSharing::from_snapshot(&path, val)
    }

    /// Every grant on `session_id`, following `next_cursor`, and the automation that keeps them, which the first page names (needs manage access).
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
                    let obj = Obj::of(value, "permissions").map_err(&err)?;
                    if after.is_none() {
                        managed_by = managing_automation(obj).map_err(&err)?;
                    }
                    Ok((
                        obj.req_list("permissions", decode_grant).map_err(&err)?,
                        obj.str("next_cursor").map_err(&err)?,
                    ))
                })
                .await?;
            Ok(SessionPermissions { grants, managed_by })
        })
    }

    /// Grants `user_id` `level` (1 read, 2 edit, 3 manage) on `session_id`, or changes it.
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
        self.write_acked(
            "PUT",
            &path,
            &json!({"user_id": user_id, "level": level}),
            decode_grant,
        )
        .await
    }

    /// Removes `user_id`'s grant on `session_id` (your own leaves the session).
    pub async fn revoke_session_access(
        &self,
        session_id: &str,
        user_id: &str,
    ) -> Result<(), SessionError> {
        let path = session_path(session_id, "/permissions")?;
        let user_id = grantee_id(user_id)?;
        self.delete(&format!("{path}/{user_id}")).await
    }
}

#[cfg(test)]
mod tests {
    use super::super::test_support::prelude::*;
    use super::*;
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
        asserts! { grantee_id(&format!("{max}a")).is_err(); grantee_id(PUBLIC_GRANTEE).is_ok(); }
        let t = RouteTransport::local();
        t.queue_ok("GET", PERMS, [
            r#"{"permissions":[{"user_id":"owner@x.com","conversation_id":"conv_a","level":4}],"next_cursor":"o"}"#,
            r#"{"permissions":[{"user_id":"__public__","conversation_id":"conv_a","level":1}],"next_cursor":null}"#,
        ])
        .ok(PERMS, r#"{"user_id":"bob@x.com","conversation_id":"conv_a","level":2}"#)
        .on("DELETE", "/v1/sessions/conv_a/permissions/bob@x.com", 204, "");
        let core = connected(t);
        for_cases! { (u, lvl) in { ("", 1); ("a/b", 1); ("ok", 4); ("ok", 0); (" __public__", 1); } {
            chk! { run(core.grant_session_access("conv_a", u, lvl)) => Err(E::InvalidIdentifier { .. }); }
        }}
        let writes_before = core.transport().writes().len();
        let grants = run(core.session_grants("conv_a")).unwrap();
        let granted = run(core.grant_session_access("conv_a", " bob@x.com ", 2))
            .unwrap()
            .level;
        run(core.revoke_session_access("conv_a", "bob@x.com")).unwrap();
        asserts! { grants.len() == 2 && grants[0].is_owner() && grants[1].user_id == PUBLIC_GRANTEE; }
        eqs! {
            (grantee_id(&format!(" {max} ")).unwrap(), writes_before, granted) => (max.as_str(), 0, 2);
            body_json(&core.transport().writes()[0]) => json!({"user_id": "bob@x.com", "level": 2});
        }
    }

    #[test]
    fn grant_errors_and_pagination_guards() {
        use SessionError as E;
        let core = connected(RouteTransport::local());
        let page = |c: &str| format!(r#"{{"permissions":[],"next_cursor":"{c}"}}"#);
        core.transport()
            .ok("/v1/sessions/s1/permissions", r#"{"user_id":5}"#)
            .ok("/v1/sessions/conv_b/permissions", "[]")
            .queue_ok("GET", PERMS, [page("a"), page("a")]);
        chk! {
            run(core.grant_session_access("s1", "ada", 2)) => Err(E::DeliveryUncertain { .. });
            run(core.session_grants("conv_b")) => Err(E::MalformedResponse { .. });
        }
        let capped = core_queue_ok(
            "GET",
            PERMS,
            (0..=MAX_GRANT_PAGES).map(|i| page(&format!("c{i}"))),
        );
        eqs! {
            run(core.session_grants("conv_a")) => Err(E::InvalidPagination);
            run(capped.session_grants("conv_a")).unwrap() => [];
            capped.transport().taken().iter().filter(|r| path_of(r).ends_with("/permissions")).count() => MAX_GRANT_PAGES;
        }
    }
}
#[cfg(test)]
#[path = "share_tests.rs"]
mod permission_tests;
