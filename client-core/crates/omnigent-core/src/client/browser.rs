//! Agent browser actions: claiming a `browser.action_request` and posting its result.

use serde_json::{Map, Value, json};

use super::json::{as_object, opt_bool, opt_str};
use super::requests::{session_path, uncertain, validate_identifier};
use super::{ClientCore, SessionError};
use crate::http::HttpTransport;
use crate::macros::pub_enums;

pub_enums! {
    #[derive(Debug, Clone, PartialEq, Eq, Hash)] #[cfg_attr(feature = "uniffi", derive(uniffi::Enum))] pub enum BrowserActionClaim => "How a claim went." {
        Claimed { claim_token: String => "The lease token the result must carry." } => "This client holds the lease: run the action, then post its result with the token.",
        NotClaimed => "Another client won, or the action is unknown or expired.",
    }
    #[derive(Debug, Clone, PartialEq, Eq, thiserror::Error)] pub enum BrowserActionError => "Why a browser-action call failed beyond the session client's own errors." {
        #[error("The browser action has no claim token. Claim it before posting a result.")] MissingClaimToken => "The claim token is empty; nothing was sent.",
        #[error("The server refused the browser action result: the claim expired or belongs to another client.")] ClaimRejected => "The result was refused (HTTP 403): the lease is not this client's, the action belongs to another session, or it already timed out on the server.",
    }
    #[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)] #[cfg_attr(feature = "uniffi", derive(uniffi::Enum))] pub enum BrowserActionDelivery => "What a result post achieved." {
        Resolved => "The server handed the result to the waiting tool call.",
        Expired => "The server had already given up on the action (it timed out), so the result was dropped.",
    }
}

fn claim_from(value: &Value) -> Result<BrowserActionClaim, String> {
    let object = as_object(value, "browser action claim")?;
    let claimed = opt_bool(object, "claimed")?.ok_or("`claimed` is missing")?;
    if !claimed {
        return Ok(BrowserActionClaim::NotClaimed);
    }
    let claim_token = opt_str(object, "claim_token")?
        .filter(|token| !token.is_empty())
        .ok_or("a granted claim has no `claim_token`")?;
    Ok(BrowserActionClaim::Claimed { claim_token })
}

impl<T: HttpTransport> ClientCore<T> {
    /// Claims `action_id` of `session_id` (the session whose stream delivered the request).
    /// # Errors
    /// [`SessionError::InvalidIdentifier`] before any request; [`SessionError::DeliveryUncertain`] when the outcome is unclear (do not run the action); [`SessionError::Forbidden`] without edit access; the other write errors.
    pub async fn claim_browser_action(
        &self,
        session_id: &str,
        action_id: &str,
    ) -> Result<BrowserActionClaim, SessionError> {
        let path = session_path(session_id, &format!("/browser/action_claim/{action_id}"))?;
        validate_identifier(action_id)?;
        let ack = self
            .write_json("POST", &path, &Value::Object(Map::new()))
            .await;
        self.dispatch();
        claim_from(&ack?)
            .map_err(|detail| uncertain(format!("unreadable claim acknowledgement: {detail}")))
    }

    /// Posts the `result` object (`{ok, error?, data?, data_url?}`) of a claimed action.
    /// # Errors
    /// [`SessionError::BrowserAction`] with [`BrowserActionError::MissingClaimToken`] before any request, or [`BrowserActionError::ClaimRejected`] for a 403; [`SessionError::InvalidIdentifier`]; [`SessionError::DeliveryUncertain`] when the post may or may not have landed; the other write errors.
    pub async fn post_browser_action_result(
        &self,
        session_id: &str,
        action_id: &str,
        claim_token: &str,
        result: Value,
    ) -> Result<BrowserActionDelivery, SessionError> {
        let path = session_path(session_id, &format!("/browser/action_result/{action_id}"))?;
        validate_identifier(action_id)?;
        if claim_token.is_empty() {
            return Err(BrowserActionError::MissingClaimToken.into());
        }
        let body = json!({"result": result, "claim_token": claim_token});
        let ack = self.write_json("POST", &path, &body).await;
        self.dispatch();
        let ack = match ack {
            Err(SessionError::Forbidden) => return Err(BrowserActionError::ClaimRejected.into()),
            other => other?,
        };
        let resolved = as_object(&ack, "browser action result")
            .and_then(|object| opt_bool(object, "resolved"))
            .map_err(|detail| uncertain(format!("unreadable result acknowledgement: {detail}")))?;
        Ok(if resolved == Some(false) {
            BrowserActionDelivery::Expired
        } else {
            BrowserActionDelivery::Resolved
        })
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::client::test_support::{RouteTransport, connected};
    use futures::executor::block_on;
    use serde_json::json;
    const CLAIM: &str = "/v1/sessions/conv_a/browser/action_claim/baction_1";
    const RESULT: &str = "/v1/sessions/conv_a/browser/action_result/baction_1";

    #[test]
    fn claim_result_and_errors() {
        use BrowserActionError as BE;
        use SessionError as E;
        let t = RouteTransport::local();
        t.queue(
            "POST",
            CLAIM,
            [
                (200, r#"{"claimed":true,"claim_token":"tok_1"}"#),
                (200, r#"{"claimed":false}"#),
                (200, r#"{"claimed":true}"#),
                (200, "<html>"),
                (404, r#"{"detail":"Session not found"}"#),
            ],
        );
        t.queue(
            "POST",
            RESULT,
            [
                (202, r#"{"resolved":true}"#),
                (202, r#"{"resolved":false}"#),
                (200, r#"{"resolved":5}"#),
                (403, r#"{"error":{"message":"bad token"}}"#),
            ],
        );
        let c = connected(t);
        let claim = |id| block_on(c.claim_browser_action("conv_a", id));
        let post =
            |tok, val| block_on(c.post_browser_action_result("conv_a", "baction_1", tok, val));
        let payload = json!({"ok": true});
        assert_eq!(
            claim("baction_1"),
            Ok(BrowserActionClaim::Claimed {
                claim_token: "tok_1".into()
            })
        );
        assert_eq!(
            post("tok_1", payload.clone()),
            Ok(BrowserActionDelivery::Resolved)
        );
        assert_eq!(
            c.transport().write_bodies(),
            [
                json!({}),
                json!({"result": payload, "claim_token": "tok_1"})
            ]
        );
        assert_eq!(claim("baction_1"), Ok(BrowserActionClaim::NotClaimed));
        assert_eq!(post("x", json!({})), Ok(BrowserActionDelivery::Expired));
        assert!(matches!(
            claim("baction_1"),
            Err(E::DeliveryUncertain { .. })
        ));
        assert!(matches!(
            claim("baction_1"),
            Err(E::DeliveryUncertain { .. })
        ));
        assert!(matches!(
            claim("baction_1"),
            Err(E::Rejected { status: 404, .. })
        ));
        assert!(matches!(
            post("t", json!({})),
            Err(E::DeliveryUncertain { .. })
        ));
        assert_eq!(
            post("x", json!({})),
            Err(E::BrowserAction(BE::ClaimRejected))
        );
        let sent = c.transport().writes().len();
        assert_eq!(
            post("", json!({})),
            Err(E::BrowserAction(BE::MissingClaimToken))
        );
        assert!(matches!(claim("../x"), Err(E::InvalidIdentifier { .. })));
        assert_eq!(c.transport().writes().len(), sent);
    }
}
