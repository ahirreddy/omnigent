//! File review comments and the Inbox's comment feed.

use std::collections::BTreeSet;

use super::requests::session_path;

client_records! {
    uniffi pub struct FileComment {
        id: String, session_id: String, path: String, body: String, is_open: bool, anchor: Option<String>,
        ?start_index: Option<u64>, ?end_index: Option<u64>, author: Option<String>, created_at: i64, updated_at_micros: u64,
    }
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
}
client_methods! {
    pub async fn session_comments(&self, session_id: &str) -> Vec<FileComment> =>
        self.get_decoded(&session_path(session_id, "/comments")?, &[], |v| v.as_array().ok_or_else(|| "not a list".to_owned())?.iter().map(comment_from).collect()).await;
}

#[cfg(test)]
mod tests {
    use super::super::test_support::prelude::*;
    use super::*;

    const COMMENTS: &str = r#"[{"id":"c1","conversation_id":"s1","path":"a.rs","start_index":0,"end_index":3,"body":"old","status":"draft","created_at":10,"updated_at":10000000,"anchor_content":"fn ","created_by":"bob@x"},{"id":"c2","conversation_id":"s1","path":"a.rs","start_index":0,"end_index":3,"body":"new","status":"draft","created_at":20,"updated_at":20000001,"anchor_content":null,"created_by":"bob@x"},{"id":"c3","conversation_id":"s1","path":"b.rs","start_index":0,"end_index":1,"body":"done","status":"addressed","created_at":30,"updated_at":30000000,"created_by":"bob@x"},{"id":"c4","conversation_id":"s1","path":"b.rs","start_index":0,"end_index":1,"body":"mine","status":"draft","created_at":40,"updated_at":40000000,"created_by":"me@x"},{"id":"c5","conversation_id":"s1","path":"b.rs","start_index":0,"end_index":1,"body":"anon","status":"draft","created_at":50,"updated_at":50000000,"created_by":null},{"id":"c6","conversation_id":"s1","path":"b.rs","start_index":0,"end_index":1,"body":"same","status":"draft","created_at":20,"updated_at":20000009,"created_by":"carol@x"}]"#;

    #[test]
    fn session_comments_and_inbox_filtering() {
        let t = RouteTransport::local();
        t.ok("/v1/sessions/s1/comments", COMMENTS).ok("/v1/sessions", r#"{"data":[{"id":"a","status":"idle","created_at":1,"comments_count":3},{"id":"b","status":"idle","created_at":1}],"has_more":false}"#);
        let c = connected(t);
        let (all, sess) = (
            run(c.session_comments("s1")).unwrap(),
            run(c.listed_page(
                None,
                super::super::sessions::DEFAULT_PAGE_LIMIT,
                super::super::sessions::ListedSessions::WithArchived,
            ))
            .unwrap()
            .sessions,
        );
        let inb: Vec<_> = comment_inbox(&all, &BTreeSet::from(["c1".into()]), Some("me@x"))
            .into_iter()
            .map(|x| x.id)
            .collect();
        eqs! {
            (inb, comment_inbox(&all, &BTreeSet::new(), None).len(), sess[0].comments_count, sess[1].comments_count) => (vec!["c6".into(), "c2".into()], 4, 3, 0);
        }
        chk! { run(c.session_comments("a/b")) => Err(SessionError::InvalidIdentifier { .. }); }
    }
}
