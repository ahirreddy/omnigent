//! Which files play as video or show as a PDF, and a recording's chapters.

use crate::macros::{build, lut, methods, pub_consts, pub_enums, pub_structs, table};

pub_consts! {
    const VIDEO_TYPES: [&str; 5] = table! { "video/mp4", "video/webm", "video/quicktime", "video/ogg", "video/x-m4v" };
    const VIDEO_TYPE_BY_EXTENSION: [(&str, &str); 5] = table! { ("mp4", "video/mp4"), ("m4v", "video/x-m4v"), ("webm", "video/webm"), ("mov", "video/quicktime"), ("ogv", "video/ogg") };
    const OCTET_STREAM: &str = "application/octet-stream";
    const TRANSPORT_STREAM: &str = "video/mp2t";
    pub const CHAPTERS_SUFFIX: &str = ".chapters.vtt" => "Suffix for a recording's chapters file.";
    const MAX_CHAPTERS_BYTES: usize = 65_536;
    const MAX_CHAPTERS: usize = 200;
    const MAX_CHAPTER_TITLE: usize = 500;
}

pub_enums! {
    #[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)] #[cfg_attr(feature = "uniffi", derive(uniffi::Enum))] pub enum ModelFormat { Stl, ThreeMf, Obj }
}

pub_structs! {
    #[derive(Debug, Clone, PartialEq)] #[cfg_attr(feature = "uniffi", derive(uniffi::Record))] pub struct VideoChapter { pub time: f64, pub end: f64, pub title: String }
}

const MODEL_TYPES: [(&str, ModelFormat); 6] = table! {
    ("model/stl", ModelFormat::Stl), ("application/sla", ModelFormat::Stl),
    ("application/vnd.ms-pki.stl", ModelFormat::Stl), ("model/3mf", ModelFormat::ThreeMf),
    ("application/vnd.ms-package.3dmanufacturing-3dmodel+xml", ModelFormat::ThreeMf),
    ("model/obj", ModelFormat::Obj)
};

methods! {
    #[must_use] pub fn model_format(path: &str, content_type: Option<&str>) -> Option<ModelFormat> => "3D model format `path` previews as." {
        if let Some(kind) = media_type(content_type) && let Some((_, f)) = MODEL_TYPES.iter().find(|(t, _)| *t == kind) { return Some(*f); }
        lut! { extension(path)?.as_str(); "stl" => Some(ModelFormat::Stl); "3mf" => Some(ModelFormat::ThreeMf); "obj" => Some(ModelFormat::Obj); _ => None; }
    }
    fn media_type(content_type: Option<&str>) -> Option<String> {
        let e = content_type?.split(';').next()?.trim().to_ascii_lowercase();
        (!e.is_empty()).then_some(e)
    }
    fn extension(name: &str) -> Option<String> {
        name.rsplit('/').next().unwrap_or(name).rsplit_once('.').map(|(_, ext)| ext.to_ascii_lowercase())
    }
    #[must_use] pub fn is_video_file(path: &str, content_type: Option<&str>) -> bool => "Whether `path` plays as a video." {
        if let Some(kind) = media_type(content_type) && kind != OCTET_STREAM { return kind.starts_with("video/") && kind != TRANSPORT_STREAM; }
        let name = path.split(['?', '#']).next().unwrap_or(path);
        extension(name).is_some_and(|ext| VIDEO_TYPE_BY_EXTENSION.iter().any(|(k, _)| *k == ext))
    }
    #[must_use] pub fn allowed_video_type(content_type: Option<&str>, path: &str) -> Option<&'static str> => "Playable MIME type for a downloaded video." {
        if let Some(kind) = media_type(content_type) && kind != OCTET_STREAM { return VIDEO_TYPES.into_iter().find(|k| *k == kind); }
        let ext = extension(path)?;
        VIDEO_TYPE_BY_EXTENSION.into_iter().find(|(k, _)| *k == ext).map(|(_, kind)| kind)
    }
    #[must_use] pub fn is_pdf_file(path: &str, content_type: Option<&str>) -> bool => "Whether `path` shows as a PDF." {
        content_type.filter(|k| !k.is_empty()).map_or_else(
            || path.rsplit('.').next().is_some_and(|e| e.eq_ignore_ascii_case("pdf")),
            |k| k == "application/pdf",
        )
    }
    fn timestamp(text: &str) -> Option<f64> {
        let (clock, millis) = text.split_once('.')?;
        let parts: Vec<&str> = clock.split(':').collect();
        let (h, m, s) = lut! { parts.as_slice(); [m, s] => ("0", *m, *s); [h, m, s] if h.len() >= 2 => (*h, *m, *s); _ => return None; };
        let num = |d: &str, exact: Option<usize>| (exact.is_none_or(|l| d.len() == l) && !d.is_empty() && d.bytes().all(|b| b.is_ascii_digit())).then(|| d.parse::<f64>().ok()).flatten();
        let (h, m, s, ms) = (num(h, None)?, num(m, Some(2))?, num(s, Some(2))?, num(millis, Some(3))?);
        (m < 60.0 && s < 60.0).then_some(h.mul_add(3600.0, m.mul_add(60.0, s + ms / 1000.0)))
    }
    fn timing(line: &str) -> Option<(f64, f64)> {
        let (start, rest) = line.split_once("-->")?;
        Some((timestamp(start.trim())?, timestamp(rest.split_whitespace().next()?)?))
    }
    #[must_use] #[cfg_attr(feature = "uniffi", uniffi::export)] pub fn parse_video_chapters(text: &str) -> Vec<VideoChapter> => "Chapters listed in a `WebVTT` file, sorted by start." {
        if text.len() > MAX_CHAPTERS_BYTES { return vec![]; }
        let normalized = text.strip_prefix('\u{feff}').unwrap_or(text).replace("\r\n", "\n").replace('\r', "\n");
        let mut blocks = normalized.split("\n\n").filter(|b| !b.trim().is_empty());
        let sig = blocks.next().unwrap_or_default().lines().next().unwrap_or_default();
        if !(sig == "WEBVTT" || sig.starts_with("WEBVTT ") || sig.starts_with("WEBVTT\t")) { return vec![]; }
        let mut cues = Vec::new();
        for block in blocks {
            let lines: Vec<&str> = block.lines().skip_while(|l| l.is_empty()).collect();
            let (t_line, payload) = match lines.as_slice() {
                [first, rest @ ..] if first.contains("-->") => (*first, rest),
                [_, second, rest @ ..] if second.contains("-->") => (*second, rest),
                _ => continue,
            };
            if let Some((time, end)) = timing(t_line) { cues.push((time, end, payload.join("\n"))); }
        }
        if cues.len() > MAX_CHAPTERS { return vec![]; }
        let mut chapters: Vec<VideoChapter> = Vec::new();
        for (time, end, payload) in cues {
            let title = payload.trim();
            if title.is_empty() || title.encode_utf16().count() > MAX_CHAPTER_TITLE { continue; }
            if !chapters.iter().any(|c| c.time.to_bits() == time.to_bits() && c.end.to_bits() == end.to_bits() && c.title == title) {
                chapters.push(build! { VideoChapter { time, end, title: title.to_owned() } });
            }
        }
        chapters.sort_by(|l, r| l.time.total_cmp(&r.time));
        chapters
    }
}

#[cfg(test)]
mod tests {
    use super::{
        ModelFormat as M, allowed_video_type, is_pdf_file, is_video_file, model_format,
        parse_video_chapters,
    };
    use crate::testing::{asserts, for_cases};
    #[test]
    fn media_classification_and_webvtt_chapters() {
        let oct = Some("application/octet-stream");
        for_cases! { (p, ct, exp) in { ("part.STL", None, Some(M::Stl)); ("a/b.3mf", oct, Some(M::ThreeMf)); ("mesh.txt", Some("model/obj"), Some(M::Obj)); ("notes.md", None, None); } {
            assert_eq!(model_format(p, ct), exp);
        }}
        for_cases! { (ct, p, exp) in { (Some("Video/QuickTime; x=1"), "x", Some("video/quicktime")); (Some("video/x-matroska"), "a.mp4", None); (oct, "a.ogv", Some("video/ogg")); (None, "a.mp4?x", None); } {
            assert_eq!(allowed_video_type(ct, p), exp);
        }}
        let vtt = "WEBVTT\r\n\r\nNOTE skip\r\n\r\n2\r\n00:05.250 --> 00:09.000 align:start\r\n  Open  \r\n\r\n1\r\n00:00.000 --> 00:05.250\r\nSign in\r\n\r\n01:00:00.000 --> 01:00:01.500\r\nLast\r\n\r\n00:00.000 --> 00:05.250\r\nSign in\r\n";
        let ch = parse_video_chapters(vtt);
        asserts! {
            is_video_file("clip.webm?raw#t=3", None); is_video_file("rec", Some("video/mp4; codecs=avc1"));
            !is_video_file("main.ts", Some("video/mp2t")); !is_video_file("clip.mp4", Some("text/plain"));
            is_pdf_file("Report.PDF", None); is_pdf_file("r", Some("application/pdf")); !is_pdf_file("r.pdf", oct);
            (ch[1].time - 5.25).abs() < 1e-9 && (ch[2].time - 3600.0).abs() < 1e-9;
        }
        assert_eq!(
            ch.iter().map(|c| c.title.as_str()).collect::<Vec<_>>(),
            ["Sign in", "Open", "Last"]
        );
        let mut many = String::from("WEBVTT");
        for i in 0..201 {
            std::fmt::Write::write_fmt(
                &mut many,
                format_args!("\n\n00:00.{i:03} --> 00:01.000\nS{i}"),
            )
            .unwrap();
        }
        let huge = format!("WEBVTT\n\n00:00.000 --> 00:01.000\n{}", "a".repeat(70_000));
        for bad in [
            "WEBVTTX\n\n00:00.000 --> 00:01.000\nHi\n",
            "WEBVTT\n\n0:00.000 --> 00:01.000\nB\n",
            &many,
            &huge,
        ] {
            assert_eq!(parse_video_chapters(bad), []);
        }
    }
}
