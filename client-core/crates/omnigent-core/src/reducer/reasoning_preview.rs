//! The first prose line of a thought, which a settled reasoning row previews in its header (`reasoningPreview` in `web/src/components/blocks/ReasoningView.tsx`).

use crate::macros::{choose, lut, methods};

methods! {
    #[must_use] pub(super) fn reasoning_preview(text: &str) -> String {
        for raw in text.split('\n') {
            let stripped = strip_ansi(raw);
            let line = stripped.trim();
            if line.is_empty() || is_markup_only(line) { continue; }
            let preview = unwrap_inline_code(&unwrap_strong(without_block_markers(line)));
            let preview = preview.trim();
            if !preview.is_empty() { return preview.to_owned(); }
        }
        String::new()
    }
    fn is_markup_only(line: &str) -> bool {
        if line.starts_with("```") || line.starts_with("~~~") { return true; }
        let is_mark = |c: char| matches!(c, '-' | '*' | '_');
        line.starts_with(is_mark) && line.chars().all(|c| is_mark(c) || c.is_whitespace()) && line.chars().filter(|c| is_mark(*c)).count() >= 3
    }
    fn without_block_markers(mut line: &str) -> &str {
        while let Some(rest) = heading_marker(line)
            .or_else(|| line.strip_prefix('>').map(str::trim_start))
            .or_else(|| line.strip_prefix(['-', '*', '+']).and_then(spaced_after_marker))
            .or_else(|| {
                let digits = line.trim_start_matches(|c: char| c.is_ascii_digit());
                (digits.len() < line.len()).then(|| digits.strip_prefix(['.', ')'])).flatten().and_then(spaced_after_marker)
            })
        { line = rest; }
        line
    }
    fn heading_marker(line: &str) -> Option<&str> {
        let rest = line.trim_start_matches('#');
        (1..=6).contains(&(line.len() - rest.len())).then_some(rest).and_then(spaced_after_marker)
    }
    fn spaced_after_marker(rest: &str) -> Option<&str> { let t = rest.trim_start(); (t.len() < rest.len()).then_some(t) }
    fn unwrap_strong(line: &str) -> String {
        let (mut out, mut rest) = (String::with_capacity(line.len()), line);
        while let Some(at) = rest.find("**") {
            let (before, marked) = rest.split_at_checked(at).unwrap_or((rest, ""));
            out.push_str(before);
            let inner_start = marked.get(2..).unwrap_or_default();
            // The span holds at least one character before its closing `**`.
            let first = inner_start.chars().next().map_or(0, char::len_utf8);
            let close = inner_start.get(first..).and_then(|a| a.find("**")).filter(|_| first > 0);
            if let Some((inner, after)) = close.and_then(|end| inner_start.split_at_checked(first + end)) {
                out.push_str(inner);
                rest = after.get(2..).unwrap_or_default();
            } else {
                out.push('*');
                rest = marked.get(1..).unwrap_or_default();
            }
        }
        out.push_str(rest);
        out
    }
    fn unwrap_inline_code(line: &str) -> String {
        let (mut out, mut rest) = (String::with_capacity(line.len()), line);
        while let Some(at) = rest.find('`') {
            let (before, marked) = rest.split_at_checked(at).unwrap_or((rest, ""));
            out.push_str(before);
            let inner_start = marked.get(1..).unwrap_or_default();
            if let Some(end) = inner_start.find('`').filter(|e| *e > 0) {
                out.push_str(inner_start.get(..end).unwrap_or_default());
                rest = inner_start.get(end + 1..).unwrap_or_default();
            } else {
                out.push('`');
                rest = inner_start;
            }
        }
        out.push_str(rest);
        out
    }
    #[must_use] pub(super) fn strip_ansi(text: &str) -> String {
        let chars: Vec<char> = text.chars().collect();
        let (mut out, mut at) = (String::with_capacity(text.len()), 0);
        while let Some(&c) = chars.get(at) {
            let rest = chars.get(at + 1..).unwrap_or_default();
            at += lut! { c;
                '\u{1b}' => 1 + escape_len(rest); '\u{9b}' => 1 + csi_len(rest).unwrap_or(0);
                '\u{9d}' => 1 + osc_len(rest, &['\u{7}', '\u{9c}'], &['\u{7}', '\u{9c}', '\u{1b}']);
                '\u{80}'..='\u{9f}' => 1; _ => { out.push(c); 1 };
            };
        }
        out
    }
    fn escape_len(rest: &[char]) -> usize {
        lut! { rest.first().copied();
            Some('[') => csi_len(rest.get(1..).unwrap_or_default()).map_or(0, |l| l + 1);
            Some(']') => {
                let body = rest.get(1..).unwrap_or_default();
                let len = osc_len(body, &['\u{7}'], &['\u{7}', '\u{1b}']);
                // A string terminator (`ESC \\`) ends it too, when no bell did.
                let st = !(len > 0 && body.get(len - 1) == Some(&'\u{7}')) && body.get(len..len + 2) == Some(&['\u{1b}', '\\'][..]);
                1 + len + choose! { st => 2; 0 }
            };
            Some('@'..='Z' | '\\'..='_') => 1; _ => 0;
        }
    }
    fn csi_len(rest: &[char]) -> Option<usize> {
        let params = rest.iter().take_while(|c| ('0'..='?').contains(*c)).count();
        let inter = rest.get(params..)?.iter().take_while(|c| (' '..='/').contains(*c)).count();
        let end = params + inter;
        rest.get(end).filter(|c| ('@'..='~').contains(*c)).map(|_| end + 1)
    }
    fn osc_len(rest: &[char], terminators: &[char], stops: &[char]) -> usize {
        let body = rest.iter().take_while(|c| **c != '\n' && !stops.contains(c)).count();
        body + usize::from(rest.get(body).is_some_and(|c| terminators.contains(c)))
    }
}

#[cfg(test)]
#[path = "reasoning_preview_tests.rs"]
mod tests;
