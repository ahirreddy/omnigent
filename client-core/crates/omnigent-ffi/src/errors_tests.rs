//! FFI contract tests: error marshaling, host handles, and boundary conversions.

#![allow(clippy::too_many_lines, reason = "consolidated test cases")]

use std::sync::Arc;
use std::sync::atomic::{AtomicUsize, Ordering};

use futures::executor::block_on;
use omnigent_core as core;
use omnigent_core::SessionError;
use omnigent_core::auth::SecureStoreError as CoreStoreError;
use omnigent_core::auth::databricks::DatabricksError;
use omnigent_core::auth::errors::{HostedAuthError, OidcError};
use omnigent_core::config::managed::ManagedConfigError;
use omnigent_core::realtime::LinkError;

use crate::connection::{DeepLinkRoute, conversation_url};
use crate::errors::{
    AuthErrorKind, AuthFailure, CoreError, DatabricksErrorKind, LinkErrorKind, OidcErrorKind,
    SessionErrorKind, TransportErrorKind, core_error,
};
use crate::events::CoreListener;
use crate::host::{
    CoreTask, EntropyError, EntropySource, ForeignEntropy, HttpResponse, HttpTransport,
    SecureStoreError, SettingsStorageError, TransportError,
};
use crate::test_support::{FakeHttp, Recorder, hdr};
use crate::workspace::workspace_decompress_lzo;

#[test]
fn core_errors_marshal_truncate_and_classify_sign_in() {
    assert_eq!(crate::core_version(), env!("CARGO_PKG_VERSION"));
    let cap = CoreError::from(core::CoreError::HttpStatus {
        status: 503,
        body: "é".repeat(1_500),
    });
    assert!(
        matches!(&cap, CoreError::HttpStatus { status: 503, body } if body.chars().count() == 1_000)
    );
    macro_rules! check {
        ($e:expr, $si:expr, $pat:pat $(if $g:expr)?) => {{
            let e: CoreError = $e;
            assert!(!e.to_string().is_empty() && e.requires_sign_in() == $si, "{e:?}");
            assert!(matches!(&e, $pat $(if $g)?), "{e:?}");
        }};
    }
    check!(
        TransportError::Offline {
            message: "x".into()
        }
        .into(),
        false,
        CoreError::Transport {
            kind: TransportErrorKind::Offline,
            ..
        }
    );
    check!(
        core_error(ManagedConfigError::TooManyServers { domain: Some("ai.omnigent.mac".into()), count: 9 }),
        false,
        CoreError::ManagedConfig { domain: Some(d), .. } if d == "ai.omnigent.mac"
    );
    check!(
        CoreStoreError::Unavailable {
            message: "locked".into()
        }
        .into(),
        false,
        CoreError::SecureStore {
            unavailable: true,
            ..
        }
    );
    check!(
        SessionError::Unauthorized {
            reason: Some("expired".into())
        }
        .into(),
        true,
        CoreError::Session {
            kind: SessionErrorKind::Unauthorized,
            ..
        }
    );
    check!(
        core_error(HostedAuthError::CredentialExpired),
        true,
        CoreError::Auth {
            kind: AuthErrorKind::CredentialExpired,
            failure: AuthFailure::Expired,
            ..
        }
    );
    check!(
        core_error(OidcError::NoStoredGrant {
            host: "h.example.com".into()
        }),
        true,
        CoreError::Oidc {
            kind: OidcErrorKind::NoStoredGrant,
            failure: AuthFailure::SignInRequired,
            ..
        }
    );
    check!(
        core_error(LinkError::HttpStatus { status: 401 }),
        true,
        CoreError::Link {
            kind: LinkErrorKind::HttpStatus,
            ..
        }
    );
    check!(
        DatabricksError::CredentialsChanged.into(),
        true,
        CoreError::Databricks {
            kind: DatabricksErrorKind::CredentialsChanged,
            ..
        }
    );
    assert!(!CoreError::from(DatabricksError::Cancelled).requires_sign_in());
    assert!(!CoreError::invalid_state("x").requires_sign_in());
}

struct ShortEntropy;
impl EntropySource for ShortEntropy {
    fn random_bytes(&self, len: u32) -> Result<Vec<u8>, EntropyError> {
        Ok(vec![0; usize::try_from(len.saturating_sub(1)).unwrap()])
    }
}

fn crosses_the_boundary<T: ?Sized + uniffi::FfiConverterArc<crate::UniFfiTag>>(object: Arc<T>) {
    let lifted = T::try_lift(T::lower(Arc::clone(&object))).unwrap();
    assert!(Arc::ptr_eq(&object, &lifted));
    drop(lifted);
    let mut buf = Vec::new();
    T::write(Arc::clone(&object), &mut buf);
    let read = T::try_read(&mut buf.as_slice()).unwrap();
    assert!(Arc::ptr_eq(&object, &read));
    drop(read);
    assert_eq!(Arc::strong_count(&object), 1);
    assert!(T::try_read(&mut buf.get(..2).unwrap()).is_err());
}

#[test]
fn host_redaction_callback_errors_handles_and_boundary() {
    let h = hdr("Authorization", "Bearer secret");
    let resp = HttpResponse {
        status: 401,
        headers: vec![h.clone()],
        body: b"secret".to_vec(),
    };
    assert!(!format!("{h:?}").contains("secret") && !format!("{resp:?}").contains("secret"));

    let runs = Arc::new(AtomicUsize::new(0));
    let counted = Arc::clone(&runs);
    let task = CoreTask::new(async move {
        counted.fetch_add(1, Ordering::SeqCst);
    });
    block_on(task.run());
    block_on(task.run());
    assert_eq!(runs.load(Ordering::SeqCst), 1);

    let boom = || uniffi::UnexpectedUniFFICallbackError::new("boom");
    assert!(TransportError::from(boom()).to_string().contains("boom"));
    assert!(SecureStoreError::from(boom()).to_string().contains("boom"));
    assert!(EntropyError::from(boom()).to_string().contains("boom"));
    assert!(
        SettingsStorageError::from(boom())
            .to_string()
            .contains("boom")
    );
    assert_eq!(
        core::auth::EntropySource::random_bytes(&ForeignEntropy(Arc::new(ShortEntropy)), 4),
        Err(core::auth::EntropyError::ShortRead {
            requested: 4,
            received: 3
        })
    );

    crosses_the_boundary::<dyn HttpTransport>(Arc::new(FakeHttp::default()));
    crosses_the_boundary::<dyn CoreListener>(Arc::new(Recorder::default()));

    let url = conversation_url(
        "https://omnigent.example.com".into(),
        DeepLinkRoute::Conversation {
            session_id: "conv_1".into(),
        },
    )
    .unwrap();
    assert!(url.ends_with("/c/conv_1"));
    assert_eq!(
        workspace_decompress_lzo(vec![0x11, 0x00, 0x00], 0),
        Some(Vec::new())
    );
}
