//! Loopback servers authenticate by their reported auth mode rather than assuming single-user.

use futures::executor::block_on;
use omnigent_protocol::{AuthMode, ManifestAuth};

use super::SecretString;
use super::accounts::{
    AccountLoginOptions, load_credential, login, remove_credential, save_credential,
};
use super::endpoint::ServerEndpoint;
use super::errors::HostedAuthError;
use super::hosted::HostedConnection;
use super::mode::{AuthenticationMode, ServerInfo, mode_from_info, resolve_mode};
use super::testing::{MemoryStore, ScriptedTransport, header};

const LOOPBACK: &str = "http://127.0.0.1:6797";
const TOKEN: &str = "fixture-loopback-token";
const NOW: u64 = 1_700_000_000_000;
const ACCOUNTS_INFO: &str =
    r#"{"single_user":false,"accounts_enabled":true,"login_url":"/login","needs_setup":false}"#;
const SINGLE_USER_INFO: &str = r#"{"single_user":true,"accounts_enabled":false}"#;

fn loopback() -> ServerEndpoint {
    ServerEndpoint::new(LOOPBACK).unwrap()
}

fn manifest(mode: AuthMode) -> ManifestAuth {
    ManifestAuth {
        mode,
        session_cookie: None,
        native_redirect_uris: vec![],
    }
}

#[test]
fn loopback_mode_and_mismatch_guards_follow_server_info() {
    let ep = loopback();
    let info = |json: &str| ServerInfo::from_json(json.as_bytes()).unwrap();
    let accounts = info(ACCOUNTS_INFO);
    let single = info(SINGLE_USER_INFO);
    assert_eq!(mode_from_info(&ep, &accounts), AuthenticationMode::Accounts);
    assert_eq!(
        resolve_mode(&ep, Some(&manifest(AuthMode::Header)), &single),
        AuthenticationMode::LocalSingleUser
    );
    assert_eq!(
        resolve_mode(
            &ep,
            Some(&manifest(AuthMode::Header)),
            &info(r#"{"single_user":false,"accounts_enabled":false}"#)
        ),
        AuthenticationMode::Proxy
    );
    assert_eq!(
        resolve_mode(
            &ServerEndpoint::new("https://omni.example").unwrap(),
            Some(&manifest(AuthMode::Header)),
            &single
        ),
        AuthenticationMode::Proxy
    );

    // Mismatched credentials fail closed: no anon on accounts, no bearer or login on single-user.
    let t = ScriptedTransport::new();
    t.json(200, ACCOUNTS_INFO);
    assert_eq!(
        block_on(
            HostedConnection::new(ep.clone(), None, None)
                .unwrap()
                .connect(&t)
        ),
        Err(HostedAuthError::UnsupportedAuthentication)
    );
    t.json(200, SINGLE_USER_INFO);
    assert_eq!(
        block_on(
            HostedConnection::new(ep.clone(), Some(SecretString::new(TOKEN)), None)
                .unwrap()
                .connect(&t)
        ),
        Err(HostedAuthError::UnsupportedAuthentication)
    );
    t.json(200, SINGLE_USER_INFO);
    assert_eq!(
        block_on(login(
            &t,
            &ep,
            "alice",
            &SecretString::new("pw"),
            AccountLoginOptions::default(),
            NOW
        )),
        Err(HostedAuthError::UnsupportedAuthentication)
    );
}

#[test]
fn loopback_accounts_login_restore_and_single_user_connect() {
    let ep = loopback();
    let store = MemoryStore::default();
    let t = ScriptedTransport::new();
    t.json(200, ACCOUNTS_INFO).json(
        200,
        &format!(r#"{{"token":"{TOKEN}","expires_in":3600,"user":{{"id":"alice"}}}}"#),
    );
    let cred = block_on(login(
        &t,
        &ep,
        "alice",
        &SecretString::new("pw"),
        AccountLoginOptions::default(),
        NOW,
    ))
    .unwrap();
    let scope = block_on(save_credential(&store, &ep, &cred, NOW)).unwrap();
    let loaded = block_on(load_credential(&store, &scope, NOW))
        .unwrap()
        .unwrap();

    let t = ScriptedTransport::new();
    t.json(200, ACCOUNTS_INFO)
        .json(200, r#"{"user_id":"alice","is_admin":true}"#);
    let mut conn =
        HostedConnection::new(ep.clone(), Some(loaded.token), Some("alice".into())).unwrap();
    let server = block_on(conn.connect(&t)).unwrap();
    assert!(!server.single_user && conn.is_connected());
    assert_eq!(
        header(&t.take()[1], "Authorization"),
        Some(format!("Bearer {TOKEN}").as_str())
    );
    conn.rotate_bearer(SecretString::new("fixture-renewed"))
        .unwrap();
    block_on(remove_credential(&store, &scope)).unwrap();
    assert_eq!(block_on(load_credential(&store, &scope, NOW)), Ok(None));

    // Single-user runtime still connects without credentials.
    let t = ScriptedTransport::new();
    t.json(200, SINGLE_USER_INFO)
        .json(200, r#"{"user_id":"local"}"#);
    let mut single = HostedConnection::new(ep, None, None).unwrap();
    assert!(block_on(single.connect(&t)).unwrap().single_user);
    assert!(single.is_single_user());
    single.disconnect();
    assert!(!single.is_single_user());
}
