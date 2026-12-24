import Foundation
import OmnigentCoreFFI

@testable import OmnigentUIComponents

// Test-only convenience initializers for ViewState wrappers and core FFI records.
// swiftlint:disable discouraged_optional_boolean discouraged_optional_collection function_parameter_count

// MARK: - Transcript

nonisolated extension OmnigentCoreFFI.DetailSection {
  init(id: String, title: String, text: String) {
    self.init(id: id, title: title, text: text, isCode: false)
  }
}

nonisolated extension OmnigentCoreFFI.Attachment {
  init(
    id: String, kind: AttachmentKind, title: String, reference: String? = nil,
    mimeType: String? = nil
  ) {
    self.init(
      id: id, kind: kind, title: title, reference: reference, mimeType: mimeType, isEmbedded: false)
  }

  init(
    id: String, kind: AttachmentKind, title: String, reference: String? = nil, isEmbedded: Bool
  ) {
    self.init(
      id: id, kind: kind, title: title, reference: reference, mimeType: nil, isEmbedded: isEmbedded)
  }
}

nonisolated extension OmnigentCoreFFI.QuestionReply {
  init(answer: String) {
    self.init(question: nil, answer: answer)
  }
}

// MARK: - Decisions

nonisolated extension PermissionSuggestion {
  init(label: String) {
    self.init(label: label, persists: false)
  }
}

nonisolated extension CommandApproval {
  init(command: String) {
    self.init(command: command, cwd: nil, reason: nil)
  }
}

nonisolated extension NativeDelivery {
  init(state: NativeDeliveryState, attempt: String) {
    self.init(state: state, attempt: attempt, verdict: nil)
  }
}

nonisolated extension PermissionOptions {
  init(
    allowAllEdits: Bool = false, allowAutoMode: Bool = false,
    permissionDirectories: [String] = [], rememberLabel: String? = nil, plan: String? = nil,
    command: CommandApproval? = nil, execPolicyAmendment: [String]? = nil,
    persistModes: [PersistMode] = [], antigravity: AntigravityPermission? = nil,
    files: [DecisionFileChange] = [], suggestions: [PermissionSuggestion] = [],
    planModes: [PermissionMode] = [], nativeDelivery: NativeDelivery? = nil
  ) {
    self.init(
      allowAllEdits: allowAllEdits, allowAutoMode: allowAutoMode,
      permissionDirectories: permissionDirectories, rememberLabel: rememberLabel, plan: plan,
      command: command, execPolicyAmendment: execPolicyAmendment, persistModes: persistModes,
      antigravity: antigravity, fileChanges: files, suggestions: suggestions,
      planModes: planModes, nativeDelivery: nativeDelivery)
  }
}

nonisolated extension OmnigentUIComponents.DecisionCard {
  init(
    id: String, carryingSessionId: String, targetSessionId: String? = nil, title: String,
    detail: String, kind: DecisionKind, permissions: PermissionOptions = PermissionOptions(),
    phase: String? = nil, policyName: String? = nil, acceptsFeedback: Bool = false,
    answered: Bool = false, message: String? = nil, toolInput: String? = nil,
    agentKeepsWorking: Bool = false
  ) {
    self.init(
      OmnigentCoreFFI.DecisionCard(
        id: id, carryingSessionId: carryingSessionId,
        targetSessionId: targetSessionId ?? carryingSessionId, title: title, detail: detail,
        message: message, toolInput: toolInput, kind: kind, permissions: permissions, phase: phase,
        policyName: policyName, acceptsFeedback: acceptsFeedback, answered: answered,
        agentKeepsWorking: agentKeepsWorking))
  }
}

nonisolated extension FormOption {
  init(value: String, label: String, preview: String = "") {
    self.init(value: value, label: label, detail: "", preview: preview)
  }
}

nonisolated extension FormField {
  init(
    key: String, title: String, detail: String = "", kind: FieldKind, required: Bool = true,
    options: [FormOption] = [], allowsCustom: Bool = false, isSecret: Bool = false,
    exactText: Bool = false, minimum: Double? = nil, maximum: Double? = nil,
    maxLength: UInt64? = nil, minItems: UInt64? = nil, maxItems: UInt64? = nil,
    format: TextFormat? = nil, defaultValue: ElicitationValue? = nil,
    acceptsNotes: Bool = false
  ) {
    self.init(
      key: key, title: title, detail: detail, kind: kind, required: required, options: options,
      allowsCustom: allowsCustom, isSecret: isSecret, exactText: exactText, minimum: minimum,
      maximum: maximum, minLength: nil, maxLength: maxLength, minItems: minItems,
      maxItems: maxItems, format: format, defaultValue: defaultValue, acceptsNotes: acceptsNotes)
  }
}

nonisolated extension FormProblem {
  init(message: String, fieldKey: String? = nil) {
    self.init(fieldKey: fieldKey, message: message)
  }
}

nonisolated extension EditedFile {
  init(path: String, added: Int? = nil, removed: Int? = nil, kind: EditKind? = nil) {
    self.init(
      path: path, kind: kind,
      linesAdded: added.map { UInt32(max(0, $0)) },
      linesRemoved: removed.map { UInt32(max(0, $0)) })
  }
}

// MARK: - Conversation & Creation

nonisolated extension OmnigentCoreFFI.EventSection {
  init(id: String, title: String, summary: String, sessionId: String?) {
    self.init(id: id, title: title, summary: summary, details: [], sessionId: sessionId)
  }
}

nonisolated extension CreationHost {
  init(hostId: String, name: String, status: String, sandboxProvider: String? = nil) {
    self.init(
      hostId: hostId, name: name, status: status, sandboxProvider: sandboxProvider,
      configuredHarnesses: nil, isAvailable: status == "online" && sandboxProvider == nil)
  }
}

nonisolated extension CreationAgent {
  init(id: String, name: String, harness: String? = nil, description: String? = nil) {
    self.init(
      id: id, name: name, harness: harness, description: description, pickerSection: .agent)
  }
}

nonisolated extension CreationSelection {
  init(hostId: String, agentId: String) {
    self.init(hostId: hostId, agentId: agentId, workspace: "", model: nil)
  }
}

// MARK: - Composer

nonisolated extension SlashCommand {
  init(name: String, description: String = "", isSkill: Bool = false) {
    self.init(name: name, prefix: "/", description: description, isSkill: isSkill)
  }

  init(name: String, prefix: String, isSkill: Bool = false) {
    self.init(name: name, prefix: prefix, description: "", isSkill: isSkill)
  }
}

nonisolated extension ReplyQuote {
  init(text: String) {
    self.init(before: "", text: text)
  }
}

nonisolated extension ShellInput {
  init() {
    self.init(refusal: nil)
  }
}

// MARK: - Agents & Tasks

nonisolated extension AgentTreeNode {
  init(
    id: String, parentID: String? = nil, depth: Int = 0, name: String,
    harness: String? = nil, role: AgentTreeRole = .generic, activity: AgentTreeActivity = .idle,
    statusLabel: String = "Idle", statusDetail: String? = nil, isSettled: Bool = false,
    preview: String? = nil, routedModel: String? = nil, childCount: Int = 0
  ) {
    self.init(
      AgentNode(
        sessionId: id, parentId: parentID, depth: UInt32(max(0, depth)), name: name, role: role,
        activity: activity, statusLabel: statusLabel, statusDetail: statusDetail,
        isSettled: isSettled, preview: preview, routedModel: routedModel,
        childCount: UInt32(max(0, childCount)), isSideChat: false, harness: harness))
  }
}

nonisolated extension TaskRow {
  init(
    id: String, number: Int, name: String, state: TaskState, stateLabel: String,
    isNative: Bool = false, detail: TaskDetailLine? = nil, endedAt: Date? = nil,
    runningSince: Date? = nil, action: TaskMenuItem? = nil,
    markerRowID: String? = nil, dependsOn: [String] = [], goal: String? = nil,
    history: [TaskHistoryLine] = []
  ) {
    self.init(
      id: id, number: UInt32(max(0, number)), name: name, state: state, stateLabel: stateLabel,
      native: isNative, detail: detail, goal: goal,
      endedAt: endedAt.map { Int64($0.timeIntervalSince1970) },
      startedAt: runningSince.map { Int64($0.timeIntervalSince1970) },
      countsUp: runningSince != nil, action: action?.kind, actionTitle: action?.title,
      markerId: markerRowID, failedNames: [], dependsOnNames: dependsOn, pendingNames: [],
      history: history)
  }
}

nonisolated extension TasksView {
  init(
    planName: String? = nil, updatedAt: Date? = nil, summary: String,
    counts: [TaskCountLine] = [], paused: String? = nil, canStop: Bool = false,
    isStopping: Bool = false, canContinue: Bool = false, fromPlan: Bool = false,
    rows: [TaskRowState]
  ) {
    self.init(
      planName: planName, workflowId: nil, fromPlan: fromPlan,
      native: rows.allSatisfy(\.native),
      updatedAt: updatedAt.map { Int64($0.timeIntervalSince1970) },
      summary: summary, finished: UInt32(rows.count { $0.state == .done }), preview: nil,
      counts: counts, paused: paused, canStop: canStop, stopping: isStopping,
      canContinue: canContinue, rows: rows)
  }
}

// MARK: - Inbox

nonisolated extension InboxSuggestion {
  init(
    kindLabel: String, title: String, body: String, charts: [InboxChart] = [],
    links: [InboxLink] = [], actions: [String] = [], sourceTitle: String = "its session",
    dismissChoices: [InboxDismissChoice] = [], isAdvisor: Bool = false
  ) {
    let record = AgentInboxItemRecord(
      id: "", sourceSessionId: "", agentId: "", kind: "", kindLabel: kindLabel, title: title,
      bodyMd: body, preview: "", links: links,
      actions: actions.map { InboxActionRecord(label: $0, prompt: "") },
      charts: charts.map(\.record), isUnread: true, isOpen: true, createdAt: 0)
    self.init(
      record, sourceTitle: sourceTitle, dismissChoices: dismissChoices, isAdvisor: isAdvisor)
    self.record.kindLabel = kindLabel
  }
}

nonisolated extension InboxLinkRecord {
  init(title: String, sessionID: String? = nil, url: URL? = nil) {
    self.init(title: title, sessionId: sessionID, webUrl: url?.absoluteString)
  }
}

nonisolated extension AutomationFailureRecord {
  init(automationID: String, name: String, reason: String) {
    self.init(taskId: automationID, taskName: name, runId: "", reason: reason, at: 0)
  }
}

// MARK: - Pull Requests

nonisolated extension PullRequestCommit {
  init(
    sha: String, title: String, author: String?, date: Date?, headOf: [CommitHeadOf] = []
  ) {
    self.init(
      sha: sha, title: title, author: author, date: date?.formatted(.iso8601), headOf: headOf)
  }
}

nonisolated extension ReviewComment {
  init(id: String, author: String, date: Date?, body: String, url: URL?, hidden: Bool) {
    self.init(
      publication: nil, id: id, author: author, body: body,
      createdAt: date?.formatted(.iso8601), url: url?.absoluteString, minimized: hidden)
  }
}

nonisolated extension PullRequestReviewThreadState {
  init(id: String, lineLabel: String, comments: [PullRequestReviewCommentRow]) {
    let page = ReviewCommentPage(comments: comments, hasMore: false, nextCursor: nil, warning: nil)
    let thread = ReviewThread(
      id: id, path: "", side: nil, line: nil, startLine: nil, startSide: nil, originalLine: nil,
      originalStartLine: nil, onFile: true, resolved: false, outdated: false,
      canChangeResolution: false, canReply: false, diffHunk: "", comments: page)
    self.init(thread: thread)
    self.lineLabelOverride = lineLabel
  }
}

nonisolated extension PullRequestDetailViewState {
  init(
    url: String, title: String, numberLabel: String, status: PullRequestSummary.Status,
    context: String, providerName: String
  ) {
    let digits = numberLabel.drop(while: { !$0.isNumber })
    let prefix = String(numberLabel.prefix(numberLabel.count - digits.count))
    let number = UInt64(digits) ?? 0
    let checks = PullRequestChecks(
      passing: 0, failing: 0, pending: 0, cancelled: 0, skipped: 0, total: 0, partial: false,
      runs: [])
    let detail = PullRequestDetail(
      number: number, title: title, url: url, status: .open,
      condition: PullRequestCondition(status), author: nil, baseRef: nil, headRef: nil,
      headSha: nil, baseSha: nil, body: nil, checks: checks, checksSupported: true, comments: [],
      commentsPartial: false, timelineEvents: [], timelinePartial: false, reviewers: nil,
      labels: nil, mergeStateStatus: nil, reportsMergeState: false, autoMergeMethod: nil,
      headRepositoryUrl: nil)
    let capabilities = PullRequestCapabilities(
      labelEditing: false, merging: false, commentPosting: false, reviewerEditing: false,
      detailsEditing: false, attachmentUploads: false, reviewThreads: false,
      reviewThreadReplies: false, reviewThreadCreation: false, commitHistory: false,
      lineCounts: false, linkedPrDiff: false, accountSwitching: false, baseRemoteSelection: false,
      mergeAsAccount: false)
    self.init(
      detail: detail, capabilities: capabilities, numberPrefix: prefix.isEmpty ? "#" : prefix,
      context: context, providerName: providerName)
  }
}

nonisolated extension PullRequestTimelineEvent {
  init(
    id: String, kind: TimelineEventKind, author: String, date: Date?, sha: String?,
    message: String?, url: URL?
  ) {
    self.init(
      id: id, kind: kind, author: author, createdAt: date?.formatted(.iso8601),
      url: url?.absoluteString, sha: sha, message: message)
  }
}

// MARK: - Server Settings

nonisolated extension DefaultPolicyRecord {
  init(
    id: String, name: String, detail: String = "", isEnabled: Bool = true, isReadOnly: Bool = false
  ) {
    self.init(id: id, name: name, handler: detail, enabled: isEnabled, fromConfig: isReadOnly)
  }
}

nonisolated extension McpServiceRecord {
  init(
    id: String, name: String, detail: String = "", isConnected: Bool, tools: [String] = [],
    acceptsToken: Bool = false, canDisconnect: Bool = false, connectsInBrowser: Bool = false
  ) {
    self.init(
      id: id, title: name, description: detail.isEmpty ? nil : detail, connected: isConnected,
      tools: tools, acceptsToken: acceptsToken, canDisconnect: canDisconnect,
      connectsInBrowser: connectsInBrowser)
  }
}

nonisolated extension ProviderConnectionRecord {
  init(id: String, name: String = "", isConnected: Bool, account: String? = nil) {
    self.init(provider: id, connected: isConnected, account: account)
  }
}

nonisolated extension ServerMemberRecord {
  init(
    id: String, detail: String = "", isAdmin: Bool, canResetPassword: Bool = false,
    canRemove: Bool = false
  ) {
    self.init(
      id: id, isAdmin: isAdmin, createdAt: nil, lastLoginAt: nil, hasPassword: canResetPassword)
  }
}

nonisolated extension PolicyParam {
  init(
    id: String, kind: PolicyParamKind, detail: String? = nil, defaultValue: String = "",
    options: [String] = []
  ) {
    self.init(
      key: id, kind: kind, description: detail, defaultValue: defaultValue, options: options,
      required: false)
  }
}

nonisolated extension MemberInvite {
  init(url: String, expiresAt: Date? = nil) {
    self.init(
      url: url, expiresAt: expiresAt.map { Int64($0.timeIntervalSince1970) }, isAdmin: false)
  }
}

nonisolated extension SharingViewState {
  init(
    mode: String, modeChoices: [SettingChoice], modeEditable: Bool, publicSharing: Bool,
    publicSharingEditable: Bool, publicLevel: String? = nil,
    publicLevelChoices: [SettingChoice] = [], publicLevelEditable: Bool = false,
    defaultPublic: String? = nil, defaultPublicChoices: [SettingChoice] = [],
    defaultPublicEditable: Bool = false, nestedAgentDestinations: String? = nil,
    nestedAgentDestinationChoices: [SettingChoice] = [],
    nestedAgentDestinationsEditable: Bool = false
  ) {
    self.init(
      SharingSettingsRecord(
        mode: mode, modeEditable: modeEditable, modeOptions: modeChoices.map(\.id),
        publicSharing: publicSharing, publicSharingEditable: publicSharingEditable,
        publicMaxLevel: publicLevel, publicMaxLevelEditable: publicLevelEditable,
        publicMaxLevelOptions: publicLevelChoices.map(\.id), defaultPublicSessions: defaultPublic,
        defaultPublicSessionsEditable: defaultPublicEditable,
        defaultPublicSessionsOptions: defaultPublicChoices.map(\.id),
        nestedAgentDestinations: nestedAgentDestinations,
        nestedAgentDestinationsEditable: nestedAgentDestinationsEditable,
        nestedAgentDestinationsOptions: nestedAgentDestinationChoices.map(\.id)))
  }
}

// MARK: - Liveness, Automations, Workflows, Usage, Fork

nonisolated extension SessionLiveness.Signals {
  init(runnerOnline: Bool?, hostOnline: Bool?, hostID: String?) {
    self.init(
      sandbox: SandboxSignals(
        launch: nil, profile: nil, hostSandbox: nil, hostId: hostID, hostOnline: hostOnline,
        runnerOnline: runnerOnline, hostResumable: false, turnActive: false, canEdit: true,
        isOwner: true))
  }
}

nonisolated extension AutomationRow {
  init(
    id: String, name: String, scheduleText: String, nextRunText: String? = nil,
    isPaused: Bool = false
  ) {
    let automation = Automation(
      id: id, name: name, prompt: "", workflowId: nil, workflowDetails: nil, rrule: "",
      scheduleText: scheduleText, agentId: "", timezone: "", continuesSession: false,
      state: isPaused ? .paused : .active, nextRunAt: nil, lastRunAt: nil, lastRunStatus: nil,
      lastRunSessionId: nil, updatedAt: 0, modelOverride: nil, reasoningEffort: nil,
      permissionMode: nil, sessionId: nil, hostId: nil, workspace: nil, baseBranch: nil,
      runsInSandbox: false, projectId: nil, isTrigger: false, mcpServices: [], maxCostUsd: nil,
      sourceSessionId: nil, sharedWithMe: false, ownerName: "", shareable: false)
    self.init(automation, now: .now)
    self.nextRunText = nextRunText
  }
}

nonisolated extension WorkflowRowState {
  init(id: String, name: String, description: String) {
    self.init(
      SavedWorkflow(
        id: id, name: name, description: description, isDraft: false, sharedWithMe: false,
        ownerDisplayName: nil, shareable: false, createdAt: 0, updatedAt: 0))
  }
}

nonisolated extension WorkflowStepState {
  init(
    id: String, number: Int, name: String, goal: String? = nil, row: Int = 0, halfColumn: Int = 0
  ) {
    let step = PlanStep(id: id, name: name, goal: goal, dependsOn: [])
    let node = StepNode(
      id: id, number: UInt32(clamping: number), row: UInt32(clamping: row),
      halfColumn: UInt32(clamping: halfColumn))
    self.init(step: step, node: node)
  }
}

nonisolated extension WorkflowGraphState {
  init(steps: [WorkflowStepState], edges: [StepEdge], rows: Int, columns: Int) {
    self.init(steps: [])
    self.steps = steps
    self.layout = StepsLayout(
      nodes: steps.map(\.node), edges: edges, rows: UInt32(clamping: rows),
      columns: UInt32(clamping: columns))
  }
}

nonisolated extension UsageSessionRow {
  init(
    id: String, title: String, model: String, harness: String, updatedAt: Date, costUSD: Double,
    costText: String? = nil
  ) {
    let models = model.isEmpty ? [] : [OmnigentCoreFFI.ModelCost(model: model, costUsd: costUSD)]
    self.init(
      SessionUsage(
        id: id, title: title, createdAt: 0, updatedAt: Int64(updatedAt.timeIntervalSince1970),
        costUsd: costUSD, models: models, harness: harness))
  }
}

nonisolated extension ForkHost {
  init(id: String, name: String, unavailableReason: String? = nil) {
    self.init(hostId: id, name: name, unavailableReason: unavailableReason)
  }
}

// swiftlint:enable discouraged_optional_boolean discouraged_optional_collection function_parameter_count
