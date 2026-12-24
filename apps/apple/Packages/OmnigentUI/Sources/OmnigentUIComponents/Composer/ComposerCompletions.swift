import CoreGraphics
import Foundation
import OmnigentCoreFFI
import OmnigentPlatform
import OmnigentWorkspaceUI

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

/// `/` command and `@` mention completions for the current draft.
///
/// `/` (or `$`) opens commands at the start of the draft and skills after other text, under
/// "Commands" and "Skills" headers. `@` browses the workspace like the web: `@src/` lists `src`,
/// `@src/ma` filters it, and a folder row opens the folder (Return) or attaches it whole (Tab).
struct ComposerCompletions {
  struct Item: Identifiable, Hashable {
    let id: String
    let title: String
    let detail: String
    let replacement: String
    let systemImage: String
    /// The workspace path of an `@` row.
    var mentionPath: String?
    /// The header this row starts ("Commands", "Skills"), if any.
    var section: String?

    /// An `@` folder row: Return opens it, Tab or its button attaches it whole.
    var isFolder: Bool { mentionPath?.hasSuffix("/") == true }
  }

  /// The most `@` rows listed for one folder, as on the web.
  static let mentionLimit = 50

  let items: [Item]
  /// The folder an `@` mention is browsing (`""` for the workspace root); `nil` for commands.
  let mentionFolder: String?
  private let prefixRange: Range<String.Index>?
  private let draft: String

  init(draft: String, commands: [SlashCommand], mentions: [String]) {
    self.draft = draft
    if !commands.isEmpty, let token = Self.commandToken(in: draft) {
      let isInline = !draft[..<token.lowerBound].allSatisfy(\.isWhitespace)
      items = Self.commandItems(
        token: String(draft[token]), commands: isInline ? commands.filter(\.isSkill) : commands)
      prefixRange = token
      mentionFolder = nil
      return
    }
    if !mentions.isEmpty,
      let mentionStart = OmnigentWorkspaceUI.WorkspacePaths.mentionStart(in: draft)
    {
      let query = String(draft[draft.index(after: mentionStart)...])
      items = Self.mentionItems(query: query, candidates: mentions)
      prefixRange = mentionStart..<draft.endIndex
      mentionFolder = query.lastIndex(of: "/").map { String(query[..<$0]) } ?? ""
      return
    }
    items = []
    prefixRange = nil
    mentionFolder = nil
  }

  /// The `/` or `$` token being typed at the end of the draft: at the start or after
  /// whitespace, made of letters, digits, `_`, `:` and `-`.
  static func commandToken(in draft: String) -> Range<String.Index>? {
    let start = draft.lastIndex(where: \.isWhitespace).map { draft.index(after: $0) }
    let tokenStart = start ?? draft.startIndex
    guard tokenStart < draft.endIndex, let typed = draft[tokenStart...].first,
      typed == "/" || typed == "$"
    else { return nil }
    let name = draft[draft.index(after: tokenStart)...]
    let allowed = name.allSatisfy { $0.isLetter || $0.isNumber || "_:-".contains($0) }
    return allowed ? tokenStart..<draft.endIndex : nil
  }

  /// Commands for the typed token, names that start with the query first; built-ins, then
  /// skills. `/` lists every command; `$` lists the ones typed with `$`. A token that already
  /// names its only match offers nothing, so Return sends it.
  private static func commandItems(token: String, commands: [SlashCommand]) -> [Item] {
    let typed = String(token.prefix(1))
    let query = token.dropFirst().lowercased()
    let offered = commands.filter { typed == "/" || $0.prefix == typed }
    func ranked(_ group: [SlashCommand]) -> [SlashCommand] {
      let leading = group.filter { query.isEmpty || $0.name.lowercased().hasPrefix(query) }
      let inner = group.filter {
        !query.isEmpty && !$0.name.lowercased().hasPrefix(query)
          && $0.name.lowercased().contains(query)
      }
      return leading + inner
    }
    let builtins = ranked(offered.filter { !$0.isSkill })
    let skills = ranked(offered.filter(\.isSkill))
    let matches = builtins + skills
    if matches.count == 1, matches[0].id == token || token == "/\(matches[0].name)" { return [] }
    func items(_ group: [SlashCommand], section: String) -> [Item] {
      group.enumerated().map { index, command in
        Item(
          id: command.id, title: command.id, detail: command.description,
          replacement: "\(command.id) ",
          systemImage: command.isSkill ? "wand.and.sparkles" : "command",
          section: index == 0 && !builtins.isEmpty && !skills.isEmpty ? section : nil)
      }
    }
    return items(builtins, section: "Commands") + items(skills, section: "Skills")
  }

  /// Rows for an `@` query: the candidates under the browsed folder whose path contains the
  /// typed filter, as the store listed them (folders first).
  private static func mentionItems(query: String, candidates: [String]) -> [Item] {
    let lowered = query.lowercased()
    let folder = lowered.lastIndex(of: "/").map { String(lowered[...$0]) } ?? ""
    let filter =
      lowered.lastIndex(of: "/").map { String(lowered[lowered.index(after: $0)...]) }
      ?? lowered
    return candidates.filter { candidate in
      let path = candidate.lowercased()
      guard path.hasPrefix(folder), path != folder else { return false }
      return filter.isEmpty || path.dropFirst(folder.count).contains(filter)
    }
    .prefix(mentionLimit)
    .map { path in
      let isFolder = path.hasSuffix("/")
      return Item(
        id: "@\(path)", title: path, detail: "",
        replacement: isFolder ? "@\(path)" : "@\(path) ",
        systemImage: isFolder ? "folder" : "doc", mentionPath: path)
    }
  }

  /// Whether `draft` ends in an `@` mention being typed.
  static func isTypingMention(_ draft: String) -> Bool {
    OmnigentWorkspaceUI.WorkspacePaths.mentionStart(in: draft) != nil
  }

  /// The draft without the token being completed (a picked path becomes a chip instead).
  func removingToken() -> String {
    guard let prefixRange else { return draft }
    var copy = draft
    copy.removeSubrange(prefixRange)
    return copy
  }

  /// The row at `index`, clamped to the list; `nil` when the list is empty.
  func item(at index: Int) -> Item? {
    guard !items.isEmpty else { return nil }
    return items[min(max(index, 0), items.count - 1)]
  }

  func applying(_ item: Item) -> String {
    guard let prefixRange else { return draft }
    var copy = draft
    copy.replaceSubrange(prefixRange, with: item.replacement)
    return copy
  }
}

/// Workspace files and folders tagged with `@`, as chips over the editor; they go with the next
/// message as `[Attached: path]` lines.
struct MentionChips {
  let paths: [String]
  let remove: (@MainActor (String) -> Void)?

  func makeView(in context: NativeViewContext) -> NativeView {
    let row = NativeStack(
      .horizontal, spacing: Theme.Spacing.small, insets: .init(Theme.Spacing.tiny))
    for path in paths {
      let chip = NativeStack(
        .horizontal, spacing: Theme.Spacing.extraSmall,
        insets: .init(horizontal: Theme.Spacing.small, vertical: Theme.Spacing.extraSmall))
      chip.backdrop = ThemeBackdrop(.card(), in: context, radius: Theme.Radius.medium)
      chip.append(
        contentIcon(path.hasSuffix("/") ? "folder" : "doc", size: 13, color: .secondaryText))
      let label = contentLabel(path, font: Theme.codeFont, lines: 1)
      label.lineBreakMode = .byTruncatingMiddle
      label.explain(path)
      chip.append(label, fixed: min(198, label.contentSizeThatFits().width))
      if let remove {
        chip.append(
          ContentAction(
            "Remove \(path)", symbol: "xmark.circle.fill", iconOnly: true,
            in: context
          ) { remove(path) })
      }
      row.append(chip.named("composer-mention-\(path)"))
    }
    return NativeScrollPane(content: row, axis: .horizontal)
  }
}

final class ComposerCompletionCache {
  private struct Query: Equatable {
    let draft: String
    let commands: [SlashCommand]
    let mentions: [String]
  }
  private var previous: (query: Query, result: ComposerCompletions)?

  func result(draft: String, commands: [SlashCommand], mentions: [String]) -> ComposerCompletions {
    let query = Query(draft: draft, commands: commands, mentions: mentions)
    if let previous, previous.query == query { return previous.result }
    let result = ComposerCompletions(draft: draft, commands: commands, mentions: mentions)
    previous = (query, result)
    return result
  }
}

/// What both transcript styles' composers (``ComposerView`` and ``CLIComposer``) share, so the
/// CLI style changes presentation only: completions, command output, picker requests, sending.

extension ComposerCompletions {
  /// The completions offered for `draft`; none once Esc dismissed them for this exact draft.
  static func offered(
    draft: String, dismissed: String?, state: ComposerViewState,
    cache: ComposerCompletionCache? = nil
  ) -> Self {
    // The `/mcp` panel takes the completions' place, so Return can't apply a hidden row.
    let showsMcpPanel = state.mcpPanel != nil && McpServersPanelState.isRequested(by: draft)
    let hidden = draft == dismissed || showsMcpPanel
    let commands = hidden ? [] : state.slashCommands
    let mentions = hidden ? [] : state.mentionCandidates
    if let cache { return cache.result(draft: draft, commands: commands, mentions: mentions) }
    return Self(draft: draft, commands: commands, mentions: mentions)
  }

  /// A mention's note under its rows, or the skills note under commands.
  static func note(draft: String, state: ComposerViewState) -> String? {
    isTypingMention(draft) ? state.mentionsNote : state.slashCommandsNote
  }

  /// Why a mention being typed has no rows: the search failed.
  static func failedMentionNote(draft: String, dismissed: String?, state: ComposerViewState)
    -> String?
  {
    guard draft != dismissed, isTypingMention(draft) else { return nil }
    return state.mentionsNote
  }
}

extension ComposerActions {
  /// Sends now (idle or steering) or queues, as `intent` says.
  /// - Returns: Whether anything was sent; `false` while `rules` block the intent.
  @MainActor @discardableResult
  func perform(_ intent: ComposerSendIntent, rules: ComposerSendRules) -> Bool {
    guard rules.blockedReason(for: intent) == nil else { return false }
    if intent != .send, extras.submitToHarness?(intent) == true { return true }
    if intent == .queue, let queueDraft = extras.queueDraft {
      queueDraft()
    } else {
      send()
    }
    return true
  }
}

/// Over the editor in both styles: a local command's output (`/help`, `/context`), then the
/// `/mcp` panel, the `/` and `@` completions, or why a mention search found nothing.
struct ComposerSuggestions {
  let state: ComposerViewState
  let actions: ComposerActions
  let draft: String
  let dismissedDraft: String?
  let completions: ComposerCompletions
  let highlighted: Int
  /// Attaches an `@` folder row whole.
  var attachFolder: ((ComposerCompletions.Item) -> Void)?
  let apply: (ComposerCompletions.Item) -> Void

  func makeView(in context: NativeViewContext) -> NativeView {
    let view = SuggestionList(frame: .zero)
    view.refresh(self, in: context)
    return view
  }
}

final class SuggestionList: NativeSlot {
  private let answer = NativeSlot(frame: .zero)
  private let notice = NativeSlot(frame: .zero)
  private let choices = NativeSlot(frame: .zero)
  private var showsServers = false
  private var currentAnswer: ComposerQuickAnswer?
  private var currentNotice: String?
  private var dismissAnswer: (@MainActor () -> Void)?
  private var dismissNotice: (@MainActor () -> Void)?

  override init(frame: CGRect) {
    super.init(frame: frame)
    content = NativeStack(spacing: Theme.Spacing.small, views: [answer, notice, choices])
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  private func refreshChoices(_ next: ComposerSuggestions, in context: NativeViewContext) {
    let state = next.state
    if let panel = state.mcpPanel, McpServersPanelState.isRequested(by: next.draft) {
      let model = McpServersPanel(state: panel, actions: next.actions.extras.mcp)
      if showsServers, let existing = choices.content {
        model.update(existing, in: context)
      } else {
        choices.content = model.makeView(in: context)
      }
      showsServers = true
    } else {
      let items = next.completions.items
      let note =
        items.isEmpty
        ? ComposerCompletions.failedMentionNote(
          draft: next.draft, dismissed: next.dismissedDraft, state: state)
        : ComposerCompletions.note(draft: next.draft, state: state)
      if !items.isEmpty || note != nil {
        let list = CompletionList(
          items: items, note: note, highlighted: next.highlighted,
          mentionFolder: next.completions.mentionFolder, attachFolder: next.attachFolder,
          pick: next.apply)
        if !showsServers, let existing = choices.content {
          list.update(existing, in: context)
        } else {
          choices.content = list.makeView(in: context)
        }
      } else {
        choices.content = nil
      }
      showsServers = false
    }
  }

  func refresh(_ next: ComposerSuggestions, in context: NativeViewContext) {
    let state = next.state
    let extras = next.actions.extras
    if currentAnswer != state.quickAnswer
      || (dismissAnswer == nil) != (extras.dismissQuickAnswer == nil)
    {
      currentAnswer = state.quickAnswer
      answer.content = currentAnswer.map { value in
        var close: (@MainActor () -> Void)?
        if extras.dismissQuickAnswer != nil { close = { [weak self] in self?.dismissAnswer?() } }
        return QuickAnswerView(answer: value, dismiss: close).makeView(in: context)
      }
    }
    dismissAnswer = extras.dismissQuickAnswer
    if currentNotice != state.commandNotice
      || (dismissNotice == nil) != (extras.dismissCommandNotice == nil)
    {
      currentNotice = state.commandNotice
      notice.content = currentNotice.map { value in
        var close: (@MainActor () -> Void)?
        if extras.dismissCommandNotice != nil { close = { [weak self] in self?.dismissNotice?() } }
        return CommandNoticeView(text: value, dismiss: close).makeView(in: context)
      }
    }
    dismissNotice = extras.dismissCommandNotice
    refreshChoices(next, in: context)
    syncVisibility([answer, notice, choices])
  }
}

extension NativeSlot {
  func syncVisibility(_ regions: [NativeSlot]) {
    var visible = false
    var changed = false
    for region in regions {
      let hidden = region.content == nil
      if hidden != region.isHidden {
        region.isHidden = hidden
        changed = true
      }
      if !hidden { visible = true }
    }
    if visible == isHidden {
      isHidden = !visible
      changed = true
    }
    if changed { invalidateMeasurement() }
  }
}

struct ComposerDraftAccessories {
  let state: ComposerViewState
  let actions: ComposerActions

  func makeView(in context: NativeViewContext) -> NativeView {
    let view = DraftAccessories(frame: .zero)
    view.refresh(self, in: context)
    return view
  }
}

final class DraftAccessories: NativeSlot {
  private let attachments = NativeSlot(frame: .zero)
  private let mentions = NativeSlot(frame: .zero)
  private let reviews = NativeSlot(frame: .zero)
  private let quotes = NativeSlot(frame: .zero)

  override init(frame: CGRect) {
    super.init(frame: frame)
    content = NativeStack(
      spacing: Theme.Spacing.small, views: [attachments, mentions, reviews, quotes])
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  func refresh(_ next: ComposerDraftAccessories, in context: NativeViewContext) {
    let state = next.state
    let actions = next.actions
    if state.attachments.isEmpty {
      attachments.content = nil
    } else {
      attachments.mount(
        DraftAttachmentStrip(
          attachments: state.attachments, remove: actions.removeAttachment,
          retry: actions.retryAttachment), in: context)
    }
    if state.mentions.isEmpty {
      mentions.content = nil
    } else {
      var remove = actions.extras.removeMention
      if let withUndo = actions.extras.removeMentionWithUndo {
        remove = { [weak self] path in withUndo(path, self?.undoManager) }
      }
      mentions.content = MentionChips(paths: state.mentions, remove: remove).makeView(in: context)
    }
    reviews.content =
      state.reviewComments.isEmpty
      ? nil
      : ComposerReviewChips(
        comments: state.reviewComments,
        open: actions.extras.openReviewComment, delete: actions.extras.deleteReviewComment
      ).makeView(in: context)
    if state.quotes.isEmpty {
      quotes.content = nil
    } else {
      let blocks = QuoteBlocks(
        quotes: state.quotes, actions: actions.extras.quotes,
        isEnabled: state.availability.reason == nil)
      if let current = quotes.content {
        blocks.update(current, in: context)
      } else {
        quotes.content = blocks.makeView(in: context)
      }
    }
    syncVisibility([attachments, mentions, reviews, quotes])
  }
}

extension ComposerActions {
  func deleteLastMention(
    draft: String, state: ComposerViewState, modifiers: ShortcutModifiers, undoManager: UndoManager?
  ) -> ShortcutResult {
    guard modifiers.isEmpty, state.availability.reason == nil, draft.isEmpty,
      let path = state.mentions.last, let remove = extras.removeMentionWithUndo
    else { return .ignored }
    remove(path, undoManager)
    return .handled
  }
}

/// The completions over the composer: every match, scrolling past a few rows, with "Commands"
/// and "Skills" headers. Up and Down move the highlighted row; Return and Tab apply it. While an
/// `@` mention browses the workspace, a folder row opens the folder and its Attach button (or
/// Tab) attaches it whole.
struct CompletionList {
  let items: [ComposerCompletions.Item]
  /// Why the list may be incomplete.
  var note: String?
  /// The row Return and Tab apply.
  var highlighted: Int?
  /// The folder an `@` mention browses (`""` for the workspace root), for the header.
  var mentionFolder: String?
  /// Attaches a folder row whole; `nil` hides the button.
  var attachFolder: ((ComposerCompletions.Item) -> Void)?
  let pick: (ComposerCompletions.Item) -> Void

  func makeView(in context: NativeViewContext) -> NativeView {
    let list = CompletionPanel(frame: .zero)
    list.refresh(self, in: context)
    return list
  }

  func update(_ view: NativeView, in context: NativeViewContext) {
    (view as? CompletionPanel)?.refresh(self, in: context)
  }

  fileprivate var hint: String {
    if mentionFolder != nil && items.contains(where: \.isFolder) {
      return "\u{2191}\u{2193} to choose, Return to open a folder, Tab to attach, Esc to dismiss"
    }
    return "\u{2191}\u{2193} to choose, Tab or Return to complete, Esc to dismiss"
  }

}

private final class CompletionPanel: NativeSlot {
  private var table: BoundControl<NativeCompletionList>?
  private let folder = NativeSlot(frame: .zero)
  private let note = NativeSlot(frame: .zero)
  private let hint = NativeSlot(frame: .zero)
  private let rows = NativeSlot(frame: .zero)
  private let stack = NativeStack(
    spacing: Theme.Spacing.extraSmall,
    insets: .init(horizontal: Theme.Spacing.medium, vertical: Theme.Spacing.extraSmall))

  override init(frame: CGRect) {
    super.init(frame: frame)
    for view in [folder, rows, note, hint] { stack.append(view) }
    content = stack
    identify("composer-completions")
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  func refresh(_ model: CompletionList, in context: NativeViewContext) {
    #if os(macOS)
      let titleSize: CGFloat = 12
      let detailSize: CGFloat = 10
    #else
      let titleSize = context.font(.callout).pointSize
      let detailSize = context.font(.caption1).pointSize
    #endif
    let source = ComposerCompletionRows(
      items: model.items, highlighted: model.highlighted,
      titleSize: titleSize, detailSize: detailSize, attachFolder: model.attachFolder,
      pick: model.pick)
    let configuration = NativeCompletionList(source: source)
    if let table {
      table.apply(configuration, in: context)
    } else {
      stack.backdrop = ThemeBackdrop(.glass(), in: context, radius: Theme.Radius.large)
      table = configuration.makeView(in: context)
    }
    let height = source.height(upTo: 320)
    if let table, (rows.content as? SizedContent)?.height != height {
      rows.content = SizedContent(table, height: height)
    }
    rows.isHidden = model.items.isEmpty
    if let path = model.mentionFolder, !model.items.isEmpty {
      let label = contentLabel(
        path.isEmpty ? "Workspace" : "/\(path)",
        font: context.font(.caption1, weight: .medium), color: .secondaryText, lines: 1)
      label.lineBreakMode = .byTruncatingHead
      folder.content = label.named("composer-completion-folder")
    } else {
      folder.content = nil
    }
    note.content = model.note.map {
      contentCaption($0, symbol: "exclamationmark.triangle", in: context).named(
        "composer-completion-note")
    }
    hint.content =
      model.items.isEmpty || context.composerLayoutStyle == .touch
      ? nil : context.formDetail(model.hint)
    for region in [folder, note, hint] { region.isHidden = region.content == nil }
    stack.invalidateMeasurement()
  }
}

#if os(macOS)
  typealias CompletionPlatformView = NSView
#else
  typealias CompletionPlatformView = UIView
#endif

/// Item indices also address native rows. A section label belongs to its first item.
struct ComposerCompletionRows {
  typealias Item = ComposerCompletions.Item

  let items: [Item]
  let highlighted: Int?
  let titleSize: CGFloat
  let detailSize: CGFloat
  let attachFolder: ((Item) -> Void)?
  let pick: (Item) -> Void

  var buttonHeight: CGFloat {
    #if os(macOS)
      max(24, ceil(titleSize * 1.4) + 8)
    #else
      max(44, ceil(titleSize * 1.4) + 8)
    #endif
  }

  func sectionHeight(at index: Int) -> CGFloat {
    guard items[index].section != nil else { return 0 }
    return ceil(detailSize * 1.4) + 2 + (index == 0 ? 0 : 8)
  }

  func height(upTo limit: CGFloat) -> CGFloat {
    var height: CGFloat = 0
    for index in items.indices {
      height += buttonHeight + sectionHeight(at: index)
      if height >= limit { return limit }
    }
    return height
  }

  func needsReload(after previous: Self?) -> Bool {
    guard let previous else { return true }
    return titleSize != previous.titleSize || detailSize != previous.detailSize
      || (attachFolder == nil) != (previous.attachFolder == nil) || items != previous.items
  }

  func activate(_ index: Int, attach: Bool) {
    guard items.indices.contains(index) else { return }
    let item = items[index]
    if attach {
      if item.isFolder { attachFolder?(item) }
    } else {
      pick(item)
    }
  }
}

struct CompletionCellLayout {
  let labels: CompletionPlatformView
  let symbol: CompletionPlatformView
  let primary: CompletionPlatformView
  let heading: CompletionPlatformView
  let actions: CompletionPlatformView

  func install(in parent: CompletionPlatformView, height: NSLayoutConstraint) {
    for view in [labels, actions, heading] {
      view.translatesAutoresizingMaskIntoConstraints = false
    }
    NSLayoutConstraint.activate([
      symbol.widthAnchor.constraint(equalToConstant: 16),
      labels.leadingAnchor.constraint(equalTo: primary.leadingAnchor),
      labels.trailingAnchor.constraint(lessThanOrEqualTo: primary.trailingAnchor),
      labels.centerYAnchor.constraint(equalTo: primary.centerYAnchor),
      height,
      actions.leadingAnchor.constraint(
        equalTo: parent.leadingAnchor, constant: Theme.Spacing.medium),
      actions.trailingAnchor.constraint(
        equalTo: parent.trailingAnchor, constant: -Theme.Spacing.medium),
      actions.bottomAnchor.constraint(equalTo: parent.bottomAnchor),
      heading.leadingAnchor.constraint(equalTo: actions.leadingAnchor),
      heading.trailingAnchor.constraint(lessThanOrEqualTo: actions.trailingAnchor),
      heading.bottomAnchor.constraint(equalTo: actions.topAnchor, constant: -Theme.Spacing.tiny),
    ])
  }
}

struct NativeCompletionList: NativeControlConfiguration {
  let source: ComposerCompletionRows

  typealias Coordinator = NativeCompletionTable
  func makeCoordinator() -> NativeCompletionTable { NativeCompletionTable() }
  typealias Control = NativeListView<Int, Int>
  func makeControl(context: Context) -> NativeListView<Int, Int> { context.coordinator.list }
  func refresh(_ view: NativeListView<Int, Int>, context: Context) {
    context.coordinator.update(source)
  }
}

final class NativeCompletionTable {
  let list: NativeListView<Int, Int>
  private var source: ComposerCompletionRows?

  init() {
    #if os(macOS)
      let estimatedHeight: CGFloat = 24
    #else
      let estimatedHeight: CGFloat = 44
    #endif
    let list = NativeListView<Int, Int>(style: .plain, scrolls: true)
    self.list = list
    list.selectionMode = .none
    list.highlightStyle = .none
    list.showsSeparators = false
    list.acceptsFirstResponder = false
    list.makeRow = { _ in CompletionRowView(frame: .zero) }
    list.configureRow = { [weak self] view, index, _ in
      guard let self, let source = self.source, source.items.indices.contains(index),
        let row = view as? CompletionRowView
      else { return }
      row.show(source, at: index)
      row.activate = { [weak self] attach in
        self?.source?.activate(index, attach: attach)
      }
    }
    list.rowHeight = .measured(estimated: estimatedHeight) { [weak self] index, _ in
      guard let source = self?.source, source.items.indices.contains(index) else { return 0 }
      return source.buttonHeight + source.sectionHeight(at: index)
    }
    #if os(iOS)
      list.tableView.alwaysBounceVertical = false
      list.tableView.contentInsetAdjustmentBehavior = .never
      list.tableView.keyboardDismissMode = .none
      list.tableView.scrollsToTop = false
      list.tableView.estimatedRowHeight = 0
    #endif
  }

  func update(_ next: ComposerCompletionRows) {
    let previous = source
    source = next
    let reload = next.needsReload(after: previous)
    if reload { list.apply(rows: Array(next.items.indices), forceReload: true) }
    guard reload || next.highlighted != previous?.highlighted else { return }
    if !reload {
      if let index = previous?.highlighted { mark(index, selected: false) }
      if let index = next.highlighted { mark(index, selected: true) }
    }
    if let index = next.highlighted, next.items.indices.contains(index) {
      list.reveal(index, position: .nearest)
    }
  }

  private func mark(_ index: Int, selected: Bool) {
    (list.visibleRowView(for: index) as? CompletionRowView)?.setHighlighted(selected)
  }
}

#if os(macOS)
  private final class CompletionButton: NSButton {
    override var acceptsFirstResponder: Bool { false }
    override func hitTest(_ point: NSPoint) -> NSView? {
      super.hitTest(point) == nil ? nil : self
    }
  }
#endif

final class CompletionRowView: NativeView {
  #if os(macOS)
    private let primary = CompletionButton()
    private let attach = CompletionButton()
    private let heading = NSTextField(labelWithString: "")
    private let symbol = NSImageView()
    private let titleLabel = NSTextField(labelWithString: "")
    private let detail = NSTextField(labelWithString: "")
    private lazy var primaryHeight = primary.heightAnchor.constraint(equalToConstant: 24)
  #else
    private let primary = UIButton(type: .custom)
    private let attach = UIButton(type: .system)
    private let heading = UILabel()
    private let symbol = UIImageView()
    private let titleLabel = UILabel()
    private let detail = UILabel()
    private lazy var primaryHeight = primary.heightAnchor.constraint(equalToConstant: 44)
  #endif
  var activate: ((Bool) -> Void)?

  override init(frame: CGRect) {
    super.init(frame: frame)
    #if os(macOS)
      setAccessibilityElement(false)
      primary.isBordered = false
      primary.title = ""
      primary.wantsLayer = true
      primary.layer?.cornerRadius = Theme.Radius.small
      primary.target = self
      primary.action = #selector(pick)
      attach.title = "Attach"
      attach.image = NSImage(systemSymbolName: "plus", accessibilityDescription: nil)
      attach.imagePosition = .imageLeading
      attach.bezelStyle = .rounded
      attach.controlSize = .small
      attach.toolTip = "Attach the whole folder"
      attach.target = self
      attach.action = #selector(attachWhole)
      heading.textColor = .secondaryLabelColor
      heading.setAccessibilityRole(.init(rawValue: "AXHeading"))
      symbol.contentTintColor = .secondaryLabelColor
      detail.textColor = .secondaryLabelColor
      titleLabel.lineBreakMode = .byTruncatingMiddle
      detail.lineBreakMode = .byTruncatingTail
      titleLabel.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)
      detail.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
      let labels = NSStackView(views: [symbol, titleLabel, detail])
      labels.orientation = .horizontal
      labels.spacing = Theme.Spacing.small
      labels.setAccessibilityElement(false)
      for view in [symbol, titleLabel, detail] { view.setAccessibilityElement(false) }
      primary.addSubview(labels)
      let actions = NSStackView(views: [primary, attach])
      actions.orientation = .horizontal
      actions.distribution = .fill
      actions.spacing = Theme.Spacing.extraSmall
    #else
      backgroundColor = .clear
      isAccessibilityElement = false
      primary.layer.cornerRadius = Theme.Radius.small
      primary.addTarget(self, action: #selector(pick), for: .touchUpInside)
      var config = UIButton.Configuration.tinted()
      config.title = "Attach"
      config.image = UIImage(systemName: "plus")
      config.buttonSize = .small
      config.imagePadding = Theme.Spacing.extraSmall
      attach.configuration = config
      attach.addTarget(self, action: #selector(attachWhole), for: .touchUpInside)
      heading.textColor = .secondaryLabel
      heading.accessibilityTraits = .header
      symbol.tintColor = .secondaryLabel
      symbol.contentMode = .scaleAspectFit
      titleLabel.lineBreakMode = .byTruncatingMiddle
      detail.lineBreakMode = .byTruncatingTail
      detail.textColor = .secondaryLabel
      detail.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
      let labels = UIStackView(arrangedSubviews: [symbol, titleLabel, detail])
      labels.axis = .horizontal
      labels.alignment = .center
      labels.spacing = Theme.Spacing.small
      labels.isUserInteractionEnabled = false
      primary.addSubview(labels)
      let actions = UIStackView(arrangedSubviews: [primary, attach])
      actions.axis = .horizontal
      actions.alignment = .center
      actions.spacing = Theme.Spacing.extraSmall
    #endif
    primary.setContentHuggingPriority(.defaultLow, for: .horizontal)
    attach.setContentHuggingPriority(.required, for: .horizontal)
    attach.setContentCompressionResistancePriority(.required, for: .horizontal)
    addSubview(heading)
    addSubview(actions)
    CompletionCellLayout(
      labels: labels, symbol: symbol, primary: primary, heading: heading, actions: actions
    ).install(in: self, height: primaryHeight)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

  func show(_ source: ComposerCompletionRows, at index: Int) {
    let item = source.items[index]
    let spoken = [item.title, item.detail].filter { !$0.isEmpty }.joined(separator: ", ")
    heading.isHidden = item.section == nil
    detail.isHidden = item.detail.isEmpty
    attach.isHidden = !item.isFolder || source.attachFolder == nil
    primaryHeight.constant = source.buttonHeight
    #if os(macOS)
      heading.stringValue = item.section ?? ""
      heading.font = .systemFont(ofSize: source.detailSize, weight: .medium)
      titleLabel.font = .monospacedSystemFont(ofSize: source.titleSize, weight: .regular)
      titleLabel.stringValue = item.title
      detail.font = .systemFont(ofSize: source.detailSize)
      detail.stringValue = item.detail
      symbol.image = NSImage(systemSymbolName: item.systemImage, accessibilityDescription: nil)
      primary.setAccessibilityLabel(spoken)
      primary.setAccessibilityHelp(item.isFolder ? "Opens the folder" : nil)
      primary.setAccessibilityIdentifier("composer-completion-\(item.id)")
      attach.setAccessibilityLabel("Attach whole folder \(item.title)")
      attach.setAccessibilityIdentifier("composer-completion-attach-\(item.id)")
    #else
      heading.text = item.section
      heading.font = .systemFont(ofSize: source.detailSize, weight: .medium)
      titleLabel.font = .monospacedSystemFont(ofSize: source.titleSize, weight: .regular)
      titleLabel.text = item.title
      detail.font = .systemFont(ofSize: source.detailSize)
      detail.text = item.detail
      symbol.image = UIImage(systemName: item.systemImage)
      primary.accessibilityLabel = spoken
      primary.accessibilityHint = item.isFolder ? "Opens the folder" : nil
      primary.accessibilityIdentifier = "composer-completion-\(item.id)"
      attach.accessibilityLabel = "Attach whole folder \(item.title)"
      attach.accessibilityIdentifier = "composer-completion-attach-\(item.id)"
    #endif
    setHighlighted(index == source.highlighted)
  }

  func setHighlighted(_ selected: Bool) {
    #if os(macOS)
      primary.layer?.backgroundColor =
        selected ? NSColor.selectedContentBackgroundColor.withAlphaComponent(0.18).cgColor : nil
      primary.setAccessibilitySelected(selected)
    #else
      primary.backgroundColor = selected ? .tertiarySystemFill : .clear
      primary.accessibilityTraits = selected ? [.button, .selected] : .button
    #endif
  }

  @objc private func pick() { activate?(false) }
  @objc private func attachWhole() { activate?(true) }
}
