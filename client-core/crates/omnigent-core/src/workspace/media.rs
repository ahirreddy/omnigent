//! Playable MIME type classification for downloaded videos.

use crate::macros::{methods, pub_consts, table};

pub_consts! {
    const VIDEO_TYPES: [&str; 5] = table! { "video/mp4", "video/webm", "video/quicktime", "video/ogg", "video/x-m4v" };
    const VIDEO_TYPE_BY_EXTENSION: [(&str, &str); 5] = table! { ("mp4", "video/mp4"), ("m4v", "video/x-m4v"), ("webm", "video/webm"), ("mov", "video/quicktime"), ("ogv", "video/ogg") };
    const OCTET_STREAM: &str = "application/octet-stream";
}

methods! {
    fn media_type(content_type: Option<&str>) -> Option<String> {
        let e = content_type?.split(';').next()?.trim().to_ascii_lowercase();
        (!e.is_empty()).then_some(e)
    }
    fn extension(name: &str) -> Option<String> {
        name.rsplit('/').next().unwrap_or(name).rsplit_once('.').map(|(_, ext)| ext.to_ascii_lowercase())
    }
    #[must_use] pub fn allowed_video_type(content_type: Option<&str>, path: &str) -> Option<&'static str> => "Playable MIME type for a downloaded video." {
        if let Some(kind) = media_type(content_type) && kind != OCTET_STREAM { return VIDEO_TYPES.into_iter().find(|k| *k == kind); }
        let ext = extension(path)?;
        VIDEO_TYPE_BY_EXTENSION.into_iter().find(|(k, _)| *k == ext).map(|(_, kind)| kind)
    }
}

#[cfg(test)]
mod tests {
    use super::allowed_video_type;
    use crate::testing::for_cases;

    #[test]
    fn allowed_video_type_classification() {
        let oct = Some("application/octet-stream");
        for_cases! { (ct, p, exp) in { (Some("Video/QuickTime; x=1"), "x", Some("video/quicktime")); (Some("video/x-matroska"), "a.mp4", None); (oct, "a.ogv", Some("video/ogg")); (None, "a.mp4?x", None); } {
            assert_eq!(allowed_video_type(ct, p), exp);
        }}
    }
}
