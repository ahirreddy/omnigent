//! What may be attached: filename and media-type validation, size caps, and bounded file reads.
//!
//! Archives, Office documents, databases and supported videos go to the agent as files under the server's
//! `filesystem_attachments` policy (the web's `classifyAttachment`).

use serde_json::Value;

use super::AttachmentError;

/// One MiB.
const MIB: usize = 1024 * 1024;

/// Most files one draft may hold.
pub const MAX_FILES_PER_DRAFT: usize = 8;
/// Most bytes one draft may hold: one file delivered as a file at its cap.
pub const MAX_DRAFT_BYTES: usize = 50 * MIB;
/// Most bytes all drafts together may hold.
pub const MAX_STORED_BYTES: usize = 100 * MIB;
/// Cap for raster images the server can downscale.
pub const MAX_IMAGE_BYTES: usize = 50 * MIB;
/// Cap for images the server preserves at their original size.
pub const MAX_UNCOMPRESSED_IMAGE_BYTES: usize = 5 * MIB;
/// Cap for PDFs.
pub const MAX_PDF_BYTES: usize = 20 * MIB;
/// Cap for text and code files.
pub const MAX_TEXT_BYTES: usize = 10 * MIB;
/// Cap for a file the agent opens with its filesystem tools (the server's
/// `MAX_FILESYSTEM_ATTACHMENT_UPLOAD_BYTES`).
pub const MAX_FILESYSTEM_BYTES: usize = 50 * MIB;
/// The media type a file delivered as a file uploads with; the server types it by extension.
pub const FILESYSTEM_MEDIA_TYPE: &str = "application/octet-stream";
/// Extensions delivered as files when the server reports no policy (the server's
/// `DEFAULT_FILESYSTEM_ATTACHMENT_EXTENSIONS`).
pub const DEFAULT_FILESYSTEM_EXTENSIONS: &[&str] = &[
    ".zip", ".docx", ".xlsx", ".pptx", ".db", ".sqlite", ".sqlite3", ".mp4", ".mov", ".webm",
];

/// Which uploads the server delivers to the agent as files (`/v1/info.filesystem_attachments`).
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct FilesystemAttachments {
    /// Lowercase extensions with their dot, such as `.zip`, always delivered as files.
    pub extensions: Vec<String>,
    /// Every other file that cannot be inlined is delivered as a file too.
    pub all_types: bool,
}

impl Default for FilesystemAttachments {
    fn default() -> Self {
        Self {
            extensions: DEFAULT_FILESYSTEM_EXTENSIONS
                .iter()
                .map(|extension| (*extension).to_owned())
                .collect(),
            all_types: false,
        }
    }
}

impl FilesystemAttachments {
    /// The policy a `/v1/info` body reports; older servers, which send none (or an unreadable
    /// one), get the default extensions, as on the web.
    #[must_use]
    pub fn from_info(info: &Value) -> Self {
        let Some(policy) = info
            .get("filesystem_attachments")
            .and_then(Value::as_object)
        else {
            return Self::default();
        };
        let Some(extensions) = policy.get("extensions").and_then(Value::as_array) else {
            return Self::default();
        };
        Self {
            extensions: extensions
                .iter()
                .filter_map(Value::as_str)
                .map(str::to_owned)
                .collect(),
            all_types: policy.get("all_types").and_then(Value::as_bool) == Some(true),
        }
    }

    fn delivers(&self, extension: &str) -> bool {
        self.extensions.iter().any(|listed| listed == extension)
    }

    /// The file types this policy accepts, for the refusal message (the web's
    /// `supportedAttachmentTypes`).
    #[must_use]
    pub fn supported_types(&self) -> String {
        let mut extensions = self.extensions.clone();
        extensions.sort();
        let mut defaults: Vec<&str> = DEFAULT_FILESYSTEM_EXTENSIONS.to_vec();
        defaults.sort_unstable();
        if extensions == defaults {
            "images, PDF, text/code, archives, office documents, databases, and MP4, MOV, and WebM videos".to_owned()
        } else if extensions.is_empty() {
            "images, PDF, and text/code files".to_owned()
        } else {
            format!(
                "images, PDF, text/code, and {} files",
                extensions.join(", ")
            )
        }
    }
}
/// Longest filename, in UTF-8 bytes.
pub const MAX_FILENAME_BYTES: usize = 255;
/// Largest chunk [`UploadFileReader::next_read_len`] asks for.
pub const READ_CHUNK_BYTES: usize = 64 * 1024;

/// Extensions accepted as `text/plain` when the declared media type says nothing more specific.
pub const TEXT_EXTENSIONS: &[&str] = &[
    "txt",
    "log",
    "md",
    "markdown",
    "csv",
    "json",
    "jsonl",
    "ndjson",
    "yaml",
    "yml",
    "toml",
    "ini",
    "cfg",
    "env",
    "lock",
    "proto",
    "graphql",
    "gql",
    "html",
    "htm",
    "xml",
    "css",
    "js",
    "jsx",
    "mjs",
    "cjs",
    "ts",
    "tsx",
    "py",
    "rb",
    "go",
    "rs",
    "java",
    "kt",
    "scala",
    "swift",
    "c",
    "h",
    "cc",
    "cpp",
    "hpp",
    "cs",
    "php",
    "pl",
    "r",
    "jl",
    "lua",
    "ex",
    "exs",
    "erl",
    "hs",
    "clj",
    "dart",
    "vue",
    "svelte",
    "sh",
    "bash",
    "zsh",
    "fish",
    "sql",
    "tf",
    "hcl",
    "gradle",
    "dockerfile",
    "ipynb",
];

const IMAGE_EXTENSIONS: &[(&str, &str)] = &[
    ("png", "image/png"),
    ("jpg", "image/jpeg"),
    ("jpeg", "image/jpeg"),
    ("gif", "image/gif"),
    ("webp", "image/webp"),
    ("heic", "image/heic"),
    ("heif", "image/heif"),
    ("tif", "image/tiff"),
    ("tiff", "image/tiff"),
    ("bmp", "image/bmp"),
    ("avif", "image/avif"),
    ("svg", "image/svg+xml"),
];

const TEXT_APPLICATION_TYPES: &[&str] = &[
    "application/json",
    "application/javascript",
    "application/jsonl",
    "application/x-ndjson",
    "application/x-ipynb+json",
];

/// Unicode format characters (category Cf). Swift's `CharacterSet.controlCharacters` covers Cc and
/// Cf; Rust's `char::is_control` covers only Cc. Cf includes bidi overrides that can disguise an
/// extension, so filenames reject both.
const FORMAT_RANGES: &[(char, char)] = &[
    ('\u{00AD}', '\u{00AD}'),
    ('\u{0600}', '\u{0605}'),
    ('\u{061C}', '\u{061C}'),
    ('\u{06DD}', '\u{06DD}'),
    ('\u{070F}', '\u{070F}'),
    ('\u{0890}', '\u{0891}'),
    ('\u{08E2}', '\u{08E2}'),
    ('\u{180E}', '\u{180E}'),
    ('\u{200B}', '\u{200F}'),
    ('\u{202A}', '\u{202E}'),
    ('\u{2060}', '\u{2064}'),
    ('\u{2066}', '\u{206F}'),
    ('\u{FEFF}', '\u{FEFF}'),
    ('\u{FFF9}', '\u{FFFB}'),
    ('\u{110BD}', '\u{110BD}'),
    ('\u{110CD}', '\u{110CD}'),
    ('\u{13430}', '\u{1343F}'),
    ('\u{1BCA0}', '\u{1BCA3}'),
    ('\u{1D173}', '\u{1D17A}'),
    ('\u{E0001}', '\u{E0001}'),
    ('\u{E0020}', '\u{E007F}'),
];

fn is_control_or_format(character: char) -> bool {
    character.is_control()
        || FORMAT_RANGES
            .iter()
            .any(|(low, high)| (*low..=*high).contains(&character))
}

fn validate_filename(filename: &str) -> Result<(), AttachmentError> {
    let valid = !filename.is_empty()
        && filename.len() <= MAX_FILENAME_BYTES
        && !filename.chars().any(is_control_or_format)
        && !filename.contains('/')
        && !filename.contains('\\')
        && filename != "."
        && filename != "..";
    if valid {
        Ok(())
    } else {
        Err(AttachmentError::InvalidFilename)
    }
}

fn is_safe_media_type_byte(byte: u8) -> bool {
    byte.is_ascii_lowercase() || byte.is_ascii_digit() || b"!#$&^_.+-/".contains(&byte)
}

/// [`resolve_media_type_under`] the default filesystem policy, as for a server that reports none.
///
/// # Errors
///
/// As [`resolve_media_type_under`].
pub fn resolve_media_type(
    filename: &str,
    declared: Option<&str>,
) -> Result<String, AttachmentError> {
    resolve_media_type_under(filename, declared, &FilesystemAttachments::default())
}

/// The media type an upload of `filename` is sent with, from its declared type (any parameters
/// such as `charset` are dropped), its extension and the server's filesystem `policy`.
///
/// An extension the policy lists is delivered as a file ([`FILESYSTEM_MEDIA_TYPE`]), whatever
/// type was declared; a default one it leaves out needs `all_types` to be delivered. Images keep
/// their declared `image/*` type; a known image extension with no declared type (or
/// `application/octet-stream`) gets its standard type. PDFs, `text/*` and the JSON/JavaScript/
/// notebook application types are kept. Anything else with a known text or code extension is sent
/// as `text/plain`. Any other file is delivered as a file when the policy takes all types.
///
/// # Errors
///
/// [`AttachmentError::InvalidFilename`] for an empty, over-long, path-like or control-character
/// name; [`AttachmentError::UnsupportedType`] for an unsafe declared type or an unsupported file.
pub fn resolve_media_type_under(
    filename: &str,
    declared: Option<&str>,
    policy: &FilesystemAttachments,
) -> Result<String, AttachmentError> {
    validate_filename(filename)?;
    let extension = filename
        .rsplit('.')
        .next()
        .unwrap_or_default()
        .to_lowercase();
    let mime = declared
        .and_then(|value| value.split(';').next())
        .map(|value| value.trim().to_lowercase())
        .unwrap_or_default();
    let unsupported = || AttachmentError::UnsupportedType {
        filename: filename.to_owned(),
        supported: policy.supported_types(),
    };
    if !mime.bytes().all(is_safe_media_type_byte) {
        return Err(unsupported());
    }
    // The last extension, as the server matches it (`PurePath.suffix`).
    let suffix = filename
        .rfind('.')
        .filter(|&dot| dot > 0)
        .and_then(|dot| filename.get(dot..))
        .map(str::to_lowercase);
    if let Some(suffix) = &suffix {
        if policy.delivers(suffix) {
            return Ok(FILESYSTEM_MEDIA_TYPE.to_owned());
        }
        if DEFAULT_FILESYSTEM_EXTENSIONS.contains(&suffix.as_str()) {
            return if policy.all_types {
                Ok(FILESYSTEM_MEDIA_TYPE.to_owned())
            } else {
                Err(unsupported())
            };
        }
    }
    if mime.starts_with("image/") {
        return Ok(mime);
    }
    if (mime.is_empty() || mime == "application/octet-stream")
        && let Some((_, image)) = IMAGE_EXTENSIONS
            .iter()
            .find(|(candidate, _)| *candidate == extension)
    {
        return Ok((*image).to_owned());
    }
    if mime == "application/pdf" || extension == "pdf" {
        return Ok("application/pdf".to_owned());
    }
    if mime.starts_with("text/") || TEXT_APPLICATION_TYPES.contains(&mime.as_str()) {
        return Ok(mime);
    }
    if TEXT_EXTENSIONS.contains(&extension.as_str()) {
        return Ok("text/plain".to_owned());
    }
    if policy.all_types {
        return Ok(FILESYSTEM_MEDIA_TYPE.to_owned());
    }
    Err(unsupported())
}

/// Largest upload accepted for the resolved media type, matching the server's image compression
/// and filesystem delivery limits.
#[must_use]
pub fn byte_limit(media_type: &str) -> usize {
    match media_type {
        "image/png" | "image/jpeg" | "image/webp" | "image/gif" => MAX_IMAGE_BYTES,
        image if image.starts_with("image/") => MAX_UNCOMPRESSED_IMAGE_BYTES,
        "application/pdf" => MAX_PDF_BYTES,
        FILESYSTEM_MEDIA_TYPE => MAX_FILESYSTEM_BYTES,
        _ => MAX_TEXT_BYTES,
    }
}

/// A validated file ready to upload.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct UploadFile {
    filename: String,
    media_type: String,
    data: Vec<u8>,
}

impl UploadFile {
    /// [`Self::under`] the default filesystem policy.
    ///
    /// # Errors
    ///
    /// As [`Self::under`].
    pub fn new(
        filename: &str,
        declared_media_type: Option<&str>,
        data: Vec<u8>,
    ) -> Result<Self, AttachmentError> {
        Self::under(
            filename,
            declared_media_type,
            data,
            &FilesystemAttachments::default(),
        )
    }

    /// Validates `filename`, resolves its media type under the server's filesystem `policy`
    /// and enforces the type's size cap.
    ///
    /// # Errors
    ///
    /// See [`resolve_media_type_under`]; [`AttachmentError::TooLarge`] when `data` exceeds the
    /// cap.
    pub fn under(
        filename: &str,
        declared_media_type: Option<&str>,
        data: Vec<u8>,
        policy: &FilesystemAttachments,
    ) -> Result<Self, AttachmentError> {
        let media_type = resolve_media_type_under(filename, declared_media_type, policy)?;
        let limit = byte_limit(&media_type);
        if data.len() > limit {
            return Err(AttachmentError::TooLarge { limit });
        }
        Ok(Self {
            filename: filename.to_owned(),
            media_type,
            data,
        })
    }

    /// The filename as chosen by the user.
    #[must_use]
    pub fn filename(&self) -> &str {
        &self.filename
    }

    /// The resolved media type.
    #[must_use]
    pub fn media_type(&self) -> &str {
        &self.media_type
    }

    /// The file's bytes.
    #[must_use]
    pub fn data(&self) -> &[u8] {
        &self.data
    }

    /// Whether the file uploads as an image (`input_image` rather than `input_file`).
    #[must_use]
    pub fn is_image(&self) -> bool {
        self.media_type.starts_with("image/")
    }
}

/// What the host learned from `stat`-ing a file before reading it. Use `lstat` semantics: a
/// symlink reports `is_symlink`, not its target.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct FileProbe {
    /// The path is a regular file.
    pub is_regular_file: bool,
    /// The path is a symbolic link.
    pub is_symlink: bool,
    /// Reported size, if the file provider knows one. It may be stale, so reads are bounded too.
    pub size: Option<u64>,
}

/// Reads a local file into an [`UploadFile`] without buffering more than its cap plus one byte.
///
/// The host stats the file, calls [`Self::begin`], then reads chunks of at most
/// [`Self::next_read_len`] bytes, passing each to [`Self::push`], until end of file or an error,
/// and finally calls [`Self::finish`].
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct UploadFileReader {
    filename: String,
    media_type: String,
    limit: usize,
    data: Vec<u8>,
}

impl UploadFileReader {
    /// Validates the name, media type and probe before any bytes are read.
    ///
    /// # Errors
    ///
    /// See [`resolve_media_type`]; [`AttachmentError::NotRegularFile`] for folders, links and
    /// other non-regular files; [`AttachmentError::TooLarge`] when the reported size exceeds the
    /// cap.
    pub fn begin(
        filename: &str,
        declared_media_type: Option<&str>,
        probe: FileProbe,
    ) -> Result<Self, AttachmentError> {
        let media_type = resolve_media_type(filename, declared_media_type)?;
        let limit = byte_limit(&media_type);
        if !probe.is_regular_file || probe.is_symlink {
            return Err(AttachmentError::NotRegularFile);
        }
        let reported = probe.size.unwrap_or(0);
        if !usize::try_from(reported).is_ok_and(|size| size <= limit) {
            return Err(AttachmentError::TooLarge { limit });
        }
        Ok(Self {
            filename: filename.to_owned(),
            media_type,
            limit,
            data: Vec::new(),
        })
    }

    /// Most bytes the host should read next. Reading one byte past the cap is how an oversize
    /// file with a stale reported size is detected.
    #[must_use]
    pub fn next_read_len(&self) -> usize {
        self.limit
            .saturating_add(1)
            .saturating_sub(self.data.len())
            .min(READ_CHUNK_BYTES)
    }

    /// Appends one chunk read from the file.
    ///
    /// # Errors
    ///
    /// [`AttachmentError::TooLarge`] once the bytes read exceed the cap; stop reading then.
    pub fn push(&mut self, chunk: &[u8]) -> Result<(), AttachmentError> {
        if self.data.len().saturating_add(chunk.len()) > self.limit {
            return Err(AttachmentError::TooLarge { limit: self.limit });
        }
        self.data.extend_from_slice(chunk);
        Ok(())
    }

    /// The file read so far, after end of file.
    ///
    /// # Errors
    ///
    /// Whatever [`UploadFile::new`] reports.
    pub fn finish(self) -> Result<UploadFile, AttachmentError> {
        UploadFile::new(&self.filename, Some(&self.media_type), self.data)
    }
}

/// Whether `value` is a server identifier: non-empty ASCII letters, digits, `_` and `-`.
#[must_use]
pub fn is_identifier(value: &str) -> bool {
    !value.is_empty()
        && value
            .bytes()
            .all(|byte| byte.is_ascii_alphanumeric() || byte == b'_' || byte == b'-')
}

#[cfg(test)]
mod tests {
    use serde_json::json;

    use super::*;
    use crate::attachments::tests::fixture_json;

    #[test]
    fn fixture_caps_and_filename_validation() {
        use AttachmentError as E;
        let f = "AttachmentDraft--SupportedTypesExactCapsAndFilenameValidation.json";
        let fix = fixture_json(f);
        let u = |v: &Value| usize::try_from(v.as_u64().unwrap()).unwrap() * MIB;
        for c in fix["supportedTypes"].as_array().unwrap() {
            let (name, mime) = (c["filename"].as_str().unwrap(), c["mediaType"].as_str());
            let lim = u(&c["limitMiB"]);
            assert!(UploadFile::new(name, mime, vec![1; lim]).is_ok());
            assert_eq!(
                UploadFile::new(name, mime, vec![1; lim + 1]),
                Err(E::TooLarge { limit: lim })
            );
        }
        let fs = u(&fix["filesystemLimitMiB"]);
        for name in fix["filesystemNames"].as_array().unwrap() {
            let n = name.as_str().unwrap();
            let ok = UploadFile::new(n, Some("text/plain"), vec![1; fs]).unwrap();
            assert_eq!(ok.media_type(), FILESYSTEM_MEDIA_TYPE);
            assert_eq!(
                UploadFile::new(n, None, vec![1; fs + 1]),
                Err(E::TooLarge { limit: fs })
            );
        }
        for name in fix["unsupportedNames"].as_array().unwrap() {
            let res = UploadFile::new(name.as_str().unwrap(), None, Vec::new());
            assert!(matches!(res, Err(E::UnsupportedType { .. })));
        }
        for name in fix["invalidNames"].as_array().unwrap() {
            let res = UploadFile::new(name.as_str().unwrap(), None, Vec::new());
            assert_eq!(res, Err(E::InvalidFilename));
        }
    }

    #[test]
    fn filesystem_media_types_and_reader_limits() {
        use AttachmentError as E;
        let info =
            crate::client::test_support::fixture_json("sessions/ComposerParity--v1-info-main.json");
        let pol = FilesystemAttachments::from_info(&info["response"]);
        assert_eq!(pol.extensions, [".gz", ".har", ".zip"]);
        let under = |n, m, p: &FilesystemAttachments| resolve_media_type_under(n, m, p);
        assert_eq!(
            under("trace.HAR", None, &pol).as_deref(),
            Ok(FILESYSTEM_MEDIA_TYPE)
        );
        assert!(under("report.docx", Some("text/plain"), &pol).is_err());
        let all = FilesystemAttachments {
            all_types: true,
            ..pol
        };
        assert_eq!(
            under("m.MOV", Some("text/plain"), &all).as_deref(),
            Ok(FILESYSTEM_MEDIA_TYPE)
        );
        let null = json!({"filesystem_attachments": null});
        assert_eq!(
            FilesystemAttachments::from_info(&null),
            FilesystemAttachments::default()
        );
        let empty = json!({"filesystem_attachments": {"extensions": [], "all_types": false}});
        assert!(under("a.zip", None, &FilesystemAttachments::from_info(&empty)).is_err());

        for (n, m, e) in [
            ("a.ts", Some("video/mp2t"), "text/plain"),
            ("Dockerfile", None, "text/plain"),
            ("p.PNG", None, "image/png"),
            ("paper", Some("application/pdf"), "application/pdf"),
        ] {
            assert_eq!(resolve_media_type(n, m).as_deref(), Ok(e));
        }
        let long = format!("{}.txt", "a".repeat(MAX_FILENAME_BYTES - 3));
        for bad in ["a\u{202E}gnp.txt", "a\u{200B}.txt", "..", &long] {
            assert_eq!(resolve_media_type(bad, None), Err(E::InvalidFilename));
        }
        assert!(
            is_identifier("file_123-abc") && !is_identifier("../file") && !is_identifier("fïle")
        );

        let probe = |reg, link, size| FileProbe {
            is_regular_file: reg,
            is_symlink: link,
            size,
        };
        let begin = |n, p| UploadFileReader::begin(n, None, p);
        let mut r = begin("notes.txt", probe(true, false, Some(8))).unwrap();
        r.push(b"contents").unwrap();
        assert_eq!(r.finish().unwrap().data(), b"contents");
        for p in [probe(true, true, Some(8)), probe(false, false, None)] {
            assert_eq!(begin("x.txt", p), Err(E::NotRegularFile));
        }
        let lim = MAX_TEXT_BYTES;
        let over = probe(true, false, Some(u64::try_from(lim + 1).unwrap()));
        assert_eq!(begin("n.txt", over), Err(E::TooLarge { limit: lim }));
        let mut s = begin("n.txt", probe(true, false, None)).unwrap();
        assert_eq!(s.next_read_len(), READ_CHUNK_BYTES);
        let full = vec![0; lim];
        s.push(&full).unwrap();
        assert_eq!(s.next_read_len(), 1);
        assert_eq!(s.push(&[0]), Err(E::TooLarge { limit: lim }));
    }
}
