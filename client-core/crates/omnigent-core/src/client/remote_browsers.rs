use super::SessionError;
use super::sandbox_operations::{SandboxUse, managed_sandbox};
use super::terminals::Credentialed;
use crate::http::{HttpRequest, HttpResponse, TransportError};
use crate::remote_browser::rest::{
    BrowserEndpoint, BrowserProfile, BrowserTab, DeleteOutcome, RemoteBrowserError,
    create_response, delete_response, profiles_response,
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
    pub async fn create_remote_browser(&self, session_id: &str, url: Option<&str>, profile: Option<&str>) -> raw Result<BrowserTab, RemoteBrowserError> =>
        self.send_browser(self.browser_request(session_id, |e| e.create_request(url, profile))?, create_response).await;
    pub async fn delete_remote_browser(&self, session_id: &str, tab_id: &str) -> raw Result<DeleteOutcome, RemoteBrowserError> =>
        self.send_browser(self.browser_request(session_id, |e| e.delete_request(tab_id))?, |r| delete_response(tab_id, r)).await;
    pub async fn list_remote_browser_profiles(&self, session_id: &str) -> raw Result<Vec<BrowserProfile>, RemoteBrowserError> =>
        self.send_browser(self.browser_request(session_id, |e| Ok(e.profiles_request()))?, profiles_response).await;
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
    const PROFILES: &str = "/api/2.0/omnigent/v1/sessions/conv_a/resources/browser_profiles";
    #[test]
    fn create_delete_and_profiles() {
        let t = RouteTransport::with_prefix(MOUNT, false);
        t.on(
            "POST",
            BROWSERS,
            200,
            r#"{"id":"btab_1","type":"browser","metadata":{"url":"about:blank"}}"#,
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
        eqs! {
            run(c.create_remote_browser("conv_a", Some("about:blank"), None)).unwrap().id => "btab_1";
            (run(c.delete_remote_browser("conv_a", "btab_1")), run(c.delete_remote_browser("conv_a", "btab_1"))) => (Ok(DeleteOutcome::Deleted), Ok(DeleteOutcome::AlreadyGone));
            run(c.list_remote_browser_profiles("conv_a")).unwrap()[0].name => "default";
        }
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
        eqs! { (run(info.remote_browser_backend()), run(info.remote_browser_backend())) => (Ok(Some(BrowserBackend::HostedTab)), Ok(None)); }
        chk! { run(info.remote_browser_backend()) => Err(SessionError::MalformedResponse { .. }); }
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
        t1.on("GET", PROFILES, 401, r#"{"detail":"expired"}"#);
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
        t2.ok(PROFILES, r#"{"data":[]}"#);
        let gate = t2.gate("GET", PROFILES);
        let c2 = connected_hosted(t2);
        let mut listing = std::pin::pin!(c2.list_remote_browser_profiles("conv_a"));
        assert!(still_pending(listing.as_mut()));
        c2.disconnect();
        gate.open();
        asserts! {
            att.url.starts_with("wss://") && att.url.ends_with("/browsers/btab_1/attach?mode=view&v=1");
            chr.url.ends_with("/chrome_browser/attach?read_only=true&omnigent_slice_key=host_a");
            tun.url.ends_with("/browser-devtools/attach?ticket=t1");
            header(&att, "Authorization").is_some();
        }
        chk! { run(c1.list_remote_browser_profiles("conv_a")) => Err(E::Unauthorized { .. }); }
        eqs! {
            header(&chr, "Authorization") => header(&att, "Authorization");
            (run(c1.list_remote_browser_profiles("conv_a")), run(listing)) => (Err(E::NotConnected), Err(E::NotConnected));
        }
    }
}
