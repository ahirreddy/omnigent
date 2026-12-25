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

struct ComposerCompletions {
  struct Item: Identifiable, Hashable {
    let id: String
    let title: String
    let detail: String
    let replacement: String
    let systemImage: String
    var mentionPath: String?
    var section: String?
    var isFolder: Bool { mentionPath?.hasSuffix("/") == true }
  }

  static let mentionLimit = 50
  let items: [Item]
  let mentionFolder: String?
  private let prefixRange: Range<String.Index>?
  private let draft: String

  init(draft: String, commands: [SlashCommand], mentions: [String]) {
    self.draft = draft
    if !commands.isEmpty, let token = Self.commandToken(in: draft) {
      let isInline = !draft[..<token.lowerBound].allSatisfy(\.isWhitespace)
      (items, prefixRange, mentionFolder) = (
        Self.commandItems(
          token: String(draft[token]), commands: isInline ? commands.filter(\.isSkill) : commands),
        token, nil
      )
      return
    }
    if !mentions.isEmpty,
      let mentionStart = OmnigentWorkspaceUI.WorkspacePaths.mentionStart(in: draft)
    {
      let query = String(draft[draft.index(after: mentionStart)...])
      (items, prefixRange, mentionFolder) = (
        Self.mentionItems(query: query, candidates: mentions), mentionStart..<draft.endIndex,
        query.lastIndex(of: "/").map { String(query[..<$0]) } ?? ""
      )
      return
    }
    (items, prefixRange, mentionFolder) = ([], nil, nil)
  }

  static func commandToken(in draft: String) -> Range<String.Index>? {
    let tokenStart =
      draft.lastIndex(where: \.isWhitespace).map { draft.index(after: $0) } ?? draft.startIndex
    guard tokenStart < draft.endIndex, let typed = draft[tokenStart...].first,
      typed == "/" || typed == "$"
    else { return nil }
    let allowed = draft[draft.index(after: tokenStart)...].allSatisfy {
      $0.isLetter || $0.isNumber || "_:-".contains($0)
    }
    return allowed ? tokenStart..<draft.endIndex : nil
  }

  private static func commandItems(token: String, commands: [SlashCommand]) -> [Item] {
    let (typed, query) = (String(token.prefix(1)), token.dropFirst().lowercased())
    let offered = commands.filter { typed == "/" || $0.prefix == typed }
    func ranked(_ group: [SlashCommand]) -> [SlashCommand] {
      group.filter { query.isEmpty || $0.name.lowercased().hasPrefix(query) }
        + group.filter {
          !query.isEmpty && !$0.name.lowercased().hasPrefix(query)
            && $0.name.lowercased().contains(query)
        }
    }
    let (builtins, skills) = (ranked(offered.filter { !$0.isSkill }), ranked(offered.filter(\.isSkill)))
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

  private static func mentionItems(query: String, candidates: [String]) -> [Item] {
    let lowered = query.lowercased()
    let folder = lowered.lastIndex(of: "/").map { String(lowered[...$0]) } ?? ""
    let filter =
      lowered.lastIndex(of: "/").map { String(lowered[lowered.index(after: $0)...]) } ?? lowered
    return candidates.filter { candidate in
      let path = candidate.lowercased()
      return path.hasPrefix(folder) && path != folder
        && (filter.isEmpty || path.dropFirst(folder.count).contains(filter))
    }.prefix(mentionLimit).map { path in
      let isFolder = path.hasSuffix("/")
      return Item(
        id: "@\(path)", title: path, detail: "", replacement: isFolder ? "@\(path)" : "@\(path) ",
        systemImage: isFolder ? "folder" : "doc", mentionPath: path)
    }
  }

  static func isTypingMention(_ draft: String) -> Bool {
    OmnigentWorkspaceUI.WorkspacePaths.mentionStart(in: draft) != nil
  }

  func removingToken() -> String {
    guard let prefixRange else { return draft }
    var copy = draft
    copy.removeSubrange(prefixRange)
    return copy
  }

  func item(at index: Int) -> Item? {
    items.isEmpty ? nil : items[min(max(index, 0), items.count - 1)]
  }

  func applying(_ item: Item) -> String {
    guard let prefixRange else { return draft }
    var copy = draft
    copy.replaceSubrange(prefixRange, with: item.replacement)
    return copy
  }

  static func offered(
    draft: String, dismissed: String?, state: ComposerViewState,
    cache: ComposerCompletionCache? = nil
  ) -> Self {
    let hidden =
      draft == dismissed || (state.mcpPanel != nil && McpServersPanelState.isRequested(by: draft))
    let (commands, mentions) = (
      hidden ? [] : state.slashCommands, hidden ? [] : state.mentionCandidates
    )
    return cache?.result(draft: draft, commands: commands, mentions: mentions)
      ?? Self(draft: draft, commands: commands, mentions: mentions)
  }

  static func note(draft: String, state: ComposerViewState) -> String? {
    isTypingMention(draft) ? state.mentionsNote : state.slashCommandsNote
  }

  static func failedMentionNote(draft: String, dismissed: String?, state: ComposerViewState)
    -> String?
  { draft != dismissed && isTypingMention(draft) ? state.mentionsNote : nil }
}

struct MentionChips {
  let paths: [String]
  let remove: (@MainActor (String) -> Void)?

  func makeView(in context: NativeViewContext) -> NativeView {
    composerChipStrip(paths, in: context) { path in
      let label = contentLabel(path, font: Theme.codeFont, lines: 1)
      label.lineBreakMode = .byTruncatingMiddle
      label.explain(path)
      let button = remove.map { action in
        ContentAction("Remove \(path)", symbol: "xmark.circle.fill", iconOnly: true, in: context) {
          action(path)
        }
      }
      return (
        id: "composer-mention-\(path)",
        body: [
          (contentIcon(path.hasSuffix("/") ? "folder" : "doc", size: 13, color: .secondaryText), nil),
          (label, min(198, label.contentSizeThatFits().width)),
        ], remove: button
      )
    }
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

extension ComposerActions {
  @MainActor @discardableResult
  func perform(_ intent: ComposerSendIntent, rules: ComposerSendRules) -> Bool {
    guard rules.blockedReason(for: intent) == nil else { return false }
    if intent != .send, extras.submitToHarness?(intent) == true { return true }
    if intent == .queue, let queueDraft = extras.queueDraft { queueDraft() } else { send() }
    return true
  }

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

struct ComposerSuggestions {
  let state: ComposerViewState
  let actions: ComposerActions
  let draft: String
  let dismissedDraft: String?
  let completions: ComposerCompletions
  let highlighted: Int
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
  @available(*, unavailable) required init?(coder: NSCoder) { nil }

  private func refreshChoices(_ next: ComposerSuggestions, in context: NativeViewContext) {
    let state = next.state
    if let panel = state.mcpPanel, McpServersPanelState.isRequested(by: next.draft) {
      let model = McpServersPanel(state: panel, actions: next.actions.extras.mcp)
      if showsServers, let existing = choices.content { model.update(existing, in: context) } else {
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
        if !showsServers, let existing = choices.content { list.update(existing, in: context) } else {
          choices.content = list.makeView(in: context)
        }
      } else { choices.content = nil }
      showsServers = false
    }
  }

  func refresh(_ next: ComposerSuggestions, in context: NativeViewContext) {
    let (state, extras) = (next.state, next.actions.extras)
    if currentAnswer != state.quickAnswer
      || (dismissAnswer == nil) != (extras.dismissQuickAnswer == nil)
    {
      currentAnswer = state.quickAnswer
      answer.content = currentAnswer.map { value in
        let dismiss: (@MainActor () -> Void)? =
          if extras.dismissQuickAnswer != nil {
            { [weak self] in self?.dismissAnswer?() }
          } else { nil }
        return QuickAnswerView(answer: value, dismiss: dismiss).makeView(in: context)
      }
    }
    dismissAnswer = extras.dismissQuickAnswer
    if currentNotice != state.commandNotice
      || (dismissNotice == nil) != (extras.dismissCommandNotice == nil)
    {
      currentNotice = state.commandNotice
      notice.content = currentNotice.map { value in
        let dismiss: (@MainActor () -> Void)? =
          if extras.dismissCommandNotice != nil {
            { [weak self] in self?.dismissNotice?() }
          } else { nil }
        return CommandNoticeView(text: value, dismiss: dismiss).makeView(in: context)
      }
    }
    dismissNotice = extras.dismissCommandNotice
    refreshChoices(next, in: context)
    syncVisibility([answer, notice, choices])
  }
}

extension NativeSlot {
  func syncVisibility(_ regions: [NativeSlot]) {
    var (visible, changed) = (false, false)
    for region in regions {
      let hidden = region.content == nil
      if hidden != region.isHidden { (region.isHidden, changed) = (hidden, true) }
      if !hidden { visible = true }
    }
    if visible == isHidden { (isHidden, changed) = (!visible, true) }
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
  @available(*, unavailable) required init?(coder: NSCoder) { nil }

  func refresh(_ next: ComposerDraftAccessories, in context: NativeViewContext) {
    let (state, actions) = (next.state, next.actions)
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
      let remove: (@MainActor (String) -> Void)? =
        if let withUndo = actions.extras.removeMentionWithUndo {
          { [weak self] path in withUndo(path, self?.undoManager) }
        } else { actions.extras.removeMention }
      mentions.content = MentionChips(paths: state.mentions, remove: remove).makeView(in: context)
    }
    reviews.content =
      state.reviewComments.isEmpty
      ? nil
      : ComposerReviewChips(
        comments: state.reviewComments, open: actions.extras.openReviewComment,
        delete: actions.extras.deleteReviewComment
      ).makeView(in: context)
    if state.quotes.isEmpty {
      quotes.content = nil
    } else {
      let blocks = QuoteBlocks(
        quotes: state.quotes, actions: actions.extras.quotes,
        isEnabled: state.availability.reason == nil)
      if let current = quotes.content { blocks.update(current, in: context) } else {
        quotes.content = blocks.makeView(in: context)
      }
    }
    syncVisibility([attachments, mentions, reviews, quotes])
  }
}

struct CompletionList {
  let items: [ComposerCompletions.Item]
  var note: String?
  var highlighted: Int?
  var mentionFolder: String?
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
    mentionFolder != nil && items.contains(where: \.isFolder)
      ? "\u{2191}\u{2193} to choose, Return to open a folder, Tab to attach, Esc to dismiss"
      : "\u{2191}\u{2193} to choose, Tab or Return to complete, Esc to dismiss"
  }
}

private final class CompletionPanel: NativeSlot {
  private let table = NativeCompletionTable()
  private var styledBackdrop = false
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
  @available(*, unavailable) required init?(coder: NSCoder) { nil }

  func refresh(_ model: CompletionList, in context: NativeViewContext) {
    let sizes = ComposerPlatform.completionFontSizes(in: context)
    let source = ComposerCompletionRows(
      items: model.items, highlighted: model.highlighted, titleSize: sizes.title,
      detailSize: sizes.detail, attachFolder: model.attachFolder, pick: model.pick)
    if !styledBackdrop {
      stack.backdrop = ThemeBackdrop(.glass(), in: context, radius: Theme.Radius.large)
      styledBackdrop = true
    }
    table.update(source)
    let height = source.height(upTo: 320)
    if (rows.content as? SizedContent)?.height != height {
      rows.content = SizedContent(table.list, height: height)
    }
    rows.isHidden = model.items.isEmpty
    if let path = model.mentionFolder, !model.items.isEmpty {
      let label = contentLabel(
        path.isEmpty ? "Workspace" : "/\(path)", font: context.font(.caption1, weight: .medium),
        color: .secondaryText, lines: 1)
      label.lineBreakMode = .byTruncatingHead
      folder.content = label.named("composer-completion-folder")
    } else { folder.content = nil }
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

struct ComposerCompletionRows {
  typealias Item = ComposerCompletions.Item
  let items: [Item]
  let highlighted: Int?
  let titleSize: CGFloat
  let detailSize: CGFloat
  let attachFolder: ((Item) -> Void)?
  let pick: (Item) -> Void
  static var minimumButtonHeight: CGFloat { ComposerPlatform.completionMinButtonHeight }
  var buttonHeight: CGFloat { max(Self.minimumButtonHeight, ceil(titleSize * 1.4) + 8) }

  func sectionHeight(at index: Int) -> CGFloat {
    items[index].section == nil ? 0 : ceil(detailSize * 1.4) + 2 + (index == 0 ? 0 : 8)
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
    if attach { if item.isFolder { attachFolder?(item) } } else { pick(item) }
  }
}

private final class NativeCompletionTable {
  let list: NativeListView<Int, Int>
  private var source: ComposerCompletionRows?

  init() {
    let list = NativeListView<Int, Int>(style: .plain, scrolls: true)
    self.list = list
    (list.selectionMode, list.highlightStyle, list.showsSeparators, list.acceptsFirstResponder) = (
      .none, .none, false, false
    )
    list.makeRow = { _ in CompletionRowView(frame: .zero) }
    list.configureRow = { [weak self] view, index, _ in
      guard let self, let source = self.source, source.items.indices.contains(index),
        let row = view as? CompletionRowView
      else { return }
      row.show(source, at: index)
      row.activate = { [weak self] attach in self?.source?.activate(index, attach: attach) }
    }
    list.rowHeight = .measured(estimated: ComposerCompletionRows.minimumButtonHeight) {
      [weak self] index, _ in
      guard let source = self?.source, source.items.indices.contains(index) else { return 0 }
      return source.buttonHeight + source.sectionHeight(at: index)
    }
    #if os(iOS)
      (
        list.tableView.alwaysBounceVertical, list.tableView.contentInsetAdjustmentBehavior,
        list.tableView.keyboardDismissMode, list.tableView.scrollsToTop,
        list.tableView.estimatedRowHeight
      ) = (false, .never, .none, false, 0)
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
    override func hitTest(_ point: NSPoint) -> NSView? { super.hitTest(point) == nil ? nil : self }
    static func makePrimary() -> CompletionButton { CompletionButton() }
    static func makeAttach() -> CompletionButton { CompletionButton() }
  }
#else
  private typealias CompletionButton = UIButton
  extension UIButton {
    fileprivate static func makePrimary() -> UIButton { UIButton(type: .custom) }
    fileprivate static func makeAttach() -> UIButton { UIButton(type: .system) }
  }
#endif

final class CompletionRowView: NativeLayoutView {
  private let primary = CompletionButton.makePrimary()
  private let attach = CompletionButton.makeAttach()
  private let heading = NativeLabel("", secondary: true, lines: 1)
  private let symbol = NativeIcon()
  private let titleLabel = NativeLabel("", lines: 1)
  private let detail = NativeLabel("", secondary: true, lines: 1)
  private var rowButtonHeight: CGFloat = ComposerCompletionRows.minimumButtonHeight
  var activate: ((Bool) -> Void)?

  override init(frame: CGRect) {
    super.init(frame: frame)
    (heading.isHeading, titleLabel.lineBreakMode) = (true, .byTruncatingMiddle)
    for view in [symbol, titleLabel, detail] as [NativeView] {
      view.configureAccessibility(isElement: false)
      view.setInteractionEnabled(false)
      primary.addSubview(view)
    }
    #if os(macOS)
      (primary.isBordered, primary.title, primary.target, primary.action) = (
        false, "", self, #selector(pick)
      )
      (attach.title, attach.imagePosition, attach.bezelStyle, attach.controlSize, attach.target,
        attach.action) = ("Attach", .imageLeading, .rounded, .small, self, #selector(attachWhole))
      attach.image = NSImage(systemSymbolName: "plus", accessibilityDescription: nil)
    #else
      backgroundColor = .clear
      primary.addTarget(self, action: #selector(pick), for: .touchUpInside)
      var config = UIButton.Configuration.tinted()
      (config.title, config.image, config.buttonSize, config.imagePadding) = (
        "Attach", UIImage(systemName: "plus"), .small, Theme.Spacing.extraSmall
      )
      attach.configuration = config
      attach.addTarget(self, action: #selector(attachWhole), for: .touchUpInside)
    #endif
    attach.setToolTip("Attach the whole folder")
    for view in [heading, primary, attach] as [NativeView] { addSubview(view) }
  }

  func show(_ source: ComposerCompletionRows, at index: Int) {
    let item = source.items[index]
    let spoken = [item.title, item.detail].filter { !$0.isEmpty }.joined(separator: ", ")
    (heading.isHidden, detail.isHidden, attach.isHidden, rowButtonHeight) = (
      item.section == nil, item.detail.isEmpty, !item.isFolder || source.attachFolder == nil,
      source.buttonHeight
    )
    (heading.value, heading.font) = (
      item.section ?? "", .systemFont(ofSize: source.detailSize, weight: .medium)
    )
    (titleLabel.font, titleLabel.value, detail.font, detail.value) = (
      .monospaced(size: source.titleSize), item.title, .systemFont(ofSize: source.detailSize),
      item.detail
    )
    symbol.show(symbol: item.systemImage)
    primary.configureAccessibility(
      id: "composer-completion-\(item.id)", label: spoken,
      help: item.isFolder ? "Opens the folder" : nil)
    attach.configureAccessibility(
      id: "composer-completion-attach-\(item.id)", label: "Attach whole folder \(item.title)")
    setHighlighted(index == source.highlighted)
    requestLayout()
  }

  func setHighlighted(_ selected: Bool) {
    primary.setSurface(
      background: selected ? .composerSelectionFill : .clear, cornerRadius: Theme.Radius.small,
      continuous: false)
    primary.configureAccessibility(role: .button, selected: selected)
  }

  override func arrange(in rect: CGRect) {
    let (rtl, margin) = (isLayoutRightToLeft, Theme.Spacing.medium)
    let contentWidth = max(0, rect.width - 2 * margin)
    let actionTop = max(0, rect.height - rowButtonHeight)
    let attachSize = attach.isHidden ? .zero : attach.contentSizeThatFits()
    let attachGap = attach.isHidden ? 0 : Theme.Spacing.extraSmall
    let primaryWidth = max(0, contentWidth - attachSize.width - attachGap)
    func rowRect(_ leading: CGFloat, _ top: CGFloat, _ width: CGFloat, _ height: CGFloat) -> CGRect
    { CGRect(x: rtl ? rect.width - leading - width : leading, y: top, width: width, height: height) }
    primary.place(in: rowRect(margin, actionTop, primaryWidth, rowButtonHeight))
    if !attach.isHidden {
      attach.place(
        in: rowRect(
          margin + primaryWidth + attachGap,
          actionTop + floor((rowButtonHeight - attachSize.height) / 2), attachSize.width,
          attachSize.height))
    }
    if !heading.isHidden {
      let size = heading.contentSizeThatFits(width: contentWidth)
      heading.place(
        in: rowRect(margin, actionTop - Theme.Spacing.tiny - size.height, size.width, size.height))
    }
    let (gap, symbolSize, inner) = (Theme.Spacing.small, CGFloat(16), primary.bounds)
    symbol.place(
      in: inner.horizontalSlot(0, width: min(symbolSize, inner.width), height: symbolSize, rtl: rtl))
    let afterSymbol = min(inner.width, symbolSize + gap)
    let titleSize = titleLabel.contentSizeThatFits()
    let titleWidth = min(max(0, inner.width - afterSymbol), titleSize.width)
    titleLabel.place(
      in: inner.horizontalSlot(afterSymbol, width: titleWidth, height: titleSize.height, rtl: rtl))
    if !detail.isHidden {
      let detailLeading = afterSymbol + titleWidth + gap
      let detailSize = detail.contentSizeThatFits()
      detail.place(
        in: inner.horizontalSlot(
          detailLeading, width: max(0, inner.width - detailLeading), height: detailSize.height,
          rtl: rtl))
    }
  }

  @objc private func pick() { activate?(false) }
  @objc private func attachWhole() { activate?(true) }
}

struct McpServersPanel {
  let state: McpServersPanelState
  let actions: McpServersPanelActions
  func makeView(in context: NativeViewContext) -> NativeView { McpPanelContent(self, in: context) }
  func update(_ view: NativeView, in context: NativeViewContext) {
    (view as? McpPanelContent)?.refresh(self, in: context)
  }
}

private final class McpPanelContent: NativeSlot {
  private let activity = VisibleActivity()
  private let rows = NativeSlot(frame: .zero)
  private let header = NativeSlot(frame: .zero)
  private let footer = NativeSlot(frame: .zero)
  private let panel = NativeStack(
    spacing: Theme.Spacing.small,
    insets: .init(horizontal: Theme.Spacing.medium, vertical: Theme.Spacing.small))
  private var model: McpServersPanel
  private var context: NativeViewContext

  init(_ model: McpServersPanel, in context: NativeViewContext) {
    (self.model, self.context) = (model, context)
    super.init(frame: .zero)
    panel.backdrop = ThemeBackdrop(.glass(), in: context, radius: Theme.Radius.large)
    for view in [header, NativeScrollPane(content: rows, maximumHeight: 256), contentDivider(), footer]
      as [NativeView]
    { panel.append(view) }
    content = panel
    identify("mcp-servers-panel")
    attachmentDidChange = { [weak self] _ in self?.watch() }
    refresh(model, in: context, initial: true)
  }
  @available(*, unavailable) required init?(coder: NSCoder) { nil }

  private var canRefresh: Bool { model.state.scopeID != nil && model.actions.watch != nil }

  private func watch(restart: Bool = false) {
    if restart || !canRefresh { activity.update(nil, attached: false, in: context) }
    guard canRefresh, let run = model.actions.watch else { return }
    activity.update({ _ in await run() }, attached: contentIsAttached, in: context)
  }

  func refresh(_ next: McpServersPanel, in context: NativeViewContext, initial: Bool = false) {
    let (previous, hadRefresh) = (model, canRefresh)
    let different = previous.state.scopeID != next.state.scopeID
    (model, self.context) = (next, context)
    if initial || canRefresh != hadRefresh {
      let line = NativeStack(.horizontal, spacing: Theme.Spacing.small)
      line.append(
        NativeStack(views: [
          contentLabel("MCP servers", font: context.font(.callout, weight: .semibold)),
          context.formDetail("Enabled for this session"),
        ]), share: 1)
      if canRefresh {
        line.append(
          ContentAction(
            "Refresh MCP servers", symbol: "arrow.clockwise", iconOnly: true, in: context
          ) { [weak self] in self?.watch(restart: true) })
      }
      header.content = line
    }
    if initial || (next.actions.openSettings == nil) != (previous.actions.openSettings == nil) {
      footer.isHidden = next.actions.openSettings == nil
      footer.content =
        footer.isHidden
        ? nil
        : {
          let line = NativeStack(.horizontal, spacing: Theme.Spacing.extraSmall)
          line.append(
            ContentAction("Go to Settings", in: context) { [weak self] in
              self?.model.actions.openSettings?()
            })
          line.append(context.formDetail("to configure MCP servers."), share: 1)
          return line
        }()
    }
    if initial || next.state != previous.state
      || (next.actions.perform == nil) != (previous.actions.perform == nil)
    { rows.content = body(next.state) }
    watch(restart: different)
  }

  private func body(_ state: McpServersPanelState) -> NativeView {
    let all = NativeStack(spacing: Theme.Spacing.small)
    if state.isLoading {
      all.append(context.formDetail("Loading MCP servers\u{2026}"))
    } else if state.rows.isEmpty, state.status == nil, state.failure == nil {
      all.append(context.formDetail("No MCP servers enabled for this session."))
    }
    let perform: (@MainActor (McpServersPanelState.Action) -> Void)? =
      if model.actions.perform != nil {
        { [weak self] value in self?.model.actions.perform?(value) }
      } else { nil }
    for row in state.rows { all.append(rowView(row, perform: perform)) }
    if let message = state.failure { all.append(context.formDetail(message, color: .systemRed)) }
    if let status = state.status { all.append(context.formDetail(status)) }
    return all
  }

  private func rowView(
    _ row: McpServersPanelState.Row, perform: (@MainActor (McpServersPanelState.Action) -> Void)?
  ) -> NativeView {
    let line = NativeStack(.horizontal, spacing: Theme.Spacing.small, alignment: .start)
    let icon: NativeView =
      switch row.symbol {
      case .failed: contentIcon("xmark.circle.fill", color: .systemRed)
      case .connecting: inspectorSpinner(compact: true)
      case .needsSignIn: contentIcon("exclamationmark.triangle.fill", color: .systemOrange)
      case .unavailable: contentIcon("exclamationmark.circle", color: .secondaryText)
      case .connected: contentIcon("powerplug.fill", color: .systemGreen)
      case .idle: contentIcon("powerplug", color: .secondaryText)
      }
    line.append(icon, fixed: 16)
    let details = NativeStack(spacing: 1)
    details.append(contentLabel(row.name, font: context.font(.body)))
    if let detail = row.detail {
      details.append(
        contentLabel(detail, font: context.font(.caption1), color: .secondaryText, lines: 1))
    }
    if let account = row.account {
      details.append(context.formDetail(account, color: toneColor(row.accountTone)))
    }
    if let live = row.live {
      details.append(context.formDetail(live, color: toneColor(row.liveTone)))
    }
    if let error = row.error { details.append(context.formDetail(error, color: .systemRed)) }
    if let action = row.action, let perform {
      line.append(
        ContentPair(details, actionButton(action) { perform(action) }, minimumLeading: 130),
        share: 1)
    } else { line.append(details, share: 1) }
    return line.named("mcp-server-row-\(row.name)")
  }

  private func toneColor(_ tone: McpServersPanelState.Tone) -> NativeColor {
    switch tone {
    case .secondary: .secondaryText
    case .warning: .systemOrange
    case .failure: .systemRed
    }
  }

  private func actionButton(
    _ action: McpServersPanelState.Action, perform: @escaping @MainActor () -> Void
  ) -> NativeView {
    switch action {
    case .signIn: return ContentAction("Sign in", in: context, action: perform)
    case .signInFromSettings:
      return ContentAction("Sign in from Settings", in: context, action: perform)
    case .reconnect(_, let reconnecting, let enabled):
      let group = NativeStack(.horizontal, spacing: Theme.Spacing.extraSmall)
      if reconnecting { group.append(inspectorSpinner(compact: true)) }
      let button = ContentAction(
        reconnecting ? "Reconnecting\u{2026}" : "Reconnect", in: context, action: perform)
      button.isEnabled = enabled && context.isEnabled
      group.append(button)
      return group
    }
  }
}
