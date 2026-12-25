import Foundation
public import Observation
import OmnigentCoreFFI
public import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

/// Observable search state for finding matches in a conversation transcript.
@MainActor @Observable public final class TranscriptFind {
  var isPresented = false
  var query = ""
  var focusRequest = 0
  private(set) var matches: [String] = []
  private(set) var selected: String?
  private(set) var navigationRequest = 0
  private var searchedQuery = ""

  /// Opens or refocuses the find field, optionally seeding it with `selection`.
  public func show(selection: String? = nil) {
    if let selection { query = selection }
    isPresented = true
    focusRequest += 1
  }

  /// Steps to the next or previous matching row, wrapping at the ends.
  public func step(forward: Bool) {
    guard isPresented else {
      show()
      return
    }
    guard searchedQuery == query, !matches.isEmpty, let selected,
      let index = matches.firstIndex(of: selected)
    else { return }
    self.selected = matches[(index + (forward ? 1 : matches.count - 1)) % matches.count]
    navigationRequest += 1
  }
  func accept(_ ids: [String], for text: String) {
    guard isPresented, query == text else { return }
    matches = ids
    if searchedQuery != text || selected.map(ids.contains) != true {
      selected = ids.first
      if selected != nil { navigationRequest += 1 }
    }
    searchedQuery = text
  }
  func close() {
    isPresented = false
    matches = []
    selected = nil
  }
  nonisolated static func matchingRows(_ rows: [Row], query: String) -> [String] {
    let needle = query.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !needle.isEmpty else { return [] }
    var matches: [String] = []
    for row in rows where !row.isActivityOnly {
      if Task.isCancelled { break }
      func contains(_ text: String) -> Bool { text.localizedStandardContains(needle) }
      if contains(row.text) || row.attachments.contains(where: { contains($0.title) })
        || row.activity.map({ activity in
          contains(activity.title) || contains(activity.summary)
            || activity.details.contains { contains($0.text) || contains($0.title) }
        }) == true
      {
        matches.append(row.id)
      }
    }
    return matches
  }
}

extension NativeViewContext {
  /// The transcript or composer currently handling Edit > Find.
  public var transcriptFind: TranscriptFind? {
    get { self[TranscriptFindOption.self] }
    set { self[TranscriptFindOption.self] = newValue }
  }

  private enum TranscriptFindOption: NativeContextKey {
    static let defaultValue: TranscriptFind? = nil
  }
}

struct TranscriptFindBar {
  let find: TranscriptFind
  let state: ConversationViewState
  let liveRows: LiveTranscriptRows?
  let loadOlder: (() -> Void)?
  func makeView(in context: NativeViewContext) -> NativeView { FindRegion(self, in: context) }
  func update(_ view: NativeView, in context: NativeViewContext) {
    (view as? FindRegion)?.apply(self, in: context)
  }
}

private final class FindRegion: NativeSlot {
  private var input: TranscriptFindBar
  private var context: NativeViewContext
  private let observation = NativeObservation()
  private let field = NativeSlot(frame: .zero)
  private let result = NativeSlot(frame: .zero)
  private let previous: ContentAction
  private let nextMatch: ContentAction
  private var search: Task<Void, Never>?
  private var request: Request?
  private var lastPageStart: String?
  private var navigation: Int
  private var focusToken: Int?

  private struct Request: Equatable {
    var sessionID: String
    var query: String
    var revision: UInt64
    var historyReads: Int
    var hasMoreHistory: Bool
    var loadingHistory: Bool
  }
  init(_ input: TranscriptFindBar, in context: NativeViewContext) {
    (self.input, self.context) = (input, context)
    let find = input.find
    navigation = find.navigationRequest
    previous = ContentAction("Previous Match", symbol: "chevron.up", iconOnly: true, in: context) {
      find.step(forward: false)
    }
    nextMatch = ContentAction("Next Match", symbol: "chevron.down", iconOnly: true, in: context) {
      find.step(forward: true)
    }
    super.init(frame: .zero)
    let line = NativeStack(
      .horizontal, spacing: 6, insets: .init(horizontal: 10, vertical: 5), alignment: .center)
    line.append(field, share: 1)
    line.append(result)
    line.append(previous)
    line.append(nextMatch)
    line.append(ContentAction("Done", in: context) { find.close() })
    content = line
    attachmentDidChange = { [weak self] mounted in
      guard let self else { return }
      if mounted { self.watch() } else { self.stop() }
    }
    refreshField()
  }
  required init?(coder: NSCoder) { nil }
  func apply(_ input: TranscriptFindBar, in context: NativeViewContext) {
    (self.input, self.context) = (input, context)
    if contentIsAttached { watch() }
  }
  private func refreshField() {
    let find = input.find
    let text = NativeValue(get: { find.query }, set: { find.query = $0 })
    #if os(macOS)
      field.mount(
        MacSearchField(
          text: text, placeholder: "Find in Conversation", identifier: "transcript-find-query",
          focusOnInsertion: true, dismiss: { find.close() }, focusToken: find.focusRequest,
          submit: { find.step(forward: true) }), in: context)
    #else
      if field.content == nil {
        let editor = ContentField("Find in Conversation", text: text, in: context)
        editor.identifyEditor("transcript-find-query")
        editor.onSubmit = { find.step(forward: true) }
        field.content = editor
      }
      if focusToken != find.focusRequest {
        focusToken = find.focusRequest
        (field.content as? ContentField)?.focusWhenShown()
      }
    #endif
  }
  private func stop() {
    observation.cancel()
    search?.cancel()
    (search, request) = (nil, nil)
  }
  private func watch() {
    observation.observe { [weak self] in
      guard let self else { return }
      let find = input.find
      guard find.isPresented else {
        stop()
        return
      }
      refreshField()
      let state = input.liveRows?.applyingHistory(to: input.state) ?? input.state
      let snapshot = input.liveRows?.read() ?? (rows: state.rows, revision: state.revision)
      let updated = Request(
        sessionID: state.header.id, query: find.query, revision: snapshot.revision,
        historyReads: state.historyReads, hasMoreHistory: state.hasMoreHistory,
        loadingHistory: state.isLoadingHistory)
      if request != updated { start(updated, rows: snapshot.rows) }
      if navigation != find.navigationRequest {
        navigation = find.navigationRequest
        if let selected = find.selected {
          context.transcriptFocus?.focus(selected, in: state.header.id)
        }
      }
      updateResult()
    }
  }
  private func updateResult() {
    let find = input.find
    previous.isEnabled = !find.matches.isEmpty
    nextMatch.isEnabled = previous.isEnabled
    if find.query.isEmpty {
      result.content = nil
    } else if search != nil || request?.loadingHistory == true {
      result.content = LoadingCaptionView(title: "Searching")
    } else if let selected = find.selected, let index = find.matches.firstIndex(of: selected) {
      result.content = context.formDetail("\(index + 1) of \(find.matches.count)")
    } else {
      result.content = context.formDetail(
        request?.hasMoreHistory == true ? "No loaded matches" : "No matches")
    }
  }
  private func start(_ updated: Request, rows: [Row]) {
    search?.cancel()
    search = nil
    let changed = request?.query != updated.query || request?.sessionID != updated.sessionID
    if changed { lastPageStart = nil }
    request = updated
    guard !updated.query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
      input.find.accept([], for: updated.query)
      return
    }
    search = Task { [weak self] in
      if changed {
        do { try await Task.sleep(for: .milliseconds(80)) } catch { return }
      }
      let worker = Task.detached(priority: .userInitiated) {
        TranscriptFind.matchingRows(rows, query: updated.query)
      }
      let matches = await withTaskCancellationHandler {
        await worker.value
      } onCancel: {
        worker.cancel()
      }
      guard !Task.isCancelled, let self, request == updated, input.find.query == updated.query
      else { return }
      search = nil
      input.find.accept(matches, for: updated.query)
      updateResult()
      if updated.hasMoreHistory, !updated.loadingHistory, let start = rows.first?.id,
        lastPageStart != start, let loadOlder = input.loadOlder
      {
        lastPageStart = start
        loadOlder()
      }
    }
  }
}

/// Messages to scroll to and highlight, by session: the web's `?message=<id>` links.
@MainActor
@Observable
public final class TranscriptFocus {
  private var messageIDs: [String: String] = [:]
  /// The row a link just scrolled to, flashed for a moment as the web does.
  public private(set) var flashedRowID: String?
  @ObservationIgnored private var flashTimer: Task<Void, Never>?
  @ObservationIgnored var flashDuration: Duration = .seconds(2)

  /// Creates an empty focus.
  public init() {}

  /// Schedules `messageID` to be revealed when `sessionID`'s transcript is shown.
  public func focus(_ messageID: String, in sessionID: String) {
    messageIDs[sessionID] = messageID
  }

  /// Returns the waiting message id for `sessionID`, if any.
  public func messageID(in sessionID: String) -> String? { messageIDs[sessionID] }

  /// Drops `sessionID`'s waiting message.
  public func clear(_ sessionID: String) {
    if messageIDs[sessionID] != nil { messageIDs[sessionID] = nil }
  }
  func flash(_ rowID: String) {
    flashedRowID = rowID
    flashTimer?.cancel()
    flashTimer = Task { [weak self, flashDuration] in
      do { try await Task.sleep(for: Theme.Timing.pause(flashDuration)) } catch { return }
      self?.flashedRowID = nil
    }
  }
  nonisolated static func entryID(forMessage messageID: String, in entries: [SegmentEntry])
    -> String?
  {
    if entries.contains(where: { $0.id == messageID }) { return messageID }
    var workID: String?
    for entry in entries.reversed() {
      switch entry.segment {
      case .item(.message(let row)) where row.role == .assistant && row.responseId == messageID:
        return entry.id
      case .worked(_, let responseID, _, _) where workID == nil && responseID == messageID:
        workID = entry.id
      default: continue
      }
    }
    if let workID { return workID }
    return entries.first { entry in
      switch entry.segment {
      case .item(.message), .item(.activity): return false
      default: return entry.segment.items.contains { $0.rowIDs.contains(messageID) }
      }
    }?.id
  }
}

extension NativeViewContext {
  /// The window's message focus; `nil` where links can't point at messages.
  public var transcriptFocus: TranscriptFocus? {
    get { self[TranscriptFocusOption.self] }
    set { self[TranscriptFocusOption.self] = newValue }
  }

  private enum TranscriptFocusOption: NativeContextKey {
    static let defaultValue: TranscriptFocus? = nil
  }
}

@MainActor final class TranscriptMessageFocus {
  private var state: ConversationViewState
  private var pages: Bool
  private var locate: (String) -> String?
  private var readRows: () -> (rows: [Row], revision: UInt64)
  private var loadOlder: () -> Void
  private var show: (String) -> Void
  private weak var focus: TranscriptFocus?
  private var linked: String?
  private var pending: Task<Void, Never>?
  private var settled: String?
  private var pageRequest: PageRequest?
  private let settle: Duration
  init(
    state: ConversationViewState, pages: Bool,
    locate: @escaping (String) -> String?,
    readRows: @escaping () -> (rows: [Row], revision: UInt64),
    loadOlder: @escaping () -> Void, show: @escaping (String) -> Void,
    settle: Duration = .milliseconds(150)
  ) {
    (self.state, self.pages, self.locate, self.readRows) = (state, pages, locate, readRows)
    (self.loadOlder, self.show, self.settle) = (loadOlder, show, settle)
  }
  isolated deinit { pending?.cancel() }
  func update(_ latest: TranscriptMessageFocus, focus: TranscriptFocus?) {
    let old = state
    state = latest.state
    pages = latest.pages
    locate = latest.locate
    readRows = latest.readRows
    loadOlder = latest.loadOlder
    show = latest.show
    let request = focus?.messageID(in: sessionID)
    if old.header.id != sessionID || linked != request || self.focus !== focus {
      self.focus = focus
      linked = request
      pending?.cancel()
      (settled, pageRequest) = (nil, nil)
      guard let request else { return }
      pending = Task { [weak self, settle] in
        do { try await Task.sleep(for: Theme.Timing.pause(settle)) } catch { return }
        guard let self, !Task.isCancelled, messageID == request else { return }
        settled = request
        attempt()
      }
    } else if !state.isLoadingHistory
      && (old.isLoadingHistory || old.historyReads != state.historyReads)
    {
      readEnded()
    } else if old.revision != state.revision {
      attempt()
    }
  }

  private struct PageRequest: Equatable {
    var topRowID: String?
  }
  private var sessionID: String { state.header.id }
  private var messageID: String? { focus?.messageID(in: sessionID) }
  private func attempt() {
    guard let focus, let messageID, settled == messageID else { return }
    if let target = locate(messageID) {
      finish(focus)
      show(target)
      focus.flash(target)
      return
    }
    let read = readRows()
    let isRead = read.rows.contains { $0.id == messageID || $0.responseId == messageID }
    if isRead, read.revision != state.revision {
      return  // The list shows it with its next rows, which try again.
    }
    if pages, state.hasMoreHistory {
      guard pageRequest == nil, !state.isLoadingHistory else { return }
      pageRequest = PageRequest(topRowID: read.rows.first?.id)
      loadOlder()
    } else if !state.rows.isEmpty {
      finish(focus)
    }
  }
  private func readEnded() {
    guard let request = pageRequest else {
      attempt()
      return
    }
    pageRequest = nil
    if let focus, readRows().rows.first?.id == request.topRowID {
      finish(focus)
    } else {
      attempt()
    }
  }
  private func finish(_ focus: TranscriptFocus) {
    pageRequest = nil
    focus.clear(sessionID)
  }
}

struct EmptyTranscriptView {
  let state: ConversationViewState
  func makeView(in context: NativeViewContext) -> NativeView {
    let stack = NativeStack(
      .vertical, spacing: Theme.Spacing.small,
      insets: .init(horizontal: 0, vertical: Self.loadingPadding), alignment: .center)
    if state.isHydrating {
      #if os(macOS)
        stack.append(TranscriptHistoryProgress().initialView(in: context))
        return stack
      #else
        stack.append(TranscriptCollectionLoadingCaption(category: context.dynamicTypeSize.category))
        return stack
      #endif
    }
    guard Self.isEmpty(state) else { return NativeSlot(frame: .zero) }
    if state.header.settings?.sideChatSourceId != nil, !state.hasMoreHistory {
      return SideChatIntro().makeView(in: context)
    }
    if !state.hasMoreHistory {
      let mascot =
        context.isActiveTabPane ? OttoView().makeView(in: context) : NativeView(frame: .zero)
      stack.append(SizedContent(mascot, width: Theme.Control.mascot, height: Theme.Control.mascot))
    }
    stack.append(contentLabel(Self.title(state), font: context.font(.title2, weight: .semibold)))
    let detail = NativeLabel(Self.detail(state), font: context.font(.callout), secondary: true)
    detail.align(.center)
    stack.append(detail)
    return stack.named("transcript-empty")
  }
  static func isEmpty(_ state: ConversationViewState) -> Bool {
    !state.isLoadingHistory && !state.isHydrating && state.turnStartedAt == nil
  }
  static let loadingTitle = "Loading conversation\u{2026}"
  static let loadingIdentifier = "transcript-loading"
  static let loadingPadding = Theme.Spacing.section * 2
  static let heading = "What should we work on?"
  static func title(_ state: ConversationViewState) -> String {
    state.hasMoreHistory ? "No messages on this page" : heading
  }
  static func detail(_ state: ConversationViewState) -> String {
    if state.hasMoreHistory { return "Load earlier messages to continue." }
    if state.header.readOnly { return "This session has no messages yet." }
    return "Send a message to get started."
  }
}

enum StatusBannerKind {
  case failure
  case uncertain
  case notice
  var systemImage: String {
    switch self {
    case .failure: "exclamationmark.triangle.fill"
    case .uncertain: "questionmark.circle.fill"
    case .notice: "arrow.turn.down.right"
    }
  }
  var tint: ThemeColor {
    switch self {
    case .failure: Theme.failure
    case .uncertain: Theme.warning
    case .notice: Theme.secondary
    }
  }
}

struct StatusBanner {
  let kind: StatusBannerKind
  let title: String?
  let detail: String
  var copyText: String?
  let identifier: String
  var actions: [NativeView] = []
  func makeView(in context: NativeViewContext) -> NativeView {
    let stack = NativeStack(
      .vertical, spacing: Theme.Spacing.small, insets: .init(Theme.Spacing.medium))
    let row = NativeStack(.horizontal, spacing: Theme.Spacing.medium, alignment: .start)
    row.append(contentIcon(kind.systemImage, color: kind.tint.resolve(in: context)))
    let text = NativeStack(.vertical, spacing: Theme.Spacing.tiny)
    if let title {
      text.append(contentLabel(title, font: context.font(.callout, weight: .semibold)))
    }
    text.append(
      contentLabel(
        detail, font: context.font(.callout), color: title == nil ? .primaryText : .secondaryText,
        selectable: true))
    row.append(text, share: 1)
    if let copyText {
      let menu = contentMenu("More", in: context) {
        [
          .action(
            .init(title: kind == .failure ? "Copy Error" : "Copy", symbol: "doc.on.doc") {
              Pasteboard.copy(copyText)
            })
        ]
      }
      row.append(menu.named("\(identifier)-more"), fixed: Theme.Control.target)
    }
    stack.append(row)
    if !actions.isEmpty {
      let buttons = NativeStack(.horizontal, spacing: Theme.Spacing.small, alignment: .center)
      buttons.appendSpace()
      for action in actions { buttons.append(action) }
      stack.append(buttons)
    }
    stack.backdrop = ThemeBackdrop(
      .card(
        tint: kind == .notice ? nil : kind.tint,
        stroke: kind == .notice ? nil : kind.tint.opacity(0.3)), in: context,
      radius: Theme.Radius.medium)
    return stack.named(identifier)
  }
}

struct SupersededBanner {
  let section: EventSection
  let target: String
  func makeView(in context: NativeViewContext) -> NativeView {
    var banner = StatusBanner(
      kind: .notice, title: section.title, detail: section.summary, identifier: "session-superseded"
    )
    if let open = context.conversationActions.openSession {
      banner.actions.append(
        ContentAction("Open", in: context) { open(target) }.named("session-open-successor"))
    }
    return banner.makeView(in: context)
  }
}

nonisolated struct TranscriptFailures: Equatable {
  var turnFailure: String?
  var sessionError: String?
  init(_ state: ConversationViewState) {
    let shownInRows = Set(
      state.rows.suffix(20).compactMap { row in
        row.activity?.isFailure == true ? row.activity?.summary : nil
      })
    let failure = state.header.failureMessage
    turnFailure = failure.flatMap { shownInRows.contains($0) ? nil : $0 }
    sessionError = state.errorMessage.flatMap {
      $0 == failure || shownInRows.contains($0) ? nil : $0
    }
  }
}

struct FailureBanner {
  let message: String
  let resume: (@MainActor () -> Void)?
  private static let title = "The last turn failed"
  func makeView(in context: NativeViewContext) -> NativeView {
    var banner = StatusBanner(
      kind: .failure, title: Self.title, detail: message, copyText: message,
      identifier: "turn-failure")
    if let resume {
      banner.actions.append(
        ContentAction("Resume session", in: context, action: resume).named("turn-failure-resume"))
    }
    return banner.makeView(in: context)
  }
}

struct StartupLine {
  let section: EventSection
  func makeView(in context: NativeViewContext) -> NativeView {
    if section.details.first?.text == "failed" {
      let error = section.details.first { $0.id == "error" }?.text ?? ""
      return StatusBanner(
        kind: .failure, title: section.summary, detail: error, copyText: error,
        identifier: "sandbox-failed"
      ).makeView(in: context)
    }
    return LoadingCaptionView(title: section.summary).named("startup-line")
  }
}

struct ErrorBanner {
  let message: String
  var title: String?
  var dismiss: (@MainActor () -> Void)?
  var retry: (@MainActor () -> Void)?
  var dismissTitle = "Dismiss"
  var retryTitle = "Retry"
  var identifier = "session-error"
  func makeView(in context: NativeViewContext) -> NativeView {
    var banner = StatusBanner(
      kind: .failure, title: title, detail: message, copyText: message, identifier: identifier)
    if let dismiss {
      banner.actions.append(
        ContentAction(dismissTitle, in: context, action: dismiss).named("\(identifier)-dismiss"))
    }
    if let retry {
      banner.actions.append(
        ContentAction(retryTitle, in: context, action: retry).named("\(identifier)-retry"))
    }
    let view = banner.makeView(in: context)
    view.configureAccessibility(label: "Error: \(message)")
    return view
  }
}

/// Identifies which control owns the Command-Return shortcut.
nonisolated public enum CommandReturnOwner: Hashable, Sendable {
  case send
  case approve

  /// Resolves whether Send or Approve owns Command-Return.
  public static func resolve(canSend: Bool, approvableCardID: String?) -> Self {
    if canSend || approvableCardID == nil { return .send }
    return .approve
  }
}

extension NativeViewContext {
  /// Set by ``ConversationScreen``; `nil` leaves Send and Approve each with their own shortcut.
  public var commandReturnOwner: CommandReturnOwner? {
    get { self[CommandReturnOwnerOption.self] }
    set { self[CommandReturnOwnerOption.self] = newValue }
  }

  private enum CommandReturnOwnerOption: NativeContextKey {
    static let defaultValue: CommandReturnOwner? = nil
  }
}

@MainActor
@Observable
final class DraftPresence {
  private(set) var hasText = false
  func report(_ hasText: Bool) {
    if hasText != self.hasText { self.hasText = hasText }
  }
}

@MainActor
struct CommandReturnArbitration {
  let presence: DraftPresence
  let sendIsOpen: Bool
  let hasAttachedContent: Bool
  let approvableCardID: String?
  var canSend: Bool {
    let hasText = presence.hasText
    return sendIsOpen && (hasText || hasAttachedContent)
  }
  var offersSend: Bool { approvableCardID == nil ? sendIsOpen : canSend }
  var owner: CommandReturnOwner {
    guard let approvableCardID else { return .send }
    return .resolve(canSend: canSend, approvableCardID: approvableCardID)
  }
}

#if os(macOS)
  enum OwedFocus {
    static func isFree(firstResponder: NSResponder?) -> Bool { !(firstResponder is NSText) }
  }
#endif

enum ComposerShowingKey {
  static func keepsFocusElsewhere(isKeyDown: Bool, hasCommand: Bool) -> Bool {
    isKeyDown && !hasCommand
  }
}
