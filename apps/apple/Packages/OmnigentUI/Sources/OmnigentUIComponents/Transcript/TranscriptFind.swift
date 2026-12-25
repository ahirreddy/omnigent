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
    (isPresented, focusRequest) = (true, focusRequest + 1)
  }
  /// Steps to the next or previous matching row, wrapping at the ends.
  public func step(forward: Bool) {
    guard isPresented else {
      show()
      return
    }
    guard searchedQuery == query, !matches.isEmpty, let selected,
      let idx = matches.firstIndex(of: selected)
    else { return }
    self.selected = matches[(idx + (forward ? 1 : matches.count - 1)) % matches.count]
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
  func close() { (isPresented, matches, selected) = (false, [], nil) }
  nonisolated static func matchingRows(_ rows: [Row], query: String) -> [String] {
    let needle = query.trimmed
    guard !needle.isEmpty else { return [] }
    func has(_ text: String) -> Bool { text.localizedStandardContains(needle) }
    var matches: [String] = []
    for row in rows where !row.isActivityOnly {
      if Task.isCancelled { break }
      let act = row.activity.map {
        has($0.title) || has($0.summary) || $0.details.contains { has($0.text) || has($0.title) }
      }
      if has(row.text) || row.attachments.contains(where: { has($0.title) }) || act == true {
        matches.append(row.id)
      }
    }
    return matches
  }
}
extension NativeViewContext {
  /// The transcript or composer currently handling Edit > Find.
  public var transcriptFind: TranscriptFind? {
    get { self[TypeKey<TranscriptFind>.self] }
    set { self[TypeKey<TranscriptFind>.self] = newValue }
  }
  /// The window's message focus; `nil` where links can't point at messages.
  public var transcriptFocus: TranscriptFocus? {
    get { self[TypeKey<TranscriptFocus>.self] }
    set { self[TypeKey<TranscriptFocus>.self] = newValue }
  }
  /// Set by ``ConversationScreen``; `nil` leaves Send and Approve each with their own shortcut.
  public var commandReturnOwner: CommandReturnOwner? {
    get { self[TypeKey<CommandReturnOwner>.self] }
    set { self[TypeKey<CommandReturnOwner>.self] = newValue }
  }
}
struct TranscriptFindBar: SlotContent {
  let find: TranscriptFind
  let state: ConvState
  let liveRows: LiveTranscriptRows?
  let loadOlder: (() -> Void)?
  func makeView(in ctx: TabCtx) -> NativeView { FindRegion(self, in: ctx) }
  func update(_ view: NativeView, in ctx: TabCtx) { (view as? FindRegion)?.apply(self, in: ctx) }
}
private final class FindRegion: NativeSlot {
  private struct Request: Equatable {
    var sessionID, query: String
    var revision: UInt64
    var historyReads: Int
    var hasMoreHistory, loadingHistory: Bool
  }
  private var (input, ctx): (TranscriptFindBar, TabCtx)
  private let (observation, field, result) = (NativeObservation(), NativeSlot(), NativeSlot())
  private let (previous, nextMatch): (ContentAction, ContentAction)
  private var search: Task<Void, Never>?
  private var (request, lastPageStart) = (nil as Request?, nil as String?)
  private var (navigation, focusToken) = (0, nil as Int?)
  init(_ input: TranscriptFindBar, in ctx: TabCtx) {
    (self.input, self.ctx, navigation) = (input, ctx, input.find.navigationRequest)
    let find = input.find
    let stepBtn: (String, String, Bool) -> ContentAction = { title, sym, fwd in
      ctx.button(title, symbol: sym, iconOnly: true) { find.step(forward: fwd) }
    }
    previous = stepBtn("Previous Match", "chevron.up", false)
    nextMatch = stepBtn("Next Match", "chevron.down", true)
    super.init(frame: .zero)
    content = NativeStack.spread(
      field, [result, previous, nextMatch, ContentAction("Done", in: ctx) { find.close() }],
      spacing: 6, insets: .edges(10, 5))
    attachmentDidChange = { [weak self] in if $0 { self?.watch() } else { self?.stop() } }
    refreshField()
  }
  required init?(coder: NSCoder) { nil }
  func apply(_ input: TranscriptFindBar, in ctx: TabCtx) {
    (self.input, self.ctx) = (input, ctx)
    if contentIsAttached { watch() }
  }
  private func refreshField() {
    let find = input.find
    let text = NativeValue({ find.query }, { find.query = $0 })
    #if os(macOS)
      let bar = MacSearchField(
        text: text, placeholder: "Find in Conversation", identifier: "transcript-find-query",
        focusOnInsertion: true, dismiss: { find.close() }, focusToken: find.focusRequest,
        submit: { find.step(forward: true) })
      field.mount(bar, in: ctx)
    #else
      if field.content == nil {
        let editor = ContentField("Find in Conversation", text: text, in: ctx)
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
      let snap = input.liveRows?.read() ?? (rows: state.rows, revision: state.revision)
      let updated = Request(
        sessionID: state.header.id, query: find.query, revision: snap.revision,
        historyReads: state.historyReads, hasMoreHistory: state.hasMoreHistory,
        loadingHistory: state.isLoadingHistory)
      if request != updated { start(updated, rows: snap.rows) }
      if navigation != find.navigationRequest {
        navigation = find.navigationRequest
        if let sel = find.selected { ctx.transcriptFocus?.focus(sel, in: state.header.id) }
      }
      updateResult()
    }
  }
  private func updateResult() {
    let find = input.find
    (previous.isEnabled, nextMatch.isEnabled) = (!find.matches.isEmpty, !find.matches.isEmpty)
    result.content =
      if find.query.isEmpty { nil } else if search != nil || request?.loadingHistory == true {
        LoadingCaptionView(title: "Searching")
      } else if let selected = find.selected, let idx = find.matches.firstIndex(of: selected) {
        ctx.formDetail("\(idx + 1) of \(find.matches.count)")
      } else {
        ctx.formDetail(request?.hasMoreHistory == true ? "No loaded matches" : "No matches")
      }
  }
  private func start(_ updated: Request, rows: [Row]) {
    search?.cancel()
    search = nil
    let changed = request?.query != updated.query || request?.sessionID != updated.sessionID
    if changed { lastPageStart = nil }
    request = updated
    guard !updated.query.trimmed.isEmpty else {
      input.find.accept([], for: updated.query)
      return
    }
    search = Task { [weak self] in
      if changed { do { try await Task.sleep(for: .milliseconds(80)) } catch { return } }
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
@MainActor @Observable public final class TranscriptFocus {
  private var messageIDs: [String: String] = [:]
  /// The row a link just scrolled to, flashed for a moment as the web does.
  public private(set) var flashedRowID: String?
  @ObservationIgnored private var flashTimer: Task<Void, Never>?
  @ObservationIgnored var flashDuration: Duration = .seconds(2)
  /// Creates an empty focus.
  public init() {}
  /// Schedules `messageID` to be revealed when `sessionID`'s transcript is shown.
  public func focus(_ messageID: String, in sessionID: String) { messageIDs[sessionID] = messageID }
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
      guard await pauseFor(flashDuration) else { return }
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
      case .worked(_, let respID, _, _) where workID == nil && respID == messageID:
        workID = entry.id
      default: continue
      }
    }
    return workID
      ?? entries.first { entry in
        switch entry.segment {
        case .item(.message), .item(.activity): false
        default: entry.segment.items.contains { $0.rowIDs.contains(messageID) }
        }
      }?.id
  }
}
@MainActor final class TranscriptMessageFocus {
  private var (state, pages): (ConvState, Bool)
  private var (locate, show): ((String) -> String?, (String) -> Void)
  private var (readRows, loadOlder): (() -> (rows: [Row], revision: UInt64), () -> Void)
  private weak var focus: TranscriptFocus?
  private var (linked, settled, pageTop) = (nil as String?, nil as String?, nil as String?)
  private var (pending, awaitingPage) = (nil as Task<Void, Never>?, false)
  private let settle: Duration
  init(
    state: ConvState, pages: Bool, locate: @escaping (String) -> String?,
    readRows: @escaping () -> (rows: [Row], revision: UInt64), loadOlder: @escaping () -> Void,
    show: @escaping (String) -> Void, settle: Duration = .milliseconds(150)
  ) {
    (self.state, self.pages, self.locate, self.readRows) = (state, pages, locate, readRows)
    (self.loadOlder, self.show, self.settle) = (loadOlder, show, settle)
  }
  isolated deinit { pending?.cancel() }
  func update(_ latest: TranscriptMessageFocus, focus: TranscriptFocus?) {
    let old = state
    (state, pages, locate, readRows) = (latest.state, latest.pages, latest.locate, latest.readRows)
    (loadOlder, show) = (latest.loadOlder, latest.show)
    let req = focus?.messageID(in: sessionID)
    if old.header.id != sessionID || linked != req || self.focus !== focus {
      (self.focus, linked) = (focus, req)
      pending?.cancel()
      (settled, awaitingPage, pageTop) = (nil, false, nil)
      guard let req else { return }
      pending = Task { [weak self, settle] in
        guard await pauseFor(settle), let self, !Task.isCancelled, messageID == req else { return }
        settled = req
        attempt()
      }
    } else if !state.isLoadingHistory
      && (old.isLoadingHistory || old.historyReads != state.historyReads)
    {
      if awaitingPage {
        let prev = pageTop
        (awaitingPage, pageTop) = (false, nil)
        if let focus, readRows().rows.first?.id == prev { finish(focus) } else { attempt() }
      } else {
        attempt()
      }
    } else if old.revision != state.revision {
      attempt()
    }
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
    if read.rows.contains(where: { $0.id == messageID || $0.responseId == messageID }),
      read.revision != state.revision
    {
      return
    }
    if pages, state.hasMoreHistory {
      guard !awaitingPage, !state.isLoadingHistory else { return }
      (awaitingPage, pageTop) = (true, read.rows.first?.id)
      loadOlder()
    } else if !state.rows.isEmpty {
      finish(focus)
    }
  }
  private func finish(_ focus: TranscriptFocus) {
    (awaitingPage, pageTop) = (false, nil)
    focus.clear(sessionID)
  }
}
struct EmptyTranscriptView {
  let state: ConvState
  func makeView(in ctx: TabCtx) -> NativeView {
    let stack = vCol(Gap.small, insets: .edges(0, Self.loadingPadding), alignment: .center)
    if state.isHydrating {
      #if os(macOS)
        stack.append(TranscriptHistoryProgress().initialView(in: ctx))
      #else
        stack.append(TranscriptCollectionLoadingCaption(category: ctx.dynamicTypeSize.category))
      #endif
      return stack
    }
    guard Self.isEmpty(state) else { return NativeSlot() }
    if state.header.settings?.sideChatSourceId != nil, !state.hasMoreHistory {
      return SideChatIntro().makeView(in: ctx)
    }
    if !state.hasMoreHistory {
      let mascot = ctx.isActiveTabPane ? OttoView().makeView(in: ctx) : NativeView(frame: .zero)
      stack.append(SizedContent(mascot, width: Theme.Control.mascot, height: Theme.Control.mascot))
    }
    stack.append(ctx.text(Self.title(state), style: .title2, weight: .semibold))
    let detail = NativeLabel(Self.detail(state), font: ctx.font(.callout), secondary: true)
    detail.align(.center)
    stack.append(detail)
    return stack.named("transcript-empty")
  }
  static func isEmpty(_ state: ConvState) -> Bool {
    !state.isLoadingHistory && !state.isHydrating && state.turnStartedAt == nil
  }
  static let loadingTitle = "Loading conversation\u{2026}"
  static let loadingIdentifier = "transcript-loading"
  static let (loadingPadding, heading) = (Gap.section * 2, "What should we work on?")
  static func title(_ state: ConvState) -> String {
    state.hasMoreHistory ? "No messages on this page" : heading
  }
  static func detail(_ state: ConvState) -> String {
    state.hasMoreHistory
      ? "Load earlier messages to continue."
      : state.header.readOnly
        ? "This session has no messages yet." : "Send a message to get started."
  }
}
enum StatusBannerKind {
  case failure, uncertain, notice
  private var meta: (String, ThemeColor) {
    self == .failure
      ? ("exclamationmark.triangle.fill", Theme.failure)
      : self == .uncertain
        ? ("questionmark.circle.fill", Theme.warning)
        : ("arrow.turn.down.right", Theme.secondary)
  }
  var systemImage: String { meta.0 }
  var tint: ThemeColor { meta.1 }
}
struct StatusBanner {
  let kind: StatusBannerKind
  let title: String?
  let detail: String
  var copyText: String?
  let identifier: String
  var actions: [NativeView] = []
  func makeView(in ctx: TabCtx) -> NativeView {
    let body = contentLabel(
      detail, font: ctx.font(.callout), color: title == nil ? .primaryText : .secondaryText,
      selectable: true)
    let text = vCol(
      Gap.tiny, [title.map { ctx.text($0, style: .callout, weight: .semibold) }, body])
    let row = hRow(
      Gap.medium, alignment: .start, [contentIcon(kind.systemImage, color: ctx.tint(kind.tint))])
    row.append(text, share: 1)
    if let copyText {
      let label = kind == .failure ? "Copy Error" : "Copy"
      let menu = contentMenu("More", in: ctx) {
        [.item(label, symbol: "doc.on.doc") { Pasteboard.copy(copyText) }]
      }
      row.append(menu.named("\(identifier)-more"), fixed: Theme.Control.target)
    }
    let style = ThemeBackdrop.Style.card(
      tint: kind == .notice ? nil : kind.tint,
      stroke: kind == .notice ? nil : kind.tint.opacity(0.3))
    let stack = vCol([row], insets: .medium).card(style, in: ctx)
    if !actions.isEmpty {
      let buttons = hRow()
      buttons.appendSpace()
      for act in actions { buttons.append(act) }
      stack.append(buttons)
    }
    return stack.named(identifier)
  }
}
nonisolated struct TranscriptFailures: Equatable {
  var turnFailure, sessionError: String?
  init(_ state: ConvState) {
    let acts = state.rows.suffix(20).compactMap(\.activity)
    let shown = Set(acts.compactMap { $0.isFailure ? $0.summary : nil })
    let failure = state.header.failureMessage
    turnFailure = failure.flatMap { shown.contains($0) ? nil : $0 }
    sessionError = state.errorMessage.flatMap { $0 == failure || shown.contains($0) ? nil : $0 }
  }
}
struct ErrorBanner {
  let message: String
  var title: String?
  var dismiss, retry: (@MainActor () -> Void)?
  var dismissTitle = "Dismiss"
  var retryTitle = "Retry"
  var identifier = "session-error"
  func makeView(in ctx: TabCtx) -> NativeView {
    let actions = [
      dismiss.map { ctx.button(dismissTitle, id: "\(identifier)-dismiss", action: $0) },
      retry.map { ctx.button(retryTitle, id: "\(identifier)-retry", action: $0) },
    ].compactMap(\.self)
    return StatusBanner(
      kind: .failure, title: title, detail: message, copyText: message, identifier: identifier,
      actions: actions
    ).makeView(in: ctx).tabWith { $0.a11y(label: "Error: \(message)") }
  }
}
/// Identifies which control owns the Command-Return shortcut.
nonisolated public enum CommandReturnOwner: Hashable, Sendable {
  case send, approve
  /// Resolves whether Send or Approve owns Command-Return.
  public static func resolve(canSend: Bool, approvableCardID: String?) -> Self {
    canSend || approvableCardID == nil ? .send : .approve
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
