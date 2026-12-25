use std::collections::BTreeSet;

use serde_json::Value;

use super::json::{as_object, opt_bool};
use super::sandbox_operations::{SandboxUse, managed_sandbox};
use super::terminals::Credentialed;
use super::{ClientCore, SessionError};
use crate::http::{HttpRequest, HttpResponse, HttpTransport, TransportError};
use crate::remote_browser::rest::{
    BrowserEndpoint, BrowserProfile, BrowserTab, DeleteOutcome, MAX_PAGE, RemoteBrowserError,
    create_response, delete_response, list_response, profiles_response,
};
use crate::remote_browser::{AttachOptions, BrowserBackend};

pub(super) const fn invalid_request(detail: String) -> RemoteBrowserError {
    RemoteBrowserError::InvalidRequest { detail }
}

impl<T: HttpTransport> ClientCore<T> {
    /// Online managed hosts for the Sandbox menu.
    ///
    /// # Errors
    /// The host list could not be read or the account changed.
    pub async fn sandbox_chrome_host_ids(
        &self,
        provider: &str,
    ) -> Result<Vec<String>, SessionError> {
        let epoch = {
            let state = super::lock(&self.state);
            if !state.routes_by_host() {
                return Ok(Vec::new());
            }
            state.epoch
        };
        let hosts = self.hosts().await?;
        if !self.is_current_epoch(epoch) {
            return Err(SessionError::NotConnected);
        }
        Ok(hosts
            .into_iter()
            .filter(|host| host.status == "online" && managed_sandbox(host, provider))
            .map(|host| host.host_id)
            .collect())
    }

    /// Resolve an owned session to its managed host using only the Mac's authenticated connection.
    ///
    /// # Errors
    /// The account changed, or the session or host could not be read.
    pub async fn sandbox_chrome_host(
        &self,
        session_id: &str,
        account_id: &str,
        provider: &str,
    ) -> Result<Option<String>, SessionError> {
        self.owned_sandbox_host(session_id, account_id, provider, SandboxUse::Chrome)
            .await
    }

    fn browser_request(
        &self,
        session_id: &str,
        build: impl FnOnce(&BrowserEndpoint) -> Result<HttpRequest, RemoteBrowserError>,
    ) -> Result<Credentialed, RemoteBrowserError> {
        self.credentialed_request(
            |root| build(&BrowserEndpoint::new(root, session_id)?),
            RemoteBrowserError::NotConnected,
            invalid_request,
        )
    }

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

    /// Every remote browser tab of `session_id`, oldest first.
    ///
    /// # Errors
    /// [`RemoteBrowserError`]; [`RemoteBrowserError::MalformedResponse`] for a cursor that does not advance.
    pub async fn list_remote_browsers(
        &self,
        session_id: &str,
    ) -> Result<Vec<BrowserTab>, RemoteBrowserError> {
        let mut tabs = Vec::new();
        let mut after: Option<String> = None;
        let mut cursors = BTreeSet::new();
        loop {
            let prepared = self.browser_request(session_id, |endpoint| {
                endpoint.list_request(MAX_PAGE, after.as_deref())
            })?;
            let page = self.send_browser(prepared, list_response).await?;
            tabs.extend(page.tabs);
            match page.last_id {
                Some(last) if page.has_more => {
                    if !cursors.insert(last.clone()) {
                        return Err(RemoteBrowserError::MalformedResponse {
                            detail: format!("the browser list cursor {last:?} repeated"),
                        });
                    }
                    after = Some(last);
                }
                _ => return Ok(tabs),
            }
        }
    }

    /// Opens a remote browser tab in `session_id`, at `url` (or a blank page), in `profile` (or `default`).
    ///
    /// # Errors
    /// [`RemoteBrowserError`]; [`RemoteBrowserError::BrowserUnavailable`] when the session's machine has no browser host.
    pub async fn create_remote_browser(
        &self,
        session_id: &str,
        url: Option<&str>,
        profile: Option<&str>,
    ) -> Result<BrowserTab, RemoteBrowserError> {
        let prepared =
            self.browser_request(session_id, |endpoint| endpoint.create_request(url, profile))?;
        self.send_browser(prepared, create_response).await
    }

    /// Closes a remote browser tab.
    ///
    /// # Errors
    /// [`RemoteBrowserError`].
    pub async fn delete_remote_browser(
        &self,
        session_id: &str,
        tab_id: &str,
    ) -> Result<DeleteOutcome, RemoteBrowserError> {
        let prepared =
            self.browser_request(session_id, |endpoint| endpoint.delete_request(tab_id))?;
        self.send_browser(prepared, |result| delete_response(tab_id, result))
            .await
    }

    /// The browser profiles on `session_id`'s machine; only `default` on servers without the profiles route.
    ///
    /// # Errors
    /// [`RemoteBrowserError`].
    pub async fn list_remote_browser_profiles(
        &self,
        session_id: &str,
    ) -> Result<Vec<BrowserProfile>, RemoteBrowserError> {
        let prepared =
            self.browser_request(session_id, |endpoint| Ok(endpoint.profiles_request()))?;
        self.send_browser(prepared, profiles_response).await
    }

    /// Whether the server offers a remote browser.
    ///
    /// # Errors
    /// The read errors and [`SessionError::MalformedResponse`] for a non-boolean field.
    pub async fn remote_browsers_offered(&self) -> Result<bool, SessionError> {
        Ok(self.remote_browser_backend().await?.is_some())
    }

    /// Prefer the session Chrome stream when both protocols are available.
    ///
    /// # Errors
    /// The read errors and [`SessionError::MalformedResponse`] for a non-boolean flag.
    pub async fn remote_browser_backend(&self) -> Result<Option<BrowserBackend>, SessionError> {
        let value = self.server_info(super::requests::InfoReadMode::Share).await;
        self.dispatch();
        let value = value?;
        let malformed = |detail| SessionError::MalformedResponse { detail };
        let object = as_object(&value, "/v1/info").map_err(malformed)?;
        if let Some(features) = object.get("features").and_then(Value::as_object)
            && opt_bool(features, "chrome_browser").map_err(malformed)? == Some(true)
        {
            return Ok(Some(BrowserBackend::Chrome));
        }
        Ok(opt_bool(object, "remote_browser")
            .map_err(malformed)?
            .unwrap_or(false)
            .then_some(BrowserBackend::HostedTab))
    }

    /// Builds an authenticated upgrade for the session's Chrome viewer.
    ///
    /// # Errors
    /// [`RemoteBrowserError::NotConnected`], [`RemoteBrowserError::InvalidIdentifier`].
    pub fn chrome_browser_attach_request(
        &self,
        session_id: &str,
        options: &AttachOptions,
    ) -> Result<HttpRequest, RemoteBrowserError> {
        self.browser_request(session_id, |endpoint| {
            endpoint.chrome_attach_request(options)
        })
        .map(|(request, _, _)| request)
    }

    /// The attach WebSocket upgrade for `tab_id`, with the connection's current bearer and org header (a rotated bearer is used from the next attempt on).
    ///
    /// # Errors
    /// [`RemoteBrowserError::NotConnected`], [`RemoteBrowserError::InvalidIdentifier`].
    pub fn remote_browser_attach_request(
        &self,
        session_id: &str,
        tab_id: &str,
        options: &AttachOptions,
    ) -> Result<HttpRequest, RemoteBrowserError> {
        self.browser_request(session_id, |endpoint| {
            endpoint.attach_request(tab_id, options)
        })
        .map(|(request, _, _)| request)
    }

    /// The upgrade the Mac app dials so `session_id`'s runner on another machine reaches the app's agent `DevTools` gate through the server, with the connection's bearer and org header.
    ///
    /// # Errors
    /// [`RemoteBrowserError::NotConnected`], [`RemoteBrowserError::InvalidIdentifier`].
    pub fn browser_devtools_tunnel_request(
        &self,
        session_id: &str,
        ticket: &str,
    ) -> Result<HttpRequest, RemoteBrowserError> {
        self.browser_request(session_id, |endpoint| {
            endpoint.devtools_tunnel_request(ticket)
        })
        .map(|(request, _, _)| request)
    }
}

#[cfg(test)]
mod tests {
    use futures::executor::block_on;
    use omnigent_protocol::remote_browser::AttachMode;

    use super::*;
    use crate::client::test_support::{
        MOUNT, RouteTransport, connected, connected_hosted, header, still_pending,
    };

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
        );
        t.queue(
            "DELETE",
            &format!("{BROWSERS}/btab_1"),
            [
                (200, r#"{"id":"btab_1","deleted":true}"#),
                (404, r#"{"detail":"gone"}"#),
            ],
        );
        let c = connected_hosted(t);
        let ids: Vec<_> = block_on(c.list_remote_browsers("conv_a"))
            .unwrap()
            .into_iter()
            .map(|b| b.id)
            .collect();
        assert_eq!(ids, ["btab_1", "btab_2"]);
        assert_eq!(
            block_on(c.delete_remote_browser("conv_a", "btab_1")),
            Ok(DeleteOutcome::Deleted)
        );
        assert_eq!(
            block_on(c.delete_remote_browser("conv_a", "btab_1")),
            Ok(DeleteOutcome::AlreadyGone)
        );
        assert_eq!(
            block_on(c.list_remote_browser_profiles("conv_a")).unwrap()[0].name,
            "default"
        );

        let pg = |last: &str| {
            format!(r#"{{"object":"list","data":[],"has_more":true,"last_id":"{last}"}}"#)
        };
        c.transport()
            .queue_ok("GET", BROWSERS, [pg("a"), pg("b"), pg("a")]);
        assert!(
            matches!(block_on(c.list_remote_browsers("conv_a")), Err(RemoteBrowserError::MalformedResponse { detail }) if detail.contains("repeated"))
        );
    }

    #[test]
    fn backend_detection() {
        let info = connected(RouteTransport::local());
        info.transport().queue_ok(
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
        assert_eq!(block_on(info.remote_browsers_offered()), Ok(true));
        assert_eq!(block_on(info.remote_browsers_offered()), Ok(false));
        assert!(matches!(
            block_on(info.remote_browsers_offered()),
            Err(SessionError::MalformedResponse { .. })
        ));
        let wants = [
            Some(BrowserBackend::Chrome),
            Some(BrowserBackend::Chrome),
            Some(BrowserBackend::HostedTab),
            None,
        ];
        for want in wants {
            assert_eq!(block_on(info.remote_browser_backend()).unwrap(), want);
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
        assert!(
            att.url.starts_with("wss://")
                && att.url.ends_with("/browsers/btab_1/attach?mode=view&v=1")
        );
        assert!(
            chr.url
                .ends_with("/chrome_browser/attach?read_only=true&omnigent_slice_key=host_a")
        );
        assert!(tun.url.ends_with("/browser-devtools/attach?ticket=t1"));
        assert!(header(&att, "Authorization").is_some());
        assert_eq!(header(&chr, "Authorization"), header(&att, "Authorization"));
        assert!(matches!(
            block_on(c1.list_remote_browsers("conv_a")),
            Err(E::Unauthorized { .. })
        ));
        assert_eq!(
            block_on(c1.list_remote_browsers("conv_a")),
            Err(E::NotConnected)
        );

        let t2 = RouteTransport::with_prefix(MOUNT, false);
        t2.ok(BROWSERS, r#"{"data":[],"has_more":false}"#);
        let gate = t2.gate("GET", BROWSERS);
        let c2 = connected_hosted(t2);
        let mut listing = std::pin::pin!(c2.list_remote_browsers("conv_a"));
        assert!(still_pending(listing.as_mut()));
        c2.disconnect();
        gate.open();
        assert_eq!(block_on(listing), Err(E::NotConnected));
    }
}
