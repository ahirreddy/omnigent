//! Diff engine, Myers budget fallback, side-by-side pairing, and unified patch parser tests.

#![allow(clippy::too_many_lines, reason = "consolidated test cases")]
#![allow(
    clippy::format_collect,
    reason = "test inputs are built line by line for readability"
)]

use super::*;
use crate::testing::{asserts, eqs, for_cases};
use proptest::prelude::*;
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
    hunk.lines
        .iter()
        .map(|l| format!("{}{}", ch(l.kind), l.text))
        .collect::<Vec<_>>()
        .join("|")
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
fn hunks_budget_limits_and_side_by_side() {
    let (before, after) = (
        "1\n2\n3\n4\n5\n6\n7\n8\n9\n",
        "1\n2\n3\n4\nfive\n6\n7\n8\n9\n",
    );
    let single = diff(before, after);
    let seq: String = (1..=30).map(|n| format!("{n}\n")).collect();
    let far = seq
        .replace("\n2\n", "\ntwo\n")
        .replace("\n25\n", "\ntwenty-five\n");
    let near = seq
        .replace("\n5\n", "\nfive\n")
        .replace("\n11\n", "\neleven\n");
    let o = DiffOptions::default();
    let added = diff_texts(None, Some("new.rs"), None, Some("a\nb\n"), &o);
    let del = diff_texts(Some("old.rs"), Some("old.rs"), Some("a\n"), None, &o);
    let (big_b, big_a): (String, String) = (
        (0..400).map(|n| format!("old {n}\n")).collect(),
        (0..400).map(|n| format!("new {n}\n")).collect(),
    );
    let approx = diff_opts(
        &big_b,
        &big_a,
        &DiffOptions {
            max_edit_cost: 50,
            ..o
        },
    );
    let b: Vec<String> = (0..100_000).map(|n| format!("line {n}")).collect();
    let mut a = b.clone();
    for idx in (0..100_000).step_by(9_973) {
        a[idx] = format!("edited {idx}");
    }
    let (b_txt, a_txt) = (b.join("\n") + "\n", a.join("\n") + "\n");
    let res = diff(&b_txt, &a_txt);
    let rows = diff(
        "keep\nold one\nold two\nend\n",
        "keep\nnew one\nend\nextra\n",
    )
    .side_by_side();
    let pairs: Vec<_> = rows[1..]
        .iter()
        .map(|row| match row {
            SplitRow::Line { left, right } => format!(
                "{}:{}",
                left.as_ref().map_or("-", |x| x.text.as_str()),
                right.as_ref().map_or("-", |x| x.text.as_str())
            ),
            SplitRow::Hunk { .. } => panic!(),
        })
        .collect();
    asserts! {
        diff("a\nb\n", "a\nb\n").is_identical(); diff("a\nb", "a\nb\n").to_unified().contains("\\ No newline at end of file\n");
        approx.approximate; diff_opts(&big_b, &big_a, &DiffOptions { max_lines: 100, ..o }).too_large;
        !res.approximate; !res.too_large;
    }
    eqs! {
        (single.hunks[0].header().as_str(), lines(&single.hunks[0]).as_str(), apply(before, &single).as_str()) => ("@@ -2,7 +2,7 @@", " 2| 3| 4|-5|+five| 6| 7| 8", after);
        (diff(&seq, &far).hunks.len(), diff(&seq, &near).hunks.len(), added.change, del.change) => (2, 1, FileChangeKind::Added, FileChangeKind::Deleted);
        (lines(&diff("a\r\nb\r\n", "a\r\nc\r\n").hunks[0]).as_str(), apply(&big_b, &approx).as_str(), apply(&b_txt, &res).as_str()) => (" a\r|-b\r|+c\r", big_a.as_str(), a_txt.as_str());
        pairs.join("|") => "keep:keep|old one:new one|old two:-|end:end|-:extra";
        changed_spans("café latte", "cafe latte") => (Some(TextRange { start: 3, end: 5 }), Some(TextRange { start: 3, end: 4 }));
    }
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
    let sum: Vec<_> = files
        .iter()
        .map(|f| {
            format!(
                "{}:{:?}:{}/{}",
                f.display_path(),
                f.change,
                f.stats().added,
                f.stats().removed
            )
        })
        .collect();
    let parsed = parse_unified(
        "diff --git a/n b/n\nnew file mode 100644\n--- /dev/null\n+++ b/n\n@@ -0,0 +1 @@\n+x\n",
    )
    .unwrap();
    let bin = parse_unified("diff --git a/b b/b\nGIT binary patch\nliteral 5\nMcmV?d00001\n\ndiff --git a/t b/t\n--- a/t\n+++ b/t\n@@ -1 +1 @@\n-a\n+b\n").unwrap();
    for_cases! { (body, expected) in {
        ("@@ -1,2 +1,2 @@\n a\n", 4); ("@@ -1,x +1 @@\n", 3);
        ("@@ -1,2 +1,2 @@\n a\n?b\n", 5); ("@@ -1 +1 @@\n-a\n+b\n+c\n", 6);
    } { assert_eq!(parse_unified(&format!("--- a/x\n+++ b/x\n{body}")).unwrap_err().line, expected, "{body}"); }}
    asserts! { files[1].hunks[0].lines[0].missing_newline; files[4].binary; bin[0].binary; parse_unified(&format!("--- a/f\n+++ b/f\n@@ -{},2 +1,2 @@\n x\n", u64::MAX)).is_err(); }
    eqs! {
        sum.join("|") => "src/main.rs:Modified:2/1|new.txt:Added:1/0|gone.txt:Deleted:0/2|new name.txt:Renamed:0/0|logo.png:Modified:0/0|café.md:Modified:1/1";
        parse_unified(&parsed[0].to_unified()).unwrap() => parsed;
        (bin[1].stats().added, split_git_paths("a/x b/y b/x b/y")) => (1, Some(("x b/y".into(), "x b/y".into())));
    }
}
proptest! {
    #![proptest_config(ProptestConfig::with_cases(200))]
    #[test]
    fn computed_diffs_apply_and_round_trip(
        before in proptest::collection::vec("[abc]{0,2}", 0..30),
        after in proptest::collection::vec("[abc]{0,2}", 0..30),
        trailing_before in any::<bool>(), trailing_after in any::<bool>(),
    ) {
        let join = |ls: &[String], tr: bool| if tr && !ls.is_empty() { ls.join("\n") + "\n" } else { ls.join("\n") };
        let (before, after) = (join(&before, trailing_before), join(&after, trailing_after));
        let result = diff(&before, &after);
        prop_assert!(!result.approximate);
        prop_assert_eq!(apply(&before, &result), after.as_str());
        if !result.hunks.is_empty() {
            let parsed = parse_unified(&result.to_unified()).unwrap();
            prop_assert_eq!((parsed.len(), &parsed[0].hunks), (1, &result.hunks));
        }
    }
}
