//! FFI contract tests: error marshaling, host handles, and settings/config boundary.

#![allow(clippy::too_many_lines, reason = "consolidated test cases")]
use std::collections::HashMap;
use std::sync::atomic::{AtomicUsize, Ordering};
use std::sync::{Arc, Mutex};

use futures::executor::block_on;
use omnigent_core as core;
use omnigent_core::SessionError;
use omnigent_core::auth::SecureStoreError as CoreStoreError;
use omnigent_core::auth::databricks::DatabricksError;
use omnigent_core::auth::errors::{HostedAuthError, OidcError};
use omnigent_core::config::managed::ManagedConfigError;
use omnigent_core::realtime::LinkError;

use crate::config::{ManagedPreferences, SettingsStore};
use crate::connection::{DeepLinkPolicy, DeepLinkRoute, parse_deep_link};
use crate::engine::lock;
use crate::errors::{
    AuthErrorKind, AuthFailure, CoreError, DatabricksErrorKind, LinkErrorKind, OidcErrorKind,
    SessionErrorKind, TransportErrorKind, core_error,
};
use crate::events::CoreListener;
use crate::host::{
    CoreTask, EntropyError, EntropySource, ForeignEntropy, HttpResponse, HttpTransport,
    ManagedPreferenceSource, SecureStoreError, SettingsStorage, SettingsStorageError,
    TransportError,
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
    let off = TransportError::Offline {
        message: "x".into(),
    };
    let cfg = ManagedConfigError::TooManyServers {
        domain: Some("ai.omnigent.mac".into()),
        count: 9,
    };
    let locked = CoreStoreError::Unavailable {
        message: "locked".into(),
    };
    let unauth = SessionError::Unauthorized {
        reason: Some("expired".into()),
    };
    let no_grant = OidcError::NoStoredGrant {
        host: "h.example.com".into(),
    };
    check!(
        off.into(),
        false,
        CoreError::Transport {
            kind: TransportErrorKind::Offline,
            ..
        }
    );
    check!(core_error(cfg), false, CoreError::ManagedConfig { domain: Some(d), .. } if d == "ai.omnigent.mac");
    check!(
        locked.into(),
        false,
        CoreError::SecureStore {
            unavailable: true,
            ..
        }
    );
    check!(
        unauth.into(),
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
        core_error(no_grant),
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

#[derive(Default)]
struct MemSettings(Mutex<HashMap<String, String>>);
impl SettingsStorage for MemSettings {
    fn get(&self, key: String) -> Result<Option<String>, SettingsStorageError> {
        Ok(lock(&self.0).get(&key).cloned())
    }
    fn set(&self, key: String, value: Option<String>) -> Result<(), SettingsStorageError> {
        let mut map = lock(&self.0);
        if let Some(v) = value {
            map.insert(key, v);
        } else {
            map.remove(&key);
        }
        drop(map);
        Ok(())
    }
}

struct StubPrefs;
impl ManagedPreferenceSource for StubPrefs {
    fn value(&self, key: String, _domain: String) -> Option<String> {
        (key == "serverUrls").then(|| r#"["https://omnigent.example.com"]"#.into())
    }
    fn is_forced(&self, _key: String, _domain: String) -> bool {
        true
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
fn host_redaction_callback_errors_handles_and_config_boundary() {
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

    let store = SettingsStore::load(Arc::new(MemSettings::default())).unwrap();
    store
        .set_server_url(Some("https://omnigent.example.com".into()))
        .unwrap();
    assert_eq!(
        store.server_url().as_deref(),
        Some("https://omnigent.example.com")
    );
    let prefs = ManagedPreferences::new(vec!["ai.omnigent.mac".into()], Arc::new(StubPrefs));
    assert_eq!(prefs.servers().unwrap().servers.len(), 1);
    let link = parse_deep_link(
        "omnigent://omnigent.example.com/c/conv_1".into(),
        DeepLinkPolicy::Desktop,
    )
    .unwrap();
    assert_eq!(
        link.route,
        DeepLinkRoute::Conversation {
            session_id: "conv_1".into()
        }
    );
    assert_eq!(
        workspace_decompress_lzo(vec![0x11, 0x00, 0x00], 0),
        Some(Vec::new())
    );
}
