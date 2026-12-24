//! Reducer tests and shared [`Harness`] verifying the row-op contract on every fixture event.

mod event_parity;
mod live_reducer;
mod recorded;
mod transcript_parity;

use std::fmt::Write as _;

use omnigent_protocol::{ConversationItem, ElicitationRequest, FromWire};
use serde_json::Value;

use super::{
    Activity, ActivityKind, ChangeSet, ConversationSnapshot, Decision, DetailSection, EventSection,
    LiveReducer, Outcome, ReducerError, Row, RowRole, SessionEventState, SessionHeader, TurnStatus,
    apply_row_ops, project_item,
};

fn fixture_text(path: &str) -> String {
    let full = format!("{}/../../fixtures/{path}", env!("CARGO_MANIFEST_DIR"));
    std::fs::read_to_string(&full).unwrap_or_else(|e| panic!("reading {full}: {e}"))
}
pub(crate) fn fixture(path: &str) -> Value {
    parse_json(&fixture_text(path))
}
pub(crate) fn fixture_lines(path: &str) -> Vec<Value> {
    let text = fixture_text(path);
    let one = |l: &str| (!l.trim().is_empty()).then(|| parse_json(l));
    text.lines().filter_map(one).collect()
}
pub(crate) fn events(name: &str) -> Vec<Value> {
    fixture_lines(&format!("events/{name}"))
}
pub(crate) fn sse_data(name: &str) -> Vec<Value> {
    let lines = fixture_lines(&format!("sse/{name}"));
    lines.into_iter().map(|f| f["data"].clone()).collect()
}
pub(crate) fn parse_json(raw: &str) -> Value {
    serde_json::from_str(raw).unwrap_or_else(|e| panic!("{raw}: {e}"))
}
pub(crate) fn decode_items(values: &[Value]) -> Vec<ConversationItem> {
    let one = |v: &Value| ConversationItem::from_value(v.clone()).expect("item");
    values.iter().map(one).collect()
}
pub(crate) fn fixture_items(path: &str) -> Vec<ConversationItem> {
    decode_items(fixture(path).as_array().expect("items"))
}
pub(crate) fn item_row(raw: &str) -> Row {
    let item: ConversationItem = serde_json::from_str(raw).expect("item");
    project_item(&item).expect("projects").expect("visible")
}
pub(crate) fn conversation(id: &str, rows: Vec<Row>) -> ConversationSnapshot {
    let mut hdr = SessionHeader::new(id, "Session");
    hdr.permission_level = Some(4);
    let mut snap = ConversationSnapshot::new(hdr);
    snap.revision = 1;
    snap.rows = rows;
    snap
}
pub(crate) fn user(id: &str, text: &str) -> Row {
    Row::text(id, RowRole::User, text)
}
pub(crate) fn assistant(id: &str, text: &str) -> Row {
    Row::text(id, RowRole::Assistant, text)
}

/// Drives a reducer and checks the published change sets against a mirror.
pub(crate) struct Harness {
    pub(crate) reducer: LiveReducer,
    rows: Vec<Row>,
    hdr: SessionHeader,
    decs: Vec<Decision>,
    secs: Vec<EventSection>,
}

impl Harness {
    pub(crate) fn new(id: &str) -> Self {
        Self::from_snapshot(conversation(id, Vec::new()))
    }
    pub(crate) fn with_rows(id: &str, rows: Vec<Row>) -> Self {
        Self::from_snapshot(conversation(id, rows))
    }
    pub(crate) fn replay(id: &str, name: &str) -> Self {
        let mut h = Self::new(id);
        h.send_all(&events(name));
        h
    }
    pub(crate) fn from_snapshot(snapshot: ConversationSnapshot) -> Self {
        let reducer = LiveReducer::new(snapshot);
        let s = reducer.snapshot();
        let (rows, hdr, decs) = (s.rows.clone(), s.header.clone(), s.decisions.clone());
        let secs = reducer.sections().to_vec();
        Self {
            reducer,
            rows,
            hdr,
            decs,
            secs,
        }
    }
    pub(crate) const fn snapshot(&self) -> &ConversationSnapshot {
        self.reducer.snapshot()
    }
    pub(crate) fn rows(&self) -> &[Row] {
        &self.snapshot().rows
    }
    pub(crate) const fn state(&self) -> &SessionEventState {
        &self.snapshot().event_state
    }
    pub(crate) const fn status(&self) -> TurnStatus {
        self.snapshot().header.status
    }
    pub(crate) fn check(&mut self, changes: &ChangeSet) {
        apply_row_ops(&mut self.rows, &changes.rows).expect("row ops apply");
        if let Some(h) = &changes.header {
            self.hdr.clone_from(h);
        }
        if let Some(d) = &changes.decisions {
            self.decs.clone_from(d);
        }
        if let Some(sec) = &changes.sections {
            self.secs.clone_from(sec);
        }
        let snap = self.snapshot();
        assert_eq!(self.rows, snap.rows);
        assert_eq!(self.hdr, snap.header);
        assert_eq!(self.decs, snap.decisions);
        assert_eq!(self.secs, super::sections(&snap.event_state));
    }
    pub(crate) fn send_str(&mut self, raw: &str) -> Outcome {
        self.send(parse_json(raw))
    }
    pub(crate) fn is_noop(&mut self, raw: &str) -> bool {
        self.send_str(raw).changes.is_empty()
    }
    pub(crate) fn section(&self, id: &str) -> Option<&EventSection> {
        self.reducer.sections().iter().find(|s| s.id == id)
    }
    pub(crate) fn find_kind(&self, k: ActivityKind) -> &Row {
        self.rows()
            .iter()
            .find(|r| r.activity_kind() == Some(k))
            .unwrap()
    }
    pub(crate) fn send(&mut self, value: Value) -> Outcome {
        let out = self.reducer.apply_value(value).expect("apply");
        self.check(&out.changes);
        out
    }
    pub(crate) fn send_at(&mut self, values: &[Value], i: usize) -> Outcome {
        self.send(values[i].clone())
    }
    pub(crate) fn try_send(&mut self, value: Value) -> Result<Outcome, ReducerError> {
        let before = self.snapshot().clone();
        let res = self.reducer.apply_value(value);
        match &res {
            Ok(out) => self.check(&out.changes),
            Err(_) => assert_eq!(*self.snapshot(), before),
        }
        res
    }
    pub(crate) fn send_all(&mut self, values: &[Value]) -> Vec<Outcome> {
        values.iter().map(|v| self.send(v.clone())).collect()
    }
    pub(crate) fn reconcile(&mut self, auth: ConversationSnapshot) -> ChangeSet {
        let changes = self.reducer.reconcile(auth);
        self.check(&changes);
        changes
    }
    pub(crate) fn ids(&self) -> Vec<&str> {
        self.rows().iter().map(|r| r.id.as_str()).collect()
    }
    pub(crate) fn texts(&self) -> Vec<&str> {
        self.rows().iter().map(|r| r.text.as_str()).collect()
    }
    pub(crate) fn any_streaming(&self) -> bool {
        self.rows().iter().any(|r| r.is_streaming)
    }
    pub(crate) fn last(&self) -> &Row {
        self.rows().last().expect("a row")
    }
}

/// A stable text rendering of a conversation for `insta` snapshots.
pub(crate) fn render(snapshot: &ConversationSnapshot) -> String {
    let mut out = String::new();
    let hdr = &snapshot.header;
    let (id, title, status) = (&hdr.id, &hdr.title, hdr.status.as_str());
    write!(out, "session {id} \"{title}\" status={status}").unwrap();
    writeln!(
        out,
        " read_only={} failure={:?}",
        hdr.read_only, hdr.failure_message
    )
    .unwrap();
    for row in &snapshot.rows {
        let streaming = if row.is_streaming { " streaming" } else { "" };
        let interrupted = if row.interrupted { " interrupted" } else { "" };
        write!(
            out,
            "- [{}] {}{streaming}{interrupted}",
            row.role.as_str(),
            row.id
        )
        .unwrap();
        for (key, val) in [("response", &row.response_id), ("call", &row.call_id)] {
            if let Some(val) = val {
                write!(out, " {key}={val}").unwrap();
            }
        }
        writeln!(out, "\n    text: {:?}", row.text).unwrap();
        if let Some(act) = &row.activity {
            let (kind, title, summary, status) =
                (act.kind.as_str(), &act.title, &act.summary, &act.status);
            writeln!(
                out,
                "    activity: {kind} {title:?} / {summary:?} status={status:?}"
            )
            .unwrap();
            for det in &act.details {
                writeln!(out, "      {} {:?}: {:?}", det.id, det.title, det.text).unwrap();
            }
        }
        for att in &row.attachments {
            let (id, kind, title, reference) =
                (&att.id, att.kind.as_str(), &att.title, &att.reference);
            writeln!(
                out,
                "    attachment: {id} {kind} {title:?} ref={reference:?}"
            )
            .unwrap();
        }
    }
    for dec in &snapshot.decisions {
        let (id, target, answered) = (&dec.id, &dec.target_session_id, dec.answered);
        writeln!(out, "decision {id} target={target} answered={answered}").unwrap();
    }
    for sec in super::sections(&snapshot.event_state) {
        writeln!(out, "section {} {:?}: {:?}", sec.id, sec.title, sec.summary).unwrap();
        for det in &sec.details {
            writeln!(out, "  {} {:?}: {:?}", det.id, det.title, det.text).unwrap();
        }
    }
    out
}

pub(crate) fn swift_snapshot(value: &Value) -> ConversationSnapshot {
    fn str_or<'a>(v: &'a Value, k: &str) -> &'a str {
        v[k].as_str().unwrap_or_default()
    }
    fn arr(v: &Value) -> impl Iterator<Item = &Value> {
        v.as_array().into_iter().flatten()
    }
    let get = |v: &Value, k: &str| v.get(k).and_then(Value::as_str).map(str::to_owned);
    let flag = |v: &Value, k: &str| v[k].as_bool().unwrap_or_default();
    let s = &value["session"];
    let id = get(s, "id").expect("session id");
    let mut header = SessionHeader::new(id.clone(), str_or(s, "title"));
    header.status = match s["status"].as_str() {
        Some("running") => TurnStatus::Running,
        Some("needsResponse") => TurnStatus::NeedsResponse,
        _ => TurnStatus::Idle,
    };
    header.read_only = flag(s, "isReadOnly");
    header.archived = flag(s, "isArchived");
    header.failure_message = get(s, "failureMessage");
    let to_row = |v: &Value| {
        let role = match v["role"].as_str() {
            Some("user") => RowRole::User,
            Some("assistant") => RowRole::Assistant,
            _ => RowRole::Tool,
        };
        let mut row = Row::text(get(v, "id").expect("id"), role, str_or(v, "text"));
        row.is_streaming = flag(v, "isStreaming");
        row.interrupted = flag(v, "interrupted");
        let a = &v["activity"];
        if a.is_object() {
            assert_eq!(a["kind"].as_str(), Some("resource"));
            let det = |d: &Value| {
                let (di, dt, dx) = (str_or(d, "id"), str_or(d, "title"), str_or(d, "text"));
                DetailSection::new(di, dt, dx, flag(d, "isCode"))
            };
            let (title, summary) = (str_or(a, "title").into(), str_or(a, "summary").into());
            let (kind, status) = (ActivityKind::Resource, get(a, "status"));
            let details = arr(&a["details"]).map(det).collect();
            row.activity = Some(Activity {
                kind,
                title,
                summary,
                status,
                details,
            });
        }
        row
    };
    let to_dec = |d: &Value| {
        let raw = serde_json::json!({"elicitation_id": d["id"], "params": {"message": d["title"], "target_session_id": d["targetSessionID"]}});
        let mut row = Decision::pending(ElicitationRequest::from_value(raw).unwrap(), &id);
        row.answered = !d["response"].is_null();
        row
    };
    let mut snap = ConversationSnapshot::new(header);
    snap.revision = value["revision"].as_u64().unwrap_or_default();
    snap.rows = arr(&value["messages"]).map(to_row).collect();
    snap.decisions = arr(&value["decisions"]).map(to_dec).collect();
    snap
}
