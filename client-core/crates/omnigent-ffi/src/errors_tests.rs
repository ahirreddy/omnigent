//! Smoke test covering every top-level `CoreError` variant and sign-in classification.

use omnigent_core as core;
use omnigent_core::SessionError;
use omnigent_core::attachments::AttachmentError;
use omnigent_core::auth::databricks::DatabricksError;
use omnigent_core::auth::errors::{HostedAuthError, OidcError};
use omnigent_core::auth::{EntropyError, SecureStoreError};
use omnigent_core::config::managed::ManagedConfigError;
use omnigent_core::config::settings::SettingsError;
use omnigent_core::deeplink::DeepLinkError;
use omnigent_core::http::TransportError;
use omnigent_core::notifications::NotificationError;
use omnigent_core::realtime::{LinkError, WatchError};
use omnigent_core::reconcile::{ConfigurationReadError, SyncError};
use omnigent_core::reducer::RowOpError;

use crate::errors::{
    AuthErrorKind, AuthFailure, CoreError, DatabricksErrorKind, LinkErrorKind, OidcErrorKind,
    SessionErrorKind, TransportErrorKind, core_error,
};
use crate::remote_browser::RemoteBrowserErrorKind;
use crate::terminal::TerminalErrorKind;
use crate::workspace::WorkspaceErrorKind;

#[test]
fn transport_and_sync_core_errors_marshal() {
    let errors: [CoreError; 8] = [
        core::CoreError::InvalidUrl {
            message: "bad".into(),
        }
        .into(),
        TransportError::Offline {
            message: "no route".into(),
        }
        .into(),
        core::CoreError::HttpStatus {
            status: 503,
            body: "é".repeat(1_500),
        }
        .into(),
        core::CoreError::Decode {
            message: "bad".into(),
        }
        .into(),
        core_error(WatchError::LimitExceeded {
            requested: 2,
            limit: 1,
        }),
        core_error(SyncError::BufferOverflow { limit: 3 }),
        core_error(ConfigurationReadError::ChangedElsewhere),
        core_error(RowOpError::OutOfBounds { index: 2, len: 1 }),
    ];
    assert!(matches!(
        &errors[1],
        CoreError::Transport {
            kind: TransportErrorKind::Offline,
            ..
        }
    ));
    assert!(
        matches!(&errors[2], CoreError::HttpStatus { status: 503, body } if body.chars().count() == 1_000)
    );
    assert!(errors.iter().all(|error| !error.to_string().is_empty()));
}

#[test]
fn host_and_resource_core_errors_marshal() {
    let errors: [CoreError; 12] = [
        core_error(SettingsError::ImportNotAnObject),
        core_error(ManagedConfigError::TooManyServers {
            domain: Some("ai.omnigent.mac".into()),
            count: 99,
        }),
        core_error(DeepLinkError::UnsupportedScheme),
        core_error(NotificationError::MissingPayload),
        SecureStoreError::Unavailable {
            message: "locked".into(),
        }
        .into(),
        EntropyError::Unavailable {
            message: "none".into(),
        }
        .into(),
        AttachmentError::TooLarge { limit: 5 }.into(),
        CoreError::Workspace {
            kind: WorkspaceErrorKind::NotConnected,
            message: "x".into(),
            requires_sign_in: true,
        },
        CoreError::Terminal {
            kind: TerminalErrorKind::NotConnected,
            message: "x".into(),
            requires_sign_in: true,
        },
        CoreError::RemoteBrowser {
            kind: RemoteBrowserErrorKind::InvalidIdentifier,
            message: "x".into(),
            requires_sign_in: false,
        },
        CoreError::invalid_state("x"),
        CoreError::MessageCache {
            message: "corrupt".into(),
        },
    ];
    assert!(
        matches!(&errors[1], CoreError::ManagedConfig { domain: Some(domain), .. } if domain == "ai.omnigent.mac")
    );
    assert!(matches!(
        &errors[4],
        CoreError::SecureStore {
            unavailable: true,
            ..
        }
    ));
    assert!(errors[7].requires_sign_in() && errors[8].requires_sign_in());
    assert!(!errors[9].requires_sign_in() && !errors[10].requires_sign_in());
    assert!(errors.iter().all(|error| !error.to_string().is_empty()));
}

#[test]
fn auth_and_session_core_errors_classify_sign_in() {
    let session = CoreError::from(SessionError::Unauthorized {
        reason: Some("expired".into()),
    });
    assert!(matches!(
        session,
        CoreError::Session {
            kind: SessionErrorKind::Unauthorized,
            requires_sign_in: true,
            ..
        }
    ));
    let auth = core_error(HostedAuthError::CredentialExpired);
    assert!(matches!(
        auth,
        CoreError::Auth {
            kind: AuthErrorKind::CredentialExpired,
            failure: AuthFailure::Expired,
            ..
        }
    ));
    let oidc = core_error(OidcError::NoStoredGrant {
        host: "h.example.com".into(),
    });
    assert!(matches!(
        oidc,
        CoreError::Oidc {
            kind: OidcErrorKind::NoStoredGrant,
            failure: AuthFailure::SignInRequired,
            ..
        }
    ));
    let link = core_error(LinkError::HttpStatus { status: 401 });
    assert!(matches!(
        link,
        CoreError::Link {
            kind: LinkErrorKind::HttpStatus,
            requires_sign_in: true,
            ..
        }
    ));
    let databricks = CoreError::from(DatabricksError::CredentialsChanged);
    assert!(matches!(
        databricks,
        CoreError::Databricks {
            kind: DatabricksErrorKind::CredentialsChanged,
            requires_sign_in: true,
            ..
        }
    ));
    assert!(
        [session, auth, oidc, link, databricks]
            .iter()
            .all(CoreError::requires_sign_in)
    );
    assert!(!CoreError::from(DatabricksError::Cancelled).requires_sign_in());
}
