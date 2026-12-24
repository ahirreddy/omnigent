//! Conversation item wire decoding, native-tool normalization, redaction, pagination,
//! fixture sweeps, and recorded snapshot tests.

use serde_json::json;

use super::*;
use crate::content::AttachmentKind;
use crate::display::safe_display_text;
use crate::page::Page;
use crate::sessions::{ItemPage, SessionSnapshot, SessionStatus};
use crate::test_support::{all_fixtures, fixture, fixture_lines, parse_json, response};

const LSC: &str = "LocalServerSessionClient--";

macro_rules! chk {
    ($e:expr => $p:pat if $g:expr) => {
        assert!(matches!($e, $p if $g));
    };
}

fn decode(value: Value) -> ConversationItem {
    let text = value.to_string();
    ConversationItem::from_value(value).unwrap_or_else(|e| panic!("{text}: {e}"))
}
fn decode_str(raw: &str) -> ConversationItem {
    decode(parse_json(raw))
}
fn decode_all(path: &str) -> Vec<ConversationItem> {
    match fixture(path) {
        Value::Array(values) => values.into_iter().map(decode).collect(),
        value => vec![decode(value)],
    }
}
fn ep(name: &str) -> Vec<ConversationItem> {
    decode_all(&format!("items/EventParity--{name}.json"))
}
fn pres(name: &str) -> Vec<ConversationItem> {
    decode_all(&format!("items/ConversationItemPresentation--{name}.json"))
}
fn page(path: &str) -> ItemPage {
    ItemPage::from_value(response(&fixture(path))).unwrap()
}
fn encoded(item: &ConversationItem) -> String {
    serde_json::to_string(item).unwrap()
}

fn visible(item: &ConversationItem) -> String {
    use ItemData as D;
    fn or(value: Option<&str>) -> &str {
        value.unwrap_or_default()
    }
    match &item.data {
        D::Message(m) => m.visible_text(),
        D::FunctionCall(c) => format!("{}\n{}", c.name, c.safe_arguments()),
        D::FunctionCallOutput(o) => o.output.safe_text(),
        D::Error(e) => format!("{}\n{}", e.code, e.message),
        D::Reasoning(r) => r.public_summary(),
        D::Compaction(c) => c.summary.clone(),
        D::NativeTool(n) => {
            let s = n.item.safe_summary().unwrap_or_default();
            format!("{s}\n{}", n.item.safe_detail())
        }
        D::ResourceEvent(r) => format!("{}\n{}", or(r.resource_name()), r.resource_id),
        D::RoutingDecision(r) => {
            format!("{}\n{}\n{}", r.model, r.rationale, or(r.agent.as_deref()))
        }
        D::SlashCommand(s) => format!("{}\n{}", s.invocation(), or(s.output.as_deref())),
        D::TerminalCommand(t) => {
            let (i, o) = (or(t.input.as_deref()), or(t.stdout.as_deref()));
            format!("{i}\n{o}\n{}", or(t.stderr.as_deref()))
        }
        D::Unknown { raw, .. } => safe_display_text(raw),
    }
}

#[test]
fn persisted_families_and_native_tool_wrappers_decode_typed() {
    let items = ep("AllSixteenPersistedFamiliesHaveMeaningfulTypedPresentation");
    let expected = [
        ("message", "Visible reply"),
        ("function_call", "typed query"),
        ("function_call_output", "Visible tool result"),
        ("error", "Visible failure"),
        ("reasoning", "Visible summary"),
        ("compaction", "Visible compacted summary"),
        ("slash_command", "/example:review current changes"),
        ("routing_decision", "fixture-model"),
        ("terminal_command", "echo display-only"),
        ("web_search_call", "fixture search"),
        ("file_search_call", "fixture document"),
        ("code_interpreter_call", "print('display-only')"),
        ("computer_call", "screenshot"),
        ("image_generation_call", "A fixture landscape"),
        ("mcp_call", "fixture MCP query"),
        ("mcp_list_tools", "fixture-discovery"),
    ];
    assert_eq!(items.len(), 16);
    for (item, (fam, content)) in items.iter().zip(expected) {
        let wire = if BARE_NATIVE_TOOL_TYPES.contains(&fam) {
            "native_tool"
        } else {
            fam
        };
        let txt = visible(item);
        assert!(!matches!(item.data, ItemData::Unknown { .. }) && item.item_type() == wire);
        assert!(
            txt.contains(content) && !txt.contains("EMBEDDED_IMAGE_BYTES"),
            "{fam}"
        );
    }
    chk!(&items[13].data => ItemData::NativeTool(i) if i.item.has_generated_image());
    let wrapped = ep("EveryNativeToolSurvivesWrapperWithoutBecomingUnknown");
    for (item, kind) in wrapped.iter().zip(BARE_NATIVE_TOOL_TYPES) {
        chk!(&item.data => ItemData::NativeTool(n) if n.item.kind.as_str() == *kind);
        assert_eq!(item.data.call_id(), Some("call"));
    }
}

#[test]
fn typed_variants_and_context_filtering() {
    use ItemData as D;
    use SlashCommandKind as SK;
    let r = ep("RoutingDistinguishesAppliedFromSuggestion");
    chk!(&r[0].data => D::RoutingDecision(a) if a.applied);
    chk!(&r[1].data => D::RoutingDecision(s) if !s.applied && s.agent.as_deref() == Some("child-agent"));
    let sl = ep("SlashReceiptDefaultsToSkillAndPreservesInvocationAndOutput");
    let kind_of = |i: ConversationItem| match i.data {
        D::SlashCommand(x) => x.kind,
        _ => panic!(),
    };
    let kinds: Vec<_> = sl.into_iter().map(kind_of).collect();
    assert_eq!(kinds, [SK::Skill, SK::Skill, SK::Command]);
    let t = ep("TerminalInputAndOutputStayDistinctAndKeepBothStreams");
    chk!(&t[0].data => D::TerminalCommand(i) if i.kind == TerminalCommandKind::Input);
    chk!(&t[1].data => D::TerminalCommand(o) if o.kind == TerminalCommandKind::Output && o.stderr.as_deref() == Some("stderr fixture"));
    let res = ep("ResourceReceiptsDistinguishCreateAndDeleteWithoutLosingIdentity");
    chk!(&res[0].data => D::ResourceEvent(c) if c.action() == ResourceAction::Created);
    chk!(&res[1].data => D::ResourceEvent(d) if d.action() == ResourceAction::Deleted);
    let ctx = ep("ContextFilteringMatchesWholeLegacyNotificationNotLooseMarkers");
    let hidden: Vec<bool> = ctx
        .iter()
        .map(ConversationItem::is_hidden_context)
        .collect();
    assert_eq!(hidden, [true, true, false, false, false, true]);
}

#[test]
fn attribution_attachments_and_reasoning_stay_redacted() {
    use AttachmentKind as A;
    use ItemData as D;
    let attrib = pres("MessageAttributionPreservesHumanAndAgentIdentity");
    assert_eq!(attrib[0].created_by.as_deref(), Some("person@example.test"));
    chk!(&attrib[1].data => D::Message(m) if m.agent.as_deref() == Some("child-agent"));
    let ref_item = &pres("RefusalsAndInterruptedMessagesRemainVisible")[0].data;
    chk!(ref_item => D::Message(m) if m.interrupted && m.visible_text().contains("I cannot provide that."));
    let raw = r#"{"id":"m1","type":"message","role":"assistant","content":[{"type":"output_text","text":"Hello"}]}"#;
    let legacy = decode_str(raw);
    assert_eq!(decode(serde_json::to_value(&legacy).unwrap()), legacy);
    let att = &pres("AttachmentDescriptorsPreserveTextWithoutEmbeddingOrFetchingContent")[0];
    let D::Message(msg) = &att.data else { panic!() };
    let atts: Vec<_> = msg.attachments().collect();
    let kinds: Vec<_> = atts.iter().map(|a| a.kind).collect();
    assert_eq!(kinds, [A::Image, A::File, A::Image, A::Audio]);
    assert!(atts[2].embedded && !encoded(att).contains("PRIVATE_"));
    for item in pres("ReasoningNeverFallsBackToRawOrEncryptedContent") {
        let s = encoded(&item);
        assert!(!s.contains("HIDDEN_") && !s.contains("ENCRYPTED_SECRET"));
        assert!(!s.contains("PRIVATE"));
    }
}

#[test]
fn tools_and_unknown_items_stay_redacted_and_bounded() {
    use ItemData as D;
    let tools = pres("JSONEncodedToolArgumentsAndOutputAreSanitized");
    chk!(&tools[0].data => D::FunctionCall(fc) if fc.safe_arguments() == "query: weather");
    let out = visible(&tools[1]);
    assert!(out.contains("Clear skies") && !out.contains("PRIVATE_TOKEN"));
    let cut_raw = r#"{"id":"c","type":"function_call","name":"req","arguments":"{\"encrypted_content\":\"PRIVATE"}"#;
    chk!(&decode_str(cut_raw).data => D::FunctionCall(c) if c.safe_arguments() == display::INCOMPLETE_PAYLOAD);
    let nested = &pres("NestedUnknownPayloadSanitizesCredentialsAndPrivateReasoning")[0];
    let txt = visible(nested);
    assert!(matches!(nested.data, D::Unknown { .. }) && txt.contains("Useful future activity"));
    assert!(!txt.contains("PRIVATE_"));
    let mut deep = json!("UNREACHABLE_DEPTH");
    for _ in 0..20 {
        deep = json!({"next": deep});
    }
    let big_val =
        json!({"id": "big", "type": "future_item", "body": "x ".repeat(10_000), "nested": deep});
    let big = decode(big_val);
    let b = visible(&big);
    assert!(matches!(big.data, D::Unknown { .. }) && b.chars().count() <= 16_012);
    assert!(!b.contains("UNREACHABLE_DEPTH"));
    let priv_msg = &pres("MessagePrivateBlocksDoNotBecomeUnknownContentCards")[0];
    assert!(!encoded(priv_msg).contains("PRIVATE"));
    let bm = &pres("NewContentBlocksHaveUsefulSafeDetails")[0].data;
    chk!(bm => D::Message(m) if matches!(m.content.as_slice(), [ContentPart::Unknown { part_type, detail }] if part_type == "future_chart" && detail.contains("Quarterly totals")));
}

#[test]
fn history_pages_flat_nested_normalization_and_strict_decode_errors() {
    let lsc = |dir, s| format!("{dir}/{LSC}{s}");
    let f = lsc(
        "sessions",
        "PersistedRunnerFailureRemainsReadableAfterReopeningWithoutLastTaskError--session.json",
    );
    let snap = SessionSnapshot::from_value(response(&fixture(&f))).unwrap();
    assert_eq!(snap.status, SessionStatus::Failed);
    let def = crate::sessions::DEFAULT_FAILURE_MESSAGE;
    assert_eq!(snap.failure_message(), Some(def));
    let hist = page(&lsc(
        "items",
        "HistoryPagesUseStoredOrderAndPreserveTypedContent.json",
    ));
    assert_eq!(hist.next_cursor(Some("cursor +&?")), Ok(Some("reason_1")));
    let meta = page(&lsc(
        "items",
        "HiddenMetaMessagesDoNotLeakAndAnAllMetaPageKeepsItsCursor--meta-page.json",
    ));
    assert!(meta.data.iter().all(ConversationItem::is_hidden_context));
    assert_eq!(meta.next_cursor(None), Ok(Some("meta_1")));
    let f_raw = r#"{"id":"e1","type":"error","status":"completed","source":"execution","code":"boom","message":"Broke"}"#;
    let n_raw = r#"{"id":"e1","type":"error","status":"completed","data":{"source":"execution","code":"boom","message":"Broke"}}"#;
    let b_raw = r#"{"id":"w","type":"web_search_call","status":"completed","action":{"type":"search","query":"q"}}"#;
    let bare = decode_str(b_raw);
    assert_eq!(decode_str(f_raw), decode_str(n_raw));
    assert_eq!(bare.item_type(), "native_tool");
    assert_eq!(decode(serde_json::to_value(&bare).unwrap()), bare);
    for sfx in [
        "MalformedPersistedErrorsDoNotHideMissingCauseBehindUnsupportedPreview.jsonl",
        "MalformedResponsesAndHistoryAreNotReportedAsEmptySuccess--items.jsonl",
    ] {
        for ex in fixture_lines(&lsc("items", sfx)) {
            assert!(ItemPage::from_value(response(&ex)).is_err());
        }
    }
    for raw in [
        r#"{"id":"m","type":"message","content":"missing role"}"#,
        r#"{"id":"f","type":"function_call","name":3,"arguments":"{}"}"#,
        r#"{"id":"n","type":"native_tool","item":7}"#,
        r#"{"id":"e","type":"error","code":"x","message":" "}"#,
        r#"{"id":"r","type":"reasoning","summary":[{"type":"summary_text"}]}"#,
        r#"{"id":"x"}"#,
    ] {
        assert!(ConversationItem::from_value(parse_json(raw)).is_err());
    }
}

#[test]
fn every_item_in_every_fixture_decodes_and_recorded_pages_snapshot() {
    let skip = [
        "MalformedPersistedErrorsDoNotHideMissingCauseBehindUnsupportedPreview",
        "MalformedResponsesAndHistoryAreNotReportedAsEmptySuccess",
    ];
    let mut count = 0;
    for (path, values) in all_fixtures() {
        if skip.iter().any(|n| path.contains(n)) || path.starts_with("manifest/") {
            continue;
        }
        for value in values {
            let p = value.pointer("/request/path").and_then(Value::as_str);
            if p.is_some_and(|s| s.ends_with("/items"))
                && let Some(body @ Value::Object(_)) = value.get("response")
            {
                let dec = Page::<ConversationItem>::from_value(body.clone()).unwrap();
                count += dec.data.len();
            }
        }
    }
    assert!(count >= 25, "{count}");
    let snaps = "recorded-items-page-1 recorded-items-page-2 recorded-items-page-3 recorded-items-desc-page-1";
    for name in snaps.split(' ') {
        insta::assert_json_snapshot!(name, page(&format!("items/{name}.json")));
    }
    let body = response(&fixture("items/recorded-session-snapshot-after-turn.json"));
    let snap = SessionSnapshot::from_value(body).unwrap();
    let p_items = |i| page(&format!("items/recorded-items-page-{i}.json")).data;
    let flat: Vec<_> = (1..=3).flat_map(p_items).collect();
    for (nested, item) in snap.items.iter().zip(&flat) {
        assert_eq!(nested.data, item.data, "{}", nested.id);
    }
}
