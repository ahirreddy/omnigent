//! The read-only table preview of data files: delimited text (`.csv`, `.tsv`) parsed here, and the records the apps read from Excel workbooks and Parquet files.

use std::cmp::Ordering;
use std::iter::Peekable;
use std::str::Chars;

use super::content::{FileBody, FileContent};
use crate::macros::{build, choose, lut, methods, pub_consts, pub_enums, pub_structs, table};
pub_consts! {
    pub const DATA_TABLE_MAX_ROWS: usize = 1000 => "Rows the preview keeps; the rest are only counted.";
    pub const DATA_TABLE_MAX_CHARS: usize = 2_000_000 => "Characters of cell text the preview keeps.";
    pub const DATA_TABLE_MAX_COLUMNS: usize = 500 => "Columns the preview keeps.";
    pub const DATA_TABLE_MAX_CELLS: usize = 200_000 => "Cells the preview keeps, header and padding included.";
    pub const DATA_TABLE_MAX_NAME_CHARS: usize = 1_000 => "Longest a column name is kept.";
    const CANDIDATE_DELIMITERS: [char; 4] = [',', ';', '\t', '|'];
    const SNIFF_RECORDS: usize = 20;
    const UTF8: &str = "utf-8";
    const PHANTOM_LEAP_DAY: &str = "1900-02-29";
    const MARCH_1_1900: i64 = -2_203_891_200_000;
    const DAY_MILLIS: i64 = 86_400_000;
}

pub_enums! {
    #[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)] #[cfg_attr(feature = "uniffi", derive(uniffi::Enum), uniffi(name = "WorkspaceDataColumnType"))] pub enum DataColumnType { Number, Date, Text }
    #[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)] #[cfg_attr(feature = "uniffi", derive(uniffi::Enum))] pub enum SpreadsheetFormat { Xlsx, Parquet }
}

pub_structs! {
    #[derive(Debug, Clone, PartialEq, Eq)] pub struct DataTable {
        pub header: Vec<String>, pub rows: Vec<Vec<String>>, pub total_rows: usize, pub total_columns: usize,
        pub column_types: Vec<DataColumnType>, pub delimiter: char, pub encoding: String, pub description: String, pub text_cut: bool, pub truncated: bool,
    }
}

impl DataTable {
    methods! {
        #[must_use] pub fn column_ranks(&self, column: usize) -> Vec<u32> => "Each kept row's place in `column`'s ascending order." {
            let col_type = self.column_types.get(column).copied().unwrap_or(DataColumnType::Text);
            let cells: Vec<&str> = self.rows.iter().map(|r| r.get(column).map_or("", String::as_str)).collect();
            let at = |i: usize| cells.get(i).copied().unwrap_or_default();
            let mut present: Vec<usize> = (0..cells.len()).filter(|&i| !is_empty(at(i))).collect();
            present.sort_by(|&a, &b| compare_cells(at(a), at(b), col_type));
            let (mut ranks, mut rank, mut prev) = (vec![0_u32; cells.len()], 0_u32, None);
            for i in present {
                let v = at(i);
                if prev.is_none_or(|b| compare_cells(b, v, col_type).is_ne()) { rank = rank.saturating_add(1); }
                prev = Some(v);
                if let Some(slot) = ranks.get_mut(i) { *slot = rank; }
            }
            ranks
        }
    }
}
/// Whether `path` is delimited text that opens in the table preview, with a source view.
#[must_use]
pub fn is_data_table_path(path: &str) -> bool {
    extension(path).is_some_and(|e| e.eq_ignore_ascii_case("csv") || e.eq_ignore_ascii_case("tsv"))
}
/// A column's type from its cells: number, date, else text, judged by the non-empty ones.
#[must_use]
pub fn infer_column_type<'a>(values: impl IntoIterator<Item = &'a str>) -> DataColumnType {
    let present: Vec<&str> = values.into_iter().filter(|v| !is_empty(v)).collect();
    if present.is_empty() {
        DataColumnType::Text
    } else if present.iter().all(|v| cell_number(v).is_some()) {
        DataColumnType::Number
    } else if present.iter().all(|v| date_sort_key(v).is_some()) {
        DataColumnType::Date
    } else {
        DataColumnType::Text
    }
}
methods! {
    fn extension(path: &str) -> Option<&str> {
        let name = path.rsplit('/').next().unwrap_or_default();
        name.rfind('.').filter(|&d| d > 0).and_then(|d| name.get(d + 1..))
    }
    #[must_use] pub fn spreadsheet_format(path: &str) -> Option<SpreadsheetFormat> => "The workbook or Parquet format of `path`, which opens only as a table." {
        let ext = extension(path)?;
        if ext.eq_ignore_ascii_case("xlsx") { Some(SpreadsheetFormat::Xlsx) } else if ext.eq_ignore_ascii_case("parquet") { Some(SpreadsheetFormat::Parquet) } else { None }
    }
    #[must_use] pub fn decode_data_file(bytes: &[u8]) -> (String, &'static str) => "A data file's bytes as text, and the encoding used." {
        if let Some(rest) = bytes.strip_prefix(&[0xFF, 0xFE]) { return (utf16(rest, u16::from_le_bytes), "utf-16le"); }
        if let Some(rest) = bytes.strip_prefix(&[0xFE, 0xFF]) { return (utf16(rest, u16::from_be_bytes), "utf-16be"); }
        std::str::from_utf8(bytes).map_or_else(|_| (bytes.iter().copied().map(windows_1252).collect(), "windows-1252"), |t| (without_bom(t).to_owned(), UTF8))
    }
    fn without_bom(text: &str) -> &str { text.strip_prefix('\u{feff}').unwrap_or(text) }
    fn utf16(bytes: &[u8], unit: fn([u8; 2]) -> u16) -> String {
        let (pairs, rem) = bytes.as_chunks::<2>();
        let mut text = String::from_utf16_lossy(&pairs.iter().map(|p| unit(*p)).collect::<Vec<u16>>());
        if !rem.is_empty() { text.push(char::REPLACEMENT_CHARACTER); }
        text
    }
    fn windows_1252(byte: u8) -> char {
        const HIGH: [char; 32] = table! {
            '\u{20ac}', '\u{81}', '\u{201a}', '\u{192}', '\u{201e}', '\u{2026}', '\u{2020}', '\u{2021}', '\u{2c6}', '\u{2030}', '\u{160}', '\u{2039}', '\u{152}', '\u{8d}', '\u{17d}', '\u{8f}',
            '\u{90}', '\u{2018}', '\u{2019}', '\u{201c}', '\u{201d}', '\u{2022}', '\u{2013}', '\u{2014}', '\u{2dc}', '\u{2122}', '\u{161}', '\u{203a}', '\u{153}', '\u{9d}', '\u{17e}', '\u{178}',
        };
        lut! { byte; 0x80..=0x9F => HIGH.get(usize::from(byte - 0x80)).copied().unwrap_or(char::REPLACEMENT_CHARACTER); _ => char::from(byte); }
    }
    #[must_use] pub fn detect_delimiter(text: &str, path: &str) -> char => "The delimiter of a delimited file; a `.tsv` file is tab-separated." {
        if path.to_lowercase().ends_with(".tsv") { return '\t'; }
        let mut best = (',', 0, 1);
        for delimiter in CANDIDATE_DELIMITERS {
            let counts = parse_records(text, delimiter, build! { RecordOptions { keep_records: 0, scan_records: SNIFF_RECORDS, ..RecordOptions::default() } }).field_counts;
            let mut tally: Vec<(usize, usize)> = Vec::new();
            for &fields in &counts {
                lut! { tally.iter_mut().find(|(c, _)| *c == fields); Some((_, a)) => *a += 1; None => tally.push((fields, 1)); }
            }
            let (fc, ag) = tally.iter().fold((1, 0), |(c, a), &(f, g)| choose! { g > a || (g == a && f > c) => (f, g); (c, a) });
            if fc >= 2 && ag * 2 >= counts.len() && (ag > best.1 || (ag == best.1 && fc > best.2)) { best = (delimiter, ag, fc); }
        }
        best.0
    }
    #[must_use] pub fn parse_data_table(text: &str, path: &str, encoding: &str) -> Option<DataTable> => "A delimited file for the table preview, or `None` when it has no header row." {
        let delimiter = detect_delimiter(text, path);
        let parsed = parse_records(text, delimiter, build! { RecordOptions { keep_records: DATA_TABLE_MAX_ROWS + 1, keep_chars: DATA_TABLE_MAX_CHARS, keep_fields: DATA_TABLE_MAX_COLUMNS, ..RecordOptions::default() } });
        let mut records = parsed.kept.into_iter();
        let header = records.next()?;
        let parsed_rows: Vec<Vec<String>> = records.collect();
        let width = parsed_rows.iter().map(Vec::len).fold(header.len(), usize::max).max(1);
        let keep = (DATA_TABLE_MAX_CELLS / width).saturating_sub(1).max(1);
        let rows: Vec<Vec<String>> = parsed_rows.into_iter().take(keep).map(|mut r| { r.resize(width, String::new()); r }).collect();
        let columns = (0..width).map(|i| header.get(i).cloned().unwrap_or_else(|| format!("column {}", i + 1))).collect();
        let column_types = infer_column_types(&rows, width);
        Some(build! { DataTable { header: columns, rows, total_rows: parsed.count.saturating_sub(1), total_columns: parsed.widest, column_types, delimiter, encoding: encoding.to_owned(), description: choose! { encoding == UTF8 => String::new(); encoding.to_owned() }, text_cut: false, truncated: false } })
    }
    #[must_use] pub fn table_from_records(records: Vec<Vec<String>>, total_rows: usize, total_columns: usize, description: &str, text_cut_earlier: bool) -> Option<DataTable> => "The table of records read from a workbook sheet or a Parquet file." {
        let mut records = records.into_iter();
        let header = records.next()?;
        let parsed_rows: Vec<Vec<String>> = records.collect();
        let width = parsed_rows.iter().map(Vec::len).fold(header.len(), usize::max).min(DATA_TABLE_MAX_COLUMNS);
        let keep = (DATA_TABLE_MAX_CELLS / width.max(1)).saturating_sub(1).max(1);
        let (mut budget, mut text_cut) = (DATA_TABLE_MAX_CHARS, text_cut_earlier);
        let columns: Vec<String> = (0..width).map(|i| {
            let name = header.get(i).map_or("", String::as_str);
            let cut: String = name.chars().take(DATA_TABLE_MAX_NAME_CHARS).collect();
            text_cut |= cut.len() < name.len();
            let label = choose! { cut.trim().is_empty() => format!("column {}", i + 1); cut };
            budget = budget.saturating_sub(label.chars().count());
            label
        }).collect();
        let mut rows: Vec<Vec<String>> = Vec::new();
        for mut row in parsed_rows.into_iter().take(keep) {
            row.truncate(width);
            let len: usize = row.iter().map(|c| c.chars().count()).sum();
            if len > budget {
                if rows.is_empty() && budget > 0 { rows.push(cut_to_budget(row, budget)); text_cut = true; }
                break;
            }
            budget -= len;
            rows.push(row);
        }
        for row in &mut rows { row.resize(width, String::new()); }
        let column_types = infer_column_types(&rows, width);
        Some(build! { DataTable { header: columns, rows, total_rows, total_columns: total_columns.max(width), column_types, delimiter: ',', encoding: UTF8.to_owned(), description: description.to_owned(), text_cut, truncated: false } })
    }
    fn infer_column_types(rows: &[Vec<String>], width: usize) -> Vec<DataColumnType> { (0..width).map(|i| infer_column_type(rows.iter().map(|r| r.get(i).map_or("", String::as_str)))).collect() }
    fn cut_to_budget(cells: Vec<String>, budget: usize) -> Vec<String> {
        let mut left = budget;
        cells.into_iter().map(|cell| {
            let len = cell.chars().count();
            if len <= left { left -= len; return cell; }
            let cut = if left > 0 { let mut k: String = cell.chars().take(left - 1).collect(); k.push('\u{2026}'); k } else { String::new() };
            left = 0;
            cut
        }).collect()
    }
    fn parse_records(text: &str, delimiter: char, options: RecordOptions) -> Records {
        let (mut reader, mut chars, mut in_quotes) = (RecordReader::new(options), text.chars().peekable(), false);
        while let Some(ch) = chars.next() {
            if in_quotes {
                if ch != '"' { reader.append(ch); } else if chars.next_if_eq(&'"').is_some() { reader.append('"'); } else { in_quotes = false; }
                continue;
            }
            if ch == '"' && !reader.field_has_chars { (in_quotes, reader.record_has_content) = (true, true); }
            else if ch == delimiter { reader.end_field(); }
            else if ch == '\n' || ch == '\r' {
                if ch == '\r' { chars.next_if_eq(&'\n'); }
                reader.end_record();
                if reader.out.count >= options.scan_records { break; }
            } else { reader.append(ch); }
        }
        if (reader.field_has_chars || reader.record_has_content) && reader.out.count < options.scan_records { reader.end_record(); }
        reader.out
    }
    fn is_empty(value: &str) -> bool { value.trim().is_empty() }
    #[must_use] pub fn compare_cells(a: &str, b: &str, column_type: DataColumnType) -> Ordering => "Orders two cells of a column of `column_type`; empty cells sort last." {
        lut! { (is_empty(a), is_empty(b)); (true, true) => return Ordering::Equal; (true, false) => return Ordering::Greater; (false, true) => return Ordering::Less; (false, false) => {}; }
        lut! { column_type;
            DataColumnType::Number => lut! { (cell_number(a), cell_number(b)); (Some(a), Some(b)) => compare_numbers(&a, &b); (a, b) => a.is_none().cmp(&b.is_none()); };
            DataColumnType::Date => lut! { (date_sort_key(a), date_sort_key(b)); (Some(a), Some(b)) => a.cmp(&b); (a, b) => a.is_none().cmp(&b.is_none()); };
            DataColumnType::Text => natural_compare(a, b);
        }
    }
    fn cell_number(value: &str) -> Option<CellNumber> {
        let rest = value.trim();
        let negative = rest.starts_with('-');
        let (lead, mut rest) = split_digits(rest.strip_prefix(['-', '+']).unwrap_or(rest));
        let mut whole = lead.to_owned();
        if rest.starts_with(',') {
            if !(1..=3).contains(&lead.len()) { return None; }
            while let Some(after_comma) = rest.strip_prefix(',') {
                let group = after_comma.get(..3).filter(|g| g.len() == 3 && g.bytes().all(|b| b.is_ascii_digit()))?;
                whole.push_str(group);
                rest = after_comma.get(3..).unwrap_or_default();
            }
            if rest.starts_with(|c: char| c.is_ascii_digit()) { return None; }
        }
        let mut fraction = "";
        if let Some(after_dot) = rest.strip_prefix('.') { (fraction, rest) = split_digits(after_dot); if fraction.is_empty() { return None; } }
        let mut exponent = 0_i64;
        if let Some(after_e) = rest.strip_prefix(['e', 'E']) {
            let neg = after_e.starts_with('-');
            let (digits, after) = split_digits(after_e.strip_prefix(['-', '+']).unwrap_or(after_e));
            if digits.is_empty() { return None; }
            let mag = digits.parse::<i64>().unwrap_or(i64::MAX).min(1 << 50);
            (exponent, rest) = (choose! { neg => -mag; mag }, after);
        }
        let percent = rest.starts_with('%');
        rest = rest.strip_prefix('%').unwrap_or(rest);
        if !rest.is_empty() || (whole.is_empty() && fraction.is_empty()) { return None; }
        let all_digits = format!("{whole}{fraction}");
        let significant = all_digits.trim_start_matches('0');
        let len = |c: usize| i64::try_from(c).unwrap_or(i64::MAX);
        Some(build! { CellNumber { negative, digits: significant.trim_end_matches('0').to_owned(), magnitude: len(whole.len()) - len(all_digits.len() - significant.len()) + exponent - choose! { percent => 2; 0 } } })
    }
    fn split_digits(text: &str) -> (&str, &str) { text.split_at(text.find(|c: char| !c.is_ascii_digit()).unwrap_or(text.len())) }
    fn compare_numbers(a: &CellNumber, b: &CellNumber) -> Ordering {
        let sign = |n: &CellNumber| lut! { (n.digits.is_empty(), n.negative); (true, _) => 0; (false, true) => -1; (false, false) => 1; };
        let (sa, sb) = (sign(a), sign(b));
        if sa != sb { return sa.cmp(&sb); }
        if sa == 0 { return Ordering::Equal; }
        let ord = a.magnitude.cmp(&b.magnitude).then_with(|| a.digits.cmp(&b.digits));
        choose! { sa < 0 => ord.reverse(); ord }
    }
    fn date_sort_key(value: &str) -> Option<(i64, i64)> {
        let text = value.trim();
        if let Some(rest) = text.strip_prefix(PHANTOM_LEAP_DAY) {
            let tod = (cell_date(&format!("1900-03-01{rest}"))? - MARCH_1_1900).clamp(0, DAY_MILLIS - 1);
            return Some((MARCH_1_1900 - 1, 1 + tod));
        }
        cell_date(text).map(|ms| (ms, 0))
    }
    fn cell_date(value: &str) -> Option<i64> {
        let text = value.trim();
        let (date, time) = lut! { text.find(['T', ' ']); Some(at) => (text.get(..at)?, Some(text.get(at + 1..)?)); None => (text, None); };
        let mut parts = date.split('-');
        let (year, month, day) = (fixed_number(parts.next()?, 4)?, fixed_number(parts.next()?, 2)?, fixed_number(parts.next()?, 2)?);
        if parts.next().is_some() || !(1..=12).contains(&month) || day < 1 || day > days_in_month(year, month) { return None; }
        let (millis, offset_min) = lut! { time; Some(t) => time_of_day(t)?; None => (0, 0); };
        Some(crate::schedule::days_from_civil(year, month, day) * 86_400_000 + millis - offset_min * 60_000)
    }
    fn time_of_day(time: &str) -> Option<(i64, i64)> {
        let (hours, rest) = take_digits(time, 2)?;
        let (minutes, mut rest) = take_digits(rest.strip_prefix(':')?, 2)?;
        let (mut seconds, mut millis) = (0, 0);
        if let Some(after) = rest.strip_prefix(':') {
            (seconds, rest) = take_digits(after, 2)?;
            if let Some(after_dot) = rest.strip_prefix('.') {
                let (frac, after) = split_digits(after_dot);
                if frac.is_empty() { return None; }
                millis = format!("{frac:0<3}").get(..3).and_then(|d| d.parse::<i64>().ok()).unwrap_or(0);
                rest = after;
            }
        }
        if hours > 23 || minutes > 59 || seconds > 59 { return None; }
        let offset = lut! { rest;
            "" | "Z" => 0;
            _ => {
                let neg = rest.starts_with('-');
                let (zh, after) = take_digits(rest.strip_prefix(['+', '-'])?, 2)?;
                let (zm, after) = take_digits(after.strip_prefix(':').unwrap_or(after), 2)?;
                if !after.is_empty() || zh > 23 || zm > 59 { return None; }
                let total = zh * 60 + zm;
                choose! { neg => -total; total }
            };
        };
        Some((((hours * 60 + minutes) * 60 + seconds) * 1000 + millis, offset))
    }
    fn take_digits(text: &str, width: usize) -> Option<(i64, &str)> { Some((fixed_number(text.get(..width)?, width)?, text.get(width..)?)) }
    fn fixed_number(text: &str, width: usize) -> Option<i64> { (text.len() == width && text.bytes().all(|b| b.is_ascii_digit())).then(|| text.parse().ok()).flatten() }
    const fn days_in_month(year: i64, month: i64) -> i64 { lut! { month; 2 if (year % 4 == 0 && year % 100 != 0) || year % 400 == 0 => 29; 2 => 28; 4 | 6 | 9 | 11 => 30; _ => 31; } }
    fn natural_compare(left: &str, right: &str) -> Ordering {
        let (mut lc, mut rc) = (left.chars().peekable(), right.chars().peekable());
        loop {
            lut! { (lc.peek().copied(), rc.peek().copied());
                (None, None) => return Ordering::Equal; (None, Some(_)) => return Ordering::Less; (Some(_), None) => return Ordering::Greater;
                (Some(lx), Some(ry)) if lx.is_ascii_digit() && ry.is_ascii_digit() => { let ord = compare_digit_runs(&digit_run(&mut lc), &digit_run(&mut rc)); if ord.is_ne() { return ord; } };
                (Some(lx), Some(ry)) => { let ord = collation_key(lx).cmp(&collation_key(ry)); if ord.is_ne() { return ord; } lc.next(); rc.next(); };
            }
        }
    }
    fn digit_run(chars: &mut Peekable<Chars<'_>>) -> String { let mut r = String::new(); while let Some(d) = chars.next_if(char::is_ascii_digit) { r.push(d); } r }
    fn compare_digit_runs(a: &str, b: &str) -> Ordering { let (a, b) = (a.trim_start_matches('0'), b.trim_start_matches('0')); a.len().cmp(&b.len()).then_with(|| a.cmp(b)) }
    fn collation_key(ch: char) -> (u8, char) {
        let class = if ch.is_whitespace() { 0 } else if ch.is_ascii_digit() { 2 } else if ch.is_alphanumeric() { 3 } else { 1 };
        (class, ch.to_lowercase().next().unwrap_or(ch))
    }
    #[must_use] pub fn file_data_table(content: &FileContent) -> Option<DataTable> => "The table `content` shows when it is a data file." {
        let path = content.path.as_str();
        if !is_data_table_path(path) { return None; }
        let mut table = lut! { &content.body;
            FileBody::Text(text) => parse_data_table(without_bom(text), path, UTF8);
            FileBody::Binary(bytes) => { let (t, enc) = decode_data_file(bytes); parse_data_table(&t, path, enc) };
        }?;
        table.truncated = content.truncated;
        Some(table)
    }
}
pub_structs! {
    #[derive(Debug, Clone, Copy)] struct RecordOptions { keep_records: usize, keep_chars: usize, scan_records: usize, keep_fields: usize }
    #[derive(Debug, Default)] struct Records { kept: Vec<Vec<String>>, count: usize, widest: usize, field_counts: Vec<usize> }
    #[allow(clippy::struct_excessive_bools, reason = "parser flags")] #[derive(Debug, Default)] struct RecordReader {
        options: RecordOptions, out: Records, field_count: usize, kept_chars: usize, record_chars: usize,
        record_overflowed: bool, keeping: bool, fields: Vec<String>, field: String, field_chars: usize,
        field_has_chars: bool, record_has_content: bool,
    }
    #[derive(Debug, PartialEq, Eq)] struct CellNumber { negative: bool, digits: String, magnitude: i64 }
}
impl Default for RecordOptions {
    fn default() -> Self {
        build! { Self { keep_records: 0, keep_chars: usize::MAX, scan_records: usize::MAX, keep_fields: usize::MAX } }
    }
}
impl RecordReader {
    methods! {
        fn new(options: RecordOptions) -> Self { Self { keeping: options.keep_records > 0, options, ..Self::default() } }
        const fn keeping_field(&self) -> bool { self.keeping && self.fields.len() < self.options.keep_fields }
        fn append(&mut self, ch: char) {
            self.field_has_chars = true;
            if !self.keeping_field() { return; }
            if self.record_chars + self.field_chars + 1 > self.options.keep_chars.saturating_sub(self.kept_chars) { self.record_overflowed = true; return; }
            self.field.push(ch);
            self.field_chars += 1;
        }
        fn end_field(&mut self) {
            if self.keeping_field() { self.fields.push(std::mem::take(&mut self.field)); self.record_chars += self.field_chars; }
            self.field_count += 1;
            self.field.clear();
            (self.field_chars, self.field_has_chars, self.record_has_content) = (0, false, true);
        }
        fn end_record(&mut self) {
            if self.record_has_content || self.field_has_chars {
                self.out.count += 1;
                self.out.widest = self.out.widest.max(self.field_count + 1);
                if self.out.field_counts.len() < SNIFF_RECORDS { self.out.field_counts.push(self.field_count + 1); }
                if self.keeping {
                    if self.fields.len() < self.options.keep_fields { self.fields.push(std::mem::take(&mut self.field)); }
                    if self.out.kept.is_empty() || !self.record_overflowed {
                        self.kept_chars += self.record_chars + self.field_chars;
                        self.out.kept.push(std::mem::take(&mut self.fields));
                        self.keeping = self.out.kept.len() < self.options.keep_records;
                    } else { self.keeping = false; }
                }
            }
            self.fields.clear();
            self.field.clear();
            (self.field_count, self.field_chars, self.record_chars, self.record_overflowed, self.field_has_chars, self.record_has_content) = (0, 0, 0, false, false, false);
        }
    }
}

#[cfg(test)]
#[path = "data_table_tests.rs"]
mod tests;
