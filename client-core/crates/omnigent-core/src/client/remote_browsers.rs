use std::collections::BTreeSet;

use super::SessionError;
use super::sandbox_operations::{SandboxUse, managed_sandbox};
use super::terminals::Credentialed;
use crate::http::{HttpRequest, HttpResponse, TransportError};
use crate::remote_browser::rest::{
    BrowserEndpoint, BrowserProfile, BrowserTab, DeleteOutcome, MAX_PAGE, RemoteBrowserError,
    create_response, delete_response, list_response, profiles_response,
};
use crate::remote_browser::{AttachOptions, BrowserBackend};

pub(super) const fn invalid_request(detail: String) -> RemoteBrowserError {
    RemoteBrowserError::InvalidRequest { detail }
}
client_methods! {
    pub async fn sandbox_chrome_host_ids(&self, provider: &str) -> Vec<String> => {
        let epoch = {
            let state = super::lock(&self.state);
            if !state.routes_by_host() { return Ok(Vec::new()); }
            state.epoch
        };
        let hosts = self.hosts().await?;
        if !self.is_current_epoch(epoch) { return Err(SessionError::NotConnected); }
        Ok(hosts.into_iter().filter(|h| h.status == "online" && managed_sandbox(h, provider)).map(|h| h.host_id).collect())
    };
    pub async fn sandbox_chrome_host(&self, session_id: &str, account_id: &str, provider: &str) -> Option<String> =>
        self.owned_sandbox_host(session_id, account_id, provider, SandboxUse::Chrome).await;
    fn browser_request(&self, session_id: &str, build: impl FnOnce(&BrowserEndpoint) -> Result<HttpRequest, RemoteBrowserError>) -> Result<Credentialed, RemoteBrowserError> =>
        self.credentialed_request(|root| build(&BrowserEndpoint::new(root, session_id)?), RemoteBrowserError::NotConnected, invalid_request);
    pub async fn list_remote_browsers(&self, session_id: &str) -> raw Result<Vec<BrowserTab>, RemoteBrowserError> => {
        let (mut tabs, mut after, mut cursors) = (Vec::new(), None::<String>, BTreeSet::new());
        loop {
            let prepared = self.browser_request(session_id, |e| e.list_request(MAX_PAGE, after.as_deref()))?;
            let page = self.send_browser(prepared, list_response).await?;
            tabs.extend(page.tabs);
            match page.last_id {
                Some(last) if page.has_more => {
                    if !cursors.insert(last.clone()) {
                        return Err(RemoteBrowserError::MalformedResponse { detail: format!("the browser list cursor {last:?} repeated") });
                    }
                    after = Some(last);
                }
                _ => return Ok(tabs),
            }
        }
    };
    pub async fn create_remote_browser(&self, session_id: &str, url: Option<&str>, profile: Option<&str>) -> raw Result<BrowserTab, RemoteBrowserError> =>
        self.send_browser(self.browser_request(session_id, |e| e.create_request(url, profile))?, create_response).await;
    pub async fn delete_remote_browser(&self, session_id: &str, tab_id: &str) -> raw Result<DeleteOutcome, RemoteBrowserError> =>
        self.send_browser(self.browser_request(session_id, |e| e.delete_request(tab_id))?, |r| delete_response(tab_id, r)).await;
    pub async fn list_remote_browser_profiles(&self, session_id: &str) -> raw Result<Vec<BrowserProfile>, RemoteBrowserError> =>
        self.send_browser(self.browser_request(session_id, |e| Ok(e.profiles_request()))?, profiles_response).await;
    pub async fn remote_browsers_offered(&self) -> bool => Ok(self.remote_browser_backend().await?.is_some());
    pub async fn remote_browser_backend(&self) -> Option<BrowserBackend> => {
        let value = dispatch!(self, self.server_info(super::requests::InfoReadMode::Share).await)?;
        let bad = super::requests::malformed_detail;
        let obj = super::json::Obj::of(&value, "/v1/info").map_err(bad)?;
        if let Some(features) = obj.obj("features").map_err(bad)? && features.opt_bool("chrome_browser").map_err(bad)? == Some(true) {
            return Ok(Some(BrowserBackend::Chrome));
        }
        Ok(obj.bool("remote_browser").map_err(bad)?.then_some(BrowserBackend::HostedTab))
    };
    pub fn chrome_browser_attach_request(&self, session_id: &str, options: &AttachOptions) -> Result<HttpRequest, RemoteBrowserError> =>
        self.browser_request(session_id, |e| e.chrome_attach_request(options)).map(|(r, _, _)| r);
    pub fn remote_browser_attach_request(&self, session_id: &str, tab_id: &str, options: &AttachOptions) -> Result<HttpRequest, RemoteBrowserError> =>
        self.browser_request(session_id, |e| e.attach_request(tab_id, options)).map(|(r, _, _)| r);
    pub fn browser_devtools_tunnel_request(&self, session_id: &str, ticket: &str) -> Result<HttpRequest, RemoteBrowserError> =>
        self.browser_request(session_id, |e| e.devtools_tunnel_request(ticket)).map(|(r, _, _)| r);
}
impl<T: crate::http::HttpTransport> super::ClientCore<T> {
    async fn send_browser<R>(
        &self,
        prepared: Credentialed,
        decode: impl FnOnce(Result<HttpResponse, TransportError>) -> Result<R, RemoteBrowserError>,
    ) -> Result<R, RemoteBrowserError> {
        self.send_credentialed(
            prepared,
            RemoteBrowserError::NotConnected,
            |err| matches!(err, RemoteBrowserError::Unauthorized { .. }),
            decode,
        )
        .await
    }
}

#[cfg(test)]
mod tests {
    use super::super::test_support::prelude::*;
    use super::*;
    use omnigent_protocol::remote_browser::AttachMode;
    const BROWSERS: &str = "/api/2.0/omnigent/v1/sessions/conv_a/resources/browsers";
    #[test]
    fn list_delete_profiles_and_cycle() {
        let t = RouteTransport::with_prefix(MOUNT, false);
        let tab = |id: &str| {
            format!(r#"{{"id":"{id}","type":"browser","metadata":{{"url":"about:blank"}}}}"#)
        };
        t.queue_ok(
            "GET",
            BROWSERS,
            [
                format!(
                    r#"{{"data":[{}],"has_more":true,"last_id":"btab_1"}}"#,
                    tab("btab_1")
                ),
                format!(r#"{{"data":[{}],"has_more":false}}"#, tab("btab_2")),
            ],
        )
        .queue(
            "DELETE",
            &format!("{BROWSERS}/btab_1"),
            [
                (200, r#"{"id":"btab_1","deleted":true}"#),
                (404, r#"{"detail":"gone"}"#),
            ],
        );
        let c = connected_hosted(t);
        let ids: Vec<_> = run(c.list_remote_browsers("conv_a"))
            .unwrap()
            .into_iter()
            .map(|b| b.id)
            .collect();
        let pg = |last: &str| {
            format!(r#"{{"object":"list","data":[],"has_more":true,"last_id":"{last}"}}"#)
        };
        eqs! {
            ids => ["btab_1", "btab_2"];
            (run(c.delete_remote_browser("conv_a", "btab_1")), run(c.delete_remote_browser("conv_a", "btab_1"))) => (Ok(DeleteOutcome::Deleted), Ok(DeleteOutcome::AlreadyGone));
            run(c.list_remote_browser_profiles("conv_a")).unwrap()[0].name => "default";
        }
        c.transport()
            .queue_ok("GET", BROWSERS, [pg("a"), pg("b"), pg("a")]);
        chk! { run(c.list_remote_browsers("conv_a")) => Err(RemoteBrowserError::MalformedResponse { detail }) if detail.contains("repeated"); }
    }
    #[test]
    fn backend_detection() {
        let info = core_queue_ok(
            "GET",
            "/v1/info",
            [
                r#"{"remote_browser":true}"#,
                r#"{"single_user":true}"#,
                r#"{"remote_browser":"yes"}"#,
                r#"{"features":{"chrome_browser":true}}"#,
                r#"{"remote_browser":true,"features":{"chrome_browser":true}}"#,
                r#"{"remote_browser":true,"features":{"chrome_browser":false}}"#,
                r#"{"features":{"chrome_browser":false}}"#,
            ],
        );
        eqs! { (run(info.remote_browsers_offered()), run(info.remote_browsers_offered())) => (Ok(true), Ok(false)); }
        chk! { run(info.remote_browsers_offered()) => Err(SessionError::MalformedResponse { .. }); }
        for want in [
            Some(BrowserBackend::Chrome),
            Some(BrowserBackend::Chrome),
            Some(BrowserBackend::HostedTab),
            None,
        ] {
            assert_eq!(run(info.remote_browser_backend()).unwrap(), want);
        }
    }
    #[test]
    fn auth_disconnect_and_attach_urls() {
        use RemoteBrowserError as E;
        let t1 = RouteTransport::with_prefix(MOUNT, false);
        t1.on("GET", BROWSERS, 401, r#"{"detail":"expired"}"#);
        let c1 = connected_hosted(t1);
        let opts = |key: Option<&str>| AttachOptions {
            mode: AttachMode::View,
            slice_key: key.map(str::to_owned),
        };
        let att = c1
            .remote_browser_attach_request("conv_a", "btab_1", &opts(None))
            .unwrap();
        let chr = c1
            .chrome_browser_attach_request("conv_a", &opts(Some("host_a")))
            .unwrap();
        let tun = c1.browser_devtools_tunnel_request("conv_a", "t1").unwrap();
        let t2 = RouteTransport::with_prefix(MOUNT, false);
        t2.ok(BROWSERS, r#"{"data":[],"has_more":false}"#);
        let gate = t2.gate("GET", BROWSERS);
        let c2 = connected_hosted(t2);
        let mut listing = std::pin::pin!(c2.list_remote_browsers("conv_a"));
        assert!(still_pending(listing.as_mut()));
        c2.disconnect();
        gate.open();
        asserts! {
            att.url.starts_with("wss://") && att.url.ends_with("/browsers/btab_1/attach?mode=view&v=1");
            chr.url.ends_with("/chrome_browser/attach?read_only=true&omnigent_slice_key=host_a");
            tun.url.ends_with("/browser-devtools/attach?ticket=t1");
            header(&att, "Authorization").is_some();
        }
        chk! { run(c1.list_remote_browsers("conv_a")) => Err(E::Unauthorized { .. }); }
        eqs! {
            header(&chr, "Authorization") => header(&att, "Authorization");
            (run(c1.list_remote_browsers("conv_a")), run(listing)) => (Err(E::NotConnected), Err(E::NotConnected));
        }
    }
}
