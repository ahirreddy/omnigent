//! Markdown as plain text, for a preview that shows only its start, such as a workflow step's line in the Tasks tab (`web/src/lib/markdownPreviewText.ts`).

use crate::macros::{choose, methods, pub_consts, pub_structs, table};

pub_consts! {
    const PREVIEW_SOURCE_MAX_CHARS: usize = 2000;
    const PLACEHOLDER: char = '\u{E000}';
    const BLOCK_SEPARATOR: &str = " \u{00B7} ";
}

pub_structs! {
    struct Block { text: String, inline: bool }
    struct Span { before: fn(char) -> bool, delimiters: &'static [&'static str], first: fn(char) -> bool, last: fn(char) -> bool, after: fn(Option<char>) -> bool }
}

type InlineRule = fn(&[char], usize) -> Option<(usize, Vec<char>)>;

const SPANS: [Span; 3] = table! {
    Span { before: opens_word, delimiters: &["**", "__"], first: |c| !c.is_whitespace(), last: |c| !c.is_whitespace(), after: ends_word },
    Span { before: opens_word, delimiters: &["*", "_"], first: |c| !c.is_whitespace() && c != '*' && c != '_', last: |c| !c.is_whitespace() && c != '\\', after: ends_word },
    Span { before: |c| c != '\\' && c != '~', delimiters: &["~~"], first: |c| !c.is_whitespace(), last: |c| !c.is_whitespace(), after: |next| next != Some('~') },
};

/// Markdown as plain text on one line, for a preview that cuts it short.
#[must_use]
#[cfg_attr(feature = "uniffi", uniffi::export)]
pub fn markdown_preview_text(markdown: &str) -> String {
    markdown_preview_inner(markdown)
}

impl Span {
    methods! {
        fn at(&self, text: &[char], at: usize) -> Option<(usize, Vec<char>)> {
            for (before, open) in starts(text, at, self.before) {
                for delimiter in self.delimiters {
                    let delim: Vec<char> = delimiter.chars().collect();
                    if !tail(text, open).starts_with(&delim) { continue; }
                    let start = open + delim.len();
                    if !text.get(start).is_some_and(|c| (self.first)(*c)) { continue; }
                    let close = (start + 1..=text.len()).find(|end| {
                        text.get(end - 1).is_some_and(|c| (self.last)(*c))
                            && tail(text, *end).starts_with(&delim)
                            && (self.after)(text.get(end + delim.len()).copied())
                    });
                    if let Some(end) = close {
                        let mut kept: Vec<char> = before.into_iter().collect();
                        kept.extend_from_slice(text.get(start..end).unwrap_or_default());
                        return Some((end + delim.len(), kept));
                    }
                }
            }
            None
        }
    }
}

methods! {
    fn markdown_preview_inner(markdown: &str) -> String {
        let source = markdown.chars().take(PREVIEW_SOURCE_MAX_CHARS).collect::<String>().replace("\r\n", "\n").replace('\r', "\n");
        let (mut blocks, mut fence, mut block_ended): (Vec<Block>, Option<(char, usize)>, bool) = (Vec::new(), None, true);
        for line in source.split('\n') {
            let fl = fence_line(line);
            if let Some((ch, len)) = fence {
                if fl.is_some_and(|(c, n, rest)| c == ch && n >= len && rest.trim().is_empty()) { fence = None; }
                else { blocks.push(Block { text: line.to_owned(), inline: false }); }
                block_ended = true;
            } else if let Some((ch, len, _)) = fl { fence = Some((ch, len)); block_ended = true; }
            else if line.trim().is_empty() || is_rule_line(line) || is_table_delimiter_line(line) { block_ended = true; }
            else if let Some(row) = table_row(line) {
                let cells: Vec<String> = table_cells(row).iter().map(|c| inline_plain_text(&c.replace("\\|", "|")).trim().to_owned()).filter(|c| !c.is_empty()).collect();
                blocks.push(Block { text: cells.join(BLOCK_SEPARATOR), inline: false });
                block_ended = true;
            } else {
                let unquoted = without_quote_markers(line);
                let (marker, content) = unquoted.split_at_checked(block_marker_len(unquoted)).unwrap_or(("", unquoted));
                match blocks.last_mut() {
                    Some(last) if !block_ended && marker.is_empty() && last.inline => { last.text.push(' '); last.text.push_str(content); }
                    _ => blocks.push(Block { text: content.to_owned(), inline: true }),
                }
                block_ended = marker.trim_start().starts_with('#');
            }
        }
        let mut text = String::new();
        for block in blocks {
            let plain = choose! { block.inline => inline_plain_text(&block.text); block.text }.split_whitespace().collect::<Vec<_>>().join(" ");
            if plain.is_empty() { continue; }
            if !text.is_empty() { text.push_str(choose! { ends_with_punctuation(&text) => " "; BLOCK_SEPARATOR }); }
            text.push_str(&plain);
        }
        text
    }
    fn without_indent(line: &str) -> Option<&str> { let rest = line.trim_start_matches(' '); (line.len() - rest.len() <= 3).then_some(rest) }
    fn fence_line(line: &str) -> Option<(char, usize, &str)> {
        let rest = without_indent(line)?;
        let ch = rest.chars().next().filter(|c| matches!(*c, '`' | '~'))?;
        let after = rest.trim_start_matches(ch);
        let len = rest.len() - after.len();
        (len >= 3).then_some((ch, len, after))
    }
    fn is_rule_line(line: &str) -> bool {
        let Some(rest) = without_indent(line) else { return false; };
        let rest = rest.trim_end_matches([' ', '\t']);
        if !rest.is_empty() && rest.chars().all(|c| c == '=') { return true; }
        let Some(mark) = rest.chars().next().filter(|c| matches!(*c, '-' | '*' | '_')) else { return false; };
        rest.chars().all(|c| c == mark || c == ' ' || c == '\t') && rest.chars().filter(|c| *c == mark).count() >= 3
    }
    fn is_table_delimiter_line(line: &str) -> bool {
        let t = line.trim_matches([' ', '\t']);
        let inner = t.strip_prefix('|').unwrap_or(t);
        let inner = inner.strip_suffix('|').unwrap_or(inner);
        let cells: Vec<&str> = inner.split('|').collect();
        cells.len() >= 2 && cells.iter().all(|c| {
            let c = c.trim_matches([' ', '\t']);
            let c = c.strip_prefix(':').unwrap_or(c);
            let c = c.strip_suffix(':').unwrap_or(c);
            !c.is_empty() && c.chars().all(|ch| ch == '-')
        })
    }
    fn table_row(line: &str) -> Option<&str> { line.trim_matches([' ', '\t']).strip_prefix('|')?.strip_suffix('|') }
    fn table_cells(row: &str) -> Vec<String> {
        let (mut cells, mut cell, mut chars) = (Vec::new(), String::new(), row.chars());
        while let Some(c) = chars.next() {
            match c {
                '\\' => match chars.next() { Some(e) => { cell.push('\\'); cell.push(e); } None => cells.push(std::mem::take(&mut cell)) },
                '|' => cells.push(std::mem::take(&mut cell)),
                _ => cell.push(c),
            }
        }
        cells.push(cell);
        cells.retain(|c| !c.is_empty());
        cells
    }
    fn without_quote_markers(line: &str) -> &str {
        let mut rest = line.trim_start_matches([' ', '\t']);
        while let Some(after) = rest.strip_prefix('>') { rest = after.strip_prefix([' ', '\t']).unwrap_or(after); }
        rest
    }
    fn block_marker_len(line: &str) -> usize {
        let spaced = |r: &str| r.is_empty() || r.starts_with([' ', '\t']);
        let rest = line.trim_start_matches([' ', '\t']);
        let after_hashes = rest.trim_start_matches('#');
        if (1..=6).contains(&(rest.len() - after_hashes.len())) && spaced(after_hashes) { return line.len() - after_hashes.len(); }
        let after_digits = rest.trim_start_matches(|c: char| c.is_ascii_digit());
        let after = match rest.strip_prefix(['-', '*', '+']) {
            Some(a) => a,
            None if (1..=9).contains(&(rest.len() - after_digits.len())) => match after_digits.strip_prefix(['.', ')']) { Some(a) => a, None => return 0 },
            None => return 0,
        };
        if !spaced(after) { return 0; }
        let task = after.trim_start_matches([' ', '\t']);
        let boxed = (task.len() < after.len()).then(|| ["[ ]", "[x]", "[X]"].iter().find_map(|m| task.strip_prefix(m))).flatten().filter(|r| spaced(r));
        line.len() - boxed.unwrap_or(after).len()
    }
    fn ends_with_punctuation(text: &str) -> bool { text.trim_end_matches(['"', '\'', ')', ']']).ends_with(['.', '!', '?', ':', ';', ',']) }
    fn inline_plain_text(source: &str) -> String {
        let chars: Vec<char> = source.chars().filter(|c| *c != PLACEHOLDER).collect();
        let mut codes: Vec<Vec<char>> = Vec::new();
        let mut text = replace_all(&chars, |t, at| {
            let (end, before, code) = code_span(t, at)?;
            let mut ph: Vec<char> = before.into_iter().collect();
            ph.push(PLACEHOLDER); ph.extend(codes.len().to_string().chars()); ph.push(PLACEHOLDER);
            codes.push(t.get(code).unwrap_or_default().to_vec());
            Some((end, ph))
        });
        let rules: [InlineRule; 4] = [image, link, reference_link, autolink];
        for rule in rules { text = replace_all(&text, rule); }
        for span in SPANS { text = replace_all(&text, |t, at| span.at(t, at)); }
        restore_code(&replace_all(&text, escape), &codes)
    }
    fn replace_all(text: &[char], mut rule: impl FnMut(&[char], usize) -> Option<(usize, Vec<char>)>) -> Vec<char> {
        let (mut out, mut at) = (Vec::with_capacity(text.len()), 0);
        while let Some(&c) = text.get(at) {
            match rule(text, at) {
                Some((end, rep)) if end > at => { out.extend(rep); at = end; }
                _ => { out.push(c); at += 1; }
            }
        }
        out
    }
    fn tail(text: &[char], from: usize) -> &[char] { text.get(from..).unwrap_or_default() }
    const fn is_word(c: char) -> bool { c.is_ascii_alphanumeric() || c == '_' }
    fn starts(text: &[char], at: usize, before_allowed: fn(char) -> bool) -> Vec<(Option<char>, usize)> {
        let mut out = Vec::new();
        if at == 0 { out.push((None, 0)); }
        if let Some(&b) = text.get(at).filter(|c| before_allowed(**c)) { out.push((Some(b), at + 1)); }
        out
    }
    fn code_span(text: &[char], at: usize) -> Option<(usize, Option<char>, std::ops::Range<usize>)> {
        for (before, run) in starts(text, at, |c| c != '`' && c != '\\') {
            if text.get(run) != Some(&'`') { continue; }
            let ticks = tail(text, run).iter().take_while(|c| **c == '`').count();
            let code = run + ticks;
            let close = (code + 1..=text.len().saturating_sub(ticks)).find(|end| {
                text.get(end - 1) != Some(&'`') && text.get(*end..end + ticks).is_some_and(|r| r.iter().all(|c| *c == '`')) && text.get(end + ticks) != Some(&'`')
            });
            if let Some(end) = close { return Some((end + ticks, before, code..end)); }
        }
        None
    }
    fn bracketed(text: &[char], at: usize, allow_empty: bool) -> Option<(Vec<char>, usize)> {
        if text.get(at) != Some(&'[') { return None; }
        let label = tail(text, at + 1);
        let len = label.iter().position(|c| *c == ']')?;
        (allow_empty || len > 0).then(|| (label.get(..len).unwrap_or_default().to_vec(), at + len + 2))
    }
    fn destination(text: &[char], at: usize) -> Option<usize> {
        if text.get(at) != Some(&'(') { return None; }
        let plain = |c: &char| !matches!(*c, '(' | ')') && !c.is_whitespace();
        let mut end = at + 1;
        loop {
            match text.get(end) {
                Some(c) if plain(c) => end += 1,
                Some(&'(') => {
                    let inner = end + 1 + tail(text, end + 1).iter().take_while(|c| plain(c)).count();
                    if text.get(inner) != Some(&')') { break; }
                    end = inner + 1;
                }
                _ => break,
            }
        }
        let gap = tail(text, end).iter().take_while(|c| matches!(**c, ' ' | '\t')).count();
        if gap > 0 && text.get(end + gap) == Some(&'"') {
            let title = end + gap + 1;
            if let Some(quote) = tail(text, title).iter().position(|c| *c == '"') && text.get(title + quote + 1) == Some(&')') {
                return Some(title + quote + 2);
            }
        }
        (text.get(end) == Some(&')')).then_some(end + 1)
    }
    fn image(text: &[char], at: usize) -> Option<(usize, Vec<char>)> {
        if text.get(at) != Some(&'!') { return None; }
        let (alt, after) = bracketed(text, at + 1, true)?;
        Some((destination(text, after)?, alt))
    }
    fn link(text: &[char], at: usize) -> Option<(usize, Vec<char>)> {
        let (label, after) = bracketed(text, at, false)?;
        Some((destination(text, after)?, label))
    }
    fn reference_link(text: &[char], at: usize) -> Option<(usize, Vec<char>)> {
        let (label, after) = bracketed(text, at, false)?;
        let (_, end) = bracketed(text, after, true)?;
        Some((end, label))
    }
    fn autolink(text: &[char], at: usize) -> Option<(usize, Vec<char>)> {
        if text.get(at) != Some(&'<') { return None; }
        let rest = tail(text, at + 1);
        let scheme = ["https:", "http:", "mailto:"].into_iter().find_map(|s| {
            let s: Vec<char> = s.chars().collect();
            rest.starts_with(&s).then_some(s.len())
        })?;
        let address = tail(rest, scheme).iter().take_while(|c| !c.is_whitespace() && !matches!(**c, '<' | '>')).count();
        let end = scheme + address;
        let shown = rest.get(..end).filter(|_| address > 0 && rest.get(end) == Some(&'>'))?;
        Some((at + 2 + end, shown.to_vec()))
    }
    fn ends_word(next: Option<char>) -> bool { next.is_none_or(|c| c != '*' && c != '_' && !is_word(c)) }
    const fn opens_word(before: char) -> bool { before != '\\' && before != '*' && before != '_' && !is_word(before) }
    fn escape(text: &[char], at: usize) -> Option<(usize, Vec<char>)> {
        if text.get(at) != Some(&'\\') { return None; }
        let escaped = *text.get(at + 1)?;
        "\\`*_{}[]()#+.!|<>~-".contains(escaped).then(|| (at + 2, vec![escaped]))
    }
    fn restore_code(text: &[char], codes: &[Vec<char>]) -> String {
        let (mut out, mut at) = (String::with_capacity(text.len()), 0);
        while let Some(&c) = text.get(at) {
            if c == PLACEHOLDER {
                let digits = tail(text, at + 1).iter().take_while(|c| c.is_ascii_digit()).count();
                let close = at + 1 + digits;
                if digits > 0 && text.get(close) == Some(&PLACEHOLDER) {
                    let idx: String = text.get(at + 1..close).unwrap_or_default().iter().collect();
                    if let Some(code) = idx.parse::<usize>().ok().and_then(|i| codes.get(i)) { out.extend(code); at = close + 1; continue; }
                }
            }
            out.push(c); at += 1;
        }
        out
    }
}

#[cfg(test)]
#[path = "markdown_preview_tests.rs"]
mod tests;
