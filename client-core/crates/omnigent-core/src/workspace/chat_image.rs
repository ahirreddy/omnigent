//! Automatic raster image previews in chat.

use serde_json::Value;

use super::content::{FileBody, FileContent, ImageFormat, file_content};
use super::{
    ChatImageScope, WorkspaceError, WorkspaceOperation, WorkspacePath, WorkspaceRequest,
    WorkspaceResponse,
};
use crate::{ClientCore, http::HttpTransport};

const MAX_BYTES: usize = 10 * 1024 * 1024;
const RASTER_TYPES: &[&str] = &[
    "image/png",
    "image/jpeg",
    "image/gif",
    "image/webp",
    "image/bmp",
    "image/avif",
    "image/tiff",
    "image/heic",
    "image/heif",
    "image/x-icon",
    "image/vnd.microsoft.icon",
];

fn unavailable() -> WorkspaceError {
    WorkspaceError::Unavailable {
        message: "This file has no supported image preview.".to_owned(),
    }
}

pub(super) fn content(value: &Value, path: &WorkspacePath) -> Result<FileContent, WorkspaceError> {
    if value.get("truncated").and_then(Value::as_bool) == Some(true)
        || value
            .get("bytes")
            .and_then(Value::as_u64)
            .is_some_and(|count| usize::try_from(count).map_or(true, |count| count > MAX_BYTES))
        || value
            .get("content")
            .and_then(Value::as_str)
            .is_none_or(|text| text.len() > MAX_BYTES.div_ceil(3) * 4)
    {
        return Err(unavailable());
    }
    let file = file_content(value, path)?;
    let FileBody::Binary(bytes) = &file.body else {
        return Err(unavailable());
    };
    if bytes.len() > MAX_BYTES
        || file.content_type.as_deref().is_some_and(|value| {
            let mime = value
                .split(';')
                .next()
                .unwrap_or_default()
                .trim()
                .to_ascii_lowercase();
            !RASTER_TYPES.contains(&mime.as_str())
        })
    {
        return Err(unavailable());
    }
    let raster = ImageFormat::sniff(bytes)
        .is_some_and(|format| RASTER_TYPES.contains(&format.mime_type()))
        || matches!(bytes.get(4..12), Some(b"ftypavif" | b"ftypavis"));
    if !raster {
        return Err(unavailable());
    }
    Ok(file)
}

impl<T: HttpTransport> ClientCore<T> {
    /// Reads an inline image under the displayed workspace or an authorized family workspace.
    ///
    /// # Errors
    ///
    /// See [`WorkspaceError`]. A missing scope acknowledgement declines the preview.
    #[allow(
        clippy::future_not_send,
        reason = "Send-ness follows the host transport"
    )]
    pub async fn read_chat_image(
        &self,
        session_id: &str,
        environment_id: &str,
        raw: &str,
    ) -> Result<Vec<u8>, WorkspaceError> {
        let (scope, relative) = raw
            .strip_prefix('/')
            .map_or((ChatImageScope::Workspace, raw), |path| {
                (ChatImageScope::Family, path)
            });
        let path = WorkspacePath::parse_file(relative)?;
        let extension = path
            .as_str()
            .rsplit_once('.')
            .map(|(_, extension)| extension.to_ascii_lowercase());
        if !matches!(
            extension.as_deref(),
            Some(
                "png"
                    | "jpg"
                    | "jpeg"
                    | "gif"
                    | "webp"
                    | "avif"
                    | "bmp"
                    | "tif"
                    | "tiff"
                    | "heic"
                    | "heif"
                    | "ico"
            )
        ) {
            return Err(unavailable());
        }
        let request = WorkspaceRequest::new(
            session_id,
            environment_id,
            WorkspaceOperation::ReadChatImage { path, scope },
        )?;
        match self.workspace(&request).await? {
            WorkspaceResponse::File(FileContent {
                body: FileBody::Binary(bytes),
                ..
            }) => Ok(bytes),
            _ => Err(unavailable()),
        }
    }
}
