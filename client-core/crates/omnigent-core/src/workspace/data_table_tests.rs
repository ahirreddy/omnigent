//! Data table (CSV/TSV/spreadsheet) parsing, delimiter sniffing, encoding, type inference,
//! cell sorting, and memory-cap tests.

use std::cmp::Ordering;

use super::*;
use crate::workspace::WorkspacePath;
use DataColumnType::{Date, Number, Text};

fn table(text: &str, path: &str) -> DataTable {
    parse_data_table(text, path, UTF8).expect("table")
}

fn strings(rows: &[&[&str]]) -> Vec<Vec<String>> {
    rows.iter()
        .map(|r| r.iter().copied().map(str::to_owned).collect())
        .collect()
}

fn check_sort(kind: DataColumnType, raw: &str, want: &str) {
    let mut vals: Vec<&str> = raw.split('|').collect();
    vals.sort_by(|a, b| compare_cells(a, b, kind));
    assert_eq!(vals.join("|"), want);
}

#[test]
fn extensions_quoted_fields_padding_and_caps() {
    for (p, ok) in [
        ("results.csv", true),
        ("out/DATA.TSV", true),
        ("notes.csv.md", false),
        (".csv", false),
    ] {
        assert_eq!(is_data_table_path(p), ok, "{p}");
    }
    for (p, fmt) in [
        ("out/budget.xlsx", Some(SpreadsheetFormat::Xlsx)),
        ("DATA.PARQUET", Some(SpreadsheetFormat::Parquet)),
        ("old.xls", None),
    ] {
        assert_eq!(spreadsheet_format(p), fmt, "{p}");
    }
    let raw = "name,note\r\n\"Smith, J\",\"said \"\"hi\"\"\nthen left\"\r\nLee,ok\r\n";
    let quoted = table(raw, "people.csv");
    let want_q = strings(&[&["Smith, J", "said \"hi\"\nthen left"], &["Lee", "ok"]]);
    assert_eq!(quoted.rows, want_q);
    let padded = table("a,b\n1\n\n2,3,4\n", "x.csv");
    assert_eq!(padded.header, ["a", "b", "column 3"]);
    assert_eq!(padded.rows, strings(&[&["1", "", ""], &["2", "3", "4"]]));
    assert_eq!(parse_data_table("", "empty.csv", UTF8), None);
    assert_eq!(parse_data_table("\n\n", "empty.csv", UTF8), None);

    let sp_in = format!("h\n{}{}\n", "x\n".repeat(999), ",".repeat(1999));
    let sp = table(&sp_in, "sparse.csv");
    assert_eq!(sp.header.len(), DATA_TABLE_MAX_COLUMNS);
    assert_eq!((sp.total_columns, sp.total_rows), (2000, 1000));
    assert!((sp.rows.len() + 1) * sp.header.len() <= DATA_TABLE_MAX_CELLS);
    let mut lines = vec!["id,value".to_owned()];
    lines.extend((0..DATA_TABLE_MAX_ROWS + 500).map(|i| format!("{i},x")));
    lines.push("a,b,c".into());
    let big = table(&lines.join("\n"), "big.csv");
    assert_eq!(big.rows.len(), DATA_TABLE_MAX_ROWS);
    let tot = (big.total_rows, big.total_columns);
    assert_eq!(tot, (DATA_TABLE_MAX_ROWS + 501, 3));
    let wide = "x".repeat(DATA_TABLE_MAX_CHARS * 2);
    let cut = table(&format!("col\nshort\n{wide},y,z\nlater\n"), "wide.csv");
    assert_eq!(cut.rows, strings(&[&["short"]]));
    assert_eq!((cut.total_rows, cut.total_columns), (3, 3));
    let h_raw = format!("{},b\n1,2\n", "h".repeat(DATA_TABLE_MAX_CHARS + 1));
    let hdr = table(&h_raw, "wide.csv");
    assert_eq!(hdr.header[0].len(), DATA_TABLE_MAX_CHARS);
    assert_eq!((hdr.rows.len(), hdr.total_rows), (0, 1));
}

#[test]
fn delimiter_sniffing_and_file_encoding_detection() {
    for (text, path, expected) in [
        ("a;b;c\n1;2;3\n", "x.csv", ';'),
        ("a|b\n1|2\n", "x.csv", '|'),
        ("a,b\n1,2\n", "x.tsv", '\t'),
        ("a;b\n\"1,5\";\"2,5\"\n\"3,1\";\"4,0\"\n", "eu.csv", ';'),
    ] {
        assert_eq!(detect_delimiter(text, path), expected, "{text:?}");
    }
    let xs = "x".repeat(DATA_TABLE_MAX_CHARS);
    let ys = "y;3\n".repeat(17);
    let long = format!("left,right;value\nhello,world;1\n{xs};2\n{ys}");
    assert_eq!(detect_delimiter(&long, "report.csv"), ';');
    let bom = "\u{feff}naïve".as_bytes();
    for (bytes, text, enc) in [
        (&b"caf\xE9"[..], "café", "windows-1252"),
        (b"\xFF\xFEa\x00,\x00b\x00", "a,b", "utf-16le"),
        (b"\xFE\xFF\x00a\x00,\x00b", "a,b", "utf-16be"),
        (bom, "naïve", "utf-8"),
    ] {
        assert_eq!(decode_data_file(bytes), (text.to_owned(), enc));
    }
    let p = WorkspacePath::parse("exports/people.csv").unwrap();
    let body = FileBody::Binary(b"name\ncaf\xE9\n".to_vec());
    let fc = FileContent {
        path: p,
        content_type: None,
        byte_count: 0,
        truncated: true,
        body,
    };
    let latin = file_data_table(&fc).unwrap();
    assert_eq!(latin.rows, strings(&[&["café"]]));
    assert_eq!(latin.encoding, "windows-1252");
    assert!(latin.truncated);
}

#[test]
fn type_inference_sorting_ranks_and_records() {
    let csv = "id,when,amount,label\n1,2026-01-02,\"1,234.5\",a\n2,2026-02-03T10:00:00Z,7%,b\n";
    let types = table(csv, "t.csv").column_types;
    assert_eq!(types, [Number, Date, Number, Text]);
    assert_eq!(infer_column_type(["2026-02-30"]), Text);
    assert_eq!(infer_column_type(["1900-02-29", "1900-03-01"]), Date);
    check_sort(Number, "10||2|1,000", "2|10|1,000|");
    check_sort(Number, "1|25%|0.5|150%", "25%|0.5|1|150%");
    let big_in = "9007199254740993|9,007,199,254,740,992|9007199254740992.5";
    let big_out = "9,007,199,254,740,992|9007199254740992.5|9007199254740993";
    check_sort(Number, big_in, big_out);
    check_sort(Text, "item10|item2|Item1", "Item1|item2|item10");
    let dt_in = "2024-01-01 05:00|2024-01-01|2024-01-01T04:00:00+09:00";
    let dt_out = "2024-01-01T04:00:00+09:00|2024-01-01|2024-01-01 05:00";
    check_sort(Date, dt_in, dt_out);
    let leap_in = "1900-03-01|1900-02-28|1900-02-29";
    check_sort(Date, leap_in, "1900-02-28|1900-02-29|1900-03-01");
    for (a, b, ord) in [
        ("900719925474099300%", "9007199254740993", Ordering::Equal),
        ("-0.0", "0", Ordering::Equal),
        ("2e999", "1e999", Ordering::Greater),
    ] {
        assert_eq!(compare_cells(a, b, Number), ord);
    }
    let ranked = table("n,t\n10,b\n,a\n2,B\n10,\n", "r.csv");
    assert_eq!(ranked.column_ranks(0), [2, 0, 1, 2]);
    assert_eq!(ranked.column_ranks(1), [2, 1, 2, 0]);
    let recs = strings(&[&["id", " ", "when"], &["1", "a", "2026-01-02"], &["2", "b"]]);
    let parsed = table_from_records(recs, 5, 2, "Parquet", false).unwrap();
    assert_eq!(parsed.header, ["id", "column 2", "when"]);
    assert_eq!(parsed.column_types, [Number, Text, Date]);
    assert_eq!(table_from_records(Vec::new(), 0, 0, "", false), None);
    let n_long = "n".repeat(DATA_TABLE_MAX_NAME_CHARS + 5);
    let x_wide = "x".repeat(DATA_TABLE_MAX_CHARS);
    let rows = vec![
        vec![n_long, "b".into()],
        vec![x_wide, "after".into()],
        vec!["later".into(), "row".into()],
    ];
    let cut = table_from_records(rows, 2, 2, "Excel workbook", false).unwrap();
    assert!(cut.text_cut && cut.header[0].chars().count() == DATA_TABLE_MAX_NAME_CHARS);
    assert_eq!(cut.rows.len(), 1);
    assert!(cut.rows[0][0].ends_with('\u{2026}'));
}
