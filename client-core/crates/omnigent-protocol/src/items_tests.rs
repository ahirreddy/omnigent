//! Conversation item wire decoding, native-tool normalization, redaction, pagination,
//! fixture sweeps, and recorded snapshot tests.

use serde_json::json;

use super::*;
use crate::content::AttachmentKind;
use crate::display::safe_display_text;
use crate::page::Page;
use crate::sessions::{ItemPage, SessionSnapshot, SessionStatus};
use crate::test_support::{all_fixtures, fixture, fixture_lines, response};

fn decode(value: Value) -> ConversationItem {
    let text = value.to_string();
    ConversationItem::from_value(value).unwrap_or_else(|error| panic!("{text}: {error}"))
}

fn decode_all(path: &str) -> Vec<ConversationItem> {
    match fixture(path) {
        Value::Array(values) => values.into_iter().map(decode).collect(),
        value => vec![decode(value)],
    }
}

fn page(path: &str) -> ItemPage {
    ItemPage::from_value(response(&fixture(path))).unwrap()
}

fn encoded(item: &ConversationItem) -> String {
    serde_json::to_string(item).unwrap()
}

fn visible(item: &ConversationItem) -> String {
    let parts: Vec<String> = match &item.data {
        ItemData::Message(m) => vec![m.visible_text()],
        ItemData::FunctionCall(c) => vec![c.name.clone(), c.safe_arguments()],
        ItemData::FunctionCallOutput(o) => vec![o.output.safe_text()],
        ItemData::Error(e) => vec![e.code.clone(), e.message.clone()],
        ItemData::Reasoning(r) => vec![r.public_summary()],
        ItemData::Compaction(c) => vec![c.summary.clone()],
        ItemData::NativeTool(n) => vec![
            n.item.safe_summary().unwrap_or_default(),
            n.item.safe_detail(),
        ],
        ItemData::ResourceEvent(r) => vec![
            r.resource_name().unwrap_or_default().to_owned(),
            r.resource_id.clone(),
        ],
        ItemData::RoutingDecision(r) => vec![
            r.model.clone(),
            r.rationale.clone(),
            r.agent.clone().unwrap_or_default(),
        ],
        ItemData::SlashCommand(s) => vec![s.invocation(), s.output.clone().unwrap_or_default()],
        ItemData::TerminalCommand(t) => [&t.input, &t.stdout, &t.stderr]
            .into_iter()
            .flatten()
            .cloned()
            .collect(),
        ItemData::Unknown { raw, .. } => vec![safe_display_text(raw)],
    };
    parts.join("\n")
}

#[test]
fn persisted_families_and_native_tool_wrappers_decode_typed() {
    let items = decode_all(
        "items/EventParity--AllSixteenPersistedFamiliesHaveMeaningfulTypedPresentation.json",
    );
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
    for (item, (family, content)) in items.iter().zip(expected) {
        assert!(!matches!(item.data, ItemData::Unknown { .. }), "{family}");
        let wire = if BARE_NATIVE_TOOL_TYPES.contains(&family) {
            "native_tool"
        } else {
            family
        };
        assert_eq!(item.item_type(), wire, "{family}");
        let text = visible(item);
        assert!(
            text.contains(content) && !text.contains("EMBEDDED_IMAGE_BYTES"),
            "{family}: {text}"
        );
    }
    let ItemData::NativeTool(img) = &items[13].data else {
        panic!()
    };
    assert!(img.item.has_generated_image());

    let wrapped =
        decode_all("items/EventParity--EveryNativeToolSurvivesWrapperWithoutBecomingUnknown.json");
    for (item, kind) in wrapped.iter().zip(BARE_NATIVE_TOOL_TYPES) {
        let ItemData::NativeTool(native) = &item.data else {
            panic!()
        };
        assert_eq!(native.item.kind.as_str(), *kind);
        assert_eq!(item.data.call_id(), Some("call"));
    }
}

#[test]
fn typed_variants_context_filtering_attribution_and_legacy_defaults() {
    let routing = decode_all("items/EventParity--RoutingDistinguishesAppliedFromSuggestion.json");
    let (ItemData::RoutingDecision(a), ItemData::RoutingDecision(s)) =
        (&routing[0].data, &routing[1].data)
    else {
        panic!()
    };
    assert!(a.applied && !s.applied && s.agent.as_deref() == Some("child-agent"));

    let slash = decode_all(
        "items/EventParity--SlashReceiptDefaultsToSkillAndPreservesInvocationAndOutput.json",
    );
    let kinds: Vec<_> = slash
        .iter()
        .map(|i| match &i.data {
            ItemData::SlashCommand(s) => &s.kind,
            _ => panic!(),
        })
        .collect();
    assert_eq!(
        kinds,
        [
            &SlashCommandKind::Skill,
            &SlashCommandKind::Skill,
            &SlashCommandKind::Command
        ]
    );

    let term =
        decode_all("items/EventParity--TerminalInputAndOutputStayDistinctAndKeepBothStreams.json");
    let (ItemData::TerminalCommand(inp), ItemData::TerminalCommand(out)) =
        (&term[0].data, &term[1].data)
    else {
        panic!()
    };
    assert_eq!(
        (&inp.kind, &out.kind, out.stderr.as_deref()),
        (
            &TerminalCommandKind::Input,
            &TerminalCommandKind::Output,
            Some("stderr fixture")
        )
    );

    let res = decode_all(
        "items/EventParity--ResourceReceiptsDistinguishCreateAndDeleteWithoutLosingIdentity.json",
    );
    let (ItemData::ResourceEvent(cr), ItemData::ResourceEvent(dl)) = (&res[0].data, &res[1].data)
    else {
        panic!()
    };
    assert_eq!(
        (cr.action(), dl.action()),
        (ResourceAction::Created, ResourceAction::Deleted)
    );

    let ctx = decode_all(
        "items/EventParity--ContextFilteringMatchesWholeLegacyNotificationNotLooseMarkers.json",
    );
    let hidden: Vec<bool> = ctx
        .iter()
        .map(ConversationItem::is_hidden_context)
        .collect();
    assert_eq!(hidden, [true, true, false, false, false, true]);

    let attrib = decode_all(
        "items/ConversationItemPresentation--MessageAttributionPreservesHumanAndAgentIdentity.json",
    );
    assert_eq!(attrib[0].created_by.as_deref(), Some("person@example.test"));
    let ItemData::Message(agent_msg) = &attrib[1].data else {
        panic!()
    };
    assert_eq!(agent_msg.agent.as_deref(), Some("child-agent"));

    let refusal = decode(fixture(
        "items/ConversationItemPresentation--RefusalsAndInterruptedMessagesRemainVisible.json",
    ));
    let ItemData::Message(ref_msg) = &refusal.data else {
        panic!()
    };
    assert!(ref_msg.interrupted && ref_msg.visible_text().contains("I cannot provide that."));

    let legacy = decode(
        json!({"id": "m1", "type": "message", "role": "assistant", "content": [{"type": "output_text", "text": "Hello"}]}),
    );
    assert_eq!(decode(serde_json::to_value(&legacy).unwrap()), legacy);
}

#[test]
fn attachments_reasoning_and_tool_outputs_redact_secrets() {
    let att_item = decode(fixture(
        "items/ConversationItemPresentation--AttachmentDescriptorsPreserveTextWithoutEmbeddingOrFetchingContent.json",
    ));
    let ItemData::Message(m) = &att_item.data else {
        panic!()
    };
    let atts: Vec<_> = m.attachments().collect();
    let kinds: Vec<_> = atts.iter().map(|a| a.kind).collect();
    assert_eq!(
        kinds,
        [
            AttachmentKind::Image,
            AttachmentKind::File,
            AttachmentKind::Image,
            AttachmentKind::Audio
        ]
    );
    assert!(atts[2].embedded && !encoded(&att_item).contains("PRIVATE_"));

    let reasoning = decode_all(
        "items/ConversationItemPresentation--ReasoningNeverFallsBackToRawOrEncryptedContent.json",
    );
    for item in &reasoning {
        let s = encoded(item);
        assert!(
            !s.contains("HIDDEN_") && !s.contains("ENCRYPTED_SECRET") && !s.contains("PRIVATE")
        );
    }

    let tools = decode_all(
        "items/ConversationItemPresentation--JSONEncodedToolArgumentsAndOutputAreSanitized.json",
    );
    let (ItemData::FunctionCall(call), ItemData::FunctionCallOutput(out)) =
        (&tools[0].data, &tools[1].data)
    else {
        panic!()
    };
    assert_eq!(call.safe_arguments(), "query: weather");
    assert!(
        out.output.safe_text().contains("Clear skies")
            && !out.output.safe_text().contains("PRIVATE_TOKEN")
    );

    let cut = decode(
        json!({"id": "c", "type": "function_call", "name": "req", "arguments": "{\"encrypted_content\":\"PRIVATE"}),
    );
    let ItemData::FunctionCall(cut_call) = &cut.data else {
        panic!()
    };
    assert_eq!(cut_call.safe_arguments(), display::INCOMPLETE_PAYLOAD);
}

#[test]
fn unknown_items_and_blocks_stay_bounded_and_safe() {
    let nested_unknown = decode(fixture(
        "items/ConversationItemPresentation--NestedUnknownPayloadSanitizesCredentialsAndPrivateReasoning.json",
    ));
    let ItemData::Unknown { raw, .. } = &nested_unknown.data else {
        panic!()
    };
    let text = safe_display_text(raw);
    assert!(text.contains("Useful future activity") && !text.contains("PRIVATE_"));

    let mut deep = json!("UNREACHABLE_DEPTH");
    for _ in 0..20 {
        deep = json!({"next": deep});
    }
    let big = decode(
        json!({"id": "big", "type": "future_item", "body": "x ".repeat(10_000), "nested": deep}),
    );
    let ItemData::Unknown { raw, .. } = &big.data else {
        panic!()
    };
    let bounded = safe_display_text(raw);
    assert!(bounded.chars().count() <= 16_012 && !bounded.contains("UNREACHABLE_DEPTH"));

    let priv_msg = decode(fixture(
        "items/ConversationItemPresentation--MessagePrivateBlocksDoNotBecomeUnknownContentCards.json",
    ));
    assert!(!encoded(&priv_msg).contains("PRIVATE"));
    let new_block = decode(fixture(
        "items/ConversationItemPresentation--NewContentBlocksHaveUsefulSafeDetails.json",
    ));
    let ItemData::Message(bm) = &new_block.data else {
        panic!()
    };
    assert!(
        matches!(bm.content.as_slice(), [ContentPart::Unknown { part_type, detail }] if part_type == "future_chart" && detail.contains("Quarterly totals"))
    );
}

#[test]
fn history_pages_flat_nested_normalization_and_strict_decode_errors() {
    let snap = SessionSnapshot::from_value(response(&fixture(
        "sessions/LocalServerSessionClient--PersistedRunnerFailureRemainsReadableAfterReopeningWithoutLastTaskError--session.json",
    )))
    .unwrap();
    assert_eq!(
        (&snap.status, snap.failure_message()),
        (
            &SessionStatus::Failed,
            Some(crate::sessions::DEFAULT_FAILURE_MESSAGE)
        )
    );

    let history = page(
        "items/LocalServerSessionClient--HistoryPagesUseStoredOrderAndPreserveTypedContent.json",
    );
    assert_eq!(
        history.next_cursor(Some("cursor +&?")),
        Ok(Some("reason_1"))
    );
    let meta = page(
        "items/LocalServerSessionClient--HiddenMetaMessagesDoNotLeakAndAnAllMetaPageKeepsItsCursor--meta-page.json",
    );
    assert!(
        meta.data.iter().all(ConversationItem::is_hidden_context)
            && meta.next_cursor(None) == Ok(Some("meta_1"))
    );

    // Flat and nested decode identically; bare provider items normalize to native_tool.
    let flat = decode(
        json!({"id": "e1", "type": "error", "status": "completed", "source": "execution", "code": "boom", "message": "Broke"}),
    );
    let nested = decode(
        json!({"id": "e1", "type": "error", "status": "completed", "data": {"source": "execution", "code": "boom", "message": "Broke"}}),
    );
    assert_eq!(flat, nested);
    let bare = decode(
        json!({"id": "w", "type": "web_search_call", "status": "completed", "action": {"type": "search", "query": "q"}}),
    );
    assert_eq!(bare.item_type(), "native_tool");
    assert_eq!(decode(serde_json::to_value(&bare).unwrap()), bare);

    // Malformed items/pages fail strictly instead of falling back to Unknown or empty.
    for ex in fixture_lines("items/LocalServerSessionClient--MalformedPersistedErrorsDoNotHideMissingCauseBehindUnsupportedPreview.jsonl")
        .into_iter()
        .chain(fixture_lines("items/LocalServerSessionClient--MalformedResponsesAndHistoryAreNotReportedAsEmptySuccess--items.jsonl"))
    {
        assert!(ItemPage::from_value(response(&ex)).is_err());
    }
    for bad in [
        json!({"id": "m", "type": "message", "content": "missing role"}),
        json!({"id": "f", "type": "function_call", "name": 3, "arguments": "{}"}),
        json!({"id": "n", "type": "native_tool", "item": 7}),
        json!({"id": "e", "type": "error", "code": "x", "message": " "}),
        json!({"id": "r", "type": "reasoning", "summary": [{"type": "summary_text"}]}),
        json!({"id": "x"}),
    ] {
        assert!(ConversationItem::from_value(bad.clone()).is_err(), "{bad}");
    }
}

#[test]
fn every_item_in_every_fixture_decodes() {
    let malformed = [
        "MalformedPersistedErrorsDoNotHideMissingCauseBehindUnsupportedPreview",
        "MalformedResponsesAndHistoryAreNotReportedAsEmptySuccess",
    ];
    let mut count = 0;
    for (path, values) in all_fixtures() {
        if malformed.iter().any(|name| path.contains(name)) || path.starts_with("manifest/") {
            continue;
        }
        for value in values {
            let is_items = value
                .pointer("/request/path")
                .and_then(Value::as_str)
                .is_some_and(|p| p.ends_with("/items"));
            if is_items && let Some(body @ Value::Object(_)) = value.get("response") {
                let decoded = Page::<ConversationItem>::from_value(body.clone())
                    .unwrap_or_else(|e| panic!("{path}: {e}"));
                count += decoded.data.len();
            }
        }
    }
    assert!(count >= 25, "{count}");
}

#[test]
fn recorded_item_pages_snapshot_and_match_nested_snapshot() {
    for name in [
        "recorded-items-page-1",
        "recorded-items-page-2",
        "recorded-items-page-3",
        "recorded-items-desc-page-1",
    ] {
        insta::assert_json_snapshot!(name, page(&format!("items/{name}.json")));
    }
    let snapshot = SessionSnapshot::from_value(response(&fixture(
        "items/recorded-session-snapshot-after-turn.json",
    )))
    .unwrap();
    let flat: Vec<ConversationItem> = (1..=3)
        .flat_map(|i| page(&format!("items/recorded-items-page-{i}.json")).data)
        .collect();
    for (nested, flat_item) in snapshot.items.iter().zip(&flat) {
        assert_eq!(nested.data, flat_item.data, "{}", nested.id);
    }
}
