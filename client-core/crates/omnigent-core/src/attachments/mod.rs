//! Attachment drafts and upload validation.

pub mod draft;
pub mod policy;
pub mod preview;
pub mod upload;

use url::Url;

use crate::macros::pub_enums;
pub use draft::{
    AttachmentDraft, AttachmentDraftStore, AttachmentSubmission, DraftError, DraftItem,
    DraftItemId, DraftKey, HoldId, UploadAttempt, UploadState,
};
pub use policy::{
    FileProbe, FilesystemAttachments, UploadFile, UploadFileReader, byte_limit, resolve_media_type,
    resolve_media_type_under,
};
pub use preview::{
    AttachmentPreview, PreviewError, attachment_file_id, preview_extension, preview_from_response,
    preview_request,
};
pub use upload::{UploadError, UploadTarget, UploadUncertainty, UploadedAttachment};

pub_enums! {
    /// Why a file cannot be attached.
    #[derive(Debug, Clone, PartialEq, Eq, thiserror::Error)]
    pub enum AttachmentError {
        #[error("\"{filename}\" can't be attached: only {supported} are supported.")] UnsupportedType {
            filename: String => "The file's name.",
            supported: String => "The types the server takes ([`policy::FilesystemAttachments::supported_types`]).",
        } => "Not a type the server takes (an image, PDF, text/code file, or one its filesystem policy delivers as a file), or the declared media type is unsafe.",
        #[error("this file needs a valid filename before it can be attached")] InvalidFilename => "Empty, over-long, path-like, or containing control or format characters.",
        #[error("choose a file rather than a folder or link")] NotRegularFile => "A folder, link or other non-regular file.",
        #[error("this file exceeds the {} MB upload limit", limit / 1024 / 1024)] TooLarge { limit: usize => "The cap in bytes." } => "Over the media type's cap.",
    }
}

fn origin_of(url: &Url) -> Option<String> {
    url.has_host().then(|| url.origin().ascii_serialization())
}

fn session_resource_url(base: &Url, session_id: &str, segments: &[&str]) -> Url {
    let mut url = base.clone();
    let mut path = format!(
        "{}/v1/sessions/{session_id}",
        base.path().trim_end_matches('/')
    );
    for segment in segments {
        path.push('/');
        path.push_str(segment);
    }
    url.set_path(&path);
    url.set_query(None);
    url.set_fragment(None);
    url
}

#[cfg(test)]
mod tests {
    use serde_json::Value;

    fn path(name: &str) -> String {
        format!(
            "{}/../../fixtures/attachments/{name}",
            env!("CARGO_MANIFEST_DIR")
        )
    }

    /// `template` with the fixtures' `{port}` placeholder replaced.
    #[allow(
        clippy::literal_string_with_formatting_args,
        reason = "the fixtures spell the placeholder this way"
    )]
    pub(super) fn with_port(template: &str, port: &str) -> String {
        template.replace("{port}", port)
    }

    /// One JSON fixture from `fixtures/attachments/`.
    pub(super) fn fixture_json(name: &str) -> Value {
        let path = path(name);
        let text = std::fs::read_to_string(&path)
            .unwrap_or_else(|error| panic!("reading {path}: {error}"));
        serde_json::from_str(&text).unwrap_or_else(|error| panic!("parsing {path}: {error}"))
    }

    /// Every line of a JSONL fixture from `fixtures/attachments/`.
    pub(super) fn fixture_lines(name: &str) -> Vec<Value> {
        let path = path(name);
        let text = std::fs::read_to_string(&path)
            .unwrap_or_else(|error| panic!("reading {path}: {error}"));
        text.lines()
            .filter(|line| !line.trim().is_empty())
            .map(|line| {
                serde_json::from_str(line).unwrap_or_else(|error| panic!("parsing {path}: {error}"))
            })
            .collect()
    }
}
