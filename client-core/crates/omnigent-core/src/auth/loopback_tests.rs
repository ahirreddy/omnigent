//! Loopback servers authenticate by their reported auth mode rather than assuming single-user.

use super::accounts::{
    AccountLoginOptions, load_credential, login, remove_credential, save_credential,
};
use super::{
    SecretString,
    endpoint::ServerEndpoint,
    errors::HostedAuthError,
    hosted::HostedConnection,
    mode::{AuthenticationMode, ServerInfo, mode_from_info, resolve_mode},
    testing::{MemoryStore, ScriptedTransport, header},
};
use crate::testing::{asserts, eqs};
use futures::executor::block_on;
use omnigent_protocol::{AuthMode, ManifestAuth};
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
    let remote = ServerEndpoint::new("https://omni.example").unwrap();
    let hdr = ManifestAuth {
        mode: AuthMode::Header,
        session_cookie: None,
        native_redirect_uris: vec![],
    };
    let single = info(SINGLE);
    let (tr, pw) = (ScriptedTransport::new(), SecretString::new("pw"));
    for (body, tok) in [(ACCOUNTS, None), (SINGLE, Some(TOKEN))] {
        tr.json(200, body);
        let mut conn = HostedConnection::new(ep.clone(), tok.map(SecretString::new), None).unwrap();
        assert_eq!(
            block_on(conn.connect(&tr)),
            Err(HostedAuthError::UnsupportedAuthentication)
        );
    }
    tr.json(200, SINGLE);
    let bad = block_on(login(
        &tr,
        &ep,
        "alice",
        &pw,
        AccountLoginOptions::default(),
        NOW,
    ));
    let (store, tr2) = (MemoryStore::default(), ScriptedTransport::new());
    tr2.json(200, ACCOUNTS).json(
        200,
        &format!(r#"{{"token":"{TOKEN}","expires_in":3600,"user":{{"id":"alice"}}}}"#),
    );
    let cred = block_on(login(
        &tr2,
        &ep,
        "alice",
        &pw,
        AccountLoginOptions::default(),
        NOW,
    ))
    .unwrap();
    let scope = block_on(save_credential(&store, &ep, &cred, NOW)).unwrap();
    let loaded = block_on(load_credential(&store, &scope, NOW))
        .unwrap()
        .unwrap();
    let tr3 = ScriptedTransport::new();
    tr3.json(200, ACCOUNTS)
        .json(200, r#"{"user_id":"alice","is_admin":true}"#);
    let mut conn =
        HostedConnection::new(ep.clone(), Some(loaded.token), Some("alice".into())).unwrap();
    let acc_info = block_on(conn.connect(&tr3)).unwrap();
    conn.rotate_bearer(SecretString::new("fixture-renewed"))
        .unwrap();
    block_on(remove_credential(&store, &scope)).unwrap();
    let tr4 = ScriptedTransport::new();
    tr4.json(200, SINGLE).json(200, r#"{"user_id":"local"}"#);
    let mut s_conn = HostedConnection::new(ep, None, None).unwrap();
    let s_info = block_on(s_conn.connect(&tr4)).unwrap();
    let was_single = s_conn.is_single_user();
    s_conn.disconnect();
    eqs! {
        (mode_from_info(&ServerEndpoint::new("http://127.0.0.1:6797").unwrap(), &info(ACCOUNTS)), resolve_mode(&ServerEndpoint::new("http://127.0.0.1:6797").unwrap(), Some(&hdr), &single), resolve_mode(&remote, Some(&hdr), &single)) => (AuthenticationMode::Accounts, AuthenticationMode::LocalSingleUser, AuthenticationMode::Proxy);
        bad => Err(HostedAuthError::UnsupportedAuthentication);
        header(&tr3.take()[1], "Authorization") => Some(format!("Bearer {TOKEN}").as_str());
        block_on(load_credential(&store, &scope, NOW)) => Ok(None);
    }
    asserts! { !acc_info.single_user; conn.is_connected(); s_info.single_user; was_single; !s_conn.is_single_user(); }
}
