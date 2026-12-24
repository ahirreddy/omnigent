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

const TOKEN: &str = "fixture-loopback-token";
const NOW: u64 = 1_700_000_000_000;
const ACCOUNTS: &str =
    r#"{"single_user":false,"accounts_enabled":true,"login_url":"/login","needs_setup":false}"#;
const SINGLE: &str = r#"{"single_user":true,"accounts_enabled":false}"#;

fn info(json: &str) -> ServerInfo {
    ServerInfo::from_json(json.as_bytes()).unwrap()
}

#[test]
fn loopback_modes_mismatch_guards_accounts_and_single_user_connect() {
    let ep = ServerEndpoint::new("http://127.0.0.1:6797").unwrap();
    let hdr = ManifestAuth {
        mode: AuthMode::Header,
        session_cookie: None,
        native_redirect_uris: vec![],
    };
    let single = info(SINGLE);
    assert_eq!(
        mode_from_info(&ep, &info(ACCOUNTS)),
        AuthenticationMode::Accounts
    );
    assert_eq!(
        resolve_mode(&ep, Some(&hdr), &single),
        AuthenticationMode::LocalSingleUser
    );
    let neither = info(r#"{"single_user":false,"accounts_enabled":false}"#);
    assert_eq!(
        resolve_mode(&ep, Some(&hdr), &neither),
        AuthenticationMode::Proxy
    );
    let remote = ServerEndpoint::new("https://omni.example").unwrap();
    assert_eq!(
        resolve_mode(&remote, Some(&hdr), &single),
        AuthenticationMode::Proxy
    );

    let tr = ScriptedTransport::new();
    for (body, tok) in [(ACCOUNTS, None), (SINGLE, Some(TOKEN))] {
        tr.json(200, body);
        let mut conn = HostedConnection::new(ep.clone(), tok.map(SecretString::new), None).unwrap();
        assert_eq!(
            block_on(conn.connect(&tr)),
            Err(HostedAuthError::UnsupportedAuthentication)
        );
    }
    tr.json(200, SINGLE);
    let pw = SecretString::new("pw");
    let opts = AccountLoginOptions::default();
    assert_eq!(
        block_on(login(&tr, &ep, "alice", &pw, opts, NOW)),
        Err(HostedAuthError::UnsupportedAuthentication)
    );

    let store = MemoryStore::default();
    let tr = ScriptedTransport::new();
    let body = format!(r#"{{"token":"{TOKEN}","expires_in":3600,"user":{{"id":"alice"}}}}"#);
    tr.json(200, ACCOUNTS).json(200, &body);
    let opts = AccountLoginOptions::default();
    let cred = block_on(login(&tr, &ep, "alice", &pw, opts, NOW)).unwrap();
    let scope = block_on(save_credential(&store, &ep, &cred, NOW)).unwrap();
    let loaded = block_on(load_credential(&store, &scope, NOW))
        .unwrap()
        .unwrap();
    let tr = ScriptedTransport::new();
    let me = r#"{"user_id":"alice","is_admin":true}"#;
    tr.json(200, ACCOUNTS).json(200, me);
    let user = Some("alice".into());
    let mut conn = HostedConnection::new(ep.clone(), Some(loaded.token), user).unwrap();
    assert!(!block_on(conn.connect(&tr)).unwrap().single_user && conn.is_connected());
    assert_eq!(
        header(&tr.take()[1], "Authorization"),
        Some(format!("Bearer {TOKEN}").as_str())
    );
    let next = SecretString::new("fixture-renewed");
    conn.rotate_bearer(next).unwrap();
    block_on(remove_credential(&store, &scope)).unwrap();
    assert_eq!(block_on(load_credential(&store, &scope, NOW)), Ok(None));

    let tr = ScriptedTransport::new();
    tr.json(200, SINGLE).json(200, r#"{"user_id":"local"}"#);
    let mut single = HostedConnection::new(ep, None, None).unwrap();
    assert!(block_on(single.connect(&tr)).unwrap().single_user && single.is_single_user());
    single.disconnect();
    assert!(!single.is_single_user());
}
