//! Data table (CSV/TSV/spreadsheet) parsing, delimiter sniffing, encoding, type inference,
//! cell sorting, and memory-cap tests.

use std::cmp::Ordering;

use super::*;
use crate::workspace::WorkspacePath;

fn table(text: &str, path: &str) -> DataTable {
    parse_data_table(text, path, UTF8).expect("table")
}

fn strings(rows: &[&[&str]]) -> Vec<Vec<String>> {
    rows.iter()
        .map(|row| row.iter().map(|cell| (*cell).to_owned()).collect())
        .collect()
}

fn sorted<'a>(values: &[&'a str], column_type: DataColumnType) -> Vec<&'a str> {
    let mut values = values.to_vec();
    values.sort_by(|a, b| compare_cells(a, b, column_type));
    values
}

#[test]
fn extensions_quoted_fields_padding_and_empty_tables() {
    for (path, expected) in [
        ("results.csv", true),
        ("out/DATA.TSV", true),
        ("notes.csv.md", false),
        (".csv", false),
    ] {
        assert_eq!(is_data_table_path(path), expected, "{path}");
    }
    assert_eq!(
        spreadsheet_format("out/budget.xlsx"),
        Some(SpreadsheetFormat::Xlsx)
    );
    assert_eq!(
        spreadsheet_format("DATA.PARQUET"),
        Some(SpreadsheetFormat::Parquet)
    );
    assert_eq!(spreadsheet_format("old.xls"), None);

    let quoted = table(
        "name,note\r\n\"Smith, J\",\"said \"\"hi\"\"\nthen left\"\r\nLee,ok\r\n",
        "people.csv",
    );
    assert_eq!(
        quoted.rows,
        strings(&[&["Smith, J", "said \"hi\"\nthen left"], &["Lee", "ok"]])
    );

    let padded = table("a,b\n1\n\n2,3,4\n", "x.csv");
    assert_eq!(padded.header, ["a", "b", "column 3"]);
    assert_eq!(padded.rows, strings(&[&["1", "", ""], &["2", "3", "4"]]));

    assert_eq!(parse_data_table("", "empty.csv", UTF8), None);
    assert_eq!(parse_data_table("\n\n", "empty.csv", UTF8), None);
}

#[test]
fn column_row_cell_and_text_budget_caps_still_count_totals() {
    let sparse = table(
        &format!("h\n{}{}\n", "x\n".repeat(999), ",".repeat(1999)),
        "sparse.csv",
    );
    assert_eq!(
        (sparse.header.len(), sparse.total_columns, sparse.total_rows),
        (DATA_TABLE_MAX_COLUMNS, 2000, 1000)
    );
    assert!((sparse.rows.len() + 1) * sparse.header.len() <= DATA_TABLE_MAX_CELLS);

    let mut lines = vec!["id,value".to_owned()];
    lines.extend((0..DATA_TABLE_MAX_ROWS + 500).map(|i| format!("{i},x")));
    lines.push("a,b,c".to_owned());
    let big = table(&lines.join("\n"), "big.csv");
    assert_eq!(
        (big.rows.len(), big.total_rows, big.total_columns),
        (DATA_TABLE_MAX_ROWS, DATA_TABLE_MAX_ROWS + 501, 3)
    );

    let wide = "x".repeat(DATA_TABLE_MAX_CHARS * 2);
    let cut_row = table(&format!("col\nshort\n{wide},y,z\nlater\n"), "wide.csv");
    assert_eq!(
        (cut_row.rows, cut_row.total_rows, cut_row.total_columns),
        (strings(&[&["short"]]), 3, 3)
    );

    let cut_header = table(
        &format!("{},b\n1,2\n", "h".repeat(DATA_TABLE_MAX_CHARS + 1)),
        "wide.csv",
    );
    assert_eq!(
        (
            cut_header.header[0].len(),
            cut_header.rows.len(),
            cut_header.total_rows
        ),
        (DATA_TABLE_MAX_CHARS, 0, 1)
    );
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
    let long_cell = format!(
        "left,right;value\nhello,world;1\n{};2\n{}",
        "x".repeat(DATA_TABLE_MAX_CHARS),
        "y;3\n".repeat(17)
    );
    assert_eq!(detect_delimiter(&long_cell, "report.csv"), ';');

    assert_eq!(
        decode_data_file(&[0x63, 0x61, 0x66, 0xE9]),
        ("café".to_owned(), "windows-1252")
    );
    assert_eq!(
        decode_data_file(&[0xFF, 0xFE, 0x61, 0x00, 0x2C, 0x00, 0x62, 0x00]),
        ("a,b".to_owned(), "utf-16le")
    );
    assert_eq!(
        decode_data_file(&[0xFE, 0xFF, 0x00, 0x61, 0x00, 0x2C, 0x00, 0x62]),
        ("a,b".to_owned(), "utf-16be")
    );
    assert_eq!(
        decode_data_file("\u{feff}naïve".as_bytes()),
        ("naïve".to_owned(), "utf-8")
    );

    let latin = file_data_table(&FileContent {
        path: WorkspacePath::parse("exports/people.csv").unwrap(),
        content_type: None,
        byte_count: 0,
        truncated: true,
        body: FileBody::Binary(b"name\ncaf\xE9\n".to_vec()),
    })
    .unwrap();
    assert_eq!(
        (latin.rows, latin.encoding.as_str(), latin.truncated),
        (strings(&[&["café"]]), "windows-1252", true)
    );
}

#[test]
fn type_inference_numeric_date_natural_sorting_and_ranks() {
    use DataColumnType::{Date, Number, Text};

    let parsed = table(
        "id,when,amount,label\n1,2026-01-02,\"1,234.5\",a\n2,2026-02-03T10:00:00Z,7%,b\n",
        "t.csv",
    );
    assert_eq!(parsed.column_types, [Number, Date, Number, Text]);
    assert_eq!(infer_column_type(["2026-02-30"]), Text);
    assert_eq!(infer_column_type(["1900-02-29", "1900-03-01"]), Date);

    assert_eq!(
        sorted(&["10", "", "2", "1,000"], Number),
        ["2", "10", "1,000", ""]
    );
    assert_eq!(
        sorted(&["1", "25%", "0.5", "150%"], Number),
        ["25%", "0.5", "1", "150%"]
    );
    assert_eq!(
        sorted(
            &[
                "9007199254740993",
                "9,007,199,254,740,992",
                "9007199254740992.5"
            ],
            Number
        ),
        [
            "9,007,199,254,740,992",
            "9007199254740992.5",
            "9007199254740993"
        ]
    );
    assert_eq!(
        compare_cells("900719925474099300%", "9007199254740993", Number),
        Ordering::Equal
    );
    assert_eq!(compare_cells("-0.0", "0", Number), Ordering::Equal);
    assert_eq!(compare_cells("2e999", "1e999", Number), Ordering::Greater);
    assert_eq!(
        sorted(&["item10", "item2", "Item1"], Text),
        ["Item1", "item2", "item10"]
    );
    assert_eq!(
        sorted(
            &[
                "2024-01-01 05:00",
                "2024-01-01",
                "2024-01-01T04:00:00+09:00"
            ],
            Date
        ),
        [
            "2024-01-01T04:00:00+09:00",
            "2024-01-01",
            "2024-01-01 05:00"
        ]
    );
    assert_eq!(
        sorted(&["1900-03-01", "1900-02-28", "1900-02-29"], Date),
        ["1900-02-28", "1900-02-29", "1900-03-01"]
    );

    let ranked = table("n,t\n10,b\n,a\n2,B\n10,\n", "r.csv");
    assert_eq!(
        (ranked.column_ranks(0), ranked.column_ranks(1)),
        (vec![2, 0, 1, 2], vec![2, 1, 2, 0])
    );
}

#[test]
fn table_from_records_infers_types_and_enforces_text_budget() {
    let parsed = table_from_records(
        strings(&[&["id", " ", "when"], &["1", "a", "2026-01-02"], &["2", "b"]]),
        5,
        2,
        "Parquet",
        false,
    )
    .unwrap();
    assert_eq!(parsed.header, ["id", "column 2", "when"]);
    assert_eq!(
        parsed.column_types,
        [
            DataColumnType::Number,
            DataColumnType::Text,
            DataColumnType::Date
        ]
    );
    assert_eq!(table_from_records(Vec::new(), 0, 0, "", false), None);

    let long_name = "n".repeat(DATA_TABLE_MAX_NAME_CHARS + 5);
    let wide = "x".repeat(DATA_TABLE_MAX_CHARS);
    let cut = table_from_records(
        vec![
            vec![long_name, "b".to_owned()],
            vec![wide, "after".to_owned()],
            vec!["later".to_owned(), "row".to_owned()],
        ],
        2,
        2,
        "Excel workbook",
        false,
    )
    .unwrap();
    assert!(cut.text_cut && cut.header[0].chars().count() == DATA_TABLE_MAX_NAME_CHARS);
    assert_eq!(cut.rows.len(), 1);
    assert!(cut.rows[0][0].ends_with('\u{2026}'));
}
