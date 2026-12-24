//! FFI contract tests: error marshaling, host handles, config, links, and pure helpers.

#![allow(
    clippy::too_many_lines,
    reason = "table-driven boundary contract assertions"
)]

use std::collections::HashMap;
use std::sync::atomic::{AtomicUsize, Ordering};
use std::sync::{Arc, Mutex};

use futures::executor::block_on;
use omnigent_core as core;
use omnigent_core::SessionError;
use omnigent_core::attachments::AttachmentError;
use omnigent_core::auth::databricks::DatabricksError;
use omnigent_core::auth::errors::{HostedAuthError, OidcError};
use omnigent_core::auth::{EntropyError as CoreEntropyError, SecureStoreError as CoreStoreError};
use omnigent_core::config::managed::ManagedConfigError;
use omnigent_core::config::settings::SettingsError;
use omnigent_core::deeplink::DeepLinkError;
use omnigent_core::demo::DemoTransport;
use omnigent_core::notifications::NotificationError;
use omnigent_core::realtime::{LinkError, WatchError};
use omnigent_core::reconcile::{ConfigurationReadError, SyncError};
use omnigent_core::reducer::RowOpError;

use crate::config::{ManagedPreferences, SettingsStore};
use crate::connection::{
    DeepLinkPolicy, DeepLinkRoute, UrlPolicy, configured_host_aliases, conversation_url,
    normalize_server_url, parse_deep_link,
};
use crate::decisions::{FieldKind, FormField, validate_form};
use crate::engine::lock;
use crate::errors::{
    AuthErrorKind, AuthFailure, CoreError, DatabricksErrorKind, LinkErrorKind, OidcErrorKind,
    SessionErrorKind, TransportErrorKind, core_error,
};
use crate::events::CoreListener;
use crate::host::{
    ByteSink, Clock, CoreTask, EntropyError, EntropySource, EventStreamTransport, ForeignEntropy,
    ForeignHttp, ForeignStore, HttpHeader, HttpResponse, HttpTransport, ManagedPreferenceSource,
    MessageSink, Scheduler, SecureStore, SecureStoreError, SettingsStorage, SettingsStorageError,
    StreamHandle, TransportError, WebSocketHandle, WebSocketTransport,
};
use crate::inbox::html_source_range;
use crate::remote_browser::{RemoteBrowserErrorKind, RemoteBrowserListener};
use crate::runtime::{CoreTransport, Host};
use crate::terminal::{TerminalAttachListener, TerminalErrorKind};
use crate::test_support::{
    FakeHandle, FakeHttp, FakeSocket, FakeSockets, FakeStreams, FixedEntropy, Harness, ManualClock,
    MemoryStore, Recorder, TestScheduler,
};
use crate::workspace::{
    WorkspaceErrorKind, diff_workspace_texts, normalize_workspace_path, parse_unified_diff,
    workspace_decompress_lzo,
};

#[test]
fn core_errors_marshal_redact_and_classify_sign_in() {
    assert_eq!(crate::core_version(), env!("CARGO_PKG_VERSION"));
    let cap = CoreError::from(core::CoreError::HttpStatus {
        status: 503,
        body: "é".repeat(1_500),
    });
    assert!(
        matches!(&cap, CoreError::HttpStatus { status: 503, body } if body.chars().count() == 1_000)
    );

    let cases: [(CoreError, bool); 24] = [
        (
            core::CoreError::InvalidUrl {
                message: "bad".into(),
            }
            .into(),
            false,
        ),
        (
            TransportError::Offline {
                message: "no route".into(),
            }
            .into(),
            false,
        ),
        (cap, false),
        (
            core::CoreError::Decode {
                message: "bad".into(),
            }
            .into(),
            false,
        ),
        (
            core_error(WatchError::LimitExceeded {
                requested: 2,
                limit: 1,
            }),
            false,
        ),
        (core_error(SyncError::BufferOverflow { limit: 3 }), false),
        (core_error(ConfigurationReadError::ChangedElsewhere), false),
        (
            core_error(RowOpError::OutOfBounds { index: 2, len: 1 }),
            false,
        ),
        (core_error(SettingsError::ImportNotAnObject), false),
        (
            core_error(ManagedConfigError::TooManyServers {
                domain: Some("ai.omnigent.mac".into()),
                count: 99,
            }),
            false,
        ),
        (core_error(DeepLinkError::UnsupportedScheme), false),
        (core_error(NotificationError::MissingPayload), false),
        (
            CoreStoreError::Unavailable {
                message: "locked".into(),
            }
            .into(),
            false,
        ),
        (
            CoreEntropyError::Unavailable {
                message: "none".into(),
            }
            .into(),
            false,
        ),
        (AttachmentError::TooLarge { limit: 5 }.into(), false),
        (
            CoreError::Workspace {
                kind: WorkspaceErrorKind::NotConnected,
                message: "x".into(),
                requires_sign_in: true,
            },
            true,
        ),
        (
            CoreError::Terminal {
                kind: TerminalErrorKind::NotConnected,
                message: "x".into(),
                requires_sign_in: true,
            },
            true,
        ),
        (
            CoreError::RemoteBrowser {
                kind: RemoteBrowserErrorKind::InvalidIdentifier,
                message: "x".into(),
                requires_sign_in: false,
            },
            false,
        ),
        (
            CoreError::MessageCache {
                message: "corrupt".into(),
            },
            false,
        ),
        (
            SessionError::Unauthorized {
                reason: Some("expired".into()),
            }
            .into(),
            true,
        ),
        (core_error(HostedAuthError::CredentialExpired), true),
        (
            core_error(OidcError::NoStoredGrant {
                host: "h.example.com".into(),
            }),
            true,
        ),
        (core_error(LinkError::HttpStatus { status: 401 }), true),
        (DatabricksError::CredentialsChanged.into(), true),
    ];
    for (err, needs_sign_in) in &cases {
        assert!(
            !err.to_string().is_empty() && err.requires_sign_in() == *needs_sign_in,
            "{err:?}"
        );
    }
    assert!(matches!(
        &cases[1].0,
        CoreError::Transport {
            kind: TransportErrorKind::Offline,
            ..
        }
    ));
    assert!(
        matches!(&cases[9].0, CoreError::ManagedConfig { domain: Some(d), .. } if d == "ai.omnigent.mac")
    );
    assert!(matches!(
        &cases[12].0,
        CoreError::SecureStore {
            unavailable: true,
            ..
        }
    ));
    assert!(matches!(
        &cases[19].0,
        CoreError::Session {
            kind: SessionErrorKind::Unauthorized,
            ..
        }
    ));
    assert!(matches!(
        &cases[20].0,
        CoreError::Auth {
            kind: AuthErrorKind::CredentialExpired,
            failure: AuthFailure::Expired,
            ..
        }
    ));
    assert!(matches!(
        &cases[21].0,
        CoreError::Oidc {
            kind: OidcErrorKind::NoStoredGrant,
            failure: AuthFailure::SignInRequired,
            ..
        }
    ));
    assert!(matches!(
        &cases[22].0,
        CoreError::Link {
            kind: LinkErrorKind::HttpStatus,
            ..
        }
    ));
    assert!(matches!(
        &cases[23].0,
        CoreError::Databricks {
            kind: DatabricksErrorKind::CredentialsChanged,
            ..
        }
    ));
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

struct DeafTerminal;
impl TerminalAttachListener for DeafTerminal {
    fn on_state(&self, _: crate::terminal::TerminalAttachState) {}
    fn on_output(&self, _: Vec<u8>) {}
    fn on_reset_screen(&self) {}
    fn on_clipboard_write(&self, _: String) {}
    fn on_input_dropped(&self, _: u64, _: crate::terminal::TerminalInputDropReason) {}
    fn on_notice(&self, _: String) {}
}

struct DeafBrowser;
impl RemoteBrowserListener for DeafBrowser {
    fn on_state(&self, _: crate::remote_browser::RemoteBrowserSnapshot) {}
    fn on_video(&self, _: crate::remote_browser::VideoFrame) {}
    fn on_chrome_frame(&self, _: crate::remote_browser::ChromeBrowserFrame) {}
    fn on_still(&self, _: crate::remote_browser::StillImage) {}
    fn on_closed(&self, _: Option<crate::remote_browser::RemoteTabClosedReason>) {}
    fn on_notice(&self, _: crate::remote_browser::RemoteBrowserNotice) {}
    fn on_clipboard(&self, _: crate::remote_browser::RemoteEditOp, _: String) {}
}

fn crosses_the_boundary<T: ?Sized + uniffi::FfiConverterArc<crate::UniFfiTag>>(object: Arc<T>) {
    let lifted = T::try_lift(T::lower(Arc::clone(&object))).unwrap();
    assert!(Arc::ptr_eq(&object, &lifted));
    drop(lifted);
    assert_eq!(Arc::strong_count(&object), 1);
    let mut buf = Vec::new();
    T::write(Arc::clone(&object), &mut buf);
    let read = T::try_read(&mut buf.as_slice()).unwrap();
    assert!(Arc::ptr_eq(&object, &read));
    drop(read);
    assert_eq!(Arc::strong_count(&object), 1);
    assert!(T::try_read(&mut buf.get(..2).unwrap()).is_err());
}

#[test]
fn host_debug_redaction_callback_errors_short_entropy_and_handles() {
    let hdr = HttpHeader {
        name: "Authorization".into(),
        value: "Bearer secret".into(),
    };
    assert!(format!("{hdr:?}").contains("Authorization") && !format!("{hdr:?}").contains("secret"));
    let resp = HttpResponse {
        status: 401,
        headers: vec![hdr],
        body: b"secret".to_vec(),
    };
    assert!(format!("{resp:?}").contains("401") && !format!("{resp:?}").contains("secret"));

    let h = Harness::new(UrlPolicy::Development);
    let http = ForeignHttp(h.http.clone());
    for (got, want) in [
        (format!("{:?}", CoreTask::new(async {})), "CoreTask"),
        (format!("{:?}", ByteSink::new(|_| {})), "ByteSink"),
        (format!("{:?}", MessageSink::new(|_| {})), "MessageSink"),
        (format!("{http:?}"), "ForeignHttp"),
        (
            format!("{:?}", ForeignStore(h.store.clone())),
            "ForeignStore",
        ),
        (
            format!("{:?}", ForeignEntropy(h.entropy.clone())),
            "ForeignEntropy",
        ),
        (
            format!(
                "{:?}",
                Host {
                    clock: h.clock.clone(),
                    scheduler: h.scheduler
                }
            ),
            "Host",
        ),
        (
            format!("{:?}", CoreTransport::Foreign(http)),
            "CoreTransport::Foreign",
        ),
        (
            format!(
                "{:?}",
                CoreTransport::Demo(Arc::new(DemoTransport::sample().unwrap()))
            ),
            "CoreTransport::Demo",
        ),
    ] {
        assert_eq!(got, want);
    }

    let runs = Arc::new(AtomicUsize::new(0));
    let counted = Arc::clone(&runs);
    let task = CoreTask::new(async move {
        counted.fetch_add(1, Ordering::SeqCst);
    });
    block_on(task.run());
    block_on(task.run());
    assert_eq!(runs.load(Ordering::SeqCst), 1);

    let boom = || uniffi::UnexpectedUniFFICallbackError::new("boom");
    assert_eq!(
        TransportError::from(boom()),
        TransportError::Other {
            message: "unexpected transport error: boom".into()
        }
    );
    assert_eq!(
        SecureStoreError::from(boom()),
        SecureStoreError::Other {
            message: "unexpected secure store error: boom".into()
        }
    );
    assert!(
        EntropyError::from(boom()).to_string().contains("boom")
            && SettingsStorageError::from(boom())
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

    let clock = Arc::new(ManualClock::default());
    crosses_the_boundary::<dyn HttpTransport>(Arc::new(FakeHttp::default()));
    crosses_the_boundary::<dyn EventStreamTransport>(Arc::new(FakeStreams::default()));
    crosses_the_boundary::<dyn StreamHandle>(Arc::new(FakeHandle::default()));
    crosses_the_boundary::<dyn WebSocketTransport>(Arc::new(FakeSockets::default()));
    crosses_the_boundary::<dyn WebSocketHandle>(Arc::new(FakeSocket::default()));
    crosses_the_boundary::<dyn Scheduler>(Arc::new(TestScheduler::new(Arc::clone(&clock))));
    crosses_the_boundary::<dyn Clock>(clock);
    crosses_the_boundary::<dyn SecureStore>(Arc::new(MemoryStore::default()));
    crosses_the_boundary::<dyn EntropySource>(Arc::new(FixedEntropy::default()));
    crosses_the_boundary::<dyn SettingsStorage>(Arc::new(MemSettings::default()));
    crosses_the_boundary::<dyn ManagedPreferenceSource>(Arc::new(StubPrefs));
    crosses_the_boundary::<dyn CoreListener>(Arc::new(Recorder::default()));
    crosses_the_boundary::<dyn TerminalAttachListener>(Arc::new(DeafTerminal));
    crosses_the_boundary::<dyn RemoteBrowserListener>(Arc::new(DeafBrowser));
}

#[test]
fn config_links_forms_inbox_and_workspace_helpers() {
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
    assert_eq!(
        normalize_server_url("https://omnigent.example.com/".into(), UrlPolicy::Release).unwrap(),
        "https://omnigent.example.com"
    );
    assert_eq!(
        configured_host_aliases("[instance.prod]\nhost = \"prod.example.com\"\n".into()),
        Some(vec!["prod".into()])
    );

    let route = DeepLinkRoute::Conversation {
        session_id: "conv_1".into(),
    };
    assert!(
        conversation_url("https://omnigent.example.com".into(), route.clone())
            .unwrap()
            .ends_with("/c/conv_1")
    );
    assert_eq!(
        parse_deep_link(
            "omnigent://omnigent.example.com/c/conv_1".into(),
            DeepLinkPolicy::Desktop
        )
        .unwrap()
        .route,
        route
    );

    let field = FormField {
        key: "name".into(),
        title: "Name".into(),
        detail: String::new(),
        kind: FieldKind::Text,
        required: true,
        options: Vec::new(),
        allows_custom: false,
        is_secret: false,
        exact_text: false,
        minimum: None,
        maximum: None,
        min_length: Some(1),
        max_length: None,
        min_items: None,
        max_items: None,
        format: None,
        default_value: None,
        accepts_notes: false,
    };
    assert!(validate_form(vec![field], HashMap::new()).is_some());
    assert!(html_source_range("<p>hello</p>".into(), "hello".into(), 0).is_some());
    assert_eq!(
        normalize_workspace_path("./src//a.rs".into()).unwrap(),
        "src/a.rs"
    );
    assert_eq!(
        diff_workspace_texts(
            Some("a.rs".into()),
            Some("a.rs".into()),
            Some("one\n".into()),
            Some("two\n".into())
        )
        .hunks
        .len(),
        1
    );
    assert_eq!(
        parse_unified_diff("--- a/a.rs\n+++ b/a.rs\n@@ -1,1 +1,1 @@\n-one\n+two\n".into())
            .unwrap()
            .len(),
        1
    );
    assert_eq!(
        workspace_decompress_lzo(vec![0x11, 0x00, 0x00], 0),
        Some(Vec::new())
    );
    assert_eq!(workspace_decompress_lzo(Vec::new(), 0), None);
}
