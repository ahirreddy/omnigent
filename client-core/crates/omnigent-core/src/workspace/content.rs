//! File content: decoding the server's capped JSON envelope, binary and image detection, and the preview a viewer shows.

use base64::Engine as _;
use serde_json::Value;

use super::data_table::{SpreadsheetFormat, spreadsheet_format};
use super::error::WorkspaceError;
use super::media::{ModelFormat, is_pdf_file, is_video_file, model_format};
use super::path::WorkspacePath;
use crate::client::json::{as_object, opt_bool, opt_str, opt_u64, req_str};
use crate::macros::{enum_table, pub_enums, pub_structs};

/// The server's read cap: larger files arrive truncated.
pub const SERVER_READ_CAP_BYTES: u64 = 10 * 1024 * 1024;

pub_enums! {
    #[derive(Debug, Clone, PartialEq, Eq)] pub enum FileBody { Text(String), Binary(Vec<u8>) }
    #[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)] #[cfg_attr(feature = "uniffi", derive(uniffi::Enum))] pub enum LineEnding { Lf, CrLf, Mixed }
    #[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)] #[cfg_attr(feature = "uniffi", derive(uniffi::Enum))] pub enum ImageFormat { Png, Jpeg, Gif, Webp, Bmp, Tiff, Heic, Ico }
    #[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)] #[cfg_attr(feature = "uniffi", derive(uniffi::Enum))] pub enum SyntaxLanguage { Bash, C, Cpp, CSharp, Css, Dockerfile, Go, Html, Java, JavaScript, Json, Kotlin, Makefile, Markdown, ObjectiveC, Php, Python, Ruby, Rust, Scala, Sql, Swift, Toml, TypeScript, Xml, Yaml }
    #[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)] #[cfg_attr(feature = "uniffi", derive(uniffi::Enum))] pub enum BinaryReason { NotText, NulBytes, TruncatedImage }
    #[derive(Debug, Clone, PartialEq, Eq, Hash)] #[cfg_attr(feature = "uniffi", derive(uniffi::Enum))] pub enum FilePreview {
        Text { preview: TextPreview },
        Image { format: ImageFormat, data: Vec<u8> },
        Pdf { data: Vec<u8>, truncated: bool },
        Model { format: ModelFormat, data: Vec<u8>, truncated: bool },
        Spreadsheet { format: SpreadsheetFormat, data: Vec<u8>, truncated: bool },
        Video,
        Binary { reason: BinaryReason, byte_count: u64 },
    }
}

pub_structs! {
    #[derive(Debug, Clone, PartialEq, Eq)] pub struct FileContent { pub path: WorkspacePath, pub content_type: Option<String>, pub byte_count: u64, pub truncated: bool, pub body: FileBody }
    #[derive(Debug, Clone, Copy, PartialEq, Eq)] pub struct PreviewLimits { pub max_text_bytes: u64, pub max_text_lines: u64, pub max_highlight_line_bytes: u64 }
    #[allow(clippy::struct_excessive_bools, reason = "independent facts a viewer shows; mirrored one to one as an FFI record")] #[derive(Debug, Clone, PartialEq, Eq, Hash)] #[cfg_attr(feature = "uniffi", derive(uniffi::Record))] pub struct TextPreview { pub text: String, pub line_count: u64, pub line_ending: LineEnding, pub has_bom: bool, pub language: Option<SyntaxLanguage>, pub skip_highlighting: bool, pub clipped: bool, pub server_truncated: bool }
}

impl Default for PreviewLimits {
    fn default() -> Self {
        Self {
            max_text_bytes: 4 * 1024 * 1024,
            max_text_lines: 50_000,
            max_highlight_line_bytes: 2_000,
        }
    }
}

enum_table! {
    impl ImageFormat;
    /// The MIME type.
    #[must_use] pub const fn mime_type;
    {
        Png => "image/png", Jpeg => "image/jpeg", Gif => "image/gif", Webp => "image/webp",
        Bmp => "image/bmp", Tiff => "image/tiff", Heic => "image/heic", Ico => "image/x-icon",
    }
}

impl ImageFormat {
    /// The format of `bytes`, by magic number.
    #[must_use]
    pub fn sniff(bytes: &[u8]) -> Option<Self> {
        let starts = |prefix: &[u8]| bytes.starts_with(prefix);
        if starts(b"\x89PNG\r\n\x1a\n") {
            Some(Self::Png)
        } else if starts(&[0xFF, 0xD8, 0xFF]) {
            Some(Self::Jpeg)
        } else if starts(b"GIF87a") || starts(b"GIF89a") {
            Some(Self::Gif)
        } else if starts(b"RIFF") && bytes.get(8..12) == Some(b"WEBP") {
            Some(Self::Webp)
        } else if starts(b"BM") && bytes.len() > 14 {
            Some(Self::Bmp)
        } else if starts(b"II*\0") || starts(b"MM\0*") {
            Some(Self::Tiff)
        } else if bytes.get(4..8) == Some(b"ftyp")
            && bytes
                .get(8..12)
                .is_some_and(|brand| [&b"heic"[..], b"heix", b"mif1", b"msf1"].contains(&brand))
        {
            Some(Self::Heic)
        } else if starts(&[0, 0, 1, 0]) && bytes.len() > 6 {
            Some(Self::Ico)
        } else {
            None
        }
    }
}

impl SyntaxLanguage {
    /// The language of `path`, by extension or well-known file name.
    #[must_use]
    pub fn detect(path: &WorkspacePath) -> Option<Self> {
        crate::macros::str_table! { path.name();
            "Dockerfile" | "Containerfile" => Self::Dockerfile,
            "Makefile" | "GNUmakefile" | "justfile" => Self::Makefile,
            "Gemfile" | "Rakefile" => Self::Ruby,
            "Package.swift" => Self::Swift,
            ".bashrc" | ".zshrc" | ".profile" => Self::Bash,
        }
        .or_else(|| {
            let ext = path.extension()?.to_ascii_lowercase();
            crate::macros::str_table! { ext.as_str();
                "sh" | "bash" | "zsh" | "fish" => Self::Bash, "c" | "h" => Self::C,
                "cc" | "cpp" | "cxx" | "hpp" | "hh" | "hxx" => Self::Cpp, "cs" => Self::CSharp,
                "css" | "scss" | "less" => Self::Css, "go" => Self::Go,
                "html" | "htm" => Self::Html, "java" => Self::Java,
                "js" | "mjs" | "cjs" | "jsx" => Self::JavaScript,
                "json" | "jsonl" | "jsonc" => Self::Json, "kt" | "kts" => Self::Kotlin,
                "md" | "markdown" | "mdx" => Self::Markdown, "m" | "mm" => Self::ObjectiveC,
                "php" => Self::Php, "py" | "pyi" => Self::Python, "rb" => Self::Ruby,
                "rs" => Self::Rust, "scala" | "sc" => Self::Scala, "sql" => Self::Sql,
                "swift" => Self::Swift, "toml" => Self::Toml,
                "ts" | "tsx" | "mts" | "cts" => Self::TypeScript,
                "xml" | "plist" | "svg" | "xib" | "storyboard" | "entitlements" => Self::Xml,
                "yaml" | "yml" => Self::Yaml,
            }
        })
    }
}

impl FilePreview {
    /// What a viewer shows for `path` before reading it, when its name alone decides: a video, which the web never reads through the capped JSON envelope.
    #[must_use]
    pub fn before_reading(path: &WorkspacePath) -> Option<Self> {
        is_video_file(path.as_str(), None).then_some(Self::Video)
    }
}

impl FileContent {
    /// What a viewer should show under `limits`.
    #[must_use]
    pub fn preview(&self, limits: &PreviewLimits) -> FilePreview {
        // The web's order: video, image, PDF, 3D model, workbook or Parquet, then text or binary.
        let content_type = self.content_type.as_deref();
        if is_video_file(self.path.as_str(), content_type) {
            return FilePreview::Video;
        }
        let image =
            matches!(&self.body, FileBody::Binary(bytes) if ImageFormat::sniff(bytes).is_some());
        if !image && is_pdf_file(self.path.as_str(), content_type) {
            return FilePreview::Pdf {
                data: self.bytes(),
                truncated: self.truncated,
            };
        }
        if !image && let Some(format) = model_format(self.path.as_str(), content_type) {
            return FilePreview::Model {
                format,
                data: self.bytes(),
                truncated: self.truncated,
            };
        }
        // A workbook or Parquet file whose bytes happen to be UTF-8 arrives as text.
        if !image && let Some(format) = spreadsheet_format(self.path.as_str()) {
            return FilePreview::Spreadsheet {
                format,
                data: self.bytes(),
                truncated: self.truncated,
            };
        }
        match &self.body {
            FileBody::Binary(bytes) => match ImageFormat::sniff(bytes) {
                Some(_) if self.truncated => FilePreview::Binary {
                    reason: BinaryReason::TruncatedImage,
                    byte_count: self.byte_count,
                },
                Some(format) => FilePreview::Image {
                    format,
                    data: bytes.clone(),
                },
                None => FilePreview::Binary {
                    reason: BinaryReason::NotText,
                    byte_count: self.byte_count,
                },
            },
            FileBody::Text(text) if looks_binary(text) => FilePreview::Binary {
                reason: BinaryReason::NulBytes,
                byte_count: self.byte_count,
            },
            FileBody::Text(text) => FilePreview::Text {
                preview: self.text_preview(text, limits),
            },
        }
    }

    fn bytes(&self) -> Vec<u8> {
        match &self.body {
            FileBody::Text(text) => text.as_bytes().to_vec(),
            FileBody::Binary(bytes) => bytes.clone(),
        }
    }

    fn text_preview(&self, text: &str, limits: &PreviewLimits) -> TextPreview {
        let (text, has_bom) = text
            .strip_prefix('\u{feff}')
            .map_or((text, false), |rest| (rest, true));
        let (shown, clipped) = clip(text, limits);
        let skip_highlighting = shown.split('\n').any(|line| {
            u64::try_from(line.len()).unwrap_or(u64::MAX) > limits.max_highlight_line_bytes
        });
        TextPreview {
            line_count: line_count(shown),
            line_ending: line_ending(shown),
            text: shown.to_owned(),
            has_bom,
            language: SyntaxLanguage::detect(&self.path),
            skip_highlighting,
            clipped,
            server_truncated: self.truncated,
        }
    }
}

fn looks_binary(text: &str) -> bool {
    text.bytes().take(8000).any(|byte| byte == 0)
}

fn clip<'a>(text: &'a str, limits: &PreviewLimits) -> (&'a str, bool) {
    let max_bytes = usize::try_from(limits.max_text_bytes).unwrap_or(usize::MAX);
    let max_lines = usize::try_from(limits.max_text_lines).unwrap_or(usize::MAX);
    let mut end = text
        .match_indices('\n')
        .nth(max_lines.saturating_sub(1))
        .map_or(text.len(), |(index, _)| index + 1);
    if end > max_bytes {
        let mut boundary = max_bytes;
        while !text.is_char_boundary(boundary) {
            boundary -= 1;
        }
        let head = text.get(..boundary).unwrap_or_default();
        end = head.rfind('\n').map_or(boundary, |index| index + 1);
    }
    if end >= text.len() {
        (text, false)
    } else {
        (text.get(..end).unwrap_or(text), true)
    }
}

/// Lines in `text`: a final line without a terminator counts; an empty text has none.
#[must_use]
pub fn line_count(text: &str) -> u64 {
    let breaks = u64::try_from(text.matches('\n').count()).unwrap_or(u64::MAX);
    if text.is_empty() || text.ends_with('\n') {
        breaks
    } else {
        breaks + 1
    }
}

fn line_ending(text: &str) -> LineEnding {
    let total = text.matches('\n').count();
    let crlf = text.matches("\r\n").count();
    match (crlf, total) {
        (0, _) => LineEnding::Lf,
        (crlf, total) if crlf == total => LineEnding::CrLf,
        _ => LineEnding::Mixed,
    }
}

pub(super) fn file_content(
    value: &Value,
    requested: &WorkspacePath,
) -> Result<FileContent, WorkspaceError> {
    let context = "file content";
    let object = as_object(value, context).map_err(|e| WorkspaceError::malformed(context, e))?;
    let kind = opt_str(object, "object").map_err(|e| WorkspaceError::malformed(context, e))?;
    if kind.as_deref() == Some("list") {
        return Err(WorkspaceError::UnexpectedKind {
            path: requested.to_string(),
            expected: "file",
            actual: "directory",
        });
    }
    let decode = || -> Result<FileContent, String> {
        let encoding = req_str(object, "encoding")?;
        let payload = req_str(object, "content")?;
        let body = match encoding.to_ascii_lowercase().as_str() {
            "utf-8" | "utf8" => FileBody::Text(payload),
            "base64" => FileBody::Binary(
                base64::engine::general_purpose::STANDARD
                    .decode(payload.as_bytes())
                    .map_err(|error| format!("`content` is not base64: {error}"))?,
            ),
            other => return Err(format!("unsupported encoding {other:?}")),
        };
        let actual = match &body {
            FileBody::Text(text) => text.len(),
            FileBody::Binary(bytes) => bytes.len(),
        };
        Ok(FileContent {
            path: requested.clone(),
            content_type: opt_str(object, "content_type")?,
            byte_count: opt_u64(object, "bytes")?
                .unwrap_or_else(|| u64::try_from(actual).unwrap_or(u64::MAX)),
            truncated: opt_bool(object, "truncated")?.unwrap_or(false),
            body,
        })
    };
    decode().map_err(|error| WorkspaceError::malformed(context, error))
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::testing::{asserts, chk, eqs, for_cases};
    use serde_json::json;
    fn text_file(path: &str, body: &str, truncated: bool) -> FileContent {
        FileContent {
            path: WorkspacePath::parse(path).unwrap(),
            content_type: None,
            byte_count: u64::try_from(body.len()).unwrap(),
            truncated,
            body: FileBody::Text(body.to_owned()),
        }
    }
    fn as_text(preview: FilePreview) -> TextPreview {
        let FilePreview::Text { preview } = preview else {
            panic!("expected text, got {preview:?}")
        };
        preview
    }

    #[test]
    fn decoding_clipping_languages_binary_and_sniffing() {
        use {BinaryReason as R, FilePreview as P, ImageFormat as F, WorkspaceError as E};
        let req = WorkspacePath::parse("a.txt").unwrap();
        let lim = PreviewLimits {
            max_text_bytes: 10,
            max_text_lines: 3,
            max_highlight_line_bytes: 4,
        };
        let rust = as_text(text_file("a.rs", "1\n2\n3\n4\n", false).preview(&lim));
        let utf8 = as_text(text_file("a.txt", "ééééééééé", true).preview(&lim));
        let bom = as_text(text_file("a.txt", "\u{feff}hi\r\n", false).preview(&lim));
        let lang = |p: &str| SyntaxLanguage::detect(&WorkspacePath::parse(p).unwrap());
        let def = PreviewLimits::default();
        let reason = |p| match p {
            P::Binary { reason, .. } => reason,
            other => panic!("expected binary, got {other:?}"),
        };
        let png = b"\x89PNG\r\n\x1a\n rest".to_vec();
        let mut c = text_file("a.dat", "", false);
        (c.byte_count, c.body) = (14, FileBody::Binary(png.clone()));
        chk! {
            file_content(&json!({"object": "list"}), &req) => Err(E::UnexpectedKind { .. });
            file_content(&json!({"encoding": "utf-16", "content": "x"}), &req) => Err(E::MalformedResponse { .. });
        }
        asserts! { utf8.skip_highlighting && utf8.server_truncated; bom.has_bom && !bom.clipped && bom.line_ending == LineEnding::CrLf; }
        for_cases! { (s, max, exp) in { ("éé", 2, "é"); ("é", 1, ""); } { assert_eq!(clip(s, &PreviewLimits { max_text_bytes: max, ..def }), (exp, true)); }}
        eqs! {
            line_ending("a\r\nb\n") => LineEnding::Mixed;
            (rust.text.as_str(), rust.clipped, rust.language) => ("1\n2\n3\n", true, Some(SyntaxLanguage::Rust));
            utf8.text.as_str() => "ééééé";
            lang("Dockerfile") => Some(SyntaxLanguage::Dockerfile); lang("web/x.TSX") => Some(SyntaxLanguage::TypeScript); lang(".gitignore") => None;
            reason(text_file("a.bin", "ab\0cd", false).preview(&def)) => R::NulBytes;
            c.preview(&def) => P::Image { format: F::Png, data: png };
        }
        c.truncated = true;
        assert_eq!(reason(c.preview(&def)), R::TruncatedImage);
        c.body = FileBody::Binary(vec![1, 2, 3]);
        eqs! {
            reason(c.preview(&def)) => R::NotText;
            F::sniff(b"GIF89a....") => Some(F::Gif); F::sniff(&[0xFF, 0xD8, 0xFF, 0xE0]) => Some(F::Jpeg);
            F::sniff(b"RIFF\0\0\0\0WEBPVP8 ") => Some(F::Webp); F::sniff(b"\0\0\0\x18ftypheic\0\0") => Some(F::Heic);
            F::sniff(b"BM") => None;
        }
    }
}
