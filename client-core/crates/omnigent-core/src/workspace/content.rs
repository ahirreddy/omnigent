//! File content decoding, image magic-number sniffing, and syntax language tags.

use base64::Engine as _;
use serde_json::Value;

use super::error::WorkspaceError;
use super::path::WorkspacePath;
use crate::client::json::{as_object, opt_bool, opt_str, opt_u64, req_str};
use crate::macros::{build, enum_table, lut, methods, pub_enums, pub_structs};

pub_enums! {
    #[derive(Debug, Clone, PartialEq, Eq)] pub enum FileBody { Text(String), Binary(Vec<u8>) }
    #[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)] pub enum ImageFormat { Png, Jpeg, Gif, Webp, Bmp, Tiff, Heic, Ico }
    #[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)] #[cfg_attr(feature = "uniffi", derive(uniffi::Enum))] pub enum SyntaxLanguage { Bash, C, Cpp, CSharp, Css, Dockerfile, Go, Html, Java, JavaScript, Json, Kotlin, Makefile, Markdown, ObjectiveC, Php, Python, Ruby, Rust, Scala, Sql, Swift, Toml, TypeScript, Xml, Yaml }
}

pub_structs! {
    #[derive(Debug, Clone, PartialEq, Eq)] pub struct FileContent { pub path: WorkspacePath, pub content_type: Option<String>, pub byte_count: u64, pub truncated: bool, pub body: FileBody }
}

enum_table! {
    impl ImageFormat; #[doc = "The MIME type."] #[must_use] pub const fn mime_type; {
        Png => "image/png", Jpeg => "image/jpeg", Gif => "image/gif", Webp => "image/webp",
        Bmp => "image/bmp", Tiff => "image/tiff", Heic => "image/heic", Ico => "image/x-icon",
    }
}

impl ImageFormat {
    methods! {
        #[must_use] pub fn sniff(bytes: &[u8]) -> Option<Self> => "The format of `bytes`, by magic number." {
            let starts = |p: &[u8]| bytes.starts_with(p);
            if starts(b"\x89PNG\r\n\x1a\n") { Some(Self::Png) }
            else if starts(&[0xFF, 0xD8, 0xFF]) { Some(Self::Jpeg) }
            else if starts(b"GIF87a") || starts(b"GIF89a") { Some(Self::Gif) }
            else if starts(b"RIFF") && bytes.get(8..12) == Some(b"WEBP") { Some(Self::Webp) }
            else if starts(b"BM") && bytes.len() > 14 { Some(Self::Bmp) }
            else if starts(b"II*\0") || starts(b"MM\0*") { Some(Self::Tiff) }
            else if bytes.get(4..8) == Some(b"ftyp") && bytes.get(8..12).is_some_and(|b| [&b"heic"[..], b"heix", b"mif1", b"msf1"].contains(&b)) { Some(Self::Heic) }
            else if starts(&[0, 0, 1, 0]) && bytes.len() > 6 { Some(Self::Ico) }
            else { None }
        }
    }
}

methods! {
    pub(super) fn file_content(value: &Value, requested: &WorkspacePath) -> Result<FileContent, WorkspaceError> {
        let ctx = "file content";
        let o = as_object(value, ctx).map_err(|e| WorkspaceError::malformed(ctx, e))?;
        if opt_str(o, "object").map_err(|e| WorkspaceError::malformed(ctx, e))?.as_deref() == Some("list") {
            return Err(WorkspaceError::UnexpectedKind { path: requested.to_string(), expected: "file", actual: "directory" });
        }
        let decode = || -> Result<FileContent, String> {
            let (encoding, payload) = (req_str(o, "encoding")?, req_str(o, "content")?);
            let body = match encoding.to_ascii_lowercase().as_str() {
                "utf-8" | "utf8" => FileBody::Text(payload),
                "base64" => FileBody::Binary(base64::engine::general_purpose::STANDARD.decode(payload.as_bytes()).map_err(|e| format!("`content` is not base64: {e}"))?),
                other => return Err(format!("unsupported encoding {other:?}")),
            };
            let actual = lut! { &body; FileBody::Text(t) => t.len(); FileBody::Binary(b) => b.len(); };
            Ok(build! { FileContent {
                path: requested.clone(), content_type: opt_str(o, "content_type")?,
                byte_count: opt_u64(o, "bytes")?.unwrap_or_else(|| u64::try_from(actual).unwrap_or(u64::MAX)),
                truncated: opt_bool(o, "truncated")?.unwrap_or(false), body,
            } })
        };
        decode().map_err(|e| WorkspaceError::malformed(ctx, e))
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::testing::{chk, eqs};
    use serde_json::json;

    #[test]
    fn decoding_and_image_sniffing() {
        use {ImageFormat as F, WorkspaceError as E};
        let req = WorkspacePath::parse("a.txt").unwrap();
        chk! {
            file_content(&json!({"object": "list"}), &req) => Err(E::UnexpectedKind { .. });
            file_content(&json!({"encoding": "utf-16", "content": "x"}), &req) => Err(E::MalformedResponse { .. });
        }
        eqs! {
            F::sniff(b"\x89PNG\r\n\x1a\n rest") => Some(F::Png);
            F::sniff(b"GIF89a....") => Some(F::Gif);
            F::sniff(&[0xFF, 0xD8, 0xFF, 0xE0]) => Some(F::Jpeg);
            F::sniff(b"RIFF\0\0\0\0WEBPVP8 ") => Some(F::Webp);
            F::sniff(b"\0\0\0\x18ftypheic\0\0") => Some(F::Heic);
            F::sniff(b"BM") => None;
        }
    }
}
