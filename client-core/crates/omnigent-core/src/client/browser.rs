//! Agent browser actions: claiming a `browser.action_request` and posting its result.

use serde_json::{Value, json};

use super::json::Obj;
use super::requests::{session_path, uncertain, validate_identifier};
use super::{ClientCore, SessionError};
use crate::http::HttpTransport;

client_enums! {
    #[derive(Debug, Clone, PartialEq, Eq, Hash)] #[cfg_attr(feature = "uniffi", derive(uniffi::Enum))] pub enum BrowserActionClaim => "Outcome of claiming a browser action." {
        Claimed { claim_token: String },
        NotClaimed,
    }
    #[derive(Debug, Clone, PartialEq, Eq, thiserror::Error)] pub enum BrowserActionError => "Browser action claim/delivery error." {
        #[error("The browser action has no claim token. Claim it before posting a result.")] MissingClaimToken,
        #[error("The server refused the browser action result: the claim expired or belongs to another client.")] ClaimRejected,
    }
    #[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)] #[cfg_attr(feature = "uniffi", derive(uniffi::Enum))] pub enum BrowserActionDelivery => "Outcome of posting a browser action result." {
        Resolved, Expired,
    }
}

fn claim_from(value: &Value) -> Result<BrowserActionClaim, String> {
    let obj = Obj::of(value, "browser action claim")?;
    if !obj.opt_bool("claimed")?.ok_or("`claimed` is missing")? {
        return Ok(BrowserActionClaim::NotClaimed);
    }
    let claim_token = obj
        .non_empty("claim_token")?
        .ok_or("a granted claim has no `claim_token`")?;
    Ok(BrowserActionClaim::Claimed { claim_token })
}

impl<T: HttpTransport> ClientCore<T> {
    /// Claims `action_id` of `session_id` (the session whose stream delivered the request).
    pub async fn claim_browser_action(
        &self,
        session_id: &str,
        action_id: &str,
    ) -> Result<BrowserActionClaim, SessionError> {
        let path = session_path(session_id, &format!("/browser/action_claim/{action_id}"))?;
        validate_identifier(action_id)?;
        let ack = dispatch!(self, self.write_json("POST", &path, &json!({})).await)?;
        claim_from(&ack)
            .map_err(|detail| uncertain(format!("unreadable claim acknowledgement: {detail}")))
    }

    /// Posts the `result` object (`{ok, error?, data?, data_url?}`) of a claimed action.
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
        let ack = match dispatch!(self, self.write_json("POST", &path, &body).await) {
            Err(SessionError::Forbidden) => return Err(BrowserActionError::ClaimRejected.into()),
            other => other?,
        };
        let resolved = Obj::of(&ack, "browser action result")
            .and_then(|obj| obj.opt_bool("resolved"))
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
    use crate::client::test_support::prelude::*;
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
        )
        .queue(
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
        let claim = |id| run(c.claim_browser_action("conv_a", id));
        let post = |tok, val| run(c.post_browser_action_result("conv_a", "baction_1", tok, val));
        let payload = json!({"ok": true});
        let (c1, p1, bodies) = (
            claim("baction_1"),
            post("tok_1", payload.clone()),
            c.transport().write_bodies(),
        );
        let (c2, p2, c3, c4, c5, p3, p4) = (
            claim("baction_1"),
            post("x", json!({})),
            claim("baction_1"),
            claim("baction_1"),
            claim("baction_1"),
            post("t", json!({})),
            post("x", json!({})),
        );
        let sent = c.transport().writes().len();
        let (p5, c6) = (post("", json!({})), claim("../x"));
        chk! {
            c3 => Err(E::DeliveryUncertain { .. });
            c4 => Err(E::DeliveryUncertain { .. });
            c5 => Err(E::Rejected { status: 404, .. });
            p3 => Err(E::DeliveryUncertain { .. });
            c6 => Err(E::InvalidIdentifier { .. });
        }
        eqs! {
            (c1, p1, bodies) => (Ok(BrowserActionClaim::Claimed { claim_token: "tok_1".into() }), Ok(BrowserActionDelivery::Resolved), vec![json!({}), json!({"result": payload, "claim_token": "tok_1"})]);
            (c2, p2, p4, p5, c.transport().writes().len()) => (Ok(BrowserActionClaim::NotClaimed), Ok(BrowserActionDelivery::Expired), Err(E::BrowserAction(BE::ClaimRejected)), Err(E::BrowserAction(BE::MissingClaimToken)), sent);
        }
    }
}
