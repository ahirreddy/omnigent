//! What may be attached: filename and media-type validation, size caps, and bounded file reads.

use serde_json::Value;

use super::AttachmentError;
use crate::macros::{choose, lut, methods, pub_consts, pub_structs, table};

pub_consts! {
    const MIB: usize = 1024 * 1024;
    pub const MAX_FILES_PER_DRAFT: usize = 8 => "Most files one draft may hold.";
    pub const MAX_DRAFT_BYTES: usize = 50 * MIB => "Most bytes one draft may hold: one file delivered as a file at its cap.";
    pub const MAX_STORED_BYTES: usize = 100 * MIB => "Most bytes all drafts together may hold.";
    pub const MAX_IMAGE_BYTES: usize = 50 * MIB => "Cap for raster images the server can downscale.";
    pub const MAX_UNCOMPRESSED_IMAGE_BYTES: usize = 5 * MIB => "Cap for images the server preserves at their original size.";
    pub const MAX_PDF_BYTES: usize = 20 * MIB => "Cap for PDFs.";
    pub const MAX_TEXT_BYTES: usize = 10 * MIB => "Cap for text and code files.";
    pub const MAX_FILESYSTEM_BYTES: usize = 50 * MIB => "Cap for a file the agent opens with its filesystem tools.";
    pub const FILESYSTEM_MEDIA_TYPE: &str = "application/octet-stream" => "The media type a file delivered as a file uploads with.";
    pub const DEFAULT_FILESYSTEM_EXTENSIONS: &[&str] = &[".zip", ".docx", ".xlsx", ".pptx", ".db", ".sqlite", ".sqlite3", ".mp4", ".mov", ".webm"] => "Extensions delivered as files when the server reports no policy.";
    pub const MAX_FILENAME_BYTES: usize = 255 => "Longest filename, in UTF-8 bytes.";
    pub const READ_CHUNK_BYTES: usize = 64 * 1024 => "Largest chunk [`UploadFileReader::next_read_len`] asks for.";
    pub const TEXT_EXTENSIONS: &[&str] = &table! {
        "txt", "log", "md", "markdown", "csv", "json", "jsonl", "ndjson", "yaml", "yml", "toml",
        "ini", "cfg", "env", "lock", "proto", "graphql", "gql", "html", "htm", "xml", "css", "js",
        "jsx", "mjs", "cjs", "ts", "tsx", "py", "rb", "go", "rs", "java", "kt", "scala", "swift",
        "c", "h", "cc", "cpp", "hpp", "cs", "php", "pl", "r", "jl", "lua", "ex", "exs", "erl", "hs",
        "clj", "dart", "vue", "svelte", "sh", "bash", "zsh", "fish", "sql", "tf", "hcl", "gradle",
        "dockerfile", "ipynb"
    } => "Extensions accepted as `text/plain` when the declared media type says nothing more specific.";
    const IMAGE_EXTENSIONS: &[(&str, &str)] = &table! {
        ("png", "image/png"), ("jpg", "image/jpeg"), ("jpeg", "image/jpeg"), ("gif", "image/gif"),
        ("webp", "image/webp"), ("heic", "image/heic"), ("heif", "image/heif"), ("tif", "image/tiff"),
        ("tiff", "image/tiff"), ("bmp", "image/bmp"), ("avif", "image/avif"), ("svg", "image/svg+xml")
    };
    const TEXT_APPLICATION_TYPES: &[&str] = &table! { "application/json", "application/javascript", "application/jsonl", "application/x-ndjson", "application/x-ipynb+json" };
    const FORMAT_RANGES: &[(char, char)] = &table! {
        ('\u{00AD}', '\u{00AD}'), ('\u{0600}', '\u{0605}'), ('\u{061C}', '\u{061C}'), ('\u{06DD}', '\u{06DD}'),
        ('\u{070F}', '\u{070F}'), ('\u{0890}', '\u{0891}'), ('\u{08E2}', '\u{08E2}'), ('\u{180E}', '\u{180E}'),
        ('\u{200B}', '\u{200F}'), ('\u{202A}', '\u{202E}'), ('\u{2060}', '\u{2064}'), ('\u{2066}', '\u{206F}'),
        ('\u{FEFF}', '\u{FEFF}'), ('\u{FFF9}', '\u{FFFB}'), ('\u{110BD}', '\u{110BD}'), ('\u{110CD}', '\u{110CD}'),
        ('\u{13430}', '\u{1343F}'), ('\u{1BCA0}', '\u{1BCA3}'), ('\u{1D173}', '\u{1D17A}'), ('\u{E0001}', '\u{E0001}'), ('\u{E0020}', '\u{E007F}')
    };
}

pub_structs! {
    #[derive(Debug, Clone, PartialEq, Eq)] pub struct FilesystemAttachments { pub extensions: Vec<String>, pub all_types: bool }
    /// A validated file ready to upload.
    #[derive(Debug, Clone, PartialEq, Eq)] pub struct UploadFile { filename: String, media_type: String, data: Vec<u8> }
    #[derive(Debug, Clone, Copy, PartialEq, Eq)] pub struct FileProbe { pub is_regular_file: bool, pub is_symlink: bool, pub size: Option<u64> }
    #[derive(Debug, Clone, PartialEq, Eq)] pub struct UploadFileReader { filename: String, media_type: String, limit: usize, data: Vec<u8> }
}

impl Default for FilesystemAttachments {
    fn default() -> Self {
        Self {
            extensions: DEFAULT_FILESYSTEM_EXTENSIONS
                .iter()
                .map(|e| (*e).to_owned())
                .collect(),
            all_types: false,
        }
    }
}

impl FilesystemAttachments {
    methods! {
        #[must_use] pub fn from_info(info: &Value) -> Self => "The policy a `/v1/info` body reports; older servers get the default extensions." {
            let Some(policy) = info.get("filesystem_attachments").and_then(Value::as_object) else { return Self::default(); };
            let Some(exts) = policy.get("extensions").and_then(Value::as_array) else { return Self::default(); };
            Self { extensions: exts.iter().filter_map(Value::as_str).map(str::to_owned).collect(), all_types: policy.get("all_types").and_then(Value::as_bool) == Some(true) }
        }
        fn delivers(&self, extension: &str) -> bool { self.extensions.iter().any(|l| l == extension) }
        #[must_use] pub fn supported_types(&self) -> String => "The file types this policy accepts, for the refusal message." {
            let (mut exts, mut defaults) = (self.extensions.clone(), DEFAULT_FILESYSTEM_EXTENSIONS.to_vec());
            exts.sort(); defaults.sort_unstable();
            if exts == defaults { "images, PDF, text/code, archives, office documents, databases, and MP4, MOV, and WebM videos".to_owned() }
            else if exts.is_empty() { "images, PDF, and text/code files".to_owned() }
            else { format!("images, PDF, text/code, and {} files", exts.join(", ")) }
        }
    }
}

impl UploadFile {
    methods! {
        pub fn new(filename: &str, declared_media_type: Option<&str>, data: Vec<u8>) -> Result<Self, AttachmentError> => "[`Self::under`] the default filesystem policy.\n# Errors\nAs [`Self::under`]." {
            Self::under(filename, declared_media_type, data, &FilesystemAttachments::default())
        }
        pub fn under(filename: &str, declared_media_type: Option<&str>, data: Vec<u8>, policy: &FilesystemAttachments) -> Result<Self, AttachmentError> => "Validates `filename`, resolves its media type under `policy` and enforces the type's size cap.\n# Errors\nSee [`resolve_media_type_under`]; [`AttachmentError::TooLarge`] when `data` exceeds the cap." {
            let media_type = resolve_media_type_under(filename, declared_media_type, policy)?;
            let limit = byte_limit(&media_type);
            if data.len() > limit { return Err(AttachmentError::TooLarge { limit }); }
            Ok(Self { filename: filename.to_owned(), media_type, data })
        }
        #[must_use] pub fn filename(&self) -> &str => "The filename as chosen by the user." { &self.filename }
        #[must_use] pub fn media_type(&self) -> &str => "The resolved media type." { &self.media_type }
        #[must_use] pub fn data(&self) -> &[u8] => "The file's bytes." { &self.data }
        #[must_use] pub fn is_image(&self) -> bool => "Whether the file uploads as an image." { self.media_type.starts_with("image/") }
    }
}

impl UploadFileReader {
    methods! {
        pub fn begin(filename: &str, declared_media_type: Option<&str>, probe: FileProbe) -> Result<Self, AttachmentError> => "Validates the name, media type and probe before any bytes are read.\n# Errors\nSee [`resolve_media_type`]; [`AttachmentError::NotRegularFile`]; [`AttachmentError::TooLarge`]." {
            let media_type = resolve_media_type(filename, declared_media_type)?;
            let limit = byte_limit(&media_type);
            if !probe.is_regular_file || probe.is_symlink { return Err(AttachmentError::NotRegularFile); }
            if !usize::try_from(probe.size.unwrap_or(0)).is_ok_and(|size| size <= limit) { return Err(AttachmentError::TooLarge { limit }); }
            Ok(Self { filename: filename.to_owned(), media_type, limit, data: Vec::new() })
        }
        #[must_use] pub fn next_read_len(&self) -> usize => "Most bytes the host should read next." { self.limit.saturating_add(1).saturating_sub(self.data.len()).min(READ_CHUNK_BYTES) }
        pub fn push(&mut self, chunk: &[u8]) -> Result<(), AttachmentError> => "Appends one chunk read from the file.\n# Errors\n[`AttachmentError::TooLarge`] once the bytes read exceed the cap." {
            if self.data.len().saturating_add(chunk.len()) > self.limit { return Err(AttachmentError::TooLarge { limit: self.limit }); }
            self.data.extend_from_slice(chunk);
            Ok(())
        }
        pub fn finish(self) -> Result<UploadFile, AttachmentError> => "The file read so far, after end of file.\n# Errors\nWhatever [`UploadFile::new`] reports." {
            UploadFile::new(&self.filename, Some(&self.media_type), self.data)
        }
    }
}

methods! {
    fn is_control_or_format(ch: char) -> bool { ch.is_control() || FORMAT_RANGES.iter().any(|(lo, hi)| (*lo..=*hi).contains(&ch)) }
    fn validate_filename(filename: &str) -> Result<(), AttachmentError> {
        let valid = !filename.is_empty() && filename.len() <= MAX_FILENAME_BYTES && !filename.chars().any(is_control_or_format)
            && !filename.contains('/') && !filename.contains('\\') && filename != "." && filename != "..";
        choose! { valid => Ok(()); Err(AttachmentError::InvalidFilename) }
    }
    fn is_safe_media_type_byte(b: u8) -> bool { b.is_ascii_lowercase() || b.is_ascii_digit() || b"!#$&^_.+-/".contains(&b) }
    pub fn resolve_media_type(filename: &str, declared: Option<&str>) -> Result<String, AttachmentError> => "[`resolve_media_type_under`] the default filesystem policy.\n# Errors\nAs [`resolve_media_type_under`]." {
        resolve_media_type_under(filename, declared, &FilesystemAttachments::default())
    }
    pub fn resolve_media_type_under(filename: &str, declared: Option<&str>, policy: &FilesystemAttachments) -> Result<String, AttachmentError> => "The media type an upload of `filename` is sent with.\n# Errors\n[`AttachmentError::InvalidFilename`] or [`AttachmentError::UnsupportedType`]." {
        validate_filename(filename)?;
        let ext = filename.rsplit('.').next().unwrap_or_default().to_lowercase();
        let mime = declared.and_then(|v| v.split(';').next()).map(|v| v.trim().to_lowercase()).unwrap_or_default();
        let unsupported = || AttachmentError::UnsupportedType { filename: filename.to_owned(), supported: policy.supported_types() };
        if !mime.bytes().all(is_safe_media_type_byte) { return Err(unsupported()); }
        let suffix = filename.rfind('.').filter(|&d| d > 0).and_then(|d| filename.get(d..)).map(str::to_lowercase);
        if let Some(suffix) = &suffix {
            if policy.delivers(suffix) { return Ok(FILESYSTEM_MEDIA_TYPE.to_owned()); }
            if DEFAULT_FILESYSTEM_EXTENSIONS.contains(&suffix.as_str()) {
                return choose! { policy.all_types => Ok(FILESYSTEM_MEDIA_TYPE.to_owned()); Err(unsupported()) };
            }
        }
        if mime.starts_with("image/") { return Ok(mime); }
        if (mime.is_empty() || mime == "application/octet-stream") && let Some((_, img)) = IMAGE_EXTENSIONS.iter().find(|(c, _)| *c == ext) { return Ok((*img).to_owned()); }
        if mime == "application/pdf" || ext == "pdf" { return Ok("application/pdf".to_owned()); }
        if mime.starts_with("text/") || TEXT_APPLICATION_TYPES.contains(&mime.as_str()) { return Ok(mime); }
        if TEXT_EXTENSIONS.contains(&ext.as_str()) { return Ok("text/plain".to_owned()); }
        choose! { policy.all_types => Ok(FILESYSTEM_MEDIA_TYPE.to_owned()); Err(unsupported()) }
    }
    #[must_use] pub fn byte_limit(media_type: &str) -> usize => "Largest upload accepted for the resolved media type." {
        lut! { media_type;
            "image/png" | "image/jpeg" | "image/webp" | "image/gif" => MAX_IMAGE_BYTES;
            image if image.starts_with("image/") => MAX_UNCOMPRESSED_IMAGE_BYTES;
            "application/pdf" => MAX_PDF_BYTES;
            FILESYSTEM_MEDIA_TYPE => MAX_FILESYSTEM_BYTES;
            _ => MAX_TEXT_BYTES;
        }
    }
    #[must_use] pub fn is_identifier(value: &str) -> bool => "Whether `value` is a server identifier: non-empty ASCII letters, digits, `_` and `-`." {
        !value.is_empty() && value.bytes().all(|b| b.is_ascii_alphanumeric() || b == b'_' || b == b'-')
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::attachments::tests::fixture_json;
    use crate::testing::{asserts, chk, eqs, for_cases};
    use serde_json::json;
    methods! {
        #[test] fn fixture_caps_and_filename_validation() {
            use AttachmentError as E;
            let fix = fixture_json("AttachmentDraft--SupportedTypesExactCapsAndFilenameValidation.json");
            let u = |v: &Value| usize::try_from(v.as_u64().unwrap()).unwrap() * MIB;
            for c in fix["supportedTypes"].as_array().unwrap() {
                let (name, mime, lim) = (c["filename"].as_str().unwrap(), c["mediaType"].as_str(), u(&c["limitMiB"]));
                assert!(UploadFile::new(name, mime, vec![1; lim]).is_ok());
                assert_eq!(UploadFile::new(name, mime, vec![1; lim + 1]), Err(E::TooLarge { limit: lim }));
            }
            let fs = u(&fix["filesystemLimitMiB"]);
            for name in fix["filesystemNames"].as_array().unwrap() {
                let n = name.as_str().unwrap();
                eqs! { UploadFile::new(n, Some("text/plain"), vec![1; fs]).unwrap().media_type() => FILESYSTEM_MEDIA_TYPE; UploadFile::new(n, None, vec![1; fs + 1]) => Err(E::TooLarge { limit: fs }); }
            }
            for name in fix["unsupportedNames"].as_array().unwrap() { chk! { UploadFile::new(name.as_str().unwrap(), None, Vec::new()) => Err(E::UnsupportedType { .. }); } }
            for name in fix["invalidNames"].as_array().unwrap() { assert_eq!(UploadFile::new(name.as_str().unwrap(), None, Vec::new()), Err(E::InvalidFilename)); }
        }
        #[test] fn filesystem_media_types_and_reader_limits() {
            use AttachmentError as E;
            let info = crate::client::test_support::fixture_json("sessions/ComposerParity--v1-info-main.json");
            let pol = FilesystemAttachments::from_info(&info["response"]);
            let under = |n, m, p: &FilesystemAttachments| resolve_media_type_under(n, m, p);
            let all = FilesystemAttachments { all_types: true, ..pol.clone() };
            let empty = FilesystemAttachments::from_info(&json!({"filesystem_attachments": {"extensions": [], "all_types": false}}));
            let long = format!("{}.txt", "a".repeat(MAX_FILENAME_BYTES - 3));
            let probe = |is_regular_file, is_symlink, size| FileProbe { is_regular_file, is_symlink, size };
            let begin = |n, p| UploadFileReader::begin(n, None, p);
            let mut r = begin("notes.txt", probe(true, false, Some(8))).unwrap();
            r.push(b"contents").unwrap();
            let lim = MAX_TEXT_BYTES;
            let mut s = begin("n.txt", probe(true, false, None)).unwrap();
            eqs! {
                pol.extensions => [".gz", ".har", ".zip"];
                under("trace.HAR", None, &pol).as_deref() => Ok(FILESYSTEM_MEDIA_TYPE);
                under("m.MOV", Some("text/plain"), &all).as_deref() => Ok(FILESYSTEM_MEDIA_TYPE);
                FilesystemAttachments::from_info(&json!({"filesystem_attachments": null})) => FilesystemAttachments::default();
                r.finish().unwrap().data() => b"contents";
                begin("x.txt", probe(true, true, Some(8))) => Err(E::NotRegularFile);
                begin("x.txt", probe(false, false, None)) => Err(E::NotRegularFile);
                begin("n.txt", probe(true, false, Some(u64::try_from(lim + 1).unwrap()))) => Err(E::TooLarge { limit: lim });
                s.next_read_len() => READ_CHUNK_BYTES;
            }
            asserts! { under("report.docx", Some("text/plain"), &pol).is_err(); under("a.zip", None, &empty).is_err(); is_identifier("file_123-abc"); !is_identifier("../file"); !is_identifier("fïle"); }
            for_cases! { (n, m, e) in { ("a.ts", Some("video/mp2t"), "text/plain"); ("Dockerfile", None, "text/plain"); ("p.PNG", None, "image/png"); ("paper", Some("application/pdf"), "application/pdf"); } {
                assert_eq!(resolve_media_type(n, m).as_deref(), Ok(e));
            }}
            for bad in ["a\u{202E}gnp.txt", "a\u{200B}.txt", "..", &long] { assert_eq!(resolve_media_type(bad, None), Err(E::InvalidFilename)); }
            s.push(&vec![0; lim]).unwrap();
            eqs! { s.next_read_len() => 1; s.push(&[0]) => Err(E::TooLarge { limit: lim }); }
        }
    }
}
