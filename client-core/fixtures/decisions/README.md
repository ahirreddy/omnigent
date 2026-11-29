# Decision (elicitation and permission) fixtures

Formats:

- **`.json`**: one payload, or one HTTP exchange envelope.
- **`.jsonl`**: an ordered sequence, one JSON value per line:
  - an event sequence: one stream event object (the SSE `data:` payload) per line, in apply order;
  - SSE frames: `{id, event, data, raw?}`, where `data` is parsed JSON when the payload is JSON;
    `raw` is the exact frame text and is present where bytes matter;
  - an HTTP script: one envelope per line, served in file order per (method, path);
  - WebSocket: `{direction: "send"|"recv", message}`.
- **HTTP envelope**:
  - `{"request": {"method", "path", "query"?, "body"?}, "status", "headers"?, "response"}`.
  - `response` is a string when the body is not JSON. `error` replaces status and response for transport failures.
  - Optional fields: `response_url`, `delay_ms`, and `response_base64`/`response_generated` for binary bodies.
  - `query` lists only the parameters the test asserts.
  - Hosted and Databricks paths include the mount `/api/2.0/omnigent`.

Naming:

- `recorded-*` was captured from a real server; see below.
- `<SwiftSuiteStem>--<TestNameWithoutTestPrefix>[--<label>]` was extracted from that NativeLab test (see
  `client-core/docs/port-checklist.md` for the Rust test that uses it).
- `<Suite>--_shared--*` is a payload shared by several tests in one suite.
- `EventGallery--*` and `DemoFixtures--*` come from `EventGalleryFixtures.swift` and `DemoFixtures.swift`.

Fixtures carry inputs only. Each bullet below states the expected outcome, and the Rust test asserts it.
Swift string interpolation was resolved to the concrete values each test uses, and loops were unrolled in order.

## Extracted from reducer-side NativeLab tests

- `DecisionForm--ArrayChoicesValidateCountAndMembership.json`: Array field 'tags' with minItems 1, maxItems 2, enum items One/Two/Three. Expect ['One','Two'] valid; ['Other'] invalid (membership); three items invalid (count); duplicate ['One','One'] invalid.
- `DecisionForm--AskUserQuestionPreservesIDsAndSupportsCustomAndMultiAnswers.json`: AskUserQuestion with two questions: 'scope' (id kept, single select, option Native described as 'Phone UI') and 'What next?' (multi select, no id). Expect field keys ['scope','What next?']; custom answer for scope and multi answer for next is valid; scope answered with the option only is invalid.
- `DecisionForm--CommandPolicyAndMetadataRemainExplicit.json`: Command approval with command 'swift test', cwd /workspace, reason 'Verify the change', execpolicy amendment [swift,test]. Expect execPolicyAmendment ['swift','test'] and detail containing 'Working directory: /workspace' and 'Reason: Verify the change'.
- `DecisionForm--DecisionValuesEncodeAsFlatMCPScalars.json`: Flat MCP wire form of a decision form value set: string, number, boolean, string array. Expect encoding to plain JSON scalars/arrays and decode back to the same values.
- `DecisionForm--ExternalRequestOnlyExposesSafeExplicitHandoff.jsonl`: Two URL-mode requests: https URL (a page card: the link is offered explicitly, Done accepts and Decline declines) and javascript: URL (externalURL nil, unsupportedReason set). Expect only the https link exposed as a handoff.
- `DecisionForm--MalformedConstraintsFailClosed.jsonl`: Five independent malformed schemas (required as string, fractional minLength, negative minLength, string minimum, minimum greater than maximum). Each must fail closed with unsupportedReason.
- `DecisionForm--MalformedQuestionCannotBecomeApproval.json`: AskUserQuestion question with no options. Expect a required text field (the typed answer the web offers), never a binary approval.
- `DecisionForm--PlanAndRememberCapabilitiesAreExplicit.jsonl`: Plan review (isPlanReview true, allowAllEdits true) and remember-scope request (rememberLabel 'example.invalid'). Expect both capabilities explicit.
- `DecisionForm--QuestionPreviewFallbackProducesForm.json`: No structured question, only a content_preview string containing an AskUserQuestion call. Expect a form whose first field key is 'Continue?'. A cut preview spells out no question and is the tool's approval, as on the web.
- `DecisionForm--SchemaWithoutPropertiesAndMissingURLNeverBecomeApproval.jsonl`: Four independent cases (array schema, oneOf schema, url mode without URL, non-object schema). Each must have a non-nil unsupportedReason.
- `DecisionForm--TypedSchemaHasNativeFieldsAndValidatesWithoutCoercion.json`: Typed object schema with string(minLength 2), integer(1-5), boolean; all required. Expect a form (no unsupportedReason). Validation: empty values invalid; name 'Omni', count 2, ready false valid; name 'O' invalid; count 2.5 invalid; count '2' (string) invalid.
- `DecisionForm--UnsupportedNestedSchemaNeverBecomesApproval.json`: Nested object property. Expect unsupportedReason non-nil and form nil.
- `DecisionForm--UnsupportedPatternNeverSilentlyDisappears.json`: String property with a pattern constraint. Expect unsupportedReason non-nil (not silently dropped).
- `EventParity--UnsupportedSchemaAndIncompleteURLModeCannotBecomeBinaryApproval.jsonl`: Three independent elicitation payloads (array schema, oneOf schema, url mode without URL). Each must decode with a non-nil unsupportedReason and never become a binary approval.
- `LiveConversationReducer--MultiFieldFormsUseTypedFieldsInsteadOfBinaryApprovals.json`: Multi-field form with no top-level type: name (text) and count (integer). Expect no unsupportedReason, no binary options, field keys sorted as ['count','name'] with kinds [integer,text].

## Extracted from client-side NativeLab tests

- `LocalServerSessionClient--ExplicitPermissionResponsesMatchMainAppWire--allow-all-edits.jsonl`: 2 HTTP exchange(s) in order: GET /v1/sessions/conv_a; POST /v1/sessions/conv_a/elicitations/permission1/resolve; used by LocalServerSessionClientTests.swift::testExplicitPermissionResponsesMatchMainAppWire; expected: four permission responses (allow-all-edits, remember, exit-plan decline with feedback, command policy) match the main-app content wire.
- `LocalServerSessionClient--ExplicitPermissionResponsesMatchMainAppWire--command-policy.jsonl`: 2 HTTP exchange(s) in order: GET /v1/sessions/conv_a; POST /v1/sessions/conv_a/elicitations/permission1/resolve; used by LocalServerSessionClientTests.swift::testExplicitPermissionResponsesMatchMainAppWire; expected: four permission responses (allow-all-edits, remember, exit-plan decline with feedback, command policy) match the main-app content wire.
- `LocalServerSessionClient--ExplicitPermissionResponsesMatchMainAppWire--exit-plan-mode.jsonl`: 2 HTTP exchange(s) in order: GET /v1/sessions/conv_a; POST /v1/sessions/conv_a/elicitations/permission1/resolve; used by LocalServerSessionClientTests.swift::testExplicitPermissionResponsesMatchMainAppWire; expected: four permission responses (allow-all-edits, remember, exit-plan decline with feedback, command policy) match the main-app content wire.
- `LocalServerSessionClient--ExplicitPermissionResponsesMatchMainAppWire--remember-scope.jsonl`: 2 HTTP exchange(s) in order: GET /v1/sessions/conv_a; POST /v1/sessions/conv_a/elicitations/permission1/resolve; used by LocalServerSessionClientTests.swift::testExplicitPermissionResponsesMatchMainAppWire; expected: four permission responses (allow-all-edits, remember, exit-plan decline with feedback, command policy) match the main-app content wire.
- `LocalServerSessionClient--InvalidStructuredFormDoesNotPostOrBecomeApproval.jsonl`: 1 HTTP exchange(s) in order: GET /v1/sessions/conv_a; used by LocalServerSessionClientTests.swift::testInvalidStructuredFormDoesNotPostOrBecomeApproval; expected: invalid typed forms (out-of-range, string for int, empty, approve) fail invalidDecision and never POST.
- `LocalServerSessionClient--QuestionResolutionUsesRequestedAnswerKey.jsonl`: 2 HTTP exchange(s) in order: GET /v1/sessions/conv_a; POST /v1/sessions/conv_a/elicitations/ask1/resolve; used by LocalServerSessionClientTests.swift::testQuestionResolutionUsesRequestedAnswerKey; expected: a single-select question resolves as accept with content keyed by the requested field name.
- `LocalServerSessionClient--StructuredFormPostsTypedContentWithoutCoercion.jsonl`: 2 HTTP exchange(s) in order: GET /v1/sessions/conv_a; POST /v1/sessions/conv_a/elicitations/form1/resolve; used by LocalServerSessionClientTests.swift::testStructuredFormPostsTypedContentWithoutCoercion; expected: typed form values resolve as accept with exact JSON types (string, number, bool, string array).
- `LocalServerSessionClient--TypedQuestionNeverPostsBinaryApproval.jsonl`: 1 HTTP exchange(s) in order: GET /v1/sessions/conv_a; used by LocalServerSessionClientTests.swift::testTypedQuestionNeverPostsBinaryApproval; expected: a typed question cannot be answered with a binary approve; no POST is made. Closing it declines, as the web's Cancel does.
- `LocalServerSessionClient--UnadvertisedPermissionOptionsNeverPost.jsonl`: 1 HTTP exchange(s) in order: GET /v1/sessions/conv_a; used by LocalServerSessionClientTests.swift::testUnadvertisedPermissionOptionsNeverPost; expected: permission options absent from requestedSchema are rejected invalidDecision before any POST.

## Codex request kinds

`Codex--<CodexRequestKind>[--<shape>].json`, named after the Codex app-server request
(`codex-rs/app-server-protocol`, `ServerRequest`). Each file holds four entries, shared by
`codex_tests.rs` and `tests/server/routes/test_codex_elicitation.py`:

- `codex`: the JSON-RPC request Codex sends, in the wire shape of Codex 0.142 and later.
- `elicitation`: the elicitation the server publishes for it (`_codex_elicitation.py`), without
  `content_preview`, which is the request's params as JSON capped at 1024 characters.
- `answer`: the `ElicitationResult` the app posts.
- `codex_result`: the JSON-RPC result Codex receives for that answer.

Expected cards:

- `ToolRequestUserInput--OptionsWithOther`: `request_user_input` from the model (`isOther` true):
  one choice, labels with descriptions, a typed answer allowed.
- `ToolRequestUserInput--OptionsOnly`: Codex's MCP tool approval question (`isOther` false): the
  options only; a typed answer is refused.
- `ToolRequestUserInput--FreeText`: `options: null`: a required text field.
- `ToolRequestUserInput--SecretAndMultipleQuestions`: three questions in one card: a choice, a
  masked text field (`isSecret`, no `options` key) and free text (`options: []`).
- `RequestUserInputAsync--FreeText`: the forwarder's card for a `request_user_input_async`
  question without options (`isBlocking` false): a text field. Codex keeps working while it waits.
- `ToolRequestUserInput--DefaultModeRepeatedOption`: a question outside Plan mode, which Codex
  sends with `isBlocking: false` (`core/src/tools/handlers/request_user_input.rs`), listing one
  label twice, which the server passes through: the label is offered once, and Codex keeps
  working.
- `McpServerElicitationRequest--FormEveryField`: every MCP 2025-11-25 field shape: the four
  string formats, number and integer ranges (integers as floats, as Codex 0.142 sends them),
  boolean, legacy `enumNames`, untitled and titled (`oneOf`) single select, untitled and titled
  (`items.anyOf`) multi-select with item counts, `default` on each, and `required`.
- `McpServerElicitationRequest--SingleSelect`: one untitled enum: a choice card.
- `McpServerElicitationRequest--ToolCallApproval`: `_meta.codex_approval_kind: mcp_tool_call`
  with an empty schema: an approval offering session and always persistence.
- `McpServerElicitationRequest--Url`: URL mode: a page card; Done accepts.
- `McpServerElicitationRequest--ConfirmWithEmptyRequired`: a confirmation whose schema has no
  properties and `required: []`, which Codex forwards whenever the MCP server sends it
  (`app-server-protocol/src/protocol/v2/mcp.rs`): a plain approval.
- `CommandExecutionRequestApproval--CommandPolicy`: a command with `availableDecisions` offering
  an execpolicy amendment.
- `CommandExecutionRequestApproval--NetworkAccess`: a managed-network prompt: the message names
  the host.
- `FileChangeRequestApproval`, `PermissionsRequestApproval`, `ExecCommandApproval` (legacy) and
  `ApplyPatchApproval` (legacy): binary approvals.

## Claude request kinds

`Claude--<RequestKind>[--<shape>].json`, one per kind of request Claude Code asks the user through
the claude-native hooks (`PermissionRequest` and `Elicitation`). Each file holds four entries,
shared by `claude_tests.rs` and `test_claude_fixture_round_trip` in
`tests/server/integration/test_sessions_permission_request_hook.py`:

- `claude`: the hook input Claude Code sends, with the hook client's `_omnigent_elicitation_id`.
- `elicitation`: the elicitation the server publishes for it, with `null` fields left out.
- `answer`: the `ElicitationResult` the app posts.
- `claude_result`: the hook output Claude Code receives for that answer.

Expected cards:

- `AskUserQuestion--SingleSelect`: one question; the header labels it, each option shows its
  description, and a typed ("Other") answer is allowed.
- `AskUserQuestion--MultiSelectWithOther`: several choices plus a typed one; Claude receives them
  joined by `", "`.
- `AskUserQuestion--FourQuestions`: four questions in one card, in order.
- `AskUserQuestion--PreviewWithNotes`: options with previews, shown apart from the descriptions;
  the question takes a note (`acceptsNotes`), posted in `_meta.notes`, which Claude receives with
  the chosen preview in `annotations`.
- `PermissionRequest--Bash--AlwaysAllowSuggestion`: Claude's `permission_suggestions` offered as
  one choice (`apply_suggestions`); the server applies its own copy.
- `PermissionRequest--Bash--DenyWithFeedback`: a decline whose reply reaches Claude.
- `PermissionRequest--Edit--AcceptEdits`: the accept-edits suggestion is the existing "accept all
  edits" choice, not offered twice.
- `PermissionRequest--Read--AddDirectories`: the directory suggestion is the directory choice.
- `PermissionRequest--WebFetch--RememberDomain`: the session domain rule and Claude's project rule.
- `ExitPlanMode--AutoMode`, `--AcceptEdits`: a plan approved into one of its `plan_modes`.
- `ExitPlanMode--ManualApproval`: a plain approval keeps asking before edits (`default`).
- `ExitPlanMode--KeepPlanning`: a decline whose reply says what to change.
- `Elicitation--Form`: an MCP server's form, as a native form.
- `Elicitation--Url`: an MCP server's URL-mode request, as a page card.
- `AskUserQuestion--NoUsableQuestion`: a question without options, for which the server sends no
  `ask_user_question`, only the preview: as on the web, the tool's approval; Claude then asks in
  its terminal.

## Omnigent's own agents, sub-agents and the other harnesses

`<Source>--<RequestKind>[--<shape>].json`, one request each unless noted. Each holds the
`elicitation` the server publishes, the `answer` the app posts, and usually the harness side: the
request it came from (`pi`, `opencode`, `agy`, `devin`, `cursor`, `kiro`, `acp`, `mcp`, `policy`,
`tool`) and what the harness receives back (`pi_response`, `opencode_answer`, `agy_response`,
`agy_tui_keys`, `devin_answers`, `cursor_keys`). Rust: `omni_tests.rs` (Omni, sub-agents) and
`harness_tests.rs`; server: the harness mapping's own tests (named in each test file).

- `Omni--PolicyAsk--ToolCall`: a policy ASK on an Omnigent tool (`build_elicitation_request_event`,
  URL mode on its `/approve/` page): an inline approval, never a page handoff.
- `Omni--PolicyAsk--HeldGate`: the held `/policies/evaluate` gate (`requestedSchema: {}`), for a
  harness tool and (`request_phase`) for a user message: approvals.
- `Omni--McpElicitation--Form` / `--Url`: an MCP server's `elicitation/create`: a typed form, and a
  page card (Done accepts).
- `Omni--McpElicitation--OptionalFields`: the schema a Python MCP server's Pydantic model
  produces: optional fields as `anyOf: [T, {"type": "null"}]` with `default: null`, and a
  `Literal` as `const`, the shapes the runner's own check accepts
  (`omnigent/tools/_elicitation_schema.py`). Optional native fields, a one-option choice, and an
  answer that check passes.
- `Omni--WorkflowRequestInput`: `sys_workflow_request_input` (on main): answers keyed by question
  text, the recommendation first and labelled, typed answers allowed.
- `Subagent--MirroredRequests`: `requests` from one child (`conv_child`), each mirrored into the
  parent (`conv_parent`) with `target_session_id`: a Codex free-text question, a Pi editor, a
  policy ASK, an MCP URL request, an Antigravity permission with persistence, and a Kiro
  delivery to resend. Each is answered from the parent and posted to the child.
- `Pi--Confirm`, `--Select`, `--Input`, `--Editor`: Pi's extension dialogs (SDK `pi` and
  `pi-native`). An editor's exact text, empty included, is its answer.
- `OpenCode--FormEveryField`: every `form.created` field type: options with a typed answer,
  multi-select, Yes/No and Done (options only), number and text (typed), hidden (left out).
- `Antigravity--AskQuestion` / `--Permission`: agy's question (a repeated option offered once; a
  question without options is a write-in) and its command permission with an always-allow pattern.
- `Devin--AskUserQuestion`, `Cursor--AskQuestion`: native question tools; answers keyed by text
  (Devin) and by id (Cursor).
- `Copilot--PermissionRequest--Shell`, `Acp--RequestPermission--Choice`: SDK permission cards: a
  binary approval, and ACP's permission options as a choice.
- `SdkPermission--Harnesses.json`: the same binary card from Cursor, Goose and Qwen (keyed by
  harness: `label`, the gated `tool_name` and `tool_input`, the `elicitation`, the `answer`),
  built by `_executor_adapter.py` `_permission_card`; server:
  `test_sdk_permission_card_is_the_shared_fixture`.
- `NativePermission--Harnesses.json`: each native harness's tool approval (keyed by harness: the
  `route` and `request` its runner-side mirror posts, the `elicitation`, the `answer` and the
  `harness_result` the mirror reads): Cursor, Goose, Hermes and qwen through their hooks, Kimi
  and Devin through the `PermissionRequest` route; Devin's decline carries a reply. Server:
  `test_native_permission_fixture_round_trip`.
- `Kiro--NativePermission--Ready` / `--Unconfirmed`: a verdict Kiro's terminal confirms. Every
  answer names `_meta.native_delivery_attempt`; while `sending` nothing can be sent, and an
  `unconfirmed` verdict can only be sent again as it was.

## Hand-built from the server's request shapes

- `FileChanges--ServerApprovalShapes.json`: elicitation requests keyed by label, each built with the
  formula of the server code that sends it: `routes_hooks.py` (native `PermissionRequest` hooks:
  `ToolName(<json.dumps(tool_input)[:1024]>)` plus `tool_name`), `_executor_adapter.py` (SDK
  harnesses, 300-character cap), `orchestration.py` policy evaluation
  (`json.dumps({"name", "arguments"})[:1024]`) and `_codex_elicitation.py` (`applyPatchApproval`
  with `fileChanges` and the sorted `files` list; `item/fileChange/requestApproval`, which carries
  no changes). The Codex `FileChange` uses the `{"type": ...}` tagging. Expected file changes:
  - `claude-edit`: `auth/session.rs`, modify, +3 −1; the message and the tool input come apart.
  - `claude-edit-cut`: the preview is cut inside `old_string`: the path, modify, no counts.
  - `claude-multiedit`: `README.md`, modify, +2 −1 (the batch's edits added up).
  - `claude-write`: `docs/notes.md`, write, +4, removals unknown.
  - `claude-notebook`: `analysis.ipynb`, modify, an inserted cell: +2 −0.
  - `claude-bash`: no files.
  - `devin-edit` (`oldText`/`newText` keys): `/repo/app.py`, modify, +1 −1.
  - `pi-sdk-write-cut`: cut inside an escape in `content`: the path, write, no counts.
  - `policy-sys-os-edit` (`mcp__omnigent__sys_os_edit`): `/repo/src/lib.rs`, modify, +1 −0.
  - `policy-apply-patch` (`changes: [{path, kind, diff}]`): `new.rs` create +1 −0, `old.rs`
    delete +0 −2, `main.rs` modify +1 −1, in that order.
  - `codex-apply-patch`: in `files` order, `main.rs` modify +2 −1, `new.rs` create +1 −0,
    `old.rs` delete +0 −1.
  - `codex-apply-patch-cut`: cut inside `big.rs`: `a.rs` modify +1 −1, `big.rs` create without
    counts, `z.rs` with no kind or counts (listed only in `files`).
  - `codex-file-change`: a request without matching item evidence has no file list.
