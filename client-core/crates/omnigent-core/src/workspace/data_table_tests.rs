//! Data table (CSV/TSV/spreadsheet) parsing, delimiter sniffing, encoding, type inference, cell sorting, and memory-cap tests.

use super::*;
use crate::{
    testing::{asserts, eqs, for_cases},
    workspace::WorkspacePath,
};
use DataColumnType::{Date, Number, Text};
use std::cmp::Ordering;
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
fn parsing_caps_delimiters_and_encodings() {
    let padded = table("a,b\n1\n\n2,3,4\n", "x.csv");
    let sp = table(
        &format!("h\n{}{}\n", "x\n".repeat(999), ",".repeat(1999)),
        "s.csv",
    );
    let mut lines = vec!["id,value".to_owned()];
    lines.extend((0..DATA_TABLE_MAX_ROWS + 500).map(|i| format!("{i},x")));
    let big = table(&lines.join("\n"), "big.csv");
    let cut = table(
        &format!(
            "col\nshort\n{},y\nlater\n",
            "x".repeat(DATA_TABLE_MAX_CHARS * 2)
        ),
        "w.csv",
    );
    let fc = FileContent {
        path: WorkspacePath::parse("exports/people.csv").unwrap(),
        content_type: None,
        byte_count: 0,
        truncated: true,
        body: FileBody::Binary(b"name\ncaf\xE9\n".to_vec()),
    };
    let latin = file_data_table(&fc).unwrap();
    eqs! {
        spreadsheet_format("out/budget.xlsx") => Some(SpreadsheetFormat::Xlsx);
        table("name,note\r\n\"Smith, J\",\"said \"\"hi\"\"\nthen left\"\r\nLee,ok\r\n", "p.csv").rows => strings(&[&["Smith, J", "said \"hi\"\nthen left"], &["Lee", "ok"]]);
        parse_data_table("\n\n", "empty.csv", UTF8) => None;
        (big.rows.len(), big.total_rows) => (DATA_TABLE_MAX_ROWS, DATA_TABLE_MAX_ROWS + 500);
        cut.rows => strings(&[&["short"]]);
    }
    for_cases! { (t, p, exp) in { ("a;b\n\"1,5\";\"2,5\"\n", "eu.csv", ';'); ("a|b\n1|2\n", "x.csv", '|'); ("a,b\n1,2\n", "x.tsv", '\t'); } { assert_eq!(detect_delimiter(t, p), exp); } }
    for_cases! { (b, t, e) in { (&b"caf\xE9"[..], "café", "windows-1252"); (b"\xFF\xFEa\x00,\x00b\x00", "a,b", "utf-16le"); ("\u{feff}naïve".as_bytes(), "naïve", "utf-8"); } { assert_eq!(decode_data_file(b), (t.to_owned(), e)); } }
    asserts! {
        is_data_table_path("out/DATA.TSV"); !is_data_table_path("notes.csv.md");
        padded.header == ["a", "b", "column 3"]; padded.rows == strings(&[&["1", "", ""], &["2", "3", "4"]]);
        sp.header.len() == DATA_TABLE_MAX_COLUMNS; (sp.total_columns, sp.total_rows) == (2000, 1000);
        latin.rows == strings(&[&["café"]]); latin.encoding == "windows-1252"; latin.truncated;
    }
}

#[test]
fn type_inference_sorting_ranks_and_records() {
    let ranked = table("n,t\n10,b\n,a\n2,B\n10,\n", "r.csv");
    let parsed = table_from_records(
        strings(&[&["id", " ", "when"], &["1", "a", "2026-01-02"], &["2", "b"]]),
        5,
        2,
        "Parquet",
        false,
    )
    .unwrap();
    let cut = table_from_records(
        vec![
            vec!["n".repeat(DATA_TABLE_MAX_NAME_CHARS + 5), "b".into()],
            vec!["x".repeat(DATA_TABLE_MAX_CHARS), "after".into()],
        ],
        1,
        2,
        "Excel",
        false,
    )
    .unwrap();
    for_cases! { (k, raw, want) in {
        (Number, "10||2|1,000", "2|10|1,000|");
        (Number, "1|25%|0.5|150%", "25%|0.5|1|150%");
        (Number, "9007199254740993|9,007,199,254,740,992|9007199254740992.5", "9,007,199,254,740,992|9007199254740992.5|9007199254740993");
        (Text, "item10|item2|Item1", "Item1|item2|item10");
        (Date, "2024-01-01 05:00|2024-01-01|2024-01-01T04:00:00+09:00", "2024-01-01T04:00:00+09:00|2024-01-01|2024-01-01 05:00");
    } { check_sort(k, raw, want); } }
    eqs! {
        table("id,when,amount,label\n1,2026-01-02,\"1,234.5\",a\n2,2026-02-03T10:00:00Z,7%,b\n", "t.csv").column_types => [Number, Date, Number, Text];
        infer_column_type(["2026-02-30"]) => Text;
        compare_cells("900719925474099300%", "9007199254740993", Number) => Ordering::Equal;
        (ranked.column_ranks(0), ranked.column_ranks(1)) => (vec![2, 0, 1, 2], vec![2, 1, 2, 0]);
    }
    asserts! { parsed.header == ["id", "column 2", "when"]; parsed.column_types == [Number, Text, Date]; cut.text_cut; cut.header[0].chars().count() == DATA_TABLE_MAX_NAME_CHARS; cut.rows[0][0].ends_with('\u{2026}'); }
}
