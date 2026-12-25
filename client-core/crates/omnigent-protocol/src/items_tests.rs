//! Conversation item wire decoding, native-tool normalization, redaction, pagination,
//! fixture sweeps, and recorded snapshot tests.

#![allow(clippy::too_many_lines, reason = "consolidated test cases")]
use super::*;
use crate::content::AttachmentKind;
use crate::display::safe_display_text;
use crate::page::Page;
use crate::sessions::{ItemPage, SessionSnapshot, SessionStatus};
use crate::test_support::{
    all_fixtures, asserts, chk, eqs, fixture, fixture_lines, parse_json, response,
};
use serde_json::json;
const LSC: &str = "LocalServerSessionClient--";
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
    fn or(v: Option<&str>) -> &str {
        v.unwrap_or_default()
    }
    match &item.data {
        D::Message(m) => m.visible_text(),
        D::FunctionCall(c) => format!("{}\n{}", c.name, c.safe_arguments()),
        D::FunctionCallOutput(o) => o.output.safe_text(),
        D::Error(e) => format!("{}\n{}", e.code, e.message),
        D::Reasoning(r) => r.public_summary(),
        D::Compaction(c) => c.summary.clone(),
        D::NativeTool(n) => format!(
            "{}\n{}",
            n.item.safe_summary().unwrap_or_default(),
            n.item.safe_detail()
        ),
        D::ResourceEvent(r) => format!("{}\n{}", or(r.resource_name()), r.resource_id),
        D::RoutingDecision(r) => {
            format!("{}\n{}\n{}", r.model, r.rationale, or(r.agent.as_deref()))
        }
        D::SlashCommand(s) => format!("{}\n{}", s.invocation(), or(s.output.as_deref())),
        D::TerminalCommand(t) => format!(
            "{}\n{}\n{}",
            or(t.input.as_deref()),
            or(t.stdout.as_deref()),
            or(t.stderr.as_deref())
        ),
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
        assert!(
            !matches!(item.data, ItemData::Unknown { .. })
                && item.item_type() == wire
                && txt.contains(content)
                && !txt.contains("EMBEDDED_IMAGE_BYTES"),
            "{fam}"
        );
    }
    chk! { &items[13].data => ItemData::NativeTool(i) if i.item.has_generated_image(); }
    for (item, kind) in ep("EveryNativeToolSurvivesWrapperWithoutBecomingUnknown")
        .iter()
        .zip(BARE_NATIVE_TOOL_TYPES)
    {
        chk! { &item.data => ItemData::NativeTool(n) if n.item.kind.as_str() == *kind; }
        assert_eq!(item.data.call_id(), Some("call"));
    }
}

#[test]
fn typed_variants_and_context_filtering() {
    use ItemData as D;
    use SlashCommandKind as SK;
    let r = ep("RoutingDistinguishesAppliedFromSuggestion");
    let sl = ep("SlashReceiptDefaultsToSkillAndPreservesInvocationAndOutput");
    let t = ep("TerminalInputAndOutputStayDistinctAndKeepBothStreams");
    let res = ep("ResourceReceiptsDistinguishCreateAndDeleteWithoutLosingIdentity");
    let ctx = ep("ContextFilteringMatchesWholeLegacyNotificationNotLooseMarkers");
    chk! {
        &r[0].data => D::RoutingDecision(a) if a.applied;
        &r[1].data => D::RoutingDecision(s) if !s.applied && s.agent.as_deref() == Some("child-agent");
        &t[0].data => D::TerminalCommand(i) if i.kind == TerminalCommandKind::Input;
        &t[1].data => D::TerminalCommand(o) if o.kind == TerminalCommandKind::Output && o.stderr.as_deref() == Some("stderr fixture");
        &res[0].data => D::ResourceEvent(c) if c.action() == ResourceAction::Created;
        &res[1].data => D::ResourceEvent(d) if d.action() == ResourceAction::Deleted;
    }
    eqs! {
        sl.into_iter().map(|i| match i.data { D::SlashCommand(x) => x.kind, _ => panic!() }).collect::<Vec<_>>() => [SK::Skill, SK::Skill, SK::Command];
        ctx.iter().map(ConversationItem::is_hidden_context).collect::<Vec<_>>() => [true, true, false, false, false, true];
    }
}

#[test]
fn attribution_attachments_and_reasoning_stay_redacted() {
    use AttachmentKind as A;
    use ItemData as D;
    let attrib = pres("MessageAttributionPreservesHumanAndAgentIdentity");
    let legacy = decode_str(
        r#"{"id":"m1","type":"message","role":"assistant","content":[{"type":"output_text","text":"Hello"}]}"#,
    );
    let att = &pres("AttachmentDescriptorsPreserveTextWithoutEmbeddingOrFetchingContent")[0];
    let D::Message(msg) = &att.data else { panic!() };
    let atts: Vec<_> = msg.attachments().collect();
    for item in pres("ReasoningNeverFallsBackToRawOrEncryptedContent") {
        let s = encoded(&item);
        asserts! { !s.contains("HIDDEN_"); !s.contains("ENCRYPTED_SECRET"); !s.contains("PRIVATE"); }
    }
    asserts! { atts[2].embedded; !encoded(att).contains("PRIVATE_"); }
    chk! {
        &attrib[1].data => D::Message(m) if m.agent.as_deref() == Some("child-agent");
        &pres("RefusalsAndInterruptedMessagesRemainVisible")[0].data => D::Message(m) if m.interrupted && m.visible_text().contains("I cannot provide that.");
    }
    eqs! {
        attrib[0].created_by.as_deref() => Some("person@example.test");
        decode(serde_json::to_value(&legacy).unwrap()) => legacy;
        atts.iter().map(|a| a.kind).collect::<Vec<_>>() => [A::Image, A::File, A::Image, A::Audio];
    }
}

#[test]
fn tools_and_unknown_items_stay_redacted_and_bounded() {
    use ItemData as D;
    let tools = pres("JSONEncodedToolArgumentsAndOutputAreSanitized");
    let out = visible(&tools[1]);
    let nested = &pres("NestedUnknownPayloadSanitizesCredentialsAndPrivateReasoning")[0];
    let txt = visible(nested);
    let mut deep = json!("UNREACHABLE_DEPTH");
    for _ in 0..20 {
        deep = json!({"next": deep});
    }
    let big = decode(
        json!({"id": "big", "type": "future_item", "body": "x ".repeat(10_000), "nested": deep}),
    );
    let b = visible(&big);
    asserts! {
        out.contains("Clear skies"); !out.contains("PRIVATE_TOKEN"); txt.contains("Useful future activity"); !txt.contains("PRIVATE_");
        b.chars().count() <= 16_012; !b.contains("UNREACHABLE_DEPTH"); !encoded(&pres("MessagePrivateBlocksDoNotBecomeUnknownContentCards")[0]).contains("PRIVATE");
    }
    chk! {
        &tools[0].data => D::FunctionCall(fc) if fc.safe_arguments() == "query: weather";
        &decode_str(r#"{"id":"c","type":"function_call","name":"req","arguments":"{\"encrypted_content\":\"PRIVATE"}"#).data => D::FunctionCall(c) if c.safe_arguments() == display::INCOMPLETE_PAYLOAD;
        nested.data => D::Unknown { .. }; big.data => D::Unknown { .. };
        &pres("NewContentBlocksHaveUsefulSafeDetails")[0].data => D::Message(m) if matches!(m.content.as_slice(), [ContentPart::Unknown { part_type, detail }] if part_type == "future_chart" && detail.contains("Quarterly totals"));
    }
}

#[test]
fn history_pages_flat_nested_normalization_and_strict_decode_errors() {
    let lsc = |dir, s| format!("{dir}/{LSC}{s}");
    let snap = SessionSnapshot::from_value(response(&fixture(&lsc(
        "sessions",
        "PersistedRunnerFailureRemainsReadableAfterReopeningWithoutLastTaskError--session.json",
    ))))
    .unwrap();
    let hist = page(&lsc(
        "items",
        "HistoryPagesUseStoredOrderAndPreserveTypedContent.json",
    ));
    let meta = page(&lsc(
        "items",
        "HiddenMetaMessagesDoNotLeakAndAnAllMetaPageKeepsItsCursor--meta-page.json",
    ));
    let bare = decode_str(
        r#"{"id":"w","type":"web_search_call","status":"completed","action":{"type":"search","query":"q"}}"#,
    );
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
    assert!(meta.data.iter().all(ConversationItem::is_hidden_context));
    eqs! {
        (&snap.status, snap.failure_message(), hist.next_cursor(Some("cursor +&?")), meta.next_cursor(None)) => (&SessionStatus::Failed, Some(crate::sessions::DEFAULT_FAILURE_MESSAGE), Ok(Some("reason_1")), Ok(Some("meta_1")));
        decode_str(r#"{"id":"e1","type":"error","status":"completed","source":"execution","code":"boom","message":"Broke"}"#) => decode_str(r#"{"id":"e1","type":"error","status":"completed","data":{"source":"execution","code":"boom","message":"Broke"}}"#);
        (bare.item_type(), decode(serde_json::to_value(&bare).unwrap())) => ("native_tool", bare.clone());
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
            if value
                .pointer("/request/path")
                .and_then(Value::as_str)
                .is_some_and(|s| s.ends_with("/items"))
                && let Some(body @ Value::Object(_)) = value.get("response")
            {
                count += Page::<ConversationItem>::from_value(body.clone())
                    .unwrap()
                    .data
                    .len();
            }
        }
    }
    assert!(count >= 25, "{count}");
    for name in [
        "recorded-items-page-1",
        "recorded-items-page-2",
        "recorded-items-page-3",
        "recorded-items-desc-page-1",
    ] {
        insta::assert_json_snapshot!(name, page(&format!("items/{name}.json")));
    }
    let snap = SessionSnapshot::from_value(response(&fixture(
        "items/recorded-session-snapshot-after-turn.json",
    )))
    .unwrap();
    let flat: Vec<_> = (1..=3)
        .flat_map(|i| page(&format!("items/recorded-items-page-{i}.json")).data)
        .collect();
    for (nested, item) in snap.items.iter().zip(&flat) {
        assert_eq!(nested.data, item.data, "{}", nested.id);
    }
}
