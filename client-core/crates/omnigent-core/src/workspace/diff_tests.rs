//! Diff engine, Myers budget fallback, side-by-side pairing, and unified patch parser tests.

#![allow(
    clippy::format_collect,
    reason = "test inputs are built line by line for readability"
)]

use proptest::prelude::*;

use super::*;

fn diff(before: &str, after: &str) -> FileDiff {
    diff_opts(before, after, &DiffOptions::default())
}

fn diff_opts(before: &str, after: &str, o: &DiffOptions) -> FileDiff {
    diff_texts(Some("f.txt"), Some("f.txt"), Some(before), Some(after), o)
}

fn lines(hunk: &DiffHunk) -> String {
    let ch = |k| match k {
        DiffLineKind::Context => ' ',
        DiffLineKind::Added => '+',
        DiffLineKind::Removed => '-',
    };
    let out: Vec<_> = hunk
        .lines
        .iter()
        .map(|l| format!("{}{}", ch(l.kind), l.text))
        .collect();
    out.join("|")
}

fn apply(before: &str, diff: &FileDiff) -> String {
    let old = split_lines(before);
    let (mut out, mut next) = (Vec::new(), 0_usize);
    for hunk in &diff.hunks {
        let first_old = hunk.lines.iter().find_map(|l| l.old_number).map_or_else(
            || usize::try_from(hunk.old_start).unwrap(),
            |n| usize::try_from(n).unwrap() - 1,
        );
        out.extend(old[next..first_old].iter().map(|&(t, m)| (t.to_owned(), m)));
        next = first_old;
        for l in &hunk.lines {
            match l.kind {
                DiffLineKind::Context => {
                    out.push((l.text.clone(), l.missing_newline));
                    next += 1;
                }
                DiffLineKind::Removed => next += 1,
                DiffLineKind::Added => out.push((l.text.clone(), l.missing_newline)),
            }
        }
    }
    out.extend(old[next..].iter().map(|&(t, m)| (t.to_owned(), m)));
    out.iter()
        .map(|(t, m)| if *m { t.clone() } else { format!("{t}\n") })
        .collect()
}

#[test]
fn context_hunk_merging_added_deleted_missing_newline_and_crlf() {
    assert!(diff("a\nb\n", "a\nb\n").is_identical());
    let before = "1\n2\n3\n4\n5\n6\n7\n8\n9\n";
    let after = "1\n2\n3\n4\nfive\n6\n7\n8\n9\n";
    let single = diff(before, after);
    assert_eq!(single.hunks[0].header(), "@@ -2,7 +2,7 @@");
    assert_eq!(lines(&single.hunks[0]), " 2| 3| 4|-5|+five| 6| 7| 8");
    assert_eq!(apply(before, &single), after);
    let seq: String = (1..=30).map(|n| format!("{n}\n")).collect();
    let far = seq
        .replace("\n2\n", "\ntwo\n")
        .replace("\n25\n", "\ntwenty-five\n");
    let near = seq
        .replace("\n5\n", "\nfive\n")
        .replace("\n11\n", "\neleven\n");
    let counts = (diff(&seq, &far).hunks.len(), diff(&seq, &near).hunks.len());
    assert_eq!(counts, (2, 1));
    let o = DiffOptions::default();
    let added = diff_texts(None, Some("new.rs"), None, Some("a\nb\n"), &o);
    let del = diff_texts(Some("old.rs"), Some("old.rs"), Some("a\n"), None, &o);
    assert_eq!(added.change, FileChangeKind::Added);
    assert_eq!(added.hunks[0].header(), "@@ -0,0 +1,2 @@");
    assert_eq!(del.change, FileChangeKind::Deleted);
    assert_eq!(del.hunks[0].header(), "@@ -1 +0,0 @@");
    let eof = diff("a\nb", "a\nb\n").to_unified();
    assert!(eof.contains("-b\n\\ No newline at end of file\n+b\n"));
    let crlf = diff("a\r\nb\r\n", "a\r\nc\r\n");
    assert_eq!(lines(&crlf.hunks[0]), " a\r|-b\r|+c\r");
}

#[test]
fn budget_fallback_line_limits_and_large_scattered_edits() {
    let before: String = (0..400).map(|n| format!("old {n}\n")).collect();
    let after: String = (0..400).map(|n| format!("new {n}\n")).collect();
    let o = DiffOptions {
        max_edit_cost: 50,
        ..DiffOptions::default()
    };
    let approx = diff_opts(&before, &after, &o);
    assert!(approx.approximate && apply(&before, &approx) == after);
    let cap = DiffOptions {
        max_lines: 100,
        ..DiffOptions::default()
    };
    let big = diff_opts(&before, &after, &cap);
    assert!(big.too_large);
    assert_eq!(big.hunks, []);
    assert!(!diff_opts(&before, &format!("{before}tail\n"), &cap).too_large);
    let b: Vec<String> = (0..100_000).map(|n| format!("line {n}")).collect();
    let mut a = b.clone();
    for idx in (0..100_000).step_by(9_973) {
        a[idx] = format!("edited {idx}");
    }
    a.insert(50_000, "inserted".into());
    let (b_txt, a_txt) = (b.join("\n") + "\n", a.join("\n") + "\n");
    let res = diff(&b_txt, &a_txt);
    assert!(!res.approximate && !res.too_large && res.hunks.len() == 12);
    assert_eq!(apply(&b_txt, &res), a_txt);
}

#[test]
fn side_by_side_pairing_and_unicode_changed_spans() {
    fn cell(opt: Option<&SplitCell>) -> &str {
        opt.map_or("-", |x| x.text.as_str())
    }
    let b = "keep\nold one\nold two\nend\n";
    let rows = diff(b, "keep\nnew one\nend\nextra\n").side_by_side();
    let fmt_row = |row: &SplitRow| match row {
        SplitRow::Line { left, right } => {
            format!("{}:{}", cell(left.as_ref()), cell(right.as_ref()))
        }
        SplitRow::Hunk { .. } => panic!("one hunk"),
    };
    let pairs: Vec<_> = rows[1..].iter().map(fmt_row).collect();
    let want = "keep:keep|old one:new one|old two:-|end:end|-:extra";
    assert_eq!(pairs.join("|"), want);
    let SplitRow::Line {
        left: Some(l),
        right: Some(r),
    } = &rows[2]
    else {
        panic!()
    };
    let span = Some(TextRange { start: 0, end: 3 });
    assert_eq!((l.changed, r.changed), (span, span));
    let (lu, ru) = changed_spans("café latte", "cafe latte");
    assert_eq!(lu, Some(TextRange { start: 3, end: 5 }));
    assert_eq!(ru, Some(TextRange { start: 3, end: 4 }));
    let split = "--- a/x\n+++ b/x\n@@ -1,2 +1,2 @@\n-one\n+uno\n-two\n+dos\n";
    assert_eq!(parse_unified(split).unwrap()[0].side_by_side().len(), 3);
}

const GIT_PATCH: &str = concat!(
    "diff --git a/src/main.rs b/src/main.rs\n--- a/src/main.rs\n+++ b/src/main.rs\n@@ -1,3 +1,4 @@ fn main() {\n fn main() {\n-    println!(\"hi\");\n+    println!(\"hello\");\n+    println!(\"world\");\n }\n",
    "diff --git a/new.txt b/new.txt\nnew file mode 100644\n--- /dev/null\n+++ b/new.txt\n@@ -0,0 +1 @@\n+hello\n\\ No newline at end of file\n",
    "diff --git a/gone.txt b/gone.txt\ndeleted file mode 100644\n--- a/gone.txt\n+++ /dev/null\n@@ -1,2 +0,0 @@\n-a\n-b\n",
    "diff --git a/old name.txt b/new name.txt\nrename from old name.txt\nrename to new name.txt\n",
    "diff --git a/logo.png b/logo.png\nBinary files a/logo.png and b/logo.png differ\n",
    "diff --git \"a/caf\\303\\251.md\" \"b/caf\\303\\251.md\"\n--- \"a/caf\\303\\251.md\"\n+++ \"b/caf\\303\\251.md\"\n@@ -1 +1 @@\n-x\n+y\n",
);

#[test]
fn parses_round_trips_and_rejects_malformed_patches() {
    let files = parse_unified(GIT_PATCH).unwrap();
    let fmt_f = |f: &FileDiff| {
        let (p, c, s) = (f.display_path(), f.change, f.stats());
        format!("{p}:{c:?}:{}/{}", s.added, s.removed)
    };
    let sum: Vec<_> = files.iter().map(fmt_f).collect();
    let want = "src/main.rs:Modified:2/1|new.txt:Added:1/0|gone.txt:Deleted:0/2|new name.txt:Renamed:0/0|logo.png:Modified:0/0|café.md:Modified:1/1";
    assert_eq!(sum.join("|"), want);
    assert!(files[1].hunks[0].lines[0].missing_newline && files[4].binary);
    for patch in [
        "diff --git a/n b/n\nnew file mode 100644\n--- /dev/null\n+++ b/n\n@@ -0,0 +1 @@\n+x\n",
        "diff --git a/o b/c\ncopy from o\ncopy to c\n",
        "diff --git a/b.png b/b.png\nBinary files a/b.png and b/b.png differ\n",
    ] {
        let parsed = parse_unified(patch).unwrap();
        assert_eq!(parse_unified(&parsed[0].to_unified()).unwrap(), parsed);
    }
    let git_bin = "diff --git a/b b/b\nGIT binary patch\nliteral 5\nMcmV?d00001\n\ndiff --git a/t b/t\n--- a/t\n+++ b/t\n@@ -1 +1 @@\n-a\n+b\n";
    let bin = parse_unified(git_bin).unwrap();
    assert!(bin[0].binary && bin[1].stats().added == 1);
    let plain = "--- a.txt\t2024-01-01\n+++ b.txt\t2024-01-02\n@@ -1,3 +1,3 @@\n a\n\n-c\n+d\n";
    let h = &parse_unified(plain).unwrap()[0].hunks[0];
    assert_eq!(lines(h), " a| |-c|+d");
    for (body, expected) in [
        ("@@ -1,2 +1,2 @@\n a\n", 4),
        ("@@ -1,x +1 @@\n", 3),
        ("@@ -1,2 +1,2 @@\n a\n?b\n", 5),
        ("@@ -1 +1 @@\n-a\n+b\n+c\n", 6),
        ("@@ -1 +1 @@\n\\ No newline at end of file\n", 4),
        ("@@ -1,2 +1,1 @@\n a\n b\n", 5),
    ] {
        let p = format!("--- a/x\n+++ b/x\n{body}");
        assert_eq!(parse_unified(&p).unwrap_err().line, expected, "{body}");
    }
    let (max, last) = (u64::MAX, u64::MAX - 1);
    let over = format!("--- a/f\n+++ b/f\n@@ -{max},2 +1,2 @@\n x\n");
    let ok = format!("--- a/f\n+++ b/f\n@@ -{last} +{last} @@\n x\n");
    assert!(parse_unified(&over).is_err());
    let num = parse_unified(&ok).unwrap()[0].hunks[0].lines[0].old_number;
    assert_eq!(num, Some(last));
    assert_eq!(unquote(r#""a\tb\303\251\"""#), "a\tbé\"");
    assert_eq!(unquote(r#""\777""#), "?");
    let sp = split_git_paths("a/x b/y b/x b/y");
    assert_eq!(sp, Some(("x b/y".into(), "x b/y".into())));
    assert_eq!(split_quoted(r#""never closed"#), None);
}

proptest! {
    #![proptest_config(ProptestConfig::with_cases(200))]

    #[test]
    fn computed_diffs_apply_and_round_trip(
        before in proptest::collection::vec("[abc]{0,2}", 0..30),
        after in proptest::collection::vec("[abc]{0,2}", 0..30),
        trailing_before in any::<bool>(),
        trailing_after in any::<bool>(),
    ) {
        let join = |ls: &[String], tr: bool| if tr && !ls.is_empty() { ls.join("\n") + "\n" } else { ls.join("\n") };
        let (before, after) = (join(&before, trailing_before), join(&after, trailing_after));
        let result = diff(&before, &after);
        prop_assert!(!result.approximate);
        prop_assert_eq!(apply(&before, &result), after.as_str());
        if !result.hunks.is_empty() {
            let parsed = parse_unified(&result.to_unified()).unwrap();
            prop_assert_eq!(parsed.len(), 1);
            prop_assert_eq!(&parsed[0].hunks, &result.hunks);
        }
    }
}
