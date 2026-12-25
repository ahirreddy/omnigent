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
private typealias Paths = OmnigentWorkspaceUI.WorkspacePaths
struct ComposerCompletions {
  struct Item: Identifiable, Hashable {
    let id, title, detail, replacement, systemImage: String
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
    if !commands.isEmpty, let tok = Self.commandToken(in: draft) {
      let atStart = draft[..<tok.lowerBound].allSatisfy(\.isWhitespace)
      let pool = atStart ? commands : commands.filter(\.isSkill)
      (items, prefixRange, mentionFolder) = (
        Self.commandItems(token: String(draft[tok]), commands: pool), tok, nil
      )
    } else if !mentions.isEmpty, let start = Paths.mentionStart(in: draft) {
      let query = String(draft[draft.index(after: start)...])
      items = Self.mentionItems(query: query, candidates: mentions)
      prefixRange = start..<draft.endIndex
      mentionFolder = query.lastIndex(of: "/").map { String(query[..<$0]) } ?? ""
    } else {
      (items, prefixRange, mentionFolder) = ([], nil, nil)
    }
  }
  static func commandToken(in draft: String) -> Range<String.Index>? {
    let lead = draft.lastIndex(where: \.isWhitespace).map { draft.index(after: $0) }
    let start = lead ?? draft.startIndex
    guard start < draft.endIndex, let chr = draft[start...].first, chr == "/" || chr == "$"
    else { return nil }
    let tail = draft[draft.index(after: start)...]
    let ok = tail.allSatisfy { $0.isLetter || $0.isNumber || "_:-".contains($0) }
    return ok ? start..<draft.endIndex : nil
  }
  private static func commandItems(token: String, commands: [SlashCommand]) -> [Item] {
    let (typed, query) = (String(token.prefix(1)), token.dropFirst().lowercased())
    let offered = commands.filter { typed == "/" || $0.prefix == typed }
    func ranked(_ group: [SlashCommand]) -> [SlashCommand] {
      guard !query.isEmpty else { return group }
      let named = group.map { ($0, $0.name.lowercased()) }
      return named.filter { $0.1.hasPrefix(query) }.map(\.0)
        + named.filter { !$0.1.hasPrefix(query) && $0.1.contains(query) }.map(\.0)
    }
    let builtins = ranked(offered.filter { !$0.isSkill })
    let skills = ranked(offered.filter(\.isSkill))
    let matches = builtins + skills
    if matches.count == 1, matches[0].id == token || token == "/\(matches[0].name)" { return [] }
    let split = !builtins.isEmpty && !skills.isEmpty
    func make(_ group: [SlashCommand], _ sec: String) -> [Item] {
      group.enumerated().map { idx, cmd in
        Item(
          id: cmd.id, title: cmd.id, detail: cmd.description, replacement: "\(cmd.id) ",
          systemImage: cmd.isSkill ? "wand.and.sparkles" : "command",
          section: idx == 0 && split ? sec : nil)
      }
    }
    return make(builtins, "Commands") + make(skills, "Skills")
  }
  private static func mentionItems(query: String, candidates: [String]) -> [Item] {
    let low = query.lowercased()
    let slash = low.lastIndex(of: "/")
    let folder = slash.map { String(low[...$0]) } ?? ""
    let filter = slash.map { String(low[low.index(after: $0)...]) } ?? low
    return candidates.filter { cand in
      let path = cand.lowercased()
      return path.hasPrefix(folder) && path != folder
        && (filter.isEmpty || path.dropFirst(folder.count).contains(filter))
    }.prefix(mentionLimit).map { path in
      let dir = path.hasSuffix("/")
      return Item(
        id: "@\(path)", title: path, detail: "", replacement: dir ? "@\(path)" : "@\(path) ",
        systemImage: dir ? "folder" : "doc", mentionPath: path)
    }
  }
  static func isTypingMention(_ draft: String) -> Bool { Paths.mentionStart(in: draft) != nil }
  private func replacing(_ text: String) -> String {
    prefixRange.map { draft.replacingCharacters(in: $0, with: text) } ?? draft
  }
  func removingToken() -> String { replacing("") }
  func applying(_ item: Item) -> String { replacing(item.replacement) }
  func item(at index: Int) -> Item? {
    items.isEmpty ? nil : items[min(max(index, 0), items.count - 1)]
  }
  static func offered(
    draft: String, dismissed: String?, state: ComposerViewState,
    cache: ComposerCompletionCache? = nil
  ) -> Self {
    let mcp = state.mcpPanel != nil && McpServersPanelState.isRequested(by: draft)
    let hide = draft == dismissed || mcp
    let (cmds, paths) = (hide ? [] : state.slashCommands, hide ? [] : state.mentionCandidates)
    return cache?.result(draft: draft, commands: cmds, mentions: paths)
      ?? Self(draft: draft, commands: cmds, mentions: paths)
  }
  static func note(draft: String, state: ComposerViewState) -> String? {
    isTypingMention(draft) ? state.mentionsNote : state.slashCommandsNote
  }
  static func failedMentionNote(draft: String, dismissed: String?, state: ComposerViewState)
    -> String?
  { draft != dismissed && isTypingMention(draft) ? state.mentionsNote : nil }
}
@MainActor func composerMentionChips(
  _ paths: [String], remove: (@MainActor (String) -> Void)?, in ctx: NativeViewContext
) -> NativeView {
  composerChipStrip(paths, in: ctx) { path in
    let label = contentLabel(path, font: Theme.codeFont, lines: 1).composerMeta(help: path)
    label.lineBreakMode = .byTruncatingMiddle
    let icon = contentIcon(path.hasSuffix("/") ? "folder" : "doc", size: 13)
    let btn = remove.map { run in
      ctx.actionButton("Remove \(path)", symbol: "xmark.circle.fill", iconOnly: true) { run(path) }
    }
    let width = min(198, label.contentSizeThatFits().width)
    return ("composer-mention-\(path)", [(icon, nil), (label, width)], btn)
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
  @MainActor @discardableResult func perform(_ intent: ComposerSendIntent, rules: ComposerSendRules)
    -> Bool
  {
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
final class SuggestionList: NativeSlot {
  private let (answer, notice, choices) = (NativeSlot(), NativeSlot(), NativeSlot())
  private var (currentAnswer, currentNotice): (ComposerQuickAnswer?, String?) = (nil, nil)
  private var dismissAnswer: (@MainActor () -> Void)?
  private var dismissNotice: (@MainActor () -> Void)?
  override init(frame: CGRect) {
    super.init(frame: frame)
    content = vCol([answer, notice, choices])
  }
  func refresh(
    state: ComposerViewState, actions: ComposerActions, draft: String, dismissedDraft: String?,
    completions: ComposerCompletions, highlighted: Int,
    attachFolder: ((ComposerCompletions.Item) -> Void)?,
    apply: @escaping (ComposerCompletions.Item) -> Void, in ctx: NativeViewContext
  ) {
    let ext = actions.extras
    func sync<Val: Equatable>(
      _ next: Val?, at cur: ReferenceWritableKeyPath<SuggestionList, Val?>, slot: NativeSlot,
      oldDismiss: (@MainActor () -> Void)?, newDismiss: (@MainActor () -> Void)?,
      invoke: @escaping @MainActor () -> Void,
      build: (Val, (@MainActor () -> Void)?) -> NativeView
    ) {
      guard self[keyPath: cur] != next || (oldDismiss == nil) != (newDismiss == nil) else { return }
      self[keyPath: cur] = next
      slot.content = next.map { build($0, newDismiss == nil ? nil : invoke) }
    }
    sync(
      state.quickAnswer, at: \.currentAnswer, slot: answer, oldDismiss: dismissAnswer,
      newDismiss: ext.dismissQuickAnswer, invoke: { [weak self] in self?.dismissAnswer?() },
      build: { composerQuickAnswerView($0, dismiss: $1, in: ctx) })
    sync(
      state.commandNotice, at: \.currentNotice, slot: notice, oldDismiss: dismissNotice,
      newDismiss: ext.dismissCommandNotice, invoke: { [weak self] in self?.dismissNotice?() },
      build: { composerCommandNotice($0, dismiss: $1, in: ctx) })
    (dismissAnswer, dismissNotice) = (ext.dismissQuickAnswer, ext.dismissCommandNotice)
    if let panel = state.mcpPanel, McpServersPanelState.isRequested(by: draft) {
      choices.reuse { McpPanelContent(in: ctx) }.refresh(panel, actions: ext.mcp, in: ctx)
    } else {
      let items = completions.items
      let note =
        items.isEmpty
        ? ComposerCompletions.failedMentionNote(
          draft: draft, dismissed: dismissedDraft, state: state)
        : ComposerCompletions.note(draft: draft, state: state)
      choices.show(when: !items.isEmpty || note != nil, make: CompletionPanel()) {
        $0.refresh(
          items: items, note: note, highlighted: highlighted, folder: completions.mentionFolder,
          attach: attachFolder, pick: apply, in: ctx)
      }
    }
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
final class DraftAccessories: NativeSlot {
  private let (attachments, mentions) = (NativeSlot(), NativeSlot())
  private let (reviews, quotes) = (NativeSlot(), NativeSlot())
  override init(frame: CGRect) {
    super.init(frame: frame)
    content = vCol([attachments, mentions, reviews, quotes])
  }
  func refresh(state: ComposerViewState, actions: ComposerActions, in ctx: NativeViewContext) {
    attachments.show(when: !state.attachments.isEmpty, make: DraftAttachmentStripView()) {
      $0.update(
        attachments: state.attachments, remove: actions.removeAttachment,
        retry: actions.retryAttachment, in: ctx)
    }
    let removeMention: (@MainActor (String) -> Void)? =
      actions.extras.removeMentionWithUndo.map { run in
        { @MainActor [weak self] in run($0, self?.undoManager) }
      }
      ?? actions.extras.removeMention
    mentions.content =
      state.mentions.isEmpty
      ? nil : composerMentionChips(state.mentions, remove: removeMention, in: ctx)
    reviews.content =
      state.reviewComments.isEmpty
      ? nil
      : composerReviewChips(
        state.reviewComments, open: actions.extras.openReviewComment,
        delete: actions.extras.deleteReviewComment, in: ctx)
    quotes.show(when: !state.quotes.isEmpty, make: QuotedDraft()) {
      $0.refresh(
        quotes: state.quotes, actions: actions.extras.quotes,
        isEnabled: state.availability.reason == nil, in: ctx)
    }
    syncVisibility([attachments, mentions, reviews, quotes])
  }
}
private final class CompletionPanel: NativeSlot {
  typealias Item = ComposerCompletions.Item
  static let minButtonHeight: CGFloat = platformValue(mac: 24, ios: 44)
  private let list = NativeListView<Int, Int>(style: .plain, scrolls: true)
  private var styledBackdrop = false
  private let (folder, note, hint) = (NativeSlot(), NativeSlot(), NativeSlot())
  private let stack = vCol(Gap.extraSmall, insets: .edges(Gap.medium, Gap.extraSmall))
  private var (items, highlighted): ([Item], Int?) = ([], nil)
  private var (titleSize, detailSize): (CGFloat, CGFloat) = (12, 10)
  private var attachFolder: ((Item) -> Void)?
  private var pick: ((Item) -> Void)?
  private var buttonHeight: CGFloat { max(Self.minButtonHeight, ceil(titleSize * 1.4) + 8) }
  override init(frame: CGRect) {
    super.init(frame: frame)
    (list.selectionMode, list.highlightStyle, list.maximumHeight) = (.none, .none, 320)
    (list.showsSeparators, list.acceptsFirstResponder) = (false, false)
    list.makeRow = { _ in CompletionRowView() }
    list.configureRow = { [weak self] view, idx, _ in
      guard let self, items.indices.contains(idx), let row = view as? CompletionRowView else {
        return
      }
      row.show(
        items[idx], titleSize: titleSize, detailSize: detailSize, height: buttonHeight,
        canAttach: attachFolder != nil, selected: idx == highlighted)
      row.activate = { [weak self] in self?.activate(idx, attach: $0) }
    }
    list.rowHeight = .measured(estimated: Self.minButtonHeight) { [weak self] idx, _ in
      guard let self, items.indices.contains(idx) else { return 0 }
      let sec = items[idx].section == nil ? 0 : ceil(detailSize * 1.4) + 2 + (idx == 0 ? 0 : 8)
      return buttonHeight + sec
    }
    #if os(iOS)
      let tbl = list.tableView
      (tbl.alwaysBounceVertical, tbl.contentInsetAdjustmentBehavior) = (false, .never)
      (tbl.keyboardDismissMode, tbl.scrollsToTop, tbl.estimatedRowHeight) = (.none, false, 0)
    #endif
    stack.setViews([folder, list, note, hint])
    content = stack
    identify("composer-completions")
  }
  private func activate(_ idx: Int, attach: Bool) {
    guard items.indices.contains(idx) else { return }
    let item = items[idx]
    if attach { if item.isFolder { attachFolder?(item) } } else { pick?(item) }
  }
  func refresh(
    items nextItems: [Item], note noteText: String?, highlighted nextHi: Int?,
    folder mentionFolder: String?, attach: ((Item) -> Void)?, pick: @escaping (Item) -> Void,
    in ctx: NativeViewContext
  ) {
    let (nextTitle, nextDetail): (CGFloat, CGFloat) = platformValue(
      mac: (12, 10), ios: (ctx.font(.callout).pointSize, ctx.font(.caption1).pointSize))
    let oldHi = highlighted
    let reload =
      titleSize != nextTitle || detailSize != nextDetail
      || (attachFolder == nil) != (attach == nil) || items != nextItems
    (items, highlighted, titleSize, detailSize) = (nextItems, nextHi, nextTitle, nextDetail)
    (attachFolder, self.pick) = (attach, pick)
    if !styledBackdrop {
      stack.backdropGlass(ctx)
      styledBackdrop = true
    }
    if reload {
      list.apply(rows: Array(nextItems.indices), forceReload: true)
    } else if nextHi != oldHi {
      if let oldHi {
        (list.visibleRowView(for: oldHi) as? CompletionRowView)?.setHighlighted(false)
      }
      if let nextHi {
        (list.visibleRowView(for: nextHi) as? CompletionRowView)?.setHighlighted(true)
      }
    }
    if reload || nextHi != oldHi, let nextHi, nextItems.indices.contains(nextHi) {
      list.reveal(nextHi, position: .nearest)
    }
    list.isHidden = nextItems.isEmpty
    folder.content =
      nextItems.isEmpty
      ? nil
      : mentionFolder.map { path in
        let lbl = ctx.text(
          path.isEmpty ? "Workspace" : "/\(path)", style: .caption1, weight: .medium,
          color: .secondaryText, lines: 1)
        lbl.lineBreakMode = .byTruncatingHead
        return lbl.named("composer-completion-folder")
      }
    note.content = noteText.map {
      ctx.note($0, "exclamationmark.triangle", id: "composer-completion-note")
    }
    let hasFolder = mentionFolder != nil && nextItems.contains(where: \.isFolder)
    let hintText =
      hasFolder
      ? "\u{2191}\u{2193} to choose, Return to open a folder, Tab to attach, Esc to dismiss"
      : "\u{2191}\u{2193} to choose, Tab or Return to complete, Esc to dismiss"
    hint.content =
      nextItems.isEmpty || ctx.composerLayoutStyle == .touch ? nil : ctx.formDetail(hintText)
    for region in [folder, note, hint] { region.isHidden = region.content == nil }
    stack.invalidateMeasurement()
  }
}
#if os(macOS)
  private final class CompletionButton: NSButton {
    override var acceptsFirstResponder: Bool { false }
    override func hitTest(_ point: NSPoint) -> NSView? { super.hitTest(point) == nil ? nil : self }
  }
#endif
final class CompletionRowView: NativeLayoutView {
  #if os(macOS)
    private let (primary, attach) = (CompletionButton(), CompletionButton())
  #else
    private let (primary, attach) = (UIButton(type: .custom), UIButton(type: .system))
  #endif
  private let (heading, symbol) = (NativeLabel("", secondary: true, lines: 1), NativeIcon())
  private let titleLabel = NativeLabel("", lines: 1)
  private let detail = NativeLabel("", secondary: true, lines: 1)
  private let innerRow: NativeStack
  private var rowButtonHeight: CGFloat = CompletionPanel.minButtonHeight
  var activate: ((Bool) -> Void)?
  override init(frame: CGRect) {
    innerRow = hRow(Gap.small, [SizedContent(symbol, width: 16, height: 16)])
    innerRow.append(titleLabel, share: 1, hugs: true)
    innerRow.append(detail, share: 1)
    super.init(frame: frame)
    (heading.isHeading, titleLabel.lineBreakMode) = (true, .byTruncatingMiddle)
    innerRow.hitTestBehavior = .ignoreAll
    innerRow.setInteractionEnabled(false)
    innerRow.hideFromAccessibilityTree()
    primary.addSubview(innerRow)
    #if os(macOS)
      (primary.isBordered, primary.title) = (false, "")
      (primary.target, primary.action) = (self, #selector(pick))
      (attach.title, attach.imagePosition) = ("Attach", .imageLeading)
      (attach.bezelStyle, attach.controlSize) = (.rounded, .small)
      (attach.target, attach.action) = (self, #selector(attachWhole))
      attach.image = NSImage(systemSymbolName: "plus", accessibilityDescription: nil)
    #else
      backgroundColor = .clear
      primary.addTarget(self, action: #selector(pick), for: .touchUpInside)
      var cfg = UIButton.Configuration.tinted()
      (cfg.title, cfg.image) = ("Attach", UIImage(systemName: "plus"))
      (cfg.buttonSize, cfg.imagePadding) = (.small, Gap.extraSmall)
      attach.configuration = cfg
      attach.addTarget(self, action: #selector(attachWhole), for: .touchUpInside)
    #endif
    attach.setToolTip("Attach the whole folder")
    addSubviews([heading, primary, attach])
  }
  func show(
    _ item: ComposerCompletions.Item, titleSize: CGFloat, detailSize: CGFloat, height: CGFloat,
    canAttach: Bool, selected: Bool
  ) {
    let spoken = [item.title, item.detail].filter { !$0.isEmpty }.joined(separator: ", ")
    (heading.isHidden, detail.isHidden) = (item.section == nil, item.detail.isEmpty)
    (attach.isHidden, rowButtonHeight) = (!item.isFolder || !canAttach, height)
    heading.value = item.section ?? ""
    heading.font = .systemFont(ofSize: detailSize, weight: .medium)
    (titleLabel.font, titleLabel.value) = (.monospaced(size: titleSize), item.title)
    (detail.font, detail.value) = (.systemFont(ofSize: detailSize), item.detail)
    symbol.show(symbol: item.systemImage)
    primary.configureAccessibility(
      id: "composer-completion-\(item.id)", label: spoken,
      help: item.isFolder ? "Opens the folder" : nil)
    attach.configureAccessibility(
      id: "composer-completion-attach-\(item.id)", label: "Attach whole folder \(item.title)")
    setHighlighted(selected)
    requestLayout()
  }
  func setHighlighted(_ selected: Bool) {
    let fill: NativeColor = selected ? .composerSelectionFill : .clear
    primary.setSurface(background: fill, cornerRadius: Theme.Radius.small, continuous: false)
    primary.configureAccessibility(role: .button, selected: selected)
  }
  override func arrange(in rect: CGRect) {
    let (rtl, margin, fullW) = (isLayoutRightToLeft, Gap.medium, rect.width)
    let (contentW, actionTop) = (max(0, fullW - 2 * margin), max(0, rect.height - rowButtonHeight))
    let attachSize = attach.isHidden ? .zero : attach.contentSizeThatFits()
    let attachGap = attach.isHidden ? 0 : Gap.extraSmall
    let primaryW = max(0, contentW - attachSize.width - attachGap)
    primary.placeRTL(margin, actionTop, primaryW, rowButtonHeight, in: fullW, rtl: rtl)
    innerRow.place(in: primary.bounds)
    if !attach.isHidden {
      let top = actionTop + floor((rowButtonHeight - attachSize.height) / 2)
      attach.placeRTL(
        margin + primaryW + attachGap, top, attachSize.width, attachSize.height, in: fullW, rtl: rtl
      )
    }
    if !heading.isHidden {
      let size = heading.contentSizeThatFits(width: contentW)
      heading.placeRTL(
        margin, actionTop - Gap.tiny - size.height, size.width, size.height, in: fullW, rtl: rtl)
    }
  }
  @objc private func pick() { activate?(false) }
  @objc private func attachWhole() { activate?(true) }
}
private final class McpPanelContent: NativeSlot {
  private let (activity, rows) = (VisibleActivity(), NativeSlot())
  private let (header, footer) = (NativeSlot(), NativeSlot())
  private var (state, actions) = (McpServersPanelState(), McpServersPanelActions())
  private var (ctx, initialized) = (NativeViewContext(), false)
  init(in ctx: NativeViewContext) {
    self.ctx = ctx
    super.init(frame: .zero)
    let scroll = NativeScrollPane(content: rows, maximumHeight: 256)
    let items: [NativeView] = [header, scroll, contentDivider(), footer]
    content = vCol(Gap.small, insets: .edges(Gap.medium, Gap.small), items).backdropGlass(ctx)
    identify("mcp-servers-panel")
    attachmentDidChange = { [weak self] _ in self?.watch() }
  }
  private var canRefresh: Bool { state.scopeID != nil && actions.watch != nil }
  private func watch(restart: Bool = false) {
    if restart || !canRefresh { activity.update(nil, attached: false, in: ctx) }
    guard canRefresh, let run = actions.watch else { return }
    activity.update({ _ in await run() }, attached: contentIsAttached, in: ctx)
  }
  func refresh(
    _ nextState: McpServersPanelState, actions nextActions: McpServersPanelActions,
    in nextCtx: NativeViewContext
  ) {
    let (oldState, oldActions, hadRefresh, initial) = (state, actions, canRefresh, !initialized)
    let different = oldState.scopeID != nextState.scopeID
    (state, actions, ctx, initialized) = (nextState, nextActions, nextCtx, true)
    if initial || canRefresh != hadRefresh {
      let head = nextCtx.text("MCP servers", style: .callout, weight: .semibold)
      let titles = vCol(0, [head, nextCtx.formDetail("Enabled for this session")])
      let reload =
        canRefresh
        ? nextCtx.actionButton("Refresh MCP servers", symbol: "arrow.clockwise", iconOnly: true) {
          [weak self] in self?.watch(restart: true)
        } : nil
      header.content = NativeStack.spread(titles, [reload])
    }
    if initial || (nextActions.openSettings == nil) != (oldActions.openSettings == nil) {
      let btn = nextCtx.actionButton("Go to Settings") { [weak self] in
        self?.actions.openSettings?()
      }
      footer.display(
        nextActions.openSettings == nil
          ? nil : hRow(Gap.extraSmall, [btn, nextCtx.formDetail("to configure MCP servers.")]))
    }
    if initial || nextState != oldState
      || (nextActions.perform == nil) != (oldActions.perform == nil)
    {
      rows.content = body(nextState)
    }
    watch(restart: different)
  }
  private func body(_ state: McpServersPanelState) -> NativeView {
    let all = vCol()
    if state.isLoading {
      all.append(ctx.formDetail("Loading MCP servers\u{2026}"))
    } else if state.rows.isEmpty, state.status == nil, state.failure == nil {
      all.append(ctx.formDetail("No MCP servers enabled for this session."))
    }
    let perform: (@MainActor (McpServersPanelState.Action) -> Void)? =
      actions.perform == nil ? nil : { @MainActor [weak self] in self?.actions.perform?($0) }
    for row in state.rows { all.append(rowView(row, perform: perform)) }
    if let msg = state.failure { all.append(ctx.errDetail(msg)) }
    if let status = state.status { all.append(ctx.formDetail(status)) }
    return all
  }
  private func rowView(
    _ row: McpServersPanelState.Row, perform: (@MainActor (McpServersPanelState.Action) -> Void)?
  ) -> NativeView {
    let icon: NativeView =
      switch row.symbol {
      case .failed: contentIcon("xmark.circle.fill", color: .systemRed)
      case .connecting: inspectorSpinner(compact: true)
      case .needsSignIn: contentIcon("exclamationmark.triangle.fill", color: .systemOrange)
      case .unavailable: contentIcon("exclamationmark.circle", color: .secondaryText)
      case .connected: contentIcon("powerplug.fill", color: .systemGreen)
      case .idle: contentIcon("powerplug", color: .secondaryText)
      }
    func tone(_ val: McpServersPanelState.Tone) -> NativeColor {
      val == .failure ? .systemRed : (val == .warning ? .systemOrange : .secondaryText)
    }
    let details = vCol(
      1,
      [
        ctx.text(row.name), row.detail.map { ctx.muted($0, style: .caption1, lines: 1) },
        row.account.map { ctx.formDetail($0, color: tone(row.accountTone)) },
        row.live.map { ctx.formDetail($0, color: tone(row.liveTone)) },
        row.error.map { ctx.errDetail($0) },
      ])
    let body =
      row.action.flatMap { act in
        perform.map { run in
          let control: NativeView =
            switch act {
            case .signIn: ctx.actionButton("Sign in") { run(act) }
            case .signInFromSettings: ctx.actionButton("Sign in from Settings") { run(act) }
            case .reconnect(_, let busy, let enabled):
              hRow(
                Gap.extraSmall,
                [
                  busy ? inspectorSpinner(compact: true) : nil,
                  ctx.actionButton(busy ? "Reconnecting\u{2026}" : "Reconnect", enabled: enabled) {
                    run(act)
                  },
                ])
            }
          return ContentPair(details, control, minimumLeading: 130)
        }
      } ?? details
    return NativeStack.iconRow(icon, fixed: 16, body, spacing: Gap.small)
      .named("mcp-server-row-\(row.name)")
  }
}
