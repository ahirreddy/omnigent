//! Comments on an HTML file's rendered preview, anchored to its source.

use super::comments::FileComment;

const HIDDEN_ELEMENTS: [&str; 4] = ["script", "style", "title", "noscript"];

fns! {
    #[must_use] pub fn html_anchor_range(source: &str, selected: &str, occurrence: u64) -> Option<(u64, u64)> => {
        let source: Vec<char> = source.chars().collect();
        let pieces = anchor_pieces(selected)?;
        let skipped = non_rendered_ranges(&source);
        rendered_matches(&source, &pieces, &skipped).nth(usize::try_from(occurrence).ok()?).map(|(s, e)| (to_u64(s), to_u64(e)))
    };
    #[must_use] pub fn html_anchor_occurrence(source: &str, anchor: &str, start: u64) -> u64 => {
        let source: Vec<char> = source.chars().collect();
        let Some(pieces) = anchor_pieces(anchor) else { return 0; };
        let skipped = non_rendered_ranges(&source);
        to_u64(rendered_matches(&source, &pieces, &skipped).take_while(|(i, _)| to_u64(*i) < start).count())
    };
    #[must_use] pub fn previews_as_html(path: &str) -> bool =>
        path.rsplit('/').next().unwrap_or(path).to_ascii_lowercase().rsplit_once('.')
            .is_some_and(|(stem, ext)| !stem.is_empty() && matches!(ext, "html" | "htm" | "svg"));
    #[must_use] pub fn comment_html_occurrence(comment: &FileComment, text: &str) -> Option<u64> =>
        previews_as_html(&comment.path).then(|| comment.anchor.as_deref().map(|a| html_anchor_occurrence(text, a, comment.start_index.unwrap_or_default()))).flatten();
    fn to_u64(value: usize) -> u64 => u64::try_from(value).unwrap_or(u64::MAX);
    const fn is_folded_space(c: char) -> bool => c <= ' ';
    const fn is_trimmed_space(c: char) -> bool => c.is_whitespace() || c == '\u{feff}';
    const fn is_word(c: char) -> bool => c.is_ascii_alphanumeric() || c == '_';
    fn anchor_pieces(anchor: &str) -> Option<Vec<Vec<char>>> => {
        let trimmed = anchor.trim_matches(is_trimmed_space);
        if trimmed.is_empty() { return None; }
        let (mut pieces, mut in_space) = (vec![Vec::new()], false);
        for c in trimmed.chars() {
            if is_folded_space(c) { in_space = true; continue; }
            if in_space { pieces.push(Vec::new()); in_space = false; }
            if let Some(piece) = pieces.last_mut() { piece.push(c); }
        }
        if in_space { pieces.push(Vec::new()); }
        Some(pieces)
    };
    fn match_at(source: &[char], start: usize, pieces: &[Vec<char>]) -> Option<usize> => {
        let mut at = start;
        for (index, piece) in pieces.iter().enumerate() {
            if index > 0 {
                let spaces = source.get(at..)?.iter().take_while(|c| is_folded_space(**c)).count();
                if spaces == 0 { return None; }
                at += spaces;
            }
            if source.get(at..at + piece.len())? != piece.as_slice() { return None; }
            at += piece.len();
        }
        (at > start).then_some(at)
    };
    fn rendered_matches<'a>(source: &'a [char], pieces: &'a [Vec<char>], skipped: &'a [(usize, usize)]) -> impl Iterator<Item = (usize, usize)> + 'a => {
        let mut from = 0;
        std::iter::from_fn(move || {
            while from < source.len() {
                let start = from;
                if let Some(end) = match_at(source, start, pieces) {
                    from = end;
                    if !in_ranges(start, skipped) { return Some((start, end)); }
                } else { from += 1; }
            }
            None
        })
    };
    fn in_ranges(index: usize, ranges: &[(usize, usize)]) -> bool => {
        for (start, end) in ranges {
            if index < *start { break; }
            if index < *end { return true; }
        }
        false
    };
    fn non_rendered_ranges(source: &[char]) -> Vec<(usize, usize)> => {
        let mut ranges = delimited_ranges(source, "<!--", "-->");
        ranges.extend(hidden_element_ranges(source));
        ranges.extend(delimited_ranges(source, "<", ">"));
        ranges.sort_unstable();
        ranges
    };
    fn find(source: &[char], from: usize, needle: &str) -> Option<usize> => {
        let needle: Vec<char> = needle.chars().collect();
        (from..source.len()).find(|s| source.get(*s..*s + needle.len()).is_some_and(|w| w == needle.as_slice()))
    };
    fn delimited_ranges(source: &[char], open: &str, close: &str) -> Vec<(usize, usize)> => {
        let (open_len, close_len, mut ranges, mut from) = (open.len(), close.len(), Vec::new(), 0);
        while let Some(start) = find(source, from, open) {
            let Some(end) = find(source, start + open_len, close) else { break; };
            ranges.push((start, end + close_len));
            from = end + close_len;
        }
        ranges
    };
    fn spells(source: &[char], at: usize, name: &str) -> bool =>
        name.chars().enumerate().all(|(o, e)| source.get(at + o).is_some_and(|c| c.eq_ignore_ascii_case(&e)));
    fn hidden_element_ranges(source: &[char]) -> Vec<(usize, usize)> => {
        let (mut ranges, mut index) = (Vec::new(), 0);
        while index < source.len() {
            let opened = (source.get(index) == Some(&'<')).then(|| {
                HIDDEN_ELEMENTS.iter().find(|n| spells(source, index + 1, n) && !source.get(index + 1 + n.len()).copied().is_some_and(is_word))
            }).flatten();
            if let Some(end) = opened.and_then(|n| closing_tag_end(source, index + 1 + n.len(), n)) {
                ranges.push((index, end));
                index = end;
            } else { index += 1; }
        }
        ranges
    };
    fn closing_tag_end(source: &[char], from: usize, name: &str) -> Option<usize> => {
        let mut at = from;
        while let Some(start) = find(source, at, "</") {
            if spells(source, start + 2, name) {
                let after = start + 2 + name.len();
                let spaces = source.get(after..).map_or(0, |r| r.iter().take_while(|c| c.is_whitespace()).count());
                if source.get(after + spaces) == Some(&'>') { return Some(after + spaces + 1); }
            }
            at = start + 2;
        }
        None
    };
}

#[cfg(test)]
#[path = "html_comments_tests.rs"]
mod tests;
