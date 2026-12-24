//! Raw downloads of a workspace file (`GET …/filesystem/{path}?download=true`).
//!
//! As the web's Download button and video player read them: the whole file with no size cap,
//! or one byte range (`Range: bytes=a-b`, answered `206` with `Content-Range`). Ground truth:
//! the server's `_stream_download_from_runner` and the runner's `_fs_download`, which always
//! send `Content-Disposition: attachment` with the bytes.

use super::error::{NotFoundMeaning, WorkspaceError, check};
use super::path::WorkspacePath;
use crate::http::HttpResponse;

/// Bytes `offset..offset + length` of a file.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct ByteRange {
    /// The first byte.
    pub offset: u64,
    /// How many bytes, at least one.
    pub length: u64,
}

impl ByteRange {
    /// The `Range` header value, `bytes=<first>-<last>` (both inclusive).
    #[must_use]
    pub fn header_value(&self) -> String {
        let last = self.offset.saturating_add(self.length.saturating_sub(1));
        format!("bytes={}-{last}", self.offset)
    }
}

/// What a download returned.
#[derive(Debug, Clone, PartialEq, Eq, Hash)]
#[cfg_attr(feature = "uniffi", derive(uniffi::Record))]
#[cfg_attr(feature = "uniffi", uniffi(name = "WorkspaceFileDownload"))]
pub struct FileDownload {
    /// Environment-root-relative path.
    pub path: WorkspacePath,
    /// The runner's MIME guess for the file's name.
    pub content_type: Option<String>,
    /// Where [`FileDownload::bytes`] start in the file: the range's start, or 0 for the whole
    /// file (also when the server ignored the range).
    pub offset: u64,
    /// The file's size, when the server said: the `Content-Range` total, or the whole body.
    pub total_length: Option<u64>,
    /// The bytes.
    pub bytes: Vec<u8>,
}

/// The `first`, `last` and total of `Content-Range: bytes <first>-<last>/<total|*>`.
fn content_range(value: &str) -> Option<(u64, u64, Option<u64>)> {
    let (unit, rest) = value.trim().split_once(' ')?;
    if !unit.eq_ignore_ascii_case("bytes") {
        return None;
    }
    let (span, total) = rest.split_once('/')?;
    let (first, last) = span.split_once('-')?;
    let first = first.trim().parse().ok()?;
    let last = last.trim().parse().ok()?;
    let total = match total.trim() {
        "*" => None,
        total => Some(total.parse().ok()?),
    };
    (first <= last && total.is_none_or(|total| last < total)).then_some((first, last, total))
}

/// Decodes the answer to a download of `requested`.
pub(super) fn file_download(
    response: &HttpResponse,
    requested: &WorkspacePath,
) -> Result<FileDownload, WorkspaceError> {
    let context = "the file download";
    let malformed = |detail: String| WorkspaceError::malformed(context, detail);
    let status = response.status;
    if status == 416 {
        return Err(WorkspaceError::Rejected {
            status,
            code: None,
            message: format!("The requested part of {requested} is past its end."),
        });
    }
    if status != 200 && status != 206 {
        check(response, NotFoundMeaning::Path, requested.as_str(), context)?;
        return Err(malformed(format!("unexpected status {status}")));
    }
    if response.header("content-disposition").is_none() {
        // A server that predates downloads answers the capped JSON envelope instead.
        return Err(WorkspaceError::Server {
            status,
            code: None,
            message: "This server cannot download whole files. Update it and try again.".into(),
        });
    }
    let length = u64::try_from(response.body.len()).unwrap_or(u64::MAX);
    let (offset, total_length) = if status == 206 {
        let header = response
            .header("content-range")
            .ok_or_else(|| malformed("a 206 response without Content-Range".into()))?;
        let (first, last, total) = content_range(header)
            .ok_or_else(|| malformed(format!("unreadable Content-Range {header:?}")))?;
        if last.checked_sub(first).and_then(|span| span.checked_add(1)) != Some(length) {
            return Err(malformed(format!(
                "Content-Range {header:?} does not match the {length} bytes sent"
            )));
        }
        (first, total)
    } else {
        (0, Some(length))
    };
    Ok(FileDownload {
        path: requested.clone(),
        content_type: response.header("content-type").map(str::to_owned),
        offset,
        total_length,
        bytes: response.body.clone(),
    })
}

#[cfg(test)]
mod tests {
    use super::{ByteRange, content_range, file_download};
    use crate::http::{HttpHeader, HttpResponse};
    use crate::workspace::{WorkspaceError, WorkspacePath};

    const ATT: (&str, &str) = ("Content-Disposition", "attachment; filename=\"demo.mp4\"");

    fn dl(
        status: u16,
        headers: &[(&str, &str)],
        body: &[u8],
    ) -> Result<super::FileDownload, WorkspaceError> {
        let headers = headers
            .iter()
            .map(|(n, v)| HttpHeader::new(*n, *v))
            .collect();
        let resp = HttpResponse {
            status,
            headers,
            body: body.to_vec(),
        };
        file_download(&resp, &WorkspacePath::parse("rec/demo.mp4").unwrap())
    }

    #[test]
    fn ranges_downloads_and_error_policy() {
        use WorkspaceError as E;
        let range = ByteRange {
            offset: 10,
            length: 5,
        };
        assert_eq!(range.header_value(), "bytes=10-14");
        assert_eq!(content_range("bytes 0-1/10"), Some((0, 1, Some(10))));
        assert_eq!(content_range("bytes 4-9/*"), Some((4, 9, None)));
        for bad in ["bytes 9-4/10", "bytes 0-10/10", "items 0-1/2", "bytes */10"] {
            assert_eq!(content_range(bad), None);
        }
        let whole = dl(200, &[ATT, ("Content-Type", "video/mp4")], b"abcdef").unwrap();
        assert_eq!((whole.offset, whole.total_length), (0, Some(6)));
        assert_eq!(whole.bytes, b"abcdef");
        let part = dl(206, &[ATT, ("Content-Range", "bytes 2-4/6")], b"cde").unwrap();
        assert_eq!((part.offset, part.total_length), (2, Some(6)));
        let err = |s, h, b| dl(s, h, b).unwrap_err();
        let cr = &[ATT, ("Content-Range", "bytes 2-4/6")];
        assert!(matches!(err(206, cr, b"cd"), E::MalformedResponse { .. }));
        assert!(matches!(
            err(416, &[("Content-Range", "bytes */6")], b""),
            E::Rejected { status: 416, .. }
        ));
        assert!(matches!(
            err(200, &[("Content-Type", "application/json")], b"{}"),
            E::Server { status: 200, .. }
        ));
        assert!(matches!(
            err(404, &[], br#"{"error":{"code":"not_found","message":"x"}}"#),
            E::NotFound { .. }
        ));
        let off = err(
            503,
            &[],
            br#"{"error":{"code":"runner_unavailable","message":"x"}}"#,
        );
        assert!(matches!(off, E::RunnerOffline { .. }));
    }
}
