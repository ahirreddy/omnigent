//! File review comments, local review comments on pull request diffs, and the Inbox's comment side.
use super::SessionError;
use super::events::MessageSent;
use super::json::Obj;
use super::pull_request_detail::reviews::ReviewSide;
use super::requests::{
    invalid_input, malformed, malformed_detail, rejected, session_path, validate_identifier,
};
use serde_json::{Map, Value, json};
use std::collections::BTreeSet;
const ANCHOR_SEARCH_WINDOW: u64 = 200;
const HOST_OFFLINE_COMMENTS: &str = "The host for this session is offline, so the comments weren\u{2019}t sent. Try again once it reconnects.";
pub const LOCAL_REVIEW_COMMENT_LANGUAGE: &str = "local-review-comment";
const MAX_COMMENT_PAGES: usize = 200;
const ANCHOR_LOST: &str = "This server did not preserve the review location. Your draft is saved.";
client_records! {
    uniffi pub struct FileComment {
        id: String, session_id: String, path: String, body: String, is_open: bool, anchor: Option<String>,
        ?start_index: Option<u64>, ?end_index: Option<u64>, author: Option<String>, created_at: i64, updated_at_micros: u64,
    }
    [Clone, PartialEq, Eq] pub struct NewFileComment { path: String, body: String, start_index: u64, end_index: u64, anchor: Option<String> }
    [Clone, PartialEq, Eq, Default] pub struct CommentUpdate { body: Option<String>, open: Option<bool> }
    uniffi pub struct ReviewCommentAnchor {
        pr_url: String, side: ReviewSide, line: u64, start_line: Option<u64>, head_sha: String, base_sha: String,
    }
    uniffi pub struct LocalReviewComment {
        id: String, session_id: String, path: String, start_index: u64, end_index: u64, body: String,
        status: String, created_at: i64, updated_at: u64, anchor_content: Option<String>,
        author: Option<String>, anchor: ReviewCommentAnchor,
    }
}
impl_fns! {
    ReviewCommentAnchor {
        fn to_json(&self) -> Value => json!({
            "pr_url": self.pr_url, "side": self.side.wire(), "line": self.line,
            "start_line": self.start_line, "head_sha": self.head_sha, "base_sha": self.base_sha,
        });
    }
    LocalReviewComment { #[must_use] pub fn is_open(&self) -> bool => self.status == "draft"; }
}
decoders! {
    fn comment_from(obj, "a comment") -> FileComment {
        id: req_str, session_id: req_str("conversation_id"), path: req_str, body: req_str,
        is_open = obj.req_str("status")? == "draft", anchor: trimmed("anchor_content"),
        start_index: opt_u64, end_index: opt_u64, author: non_empty("created_by"),
        created_at: req_i64, updated_at_micros: u64("updated_at"),
    }
}
fns! {
    #[must_use]
    pub fn comment_inbox(comments: &[FileComment], seen_ids: &BTreeSet<String>, viewer_id: Option<&str>) -> Vec<FileComment> => {
        let mut items: Vec<_> = comments.iter()
            .filter(|c| c.is_open && !seen_ids.contains(&c.id) && c.author.as_deref().is_some_and(|a| Some(a) != viewer_id))
            .cloned().collect();
        items.sort_by(|l, r| r.created_at.cmp(&l.created_at).then(r.updated_at_micros.cmp(&l.updated_at_micros)));
        items
    };
    #[must_use] #[cfg_attr(feature = "uniffi", uniffi::export)]
    pub fn line_at_character(text: &str, offset: u64) -> Option<u64> => {
        let (mut line, mut chars) = (1_u64, text.chars());
        for _ in 0..offset { if chars.next()? == '\n' { line += 1; } }
        Some(line)
    };
    #[must_use]
    pub fn line_character_range(text: &str, line: u64) -> Option<(u64, u64)> => {
        let mut start = 0_u64;
        for (n, seg) in (1_u64..).zip(text.split('\n')) {
            let end = start + seg.chars().fold(0_u64, |c, _| c + 1);
            if n == line { return Some((start, end)); }
            start = end + 1;
        }
        None
    };
    #[must_use]
    pub fn file_comment_lines(comments: &[FileComment], path: &str, text: &str) -> Vec<(Option<u64>, FileComment)> => {
        let mut lines: Vec<_> = comments.iter().filter(|c| c.path == path).map(|c| {
            let start = if c.is_open { anchored_start(c, text) } else { c.start_index };
            let line = start.and_then(|s| line_at_character(text, s));
            let mut positioned = c.clone();
            if let (Some(s), Some(a)) = (start, &c.anchor) && (Some(s) != c.start_index || c.end_index.is_none()) {
                positioned.end_index = s.checked_add(u64::try_from(a.chars().count()).unwrap_or(u64::MAX));
            }
            positioned.start_index = start;
            (line, positioned)
        }).collect();
        lines.sort_by_key(|(line, c)| (line.is_none(), *line, c.created_at));
        lines
    };
    #[must_use]
    pub fn anchored_start(comment: &FileComment, text: &str) -> Option<u64> => {
        let (Some(anchor), Some(stored)) = (comment.anchor.as_deref(), comment.start_index) else { return comment.start_index; };
        let anchor_len = anchor.chars().fold(0_u64, |c, _| c + 1);
        let window = stored.saturating_sub(ANCHOR_SEARCH_WINDOW)..=stored.saturating_add(anchor_len).saturating_add(ANCHOR_SEARCH_WINDOW);
        let (mut first, mut nearest, mut chars, mut counted_to, mut from) = (None, None::<u64>, 0_u64, 0_usize, 0_usize);
        while let Some(found) = text.get(from..).and_then(|rest| rest.find(anchor)) {
            let byte = from + found;
            chars += text.get(counted_to..byte).map_or(0, |b| b.chars().fold(0_u64, |c, _| c + 1));
            counted_to = byte;
            first.get_or_insert(chars);
            if window.contains(&chars) && nearest.is_none_or(|best| chars.abs_diff(stored) < best.abs_diff(stored)) {
                nearest = Some(chars);
            }
            from = byte + text.get(byte..).and_then(|r| r.chars().next()).map_or(1, char::len_utf8);
        }
        nearest.or(first).or(Some(stored))
    };
    fn anchor_from(obj: Obj<'_>) -> Result<ReviewCommentAnchor, String> => {
        let side = ReviewSide::parse(obj.str("side")?.as_deref()).ok_or("`side` is not LEFT or RIGHT")?;
        let line = obj.opt_u64("line")?.filter(|l| *l > 0).ok_or("`line` is not a positive line")?;
        let start_line = obj.opt_u64("start_line")?;
        if start_line.is_some_and(|s| s == 0 || s > line) { return Err("`start_line` is not a line before `line`".to_owned()); }
        decode_obj! { obj => ReviewCommentAnchor { pr_url: req_str, = side, = line, = start_line, head_sha: req_str, base_sha: req_str } }
    };
    fn review_comment_from(value: &Value) -> Result<Option<LocalReviewComment>, String> => {
        let obj = Obj::of(value, "a comment")?;
        let Some(anchor) = obj.obj("anchor_metadata")? else { return Ok(None); };
        decode_obj! { obj => LocalReviewComment {
            id: req_str, session_id: req_str("conversation_id"), path: req_str, start_index: u64, end_index: u64,
            body: req_str, status: req_str, created_at: req_i64, updated_at: u64, anchor_content: str,
            author: non_empty("created_by"), anchor = anchor_from(anchor)?,
        }}.map(Some)
    };
    fn snapshot(c: &LocalReviewComment) -> String => {
        let a = &c.anchor;
        let fields = |ind: &str, rows: &[(&str, Value)]| rows.iter().map(|(k, v)| format!("{ind}\"{k}\": {v}")).collect::<Vec<_>>().join(",\n");
        let body = fields("  ", &[
            ("id", json!(c.id)), ("conversation_id", json!(c.session_id)), ("path", json!(c.path)),
            ("start_index", json!(c.start_index)), ("end_index", json!(c.end_index)), ("body", json!(c.body)),
            ("status", json!(c.status)), ("created_at", json!(c.created_at)), ("updated_at", json!(c.updated_at)),
            ("anchor_content", json!(c.anchor_content)), ("created_by", json!(c.author)),
        ]);
        let anchor = fields("    ", &[
            ("pr_url", json!(a.pr_url)), ("side", json!(a.side.wire())), ("line", json!(a.line)),
            ("start_line", json!(a.start_line)), ("head_sha", json!(a.head_sha)), ("base_sha", json!(a.base_sha)),
        ]);
        format!("{{\n{body},\n  \"anchor_metadata\": {{\n{anchor}\n  }}\n}}")
    };
    #[must_use] #[cfg_attr(feature = "uniffi", uniffi::export)]
    pub fn format_local_review_comments(comments: &[LocalReviewComment], include_instruction: bool) -> String => {
        let mut parts: Vec<String> = include_instruction.then(|| "Please address these local review comments:".to_owned()).into_iter().collect();
        for c in comments {
            let body = snapshot(c).replace("[Attached", "\\u005bAttached");
            parts.push(format!("```{LOCAL_REVIEW_COMMENT_LANGUAGE}\n{body}\n```"));
        }
        parts.join("\n\n")
    };
}
client_methods! {
    pub async fn session_comments(&self, session_id: &str) -> Vec<FileComment> =>
        self.get_decoded(&session_path(session_id, "/comments")?, &[], |v| v.as_array().ok_or_else(|| "not a list".to_owned())?.iter().map(comment_from).collect()).await;
    pub async fn add_session_comment(&self, session_id: &str, c: &NewFileComment) -> FileComment => {
        let path = session_path(session_id, "/comments")?;
        if c.body.trim().is_empty() || c.path.is_empty() { return Err(invalid_input("Write a comment first.")); }
        if c.end_index < c.start_index { return Err(invalid_input("The commented range is invalid.")); }
        let body = json!({"path": c.path, "body": c.body.trim(), "start_index": c.start_index, "end_index": c.end_index, "anchor_content": c.anchor});
        self.write_decoded("POST", &path, &body, comment_from).await
    };
    pub async fn update_session_comment(&self, session_id: &str, comment_id: &str, update: &CommentUpdate) -> FileComment => {
        let path = session_path(session_id, &format!("/comments/{comment_id}"))?;
        validate_identifier(comment_id)?;
        let mut body = Map::new();
        if let Some(text) = &update.body {
            if text.trim().is_empty() { return Err(invalid_input("Write a comment first.")); }
            body.insert("body".into(), json!(text.trim()));
        }
        if let Some(open) = update.open { body.insert("status".into(), json!(if open { "draft" } else { "addressed" })); }
        if body.is_empty() { return Err(invalid_input("Nothing to change.")); }
        self.write_decoded("PATCH", &path, &Value::Object(body), comment_from).await
    };
    pub async fn delete_session_comment(&self, session_id: &str, comment_id: &str) -> () => {
        let path = session_path(session_id, &format!("/comments/{comment_id}"))?;
        validate_identifier(comment_id)?;
        self.delete(&path).await
    };
    pub async fn send_comments_to_agent(&self, session_id: &str, comment_ids: &[String]) -> MessageSent => {
        let path = session_path(session_id, "/comments/send")?;
        if comment_ids.is_empty() { return Err(invalid_input("There are no open comments to send.")); }
        for id in comment_ids { validate_identifier(id)?; }
        let value = self.write_json("POST", &path, &json!({"comment_ids": comment_ids})).await?;
        let message = value.get("formatted_message").and_then(Value::as_str)
            .ok_or_else(|| malformed_detail(format!("{path}: `formatted_message` is not a string")))?.to_owned();
        let error = match self.send_reply(session_id, &message).await { Ok(sent) => return Ok(sent), Err(e) => e };
        let reopen = CommentUpdate { body: None, open: Some(true) };
        for id in comment_ids { if self.update_session_comment(session_id, id, &reopen).await.is_err() { break; } }
        Err(match error { SessionError::HostOffline { .. } => SessionError::HostOffline { message: HOST_OFFLINE_COMMENTS.to_owned() }, other => other })
    };
    pub async fn session_review_comments(&self, session_id: &str) -> Vec<LocalReviewComment> => {
        let mut comments = dispatch!(self, self.review_comment_pages(session_id).await)?;
        comments.sort_by(|l, r| l.created_at.cmp(&r.created_at).then_with(|| l.id.cmp(&r.id)));
        Ok(comments)
    };
    async fn review_comment_pages(&self, session_id: &str) -> Vec<LocalReviewComment> => {
        let path = session_path(session_id, "/comments")?;
        let err = malformed(&path);
        let (mut comments, mut cursor) = (Vec::new(), None::<String>);
        for _ in 0..MAX_COMMENT_PAGES {
            let mut query = vec![("include_pr_comments", "true".to_owned()), ("limit", "100".to_owned())];
            if let Some(after) = &cursor { query.push(("after", after.clone())); }
            let value = self.get_json(&path, &query).await?;
            if value.is_array() { return Ok(comments); }
            let obj = Obj::of(&value, "the page").map_err(&err)?;
            comments.extend(obj.list("comments", review_comment_from).map_err(&err)?.into_iter().flatten());
            let next = obj.str("next_cursor").map_err(&err)?;
            if next.is_none() { return Ok(comments); }
            if next == cursor { return Err(SessionError::InvalidPagination); }
            cursor = next;
        }
        Err(SessionError::InvalidPagination)
    };
    pub async fn add_review_comment(&self, session_id: &str, path: &str, body: &str, anchor: &ReviewCommentAnchor) -> LocalReviewComment => {
        let route = session_path(session_id, "/comments")?;
        if body.trim().is_empty() || path.is_empty() { return Err(invalid_input("Write a comment first.")); }
        let request = json!({"path": path, "body": body, "start_index": 0, "end_index": 0, "anchor_metadata": anchor.to_json()});
        let value = dispatch!(self, self.write_json("POST", &route, &request).await)?;
        if let Some(c) = review_comment_from(&value).ok().flatten().filter(|c| c.session_id == session_id && c.path == path && c.anchor == *anchor) {
            return Ok(c);
        }
        let removed = match value.get("id").and_then(Value::as_str) {
            Some(id) => self.delete_session_comment(session_id, id).await,
            None => Err(malformed_detail(format!("{route}: the comment has no id"))),
        };
        let suffix = match removed {
            Ok(()) | Err(SessionError::Rejected { status: 404, .. }) => "Update the server before retrying.",
            Err(_) => "A comment may remain in Files; remove it before retrying.",
        };
        Err(rejected(422, format!("{ANCHOR_LOST} {suffix}")))
    };
}
#[cfg(test)]
#[path = "comments_review_tests.rs"]
mod review_tests;
#[cfg(test)]
mod tests {
    use super::super::test_support::prelude::*;
    use super::*;
    const COMMENTS: &str = r#"[{"id":"c1","conversation_id":"s1","path":"a.rs","start_index":0,"end_index":3,"body":"old","status":"draft","created_at":10,"updated_at":10000000,"anchor_content":"fn ","created_by":"bob@x"},{"id":"c2","conversation_id":"s1","path":"a.rs","start_index":0,"end_index":3,"body":"new","status":"draft","created_at":20,"updated_at":20000001,"anchor_content":null,"created_by":"bob@x"},{"id":"c3","conversation_id":"s1","path":"b.rs","start_index":0,"end_index":1,"body":"done","status":"addressed","created_at":30,"updated_at":30000000,"created_by":"bob@x"},{"id":"c4","conversation_id":"s1","path":"b.rs","start_index":0,"end_index":1,"body":"mine","status":"draft","created_at":40,"updated_at":40000000,"created_by":"me@x"},{"id":"c5","conversation_id":"s1","path":"b.rs","start_index":0,"end_index":1,"body":"anon","status":"draft","created_at":50,"updated_at":50000000,"created_by":null},{"id":"c6","conversation_id":"s1","path":"b.rs","start_index":0,"end_index":1,"body":"same","status":"draft","created_at":20,"updated_at":20000009,"created_by":"carol@x"}]"#;
    fn comment_at(start: u64, anchor: Option<&str>) -> FileComment {
        FileComment {
            id: "c".into(),
            session_id: "s1".into(),
            path: "a.rs".into(),
            body: "b".into(),
            is_open: true,
            anchor: anchor.map(str::to_owned),
            start_index: Some(start),
            end_index: None,
            author: None,
            created_at: 1,
            updated_at_micros: 1,
        }
    }
    #[test]
    fn line_ranges_anchors_and_inbox() {
        for_cases! { (text, line, want) in { ("ab\ncd\n", 1, Some((0, 2))); ("é\nñx", 2, Some((2, 4))); ("", 1, Some((0, 0))); ("ab\ncd", 3, None); ("ab", 0, None); } { assert_eq!(line_character_range(text, line), want); }}
        for_cases! { (text, ch, want) in { ("a\nb\nc", 2, Some(2)); ("é\nñ\nc", 4, Some(3)); ("ab", 3, None); } { assert_eq!(line_at_character(text, ch), want); }}
        let (text, far) = (
            format!("x = 1\n{}x = 1\n", "y\n".repeat(150)),
            format!("{}aaa", "z".repeat(900)),
        );
        for_cases! { (start, anchor, src, want) in {
            (2, Some("cd"), "é\nabcd", Some(4)); (306, Some("x = 1"), text.as_str(), Some(306));
            (3, Some("gone"), "abcd", Some(3)); (u64::MAX, Some("cd"), "abcd", Some(2)); (0, Some("aa"), far.as_str(), Some(900));
        } { assert_eq!(anchored_start(&comment_at(start, anchor), src), want); }}
        let t = RouteTransport::local();
        t.ok("/v1/sessions/s1/comments", COMMENTS).ok("/v1/sessions", r#"{"data":[{"id":"a","status":"idle","created_at":1,"comments_count":3},{"id":"b","status":"idle","created_at":1}],"has_more":false}"#);
        let c = connected(t);
        let (all, sess) = (
            run(c.session_comments("s1")).unwrap(),
            run(c.sessions()).unwrap(),
        );
        let inb: Vec<_> = comment_inbox(&all, &BTreeSet::from(["c1".into()]), Some("me@x"))
            .into_iter()
            .map(|x| x.id)
            .collect();
        let (mut moved, mut unanchored) = (comment_at(0, Some("é🙂")), comment_at(4, None));
        (moved.end_index, unanchored.end_index) = (Some(2), Some(7));
        let mut sent = moved.clone();
        sent.is_open = false;
        let pos: Vec<_> = file_comment_lines(
            &[moved, unanchored, sent, comment_at(0, Some("é🙂"))],
            "a.rs",
            "x\r\né🙂xyz",
        )
        .into_iter()
        .map(|(l, x)| (l, x.start_index, x.end_index))
        .collect();
        eqs! {
            (inb, comment_inbox(&all, &BTreeSet::new(), None).len(), sess[0].comments_count, sess[1].comments_count) => (vec!["c6".into(), "c2".into()], 4, 3, 0);
            pos => [(Some(1), Some(0), Some(2)), (Some(2), Some(3), Some(5)), (Some(2), Some(4), Some(7)), (Some(2), Some(3), Some(5))];
        }
        chk! { run(c.session_comments("a/b")) => Err(SessionError::InvalidIdentifier { .. }); }
    }
    #[test]
    fn comment_crud_and_malformed() {
        use SessionError as E;
        let wt = RouteTransport::local();
        wt.ok("/v1/sessions/s1/comments", r#"{"id":"c9","conversation_id":"s1","path":"a.rs","start_index":3,"end_index":5,"body":"why?","status":"draft","created_at":10,"updated_at":10,"anchor_content":"cd","created_by":null}"#)
          .ok("/v1/sessions/s1/comments/c1", r#"{"id":"c1","conversation_id":"s1","path":"a.rs","start_index":0,"end_index":1,"body":"new","status":"addressed","created_at":1,"updated_at":2}"#);
        let c = connected(wt);
        let draft = NewFileComment {
            path: "a.rs".into(),
            body: " why? ".into(),
            start_index: 3,
            end_index: 5,
            anchor: Some("cd".into()),
        };
        let (mut blank, mut rev) = (draft.clone(), draft.clone());
        (blank.body, rev.start_index) = ("  ".into(), 6);
        let (upd, reopen) = (
            CommentUpdate {
                body: Some(" new ".into()),
                open: Some(false),
            },
            CommentUpdate {
                body: None,
                open: Some(true),
            },
        );
        let added = run(c.add_session_comment("s1", &draft)).unwrap().id;
        let closed = !run(c.update_session_comment("s1", "c1", &upd))
            .unwrap()
            .is_open;
        run(c.update_session_comment("s1", "c1", &reopen)).unwrap();
        run(c.delete_session_comment("s1", "c1")).unwrap();
        let w = c.transport().writes();
        let mt = RouteTransport::local();
        for p in [
            "/v1/sessions/conv_a/comments",
            "/v1/sessions/conv_a/comments/c1",
            "/v1/sessions/conv_a/comments/send",
        ] {
            mt.ok(p, r#"{"id":5,"formatted_message":5}"#);
        }
        let mc = connected(mt);
        assert!(closed);
        eqs! { (added.as_str(), w[1].method.as_str(), w[3].method.as_str(), body_json(&w[1])) => ("c9", "PATCH", "DELETE", json!({"body": "new", "status": "addressed"})); }
        chk! {
            run(c.add_session_comment("s1", &blank)) => Err(E::InvalidInput { .. });
            run(c.add_session_comment("s1", &rev)) => Err(E::InvalidInput { .. });
            run(c.update_session_comment("s1", "c1", &CommentUpdate::default())) => Err(E::InvalidInput { .. });
            run(c.delete_session_comment("s1", "a/b")) => Err(E::InvalidIdentifier { .. });
            run(mc.add_session_comment("conv_a", &draft)) => Err(E::MalformedResponse { .. });
            run(mc.update_session_comment("conv_a", "c1", &reopen)) => Err(E::MalformedResponse { .. });
            run(mc.send_comments_to_agent("conv_a", &["c1".into()])) => Err(E::MalformedResponse { .. });
        }
    }
    #[test]
    fn comment_send_and_rollback() {
        use SessionError as E;
        let (send_p, ev_p) = (
            "/v1/sessions/conv_a/comments/send",
            "/v1/sessions/conv_a/events",
        );
        let t = RouteTransport::local();
        t.ok(
            send_p,
            r#"{"formatted_message":"Please:\n- a.rs:1","sent_comment_ids":["c1","c2"]}"#,
        )
        .ok(ev_p, r#"{"queued":true}"#);
        let (sc, ids) = (connected(t), ["c1".to_owned(), "c2".to_owned()]);
        run(sc.send_comments_to_agent("conv_a", &ids)).unwrap();
        let mk = |ev: Reply, patch: Reply| {
            let ft = RouteTransport::local();
            ft.ok(
                send_p,
                r#"{"formatted_message":"m","sent_comment_ids":["c1"]}"#,
            )
            .respond(None, ev_p, None, ev)
            .respond(None, "/v1/sessions/conv_a/comments/c1", None, patch);
            connected(ft)
        };
        let draft_rep = Reply::json(
            200,
            r#"{"id":"c1","conversation_id":"conv_a","path":"a.rs","body":"b","status":"draft","created_at":1}"#,
        );
        let (r1, r2, r3) = (
            mk(Reply::json(400, r#"{"detail":"no"}"#), draft_rep.clone()),
            mk(
                Reply::json(400, r#"{"detail":"no"}"#),
                Reply::json(500, "{}"),
            ),
            mk(
                Reply::json(503, r#"{"error":{"code":"host_offline","message":"Off"}}"#),
                draft_rep,
            ),
        );
        assert!(run(r1.send_comments_to_agent("conv_a", &ids[..1])).is_err());
        chk! {
            run(sc.send_comments_to_agent("conv_a", &[])) => Err(E::InvalidInput { .. });
            run(r2.send_comments_to_agent("conv_a", &ids)) => Err(E::Rejected { .. });
            run(r3.send_comments_to_agent("conv_a", &ids[..1])) => Err(E::HostOffline { message }) if message == HOST_OFFLINE_COMMENTS;
        }
        eqs! {
            lines_after_connect(&sc) => [format!("POST {send_p}"), format!("POST {ev_p}")];
            body_json(r1.transport().writes().last().unwrap()) => json!({"status": "draft"});
            r2.transport().writes().iter().filter(|x| x.method == "PATCH").count() => 1;
        }
    }
}
