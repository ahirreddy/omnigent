//! Owner-granted image reads stay on the session's host. Only the host contacts the provider.
use serde_json::json;
use url::Url;
use uuid::Uuid;

use super::workspace_connect::{decode_blob, refused};
use super::workspace_pull_requests::method_missing;
use super::{ClientCore, SessionError, lock};
use crate::http::HttpTransport;

const METHOD: &str = "ReadPullRequestImage";

fn image_target(pr: &str, image: &str) -> Option<(String, String)> {
    let image = image.to_ascii_lowercase();
    let asset = image.strip_prefix("https://github.com/user-attachments/assets/")?;
    let uuid = Uuid::parse_str(asset).ok()?;
    if uuid.hyphenated().to_string() != asset {
        return None;
    }
    let pr = Url::parse(pr).ok()?;
    if pr.origin().ascii_serialization() != "https://github.com"
        || !pr.username().is_empty()
        || pr.password().is_some()
    {
        return None;
    }
    let mut segments = pr.path_segments()?;
    let owner = segments.next()?;
    let repository = segments.next()?;
    let kind = segments.next()?;
    let number = segments.next()?;
    let slug = |part: &str| {
        !part.is_empty()
            && part
                .bytes()
                .all(|b| b.is_ascii_alphanumeric() || matches!(b, b'.' | b'_' | b'-'))
    };
    if !slug(owner)
        || !slug(repository)
        || kind != "pull"
        || number.parse::<u64>().ok()? == 0
        || !number.bytes().all(|b| b.is_ascii_digit())
    {
        return None;
    }
    Some((
        format!("https://github.com/{owner}/{repository}/pull/{number}"),
        image,
    ))
}

impl<T: HttpTransport> ClientCore<T> {
    /// Reads an attachment from this PR through the session owner's granted Connect method.
    ///
    /// # Errors
    ///
    /// Returns an error for an unsupported URL, unavailable grant, changed connection or invalid stream.
    #[allow(clippy::future_not_send, reason = "WASM transports are !Send")]
    pub async fn read_pull_request_image(
        &self,
        session: &str,
        pr: &str,
        image: &str,
    ) -> Result<Vec<u8>, SessionError> {
        super::requests::validate_identifier(session)?;
        let (pr, image) = image_target(pr, image)
            .ok_or_else(|| refused("Unsupported pull request attachment."))?;
        let epoch = lock(&self.state).epoch;
        if !self.served_pr_method(session, METHOD).await? {
            return Err(method_missing(METHOD));
        }
        let bytes = self
            .workspace_stream(
                session,
                METHOD,
                &json!({"pr_url": pr, "image_url": image}),
                Some(epoch),
            )
            .await?;
        decode_blob(&bytes, |meta| {
            let mime = meta
                .get("contentType")
                .or_else(|| meta.get("content_type"))
                .and_then(serde_json::Value::as_str);
            if super::workspace_comparison::wire_count(meta.get("size"))?.unwrap_or(0) > 0
                && matches!(
                    mime,
                    Some("image/png" | "image/jpeg" | "image/gif" | "image/webp" | "image/avif")
                )
            {
                Ok(())
            } else {
                Err(refused("The attachment is not a supported image."))
            }
        })
    }
}
