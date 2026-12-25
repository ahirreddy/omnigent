//! A unified-diff model: computed from the before/after text the server keeps for a changed file, or parsed from a patch (`gh pr diff` output).

use std::collections::HashMap;
use std::fmt;

use super::model::FileDiffContent;
use super::search::TextRange;
use crate::macros::{build, choose, lut, methods, pub_enums, pub_structs};

pub_structs! {
    #[derive(Debug, Clone, Copy, PartialEq, Eq)] pub struct DiffOptions { pub context_lines: u32, pub max_lines: u64, pub max_edit_cost: u64 }
    #[derive(Debug, Clone, PartialEq, Eq, Hash)] #[cfg_attr(feature = "uniffi", derive(uniffi::Record))] pub struct DiffLine { pub kind: DiffLineKind, pub old_number: Option<u64>, pub new_number: Option<u64>, pub text: String, pub missing_newline: bool }
    #[derive(Debug, Clone, PartialEq, Eq)] pub struct DiffHunk { pub old_start: u64, pub old_count: u64, pub new_start: u64, pub new_count: u64, pub section: String, pub lines: Vec<DiffLine> }
    #[derive(Debug, Clone, PartialEq, Eq)] pub struct FileDiff { pub old_path: Option<String>, pub new_path: Option<String>, pub change: FileChangeKind, pub hunks: Vec<DiffHunk>, pub binary: bool, pub approximate: bool, pub too_large: bool }
    #[derive(Debug, Clone, Copy, PartialEq, Eq, Default)] pub struct DiffStats { pub added: u64, pub removed: u64 }
    #[derive(Debug, Clone, PartialEq, Eq, Hash)] #[cfg_attr(feature = "uniffi", derive(uniffi::Record))] pub struct SplitCell { pub kind: DiffLineKind, pub number: u64, pub text: String, pub changed: Option<TextRange> }
}

impl Default for DiffOptions {
    fn default() -> Self {
        build! { Self { context_lines: 3, max_lines: 200_000, max_edit_cost: 1_000 } }
    }
}
pub_enums! {
    #[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)] #[cfg_attr(feature = "uniffi", derive(uniffi::Enum))] pub enum DiffLineKind { Context, Added, Removed }
    #[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)] #[cfg_attr(feature = "uniffi", derive(uniffi::Enum))] pub enum FileChangeKind { Added, Deleted, Modified, Renamed, Copied }
    #[derive(Debug, Clone, PartialEq, Eq, Hash)] #[cfg_attr(feature = "uniffi", derive(uniffi::Enum))] pub enum SplitRow { Hunk { index: u64, header: String }, Line { left: Option<SplitCell>, right: Option<SplitCell> } }
    #[derive(Debug, Clone, Copy, PartialEq, Eq)] enum Op { Equal, Delete, Insert }
}
impl DiffHunk {
    methods! {
        #[must_use] pub fn header(&self) -> String => "`@@ -old_start,old_count +new_start,new_count @@ section`, counts of 1 omitted." {
            let range = |s: u64, c: u64| choose! { c == 1 => s.to_string(); format!("{s},{c}") };
            let mut h = format!("@@ -{} +{} @@", range(self.old_start, self.old_count), range(self.new_start, self.new_count));
            if !self.section.is_empty() { h.push(' '); h.push_str(&self.section); }
            h
        }
    }
}
impl FileDiff {
    methods! {
        #[must_use] pub fn display_path(&self) -> &str => "The path to show: the new path, or the old one for a deletion." { self.new_path.as_deref().or(self.old_path.as_deref()).unwrap_or_default() }
        #[must_use] pub fn stats(&self) -> DiffStats => "Added and removed lines across hunks." {
            let mut stats = DiffStats::default();
            for line in self.hunks.iter().flat_map(|h| &h.lines) {
                lut! { line.kind; DiffLineKind::Added => stats.added += 1; DiffLineKind::Removed => stats.removed += 1; DiffLineKind::Context => {}; }
            }
            stats
        }
        #[must_use] pub const fn is_identical(&self) -> bool => "Whether there is nothing to show: no hunks and not binary or too large." { self.hunks.is_empty() && !self.binary && !self.too_large }
        #[must_use] pub fn to_unified(&self) -> String => "The diff as `git diff` text, for copying. [`parse_unified`] reads it back." {
            struct Unified<'a>(&'a FileDiff);
            impl fmt::Display for Unified<'_> {
                fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
                    let d = self.0;
                    let (old, new) = (d.old_path.as_deref().unwrap_or("/dev/null"), d.new_path.as_deref().unwrap_or("/dev/null"));
                    let (a, b) = (d.old_path.as_deref().or(d.new_path.as_deref()).unwrap_or_default(), d.new_path.as_deref().or(d.old_path.as_deref()).unwrap_or_default());
                    writeln!(f, "diff --git a/{a} b/{b}")?;
                    lut! { d.change;
                        FileChangeKind::Added => f.write_str("new file mode 100644\n")?;
                        FileChangeKind::Deleted => f.write_str("deleted file mode 100644\n")?;
                        FileChangeKind::Renamed => write!(f, "rename from {a}\nrename to {b}\n")?;
                        FileChangeKind::Copied => write!(f, "copy from {a}\ncopy to {b}\n")?;
                        FileChangeKind::Modified => {};
                    }
                    if d.binary { return writeln!(f, "Binary files {} and {} differ", prefixed("a/", old), prefixed("b/", new)); }
                    if d.hunks.is_empty() { return Ok(()); }
                    write!(f, "--- {}\n+++ {}\n", prefixed("a/", old), prefixed("b/", new))?;
                    for hunk in &d.hunks {
                        writeln!(f, "{}", hunk.header())?;
                        for line in &hunk.lines {
                            let ch = lut! { line.kind; DiffLineKind::Context => ' '; DiffLineKind::Added => '+'; DiffLineKind::Removed => '-'; };
                            writeln!(f, "{ch}{}", line.text)?;
                            if line.missing_newline { f.write_str("\\ No newline at end of file\n")?; }
                        }
                    }
                    Ok(())
                }
            }
            Unified(self).to_string()
        }
        #[must_use] pub fn side_by_side(&self) -> Vec<SplitRow> => "Rows for a side-by-side view." {
            let mut rows = Vec::new();
            for (index, hunk) in self.hunks.iter().enumerate() {
                rows.push(SplitRow::Hunk { index: u64::try_from(index).unwrap_or(u64::MAX), header: hunk.header() });
                let (mut removed, mut added) = (Vec::new(), Vec::new());
                for line in &hunk.lines {
                    lut! { line.kind;
                        DiffLineKind::Removed if added.is_empty() => removed.push(line);
                        DiffLineKind::Removed => { flush(&mut rows, &mut removed, &mut added); removed.push(line); };
                        DiffLineKind::Added => added.push(line);
                        DiffLineKind::Context => { flush(&mut rows, &mut removed, &mut added); rows.push(SplitRow::Line { left: Some(cell(line, line.old_number, None)), right: Some(cell(line, line.new_number, None)) }); };
                    }
                }
                flush(&mut rows, &mut removed, &mut added);
            }
            rows
        }
    }
}
methods! {
    fn prefixed(prefix: &str, path: &str) -> String { choose! { path == "/dev/null" => path.to_owned(); format!("{prefix}{path}") } }
    fn cell(line: &DiffLine, number: Option<u64>, changed: Option<TextRange>) -> SplitCell { build! { SplitCell { kind: line.kind, number: number.unwrap_or_default(), text: line.text.clone(), changed } } }
    fn changed_spans(old: &str, new: &str) -> (Option<TextRange>, Option<TextRange>) {
        let prefix: usize = old.chars().zip(new.chars()).take_while(|(a, b)| a == b).map(|(a, _)| a.len_utf8()).sum();
        let (old_rest, new_rest) = (old.get(prefix..).unwrap_or_default(), new.get(prefix..).unwrap_or_default());
        let suffix: usize = old_rest.chars().rev().zip(new_rest.chars().rev()).take_while(|(a, b)| a == b).map(|(a, _)| a.len_utf8()).sum();
        let span = |text: &str| Some(TextRange { start: u64::try_from(prefix).ok()?, end: u64::try_from(text.len().saturating_sub(suffix).max(prefix)).ok()? });
        (span(old), span(new))
    }
    fn split_lines(text: &str) -> Vec<(&str, bool)> {
        if text.is_empty() { return Vec::new(); }
        let body = text.strip_suffix('\n').unwrap_or(text);
        let mut lines: Vec<(&str, bool)> = body.split('\n').map(|l| (l, false)).collect();
        if !text.ends_with('\n') && let Some(last) = lines.last_mut() { last.1 = true; }
        lines
    }
    #[must_use] pub fn diff_texts(old_path: Option<&str>, new_path: Option<&str>, before: Option<&str>, after: Option<&str>, options: &DiffOptions) -> FileDiff => "The diff of two texts." {
        let change = lut! { (before, after, old_path, new_path); (None, Some(_), ..) => FileChangeKind::Added; (_, None, ..) => FileChangeKind::Deleted; (Some(_), Some(_), Some(o), Some(n)) if o != n => FileChangeKind::Renamed; _ => FileChangeKind::Modified; };
        let mut diff = build! { FileDiff { old_path: before.and(old_path).map(str::to_owned), new_path: after.and(new_path).map(str::to_owned), change, hunks: Vec::new(), binary: false, approximate: false, too_large: false } };
        if before.is_none() && after.is_none() { diff.old_path = old_path.map(str::to_owned); return diff; }
        let (old, new) = (split_lines(before.unwrap_or_default()), split_lines(after.unwrap_or_default()));
        let Some((ops, approximate)) = edit_script(&old, &new, options) else { diff.too_large = true; return diff; };
        (diff.approximate, diff.hunks) = (approximate, hunks(&ops, &old, &new, options.context_lines));
        diff
    }
    fn edit_script(old: &[(&str, bool)], new: &[(&str, bool)], options: &DiffOptions) -> Option<(Vec<Op>, bool)> {
        let prefix = old.iter().zip(new).take_while(|(a, b)| a == b).count();
        let (old_rest, new_rest) = (old.get(prefix..).unwrap_or_default(), new.get(prefix..).unwrap_or_default());
        let suffix = old_rest.iter().rev().zip(new_rest.iter().rev()).take_while(|(a, b)| a == b).count();
        let (old_mid, new_mid) = (old_rest.get(..old_rest.len() - suffix).unwrap_or_default(), new_rest.get(..new_rest.len() - suffix).unwrap_or_default());
        let limit = usize::try_from(options.max_lines).unwrap_or(usize::MAX);
        if old_mid.len() > limit || new_mid.len() > limit { return None; }
        let (a, b) = intern(old_mid, new_mid);
        let budget = usize::try_from(options.max_edit_cost).unwrap_or(usize::MAX);
        let (middle, approximate) = myers(&a, &b, budget).map_or_else(|| { let mut ops = vec![Op::Delete; a.len()]; ops.extend(std::iter::repeat_n(Op::Insert, b.len())); (ops, true) }, |ops| (ops, false));
        let mut ops = vec![Op::Equal; prefix];
        ops.extend(middle);
        ops.extend(std::iter::repeat_n(Op::Equal, suffix));
        Some((ops, approximate))
    }
    fn line(lines: &[u32], index: i64) -> Option<u32> { usize::try_from(index).ok().and_then(|i| lines.get(i)).copied() }
    #[allow(clippy::many_single_char_names, reason = "Myers' paper notation")]
    fn myers(a: &[u32], b: &[u32], budget: usize) -> Option<Vec<Op>> {
        let (n, m) = (i64::try_from(a.len()).ok()?, i64::try_from(b.len()).ok()?);
        let max_d = i64::try_from(a.len().saturating_add(b.len()).min(budget)).ok()?;
        let (mut trace, mut previous) = (Vec::new(), Row { d: -1, xs: vec![0; 1] });
        for d in 0..=max_d {
            let mut row = Row { d, xs: vec![0; usize::try_from(2 * d + 3).ok()?] };
            for k in (-d..=d).step_by(2) {
                let down = k == -d || (k != d && previous.x(k - 1) < previous.x(k + 1));
                let mut x = choose! { down => previous.x(k + 1); previous.x(k - 1) + 1 };
                let mut y = x - k;
                while x < n && y < m && line(a, x) == line(b, y) { x += 1; y += 1; }
                *row.xs.get_mut(usize::try_from(k + d + 1).ok()?)? = x;
                if x >= n && y >= m { trace.push(previous); return Some(backtrack(&trace, n, m)); }
            }
            trace.push(std::mem::replace(&mut previous, row));
        }
        None
    }
    #[allow(clippy::many_single_char_names, reason = "Myers' paper notation")]
    fn backtrack(trace: &[Row], n: i64, m: i64) -> Vec<Op> {
        let (mut ops, mut x, mut y) = (Vec::new(), n, m);
        for (d, previous) in trace.iter().enumerate().skip(1).rev() {
            let (d, k) = (i64::try_from(d).unwrap_or(i64::MAX), x - y);
            let down = k == -d || (k != d && previous.x(k - 1) < previous.x(k + 1));
            let prev_k = choose! { down => k + 1; k - 1 };
            let prev_x = previous.x(prev_k);
            let prev_y = prev_x - prev_k;
            while x > prev_x && y > prev_y { ops.push(Op::Equal); x -= 1; y -= 1; }
            ops.push(choose! { down => Op::Insert; Op::Delete });
            (x, y) = (prev_x, prev_y);
        }
        while x > 0 && y > 0 { ops.push(Op::Equal); x -= 1; y -= 1; }
        ops.reverse();
        ops
    }
    fn steps(ops: &[Op]) -> Vec<Step> {
        let (mut old, mut new) = (0, 0);
        ops.iter().map(|&op| {
            let step = Step { op, old, new };
            lut! { op; Op::Equal => { old += 1; new += 1; }; Op::Delete => old += 1; Op::Insert => new += 1; }
            step
        }).collect()
    }
    fn hunks(ops: &[Op], old: &[(&str, bool)], new: &[(&str, bool)], context: u32) -> Vec<DiffHunk> {
        let (steps, ctx) = (steps(ops), usize::try_from(context).unwrap_or(usize::MAX));
        let mut ranges: Vec<(usize, usize)> = Vec::new();
        for (index, _) in steps.iter().enumerate().filter(|(_, s)| s.op != Op::Equal) {
            let (start, end) = (index.saturating_sub(ctx), index.saturating_add(ctx).saturating_add(1).min(steps.len()));
            lut! { ranges.last_mut(); Some(r) if start <= r.1 => r.1 = end; _ => ranges.push((start, end)); }
        }
        ranges.into_iter().map(|(s, e)| hunk(steps.get(s..e).unwrap_or_default(), old, new)).collect()
    }
    fn number(index: usize) -> u64 { u64::try_from(index).unwrap_or(u64::MAX).saturating_add(1) }
    fn hunk(steps: &[Step], old: &[(&str, bool)], new: &[(&str, bool)]) -> DiffHunk {
        let (old_pos, new_pos) = steps.first().map_or((0, 0), |s| (s.old, s.new));
        let lines: Vec<DiffLine> = steps.iter().map(|s| {
            let (kind, src, old_number, new_number) = lut! { s.op;
                Op::Equal => (DiffLineKind::Context, new.get(s.new), Some(number(s.old)), Some(number(s.new)));
                Op::Delete => (DiffLineKind::Removed, old.get(s.old), Some(number(s.old)), None);
                Op::Insert => (DiffLineKind::Added, new.get(s.new), None, Some(number(s.new)));
            };
            let (text, missing_newline) = src.copied().unwrap_or_default();
            build! { DiffLine { kind, old_number, new_number, text: text.to_owned(), missing_newline } }
        }).collect();
        let count = |k: DiffLineKind| u64::try_from(lines.iter().filter(|l| l.kind == DiffLineKind::Context || l.kind == k).count()).unwrap_or(u64::MAX);
        let (old_count, new_count) = (count(DiffLineKind::Removed), count(DiffLineKind::Added));
        let start = |pos: usize, c: u64| { let p = u64::try_from(pos).unwrap_or(u64::MAX); choose! { c == 0 => p; p + 1 } };
        build! { DiffHunk { old_start: start(old_pos, old_count), old_count, new_start: start(new_pos, new_count), new_count, section: String::new(), lines } }
    }
    pub fn parse_unified(patch: &str) -> Result<Vec<FileDiff>, DiffParseError> => "Parses `git diff` / `gh pr diff` output, or a plain unified diff, into one [`FileDiff`] per file.\n# Errors\nA malformed hunk header or inconsistent hunk body." {
        let mut parser = Parser::default();
        for (i, raw) in patch.split_terminator('\n').enumerate() { parser.line(i + 1, raw)?; }
        parser.finish(patch.split_terminator('\n').count())
    }
    fn parse_error(line: usize, message: impl Into<String>) -> DiffParseError { DiffParseError { line, message: message.into() } }
    fn patch_path(raw: &str, prefix: &str) -> Option<String> {
        let raw = choose! { raw.starts_with('"') => raw; raw.split_once('\t').map_or(raw, |(p, _)| p) };
        let path = unquote(raw.trim_end());
        (path != "/dev/null").then(|| path.strip_prefix(prefix).map_or_else(|| path.clone(), str::to_owned))
    }
    fn split_git_paths(rest: &str) -> Option<(String, String)> {
        if rest.starts_with('"') { let (o, n) = split_quoted(rest)?; return Some((strip(&o, "a/"), strip(&n, "b/"))); }
        let rest = rest.strip_prefix("a/")?;
        let len = rest.len().checked_sub(3)? / 2;
        if let (Some(o), Some(n)) = (rest.get(..len), rest.get(len..)) && let Some(n) = n.strip_prefix(" b/") && o == n { return Some((o.to_owned(), n.to_owned())); }
        let (o, n) = rest.split_once(" b/")?;
        Some((o.to_owned(), n.to_owned()))
    }
    fn strip(path: &str, prefix: &str) -> String { path.strip_prefix(prefix).unwrap_or(path).to_owned() }
    fn split_quoted(rest: &str) -> Option<(String, String)> {
        let mut escaped = false;
        for (index, ch) in rest.char_indices().skip(1) {
            lut! { ch;
                '\\' if !escaped => escaped = true;
                '"' if !escaped => { let (a, b) = rest.split_at(index + 1); return Some((unquote(a), unquote(b.trim_start()))); };
                _ => escaped = false;
            }
        }
        None
    }
    fn unquote(raw: &str) -> String {
        let Some(inner) = raw.strip_prefix('"').and_then(|r| r.strip_suffix('"')) else { return raw.to_owned(); };
        let (mut bytes, mut chars) = (Vec::with_capacity(inner.len()), inner.chars().peekable());
        while let Some(ch) = chars.next() {
            if ch != '\\' { let mut b = [0; 4]; bytes.extend_from_slice(ch.encode_utf8(&mut b).as_bytes()); continue; }
            lut! { chars.next();
                Some('n') => bytes.push(b'\n'); Some('t') => bytes.push(b'\t'); Some('"') => bytes.push(b'"');
                Some(d @ '0'..='7') => {
                    let mut v = d.to_digit(8).unwrap_or_default();
                    for _ in 0..2 { if let Some(n) = chars.peek().and_then(|c| c.to_digit(8)) { v = v * 8 + n; chars.next(); } }
                    bytes.push(u8::try_from(v).unwrap_or(b'?'));
                };
                Some('\\') | None => bytes.push(b'\\');
                Some(o) => { bytes.push(b'\\'); let mut b = [0; 4]; bytes.extend_from_slice(o.encode_utf8(&mut b).as_bytes()); };
            }
        }
        String::from_utf8_lossy(&bytes).into_owned()
    }
}
fn flush<'a>(
    rows: &mut Vec<SplitRow>,
    removed: &mut Vec<&'a DiffLine>,
    added: &mut Vec<&'a DiffLine>,
) {
    for index in 0..removed.len().max(added.len()) {
        let (left, right) = (removed.get(index).copied(), added.get(index).copied());
        let (ls, rs) = lut! { (left, right); (Some(o), Some(n)) => changed_spans(&o.text, &n.text); _ => (None, None); };
        rows.push(SplitRow::Line {
            left: left.map(|l| cell(l, l.old_number, ls)),
            right: right.map(|l| cell(l, l.new_number, rs)),
        });
    }
    removed.clear();
    added.clear();
}
fn intern<'a>(old: &[(&'a str, bool)], new: &[(&'a str, bool)]) -> (Vec<u32>, Vec<u32>) {
    let mut ids: HashMap<(&'a str, bool), u32> = HashMap::new();
    let mut ids_of = |lines: &[(&'a str, bool)]| -> Vec<u32> {
        lines
            .iter()
            .map(|l| {
                let next = u32::try_from(ids.len()).unwrap_or(u32::MAX);
                *ids.entry(*l).or_insert(next)
            })
            .collect()
    };
    (ids_of(old), ids_of(new))
}
impl FileDiffContent {
    methods! {
        #[must_use] pub fn diff(&self, options: &DiffOptions) -> FileDiff => "The diff of the server's before and after text." {
            let p = self.path.as_str();
            diff_texts(Some(p), Some(p), self.before.as_deref(), self.after.as_deref(), options)
        }
    }
}
pub_structs! {
    struct Row { d: i64, xs: Vec<i64> }
    struct Step { op: Op, old: usize, new: usize }
    #[derive(Debug, Clone, PartialEq, Eq, thiserror::Error)] #[error("The diff could not be read (line {line}): {message}")] pub struct DiffParseError { pub line: usize, pub message: String }
    #[derive(Default)] struct Parser { files: Vec<FileDiff>, current: Option<PendingFile> }
    #[derive(Default)] #[allow(clippy::option_option, reason = "absent vs /dev/null")] struct PendingFile {
        diff_git: Option<(String, String)>, old_path: Option<Option<String>>, new_path: Option<Option<String>>,
        kind: Option<FileChangeKind>, rename_from: Option<String>, rename_to: Option<String>,
        binary: bool, in_binary_patch: bool, hunks: Vec<DiffHunk>, open: Option<OpenHunk>,
    }
    struct OpenHunk { hunk: DiffHunk, old_left: u64, new_left: u64, old_next: u64, new_next: u64 }
}
impl Row {
    methods! { fn x(&self, k: i64) -> i64 { usize::try_from(k + self.d + 1).ok().and_then(|i| self.xs.get(i)).copied().unwrap_or(0) } }
}
impl Parser {
    methods! {
        fn line(&mut self, number: usize, raw: &str) -> Result<(), DiffParseError> {
            if let Some(file) = self.current.as_mut() && let Some(open) = file.open.as_mut() {
                if open.old_left > 0 || open.new_left > 0 { return open.body_line(number, raw); }
                if let Some(marker) = raw.strip_prefix('\\') { return open.no_newline(number, marker); }
                if let Some(done) = file.open.take() { file.hunks.push(done.hunk); }
            }
            if let Some(rest) = raw.strip_prefix("diff --git ") {
                self.start_file();
                if let Some(file) = self.current.as_mut() { file.diff_git = split_git_paths(rest); }
                return Ok(());
            }
            if raw.starts_with("--- ") && self.current.as_ref().is_none_or(|f| f.old_path.is_some() || !f.hunks.is_empty()) { self.start_file(); }
            let Some(file) = self.current.as_mut() else { return Ok(()); };
            file.header_line(number, raw)
        }
        fn start_file(&mut self) { if let Some(f) = self.current.take() { self.files.push(f.finish()); } self.current = Some(PendingFile::default()); }
        fn finish(mut self, lines: usize) -> Result<Vec<FileDiff>, DiffParseError> {
            if let Some(f) = self.current.as_ref() && let Some(o) = f.open.as_ref() && (o.old_left > 0 || o.new_left > 0) { return Err(parse_error(lines, "the patch ends inside a hunk")); }
            if let Some(f) = self.current.take() { self.files.push(f.finish()); }
            Ok(self.files)
        }
    }
}
impl PendingFile {
    methods! {
        fn header_line(&mut self, number: usize, raw: &str) -> Result<(), DiffParseError> {
            if self.in_binary_patch { return Ok(()); }
            if let Some(p) = raw.strip_prefix("--- ") { self.old_path = Some(patch_path(p, "a/")); }
            else if let Some(p) = raw.strip_prefix("+++ ") { self.new_path = Some(patch_path(p, "b/")); }
            else if raw.starts_with("@@") { self.open = Some(OpenHunk::parse(number, raw)?); }
            else if raw.starts_with("new file mode") { self.kind = Some(FileChangeKind::Added); }
            else if raw.starts_with("deleted file mode") { self.kind = Some(FileChangeKind::Deleted); }
            else if let Some(p) = raw.strip_prefix("rename from ") { (self.kind, self.rename_from) = (Some(FileChangeKind::Renamed), Some(unquote(p))); }
            else if let Some(p) = raw.strip_prefix("rename to ") { self.rename_to = Some(unquote(p)); }
            else if let Some(p) = raw.strip_prefix("copy from ") { (self.kind, self.rename_from) = (Some(FileChangeKind::Copied), Some(unquote(p))); }
            else if let Some(p) = raw.strip_prefix("copy to ") { self.rename_to = Some(unquote(p)); }
            else if raw.starts_with("Binary files ") { self.binary = true; }
            else if raw.starts_with("GIT binary patch") { (self.binary, self.in_binary_patch) = (true, true); }
            else if !self.hunks.is_empty() && raw.starts_with(['+', '-', ' ']) { return Err(parse_error(number, "a hunk line after the hunk's counted lines")); }
            Ok(())
        }
        fn finish(mut self) -> FileDiff {
            if let Some(open) = self.open.take() { self.hunks.push(open.hunk); }
            let (git_old, git_new) = self.diff_git.map_or((None, None), |(o, n)| (Some(o), Some(n)));
            let old_path = lut! { self.old_path; Some(p) => p; None => self.rename_from.clone().or(git_old); };
            let new_path = lut! { self.new_path; Some(p) => p; None => self.rename_to.clone().or(git_new); };
            let change = self.kind.unwrap_or(lut! { (&old_path, &new_path); (None, Some(_)) => FileChangeKind::Added; (Some(_), None) => FileChangeKind::Deleted; (Some(o), Some(n)) if o != n => FileChangeKind::Renamed; _ => FileChangeKind::Modified; });
            let (old_path, new_path) = lut! { change; FileChangeKind::Added => (None, new_path.or(old_path)); FileChangeKind::Deleted => (old_path.or(new_path), None); _ => (old_path, new_path); };
            build! { FileDiff { old_path, new_path, change, hunks: self.hunks, binary: self.binary, approximate: false, too_large: false } }
        }
    }
}
impl OpenHunk {
    methods! {
        fn parse(number: usize, raw: &str) -> Result<Self, DiffParseError> {
            let malformed = || parse_error(number, format!("malformed hunk header {raw:?}"));
            let (ranges, section) = raw.strip_prefix("@@ -").ok_or_else(malformed)?.split_once(" @@").ok_or_else(malformed)?;
            let (old, new) = ranges.split_once(" +").ok_or_else(malformed)?;
            let range = |t: &str| -> Option<(u64, u64)> { lut! { t.split_once(','); Some((s, c)) => Some((s.parse().ok()?, c.parse().ok()?)); None => Some((t.parse().ok()?, 1)); } };
            let ((old_start, old_count), (new_start, new_count)) = (range(old).ok_or_else(malformed)?, range(new).ok_or_else(malformed)?);
            let next = |s: u64, c: u64| { let a = s.checked_add(c.max(1)).ok_or_else(malformed)?; Ok(choose! { c == 0 => a; s }) };
            Ok(build! { Self {
                hunk: build! { DiffHunk { old_start, old_count, new_start, new_count, section: section.trim_start().to_owned(), lines: Vec::new() } },
                old_left: old_count, new_left: new_count, old_next: next(old_start, old_count)?, new_next: next(new_start, new_count)?,
            } })
        }
        fn body_line(&mut self, number: usize, raw: &str) -> Result<(), DiffParseError> {
            if let Some(marker) = raw.strip_prefix('\\') { return self.no_newline(number, marker); }
            let (kind, text) = lut! { raw.chars().next();
                Some(' ') => (DiffLineKind::Context, raw.get(1..).unwrap_or_default());
                None => (DiffLineKind::Context, "");
                Some('+') => (DiffLineKind::Added, raw.get(1..).unwrap_or_default());
                Some('-') => (DiffLineKind::Removed, raw.get(1..).unwrap_or_default());
                Some(_) => return Err(parse_error(number, format!("{raw:?} is not a hunk line; the hunk header promised more lines")));
            };
            let (uses_old, uses_new) = (kind != DiffLineKind::Added, kind != DiffLineKind::Removed);
            if (uses_old && self.old_left == 0) || (uses_new && self.new_left == 0) { return Err(parse_error(number, "the hunk has more lines than its header says")); }
            let mut line = build! { DiffLine { kind, old_number: None, new_number: None, text: text.to_owned(), missing_newline: false } };
            if uses_old { line.old_number = Some(self.old_next); self.old_next += 1; self.old_left -= 1; }
            if uses_new { line.new_number = Some(self.new_next); self.new_next += 1; self.new_left -= 1; }
            self.hunk.lines.push(line);
            Ok(())
        }
        fn no_newline(&mut self, number: usize, marker: &str) -> Result<(), DiffParseError> {
            self.hunk.lines.last_mut().ok_or_else(|| parse_error(number, format!("\\{marker} before any hunk line")))?.missing_newline = true;
            Ok(())
        }
    }
}

#[cfg(test)]
#[path = "diff_tests.rs"]
mod tests;
