//! Diff engine, Myers budget fallback, side-by-side pairing, and unified patch parser tests.

#![allow(
    clippy::format_collect,
    reason = "test inputs are built line by line for readability"
)]

use proptest::prelude::*;

use super::*;

fn diff(before: &str, after: &str) -> FileDiff {
    diff_texts(
        Some("f.txt"),
        Some("f.txt"),
        Some(before),
        Some(after),
        &DiffOptions::default(),
    )
}

fn lines(hunk: &DiffHunk) -> Vec<String> {
    hunk.lines
        .iter()
        .map(|line| {
            let mark = match line.kind {
                DiffLineKind::Context => ' ',
                DiffLineKind::Added => '+',
                DiffLineKind::Removed => '-',
            };
            format!("{mark}{}", line.text)
        })
        .collect()
}

fn apply(before: &str, diff: &FileDiff) -> String {
    let old: Vec<(&str, bool)> = split_lines(before);
    let mut out: Vec<(String, bool)> = Vec::new();
    let mut next = 0_usize;
    for hunk in &diff.hunks {
        let first_old = hunk
            .lines
            .iter()
            .find_map(|line| line.old_number)
            .map_or_else(
                || usize::try_from(hunk.old_start).unwrap(),
                |n| usize::try_from(n).unwrap() - 1,
            );
        for (text, missing) in &old[next..first_old] {
            out.push(((*text).to_owned(), *missing));
        }
        next = first_old;
        for line in &hunk.lines {
            match line.kind {
                DiffLineKind::Context => {
                    out.push((line.text.clone(), line.missing_newline));
                    next += 1;
                }
                DiffLineKind::Removed => next += 1,
                DiffLineKind::Added => out.push((line.text.clone(), line.missing_newline)),
            }
        }
    }
    for (text, missing) in &old[next..] {
        out.push(((*text).to_owned(), *missing));
    }
    out.iter()
        .map(|(text, missing)| {
            if *missing {
                text.clone()
            } else {
                format!("{text}\n")
            }
        })
        .collect()
}

#[test]
fn context_hunk_merging_added_deleted_missing_newline_and_crlf() {
    assert!(diff("a\nb\n", "a\nb\n").is_identical());

    let before = "1\n2\n3\n4\n5\n6\n7\n8\n9\n";
    let after = "1\n2\n3\n4\nfive\n6\n7\n8\n9\n";
    let single = diff(before, after);
    assert_eq!(single.hunks[0].header(), "@@ -2,7 +2,7 @@");
    assert_eq!(
        lines(&single.hunks[0]),
        [" 2", " 3", " 4", "-5", "+five", " 6", " 7", " 8"]
    );
    assert_eq!(apply(before, &single), after);

    let seq: String = (1..=30).map(|n| format!("{n}\n")).collect();
    let far = seq
        .replace("\n2\n", "\ntwo\n")
        .replace("\n25\n", "\ntwenty-five\n");
    assert_eq!(diff(&seq, &far).hunks.len(), 2);
    let near = seq
        .replace("\n5\n", "\nfive\n")
        .replace("\n11\n", "\neleven\n");
    assert_eq!(diff(&seq, &near).hunks.len(), 1);

    let added = diff_texts(
        None,
        Some("new.rs"),
        None,
        Some("a\nb\n"),
        &DiffOptions::default(),
    );
    assert_eq!(
        (added.change, added.hunks[0].header()),
        (FileChangeKind::Added, "@@ -0,0 +1,2 @@".into())
    );
    let deleted = diff_texts(
        Some("old.rs"),
        Some("old.rs"),
        Some("a\n"),
        None,
        &DiffOptions::default(),
    );
    assert_eq!(
        (deleted.change, deleted.hunks[0].header()),
        (FileChangeKind::Deleted, "@@ -1 +0,0 @@".into())
    );

    let eof = diff("a\nb", "a\nb\n");
    assert!(
        eof.to_unified()
            .contains("-b\n\\ No newline at end of file\n+b\n")
    );
    assert_eq!(
        lines(&diff("a\r\nb\r\n", "a\r\nc\r\n").hunks[0]),
        [" a\r", "-b\r", "+c\r"]
    );
}

#[test]
fn budget_fallback_line_limits_and_large_scattered_edits() {
    let before: String = (0..400).map(|n| format!("old {n}\n")).collect();
    let after: String = (0..400).map(|n| format!("new {n}\n")).collect();
    let approx = diff_texts(
        Some("f"),
        Some("f"),
        Some(&before),
        Some(&after),
        &DiffOptions {
            max_edit_cost: 50,
            ..DiffOptions::default()
        },
    );
    assert!(approx.approximate && apply(&before, &approx) == after);

    let capped = DiffOptions {
        max_lines: 100,
        ..DiffOptions::default()
    };
    let too_large = diff_texts(Some("f"), Some("f"), Some(&before), Some(&after), &capped);
    assert!(too_large.too_large && too_large.hunks.is_empty());
    let mut edited = before.clone();
    edited.push_str("tail\n");
    assert!(!diff_texts(Some("f"), Some("f"), Some(&before), Some(&edited), &capped).too_large);

    let big_before: Vec<String> = (0..100_000).map(|n| format!("line {n}")).collect();
    let mut big_after = big_before.clone();
    for idx in (0..100_000).step_by(9_973) {
        big_after[idx] = format!("edited {idx}");
    }
    big_after.insert(50_000, "inserted".to_owned());
    let big_before = big_before.join("\n") + "\n";
    let big_after = big_after.join("\n") + "\n";
    let res = diff(&big_before, &big_after);
    assert!(!res.approximate && !res.too_large && res.hunks.len() == 12);
    assert_eq!(apply(&big_before, &res), big_after);
}

#[test]
fn side_by_side_pairing_and_unicode_changed_spans() {
    let result = diff(
        "keep\nold one\nold two\nend\n",
        "keep\nnew one\nend\nextra\n",
    );
    let rows = result.side_by_side();
    let pairs: Vec<(Option<&str>, Option<&str>)> = rows[1..]
        .iter()
        .map(|row| match row {
            SplitRow::Line { left, right } => (
                left.as_ref().map(|c| c.text.as_str()),
                right.as_ref().map(|c| c.text.as_str()),
            ),
            SplitRow::Hunk { .. } => panic!("one hunk"),
        })
        .collect();
    assert_eq!(
        pairs,
        [
            (Some("keep"), Some("keep")),
            (Some("old one"), Some("new one")),
            (Some("old two"), None),
            (Some("end"), Some("end")),
            (None, Some("extra")),
        ]
    );
    let SplitRow::Line {
        left: Some(left),
        right: Some(right),
    } = &rows[2]
    else {
        panic!()
    };
    assert_eq!(
        (left.changed, right.changed),
        (
            Some(TextRange { start: 0, end: 3 }),
            Some(TextRange { start: 0, end: 3 })
        )
    );
    assert_eq!(
        changed_spans("café latte", "cafe latte"),
        (
            Some(TextRange { start: 3, end: 5 }),
            Some(TextRange { start: 3, end: 4 })
        )
    );

    let split_patch = "--- a/x\n+++ b/x\n@@ -1,2 +1,2 @@\n-one\n+uno\n-two\n+dos\n";
    assert_eq!(
        parse_unified(split_patch).unwrap()[0].side_by_side().len(),
        3
    );
}

const GIT_PATCH: &str = "diff --git a/src/main.rs b/src/main.rs
--- a/src/main.rs
+++ b/src/main.rs
@@ -1,3 +1,4 @@ fn main() {
 fn main() {
-    println!(\"hi\");
+    println!(\"hello\");
+    println!(\"world\");
 }
diff --git a/new.txt b/new.txt
new file mode 100644
--- /dev/null
+++ b/new.txt
@@ -0,0 +1 @@
+hello
\\ No newline at end of file
diff --git a/gone.txt b/gone.txt
deleted file mode 100644
--- a/gone.txt
+++ /dev/null
@@ -1,2 +0,0 @@
-a
-b
diff --git a/old name.txt b/new name.txt
rename from old name.txt
rename to new name.txt
diff --git a/logo.png b/logo.png
Binary files a/logo.png and b/logo.png differ
diff --git \"a/caf\\303\\251.md\" \"b/caf\\303\\251.md\"
--- \"a/caf\\303\\251.md\"
+++ \"b/caf\\303\\251.md\"
@@ -1 +1 @@
-x
+y
";

#[test]
fn parses_and_round_trips_git_binary_rename_copy_and_plain_patches() {
    let files = parse_unified(GIT_PATCH).unwrap();
    let summary: Vec<_> = files
        .iter()
        .map(|f| {
            (
                f.display_path(),
                f.change,
                f.stats().added,
                f.stats().removed,
            )
        })
        .collect();
    assert_eq!(
        summary,
        [
            ("src/main.rs", FileChangeKind::Modified, 2, 1),
            ("new.txt", FileChangeKind::Added, 1, 0),
            ("gone.txt", FileChangeKind::Deleted, 0, 2),
            ("new name.txt", FileChangeKind::Renamed, 0, 0),
            ("logo.png", FileChangeKind::Modified, 0, 0),
            ("café.md", FileChangeKind::Modified, 1, 1),
        ]
    );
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
    let bin_files = parse_unified(git_bin).unwrap();
    assert!(bin_files[0].binary && bin_files[1].stats().added == 1);

    let plain = "--- a.txt\t2024-01-01\n+++ b.txt\t2024-01-02\n@@ -1,3 +1,3 @@\n a\n\n-c\n+d\n";
    assert_eq!(
        lines(&parse_unified(plain).unwrap()[0].hunks[0]),
        [" a", " ", "-c", "+d"]
    );
}

#[test]
fn malformed_patches_hunk_overflows_and_quoted_paths() {
    for (patch, expected_line) in [
        ("--- a/x\n+++ b/x\n@@ -1,2 +1,2 @@\n a\n", 4),
        ("--- a/x\n+++ b/x\n@@ -1,x +1 @@\n", 3),
        ("--- a/x\n+++ b/x\n@@ -1,2 +1,2 @@\n a\n?b\n", 5),
        ("--- a/x\n+++ b/x\n@@ -1 +1 @@\n-a\n+b\n+c\n", 6),
        (
            "--- a/x\n+++ b/x\n@@ -1 +1 @@\n\\ No newline at end of file\n",
            4,
        ),
        ("--- a/x\n+++ b/x\n@@ -1,2 +1,1 @@\n a\n b\n", 5),
    ] {
        assert_eq!(
            parse_unified(patch).unwrap_err().line,
            expected_line,
            "{patch}"
        );
    }

    let max = u64::MAX;
    assert!(parse_unified(&format!("--- a/f\n+++ b/f\n@@ -{max},2 +1,2 @@\n x\n")).is_err());
    let last = max - 1;
    assert_eq!(
        parse_unified(&format!("--- a/f\n+++ b/f\n@@ -{last} +{last} @@\n x\n")).unwrap()[0].hunks
            [0]
        .lines[0]
            .old_number,
        Some(last)
    );

    assert_eq!(unquote(r#""a\tb\303\251\"""#), "a\tbé\"");
    assert_eq!(unquote(r#""\777""#), "?");
    assert_eq!(
        split_git_paths("a/x b/y b/x b/y"),
        Some(("x b/y".into(), "x b/y".into()))
    );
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
        let join = |lines: &[String], trailing: bool| {
            let mut text = lines.join("\n");
            if trailing && !lines.is_empty() {
                text.push('\n');
            }
            text
        };
        let before = join(&before, trailing_before);
        let after = join(&after, trailing_after);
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
