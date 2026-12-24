//! Session sharing: a session's grants, granting and revoking. The REST calls are the core
//! client's (`omnigent_core::client::share`).

use omnigent_core::share as core;
pub use omnigent_core::share::{ManagingAutomation, WorkspaceSharing};

use crate::client::ClientCore;
use crate::macros::{map_struct, session_methods};

/// The grantee that means anyone with the link.
#[must_use]
#[uniffi::export]
pub fn public_grantee() -> String {
    core::PUBLIC_GRANTEE.to_owned()
}

/// One grant on a session.
#[derive(Debug, Clone, PartialEq, Eq, Hash, uniffi::Record)]
pub struct SessionGrant {
    /// The grantee: a user id or email, or `public_grantee()`.
    pub user_id: String,
    /// 1 read, 2 edit, 3 manage, 4 owner.
    pub level: u8,
    /// The owner's own grant, which cannot be changed.
    pub is_owner: bool,
}

impl From<core::SessionGrant> for SessionGrant {
    fn from(grant: core::SessionGrant) -> Self {
        Self {
            is_owner: grant.is_owner(),
            user_id: grant.user_id,
            level: grant.level,
        }
    }
}

/// A session's grants and the automation that keeps them, if one does.
#[derive(Debug, Clone, PartialEq, Eq, Hash, uniffi::Record)]
pub struct SessionPermissions {
    /// Every grant, the owner's included.
    pub grants: Vec<SessionGrant>,
    /// The automation whose runs replace the shares with its own list.
    pub managed_by: Option<ManagingAutomation>,
}

impl From<core::SessionPermissions> for SessionPermissions {
    fn from(permissions: core::SessionPermissions) -> Self {
        map_struct!(permissions => Self {
            same: [managed_by],
            vec_into: [grants],
        })
    }
}

session_methods! {
    /// Whether people with read access may browse `session_id`'s files, and its folder.
    async fn workspace_sharing(session_id: String) -> WorkspaceSharing
        => |s| s.workspace_sharing(&session_id);
    /// Lets people with read access browse `session_id`'s files, or stops it. Never retried.
    async fn set_workspace_sharing(session_id: String, enabled: bool) -> WorkspaceSharing
        => |s| s.set_workspace_sharing(&session_id, enabled);
    /// Every grant on `session_id`, and the automation that keeps them (needs manage access).
    async fn session_permissions(session_id: String) -> SessionPermissions
        => into |s| s.session_permissions(&session_id);
    /// Every grant on `session_id` (needs manage access).
    async fn session_grants(session_id: String) -> Vec<SessionGrant>
        => vec |s| s.session_grants(&session_id);
    /// Grants `user_id` `level` (1 read, 2 edit, 3 manage) on `session_id`. Never retried.
    async fn grant_session_access(
        session_id: String,
        user_id: String,
        level: u8,
    ) -> SessionGrant
        => into |s| s.grant_session_access(&session_id, &user_id, level);
    /// Removes `user_id`'s grant on `session_id`. Never retried.
    async fn revoke_session_access(session_id: String, user_id: String) -> ()
        => |s| s.revoke_session_access(&session_id, &user_id);
}
