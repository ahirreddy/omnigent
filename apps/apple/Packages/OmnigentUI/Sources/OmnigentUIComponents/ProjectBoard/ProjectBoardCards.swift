import OmnigentCoreFFI
import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
  import UniformTypeIdentifiers
#endif

/// A fixed stride avoids measuring every card during a scroll. The summary and details each
/// reserve two lines, including when the preview is still loading.
struct BoardCardMetrics {
  let title: CGFloat
  let reply: CGFloat
  let details: CGFloat
  let gap = Theme.Spacing.small
  let padding = Theme.Spacing.medium
  var height: CGFloat {
    2 * padding + title + gap + reply + (details > 0 ? details + gap : 0)
  }
  var stride: CGFloat { height + gap + 2 }

  init(_ context: NativeViewContext, details: Bool) {
    func line(_ font: NativeFont) -> CGFloat {
      ceil(font.ascender - font.descender + font.leading + 1)
    }
    title = max(20, line(context.font(.body)))
    reply = 2 * line(context.font(.callout))
    self.details = details ? 2 * line(context.font(.caption1)) : 0
  }
}

final class ProjectBoardCards: NativeLayoutView {
  private var rows: [ProjectBoardCard] = []
  private var mounted: [String: ProjectBoardCardView] = [:]
  private var spare: [ProjectBoardCardView] = []
  private let empty = contentLabel(
    "", font: NativeViewContext().font(.callout), color: .secondaryText)
  private var metrics = BoardCardMetrics(.init(), details: true)
  private var padding = ContentInsets()
  private var revision = 0
  private var focusedID: String?

  override init(frame frameRect: CGRect) {
    super.init(frame: frameRect)
    addSubview(empty)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  func show(_ column: ProjectBoardColumn, board: ProjectBoardPane) {
    rows = column.cards
    empty.setContent(board.state.emptyLabel)
    empty.isHidden = !rows.isEmpty
    empty.font = board.context.font(.callout)
    empty.identify("project-board-lane-empty-\(column.lane.rawValue)")
    metrics = BoardCardMetrics(
      board.context,
      details: !board.state.details.isEmpty || rows.contains { $0.nestedCount > 0 })
    let sides = board.isPaged ? Theme.Spacing.large : Theme.Spacing.small
    let extra =
      board.state.isComposerShown && !board.isPaged ? ProjectBoardLayout.composerClearance : 0
    padding = .init(
      top: board.isPaged ? Theme.Spacing.medium : 0, leading: sides,
      bottom: extra + Theme.Spacing.small, trailing: sides)
    revision &+= 1
    invalidateMeasurement()
  }

  override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    CGSize(
      width: limit.width ?? 220, height: CGFloat(rows.count) * metrics.stride + padding.vertical)
  }

  override func arrange(in rect: CGRect) {
    guard !empty.isHidden else { return }
    let area = padding.inset(rect, rtl: false)
    let height = empty.contentSizeThatFits(width: area.width).height
    empty.place(in: CGRect(x: area.minX, y: area.minY, width: area.width, height: height))
  }

  func frame(for id: String) -> CGRect? {
    rows.firstIndex { $0.id == id }.map(frame(at:))
  }

  private func frame(at index: Int) -> CGRect {
    CGRect(
      x: padding.leading, y: CGFloat(index) * metrics.stride + padding.top,
      width: max(0, bounds.width - padding.horizontal), height: metrics.height)
  }

  func mount(_ visible: CGRect, board: ProjectBoardPane) {
    let first = max(0, Int(floor((visible.minY - padding.top) / metrics.stride)))
    let end = min(rows.count, Int(ceil((visible.maxY - padding.top) / metrics.stride)))
    let indices = first..<(visible.isEmpty ? first : max(first, end))
    var active = Set(indices.map { rows[$0].id })
    if let dragging = board.dragging.value { active.insert(dragging) }
    for (id, view) in mounted where !active.contains(id) {
      mounted[id] = nil
      view.recycle()
      view.removeFromSuperview()
      if spare.count < 3 { spare.append(view) }
    }
    for index in indices {
      let card = rows[index]
      let view = mounted[card.id] ?? spare.popLast() ?? ProjectBoardCardView()
      if mounted[card.id] == nil {
        mounted[card.id] = view
        addSubview(view)
      }
      if view.revision != revision {
        view.show(card, board: board, metrics: metrics, revision: revision)
        view.isCardFocused = focusedID == card.id
      }
      view.place(in: frame(at: index))
    }
  }

  func focus(_ id: String?) {
    if let old = focusedID { mounted[old]?.isCardFocused = false }
    focusedID = id
    if let id { mounted[id]?.isCardFocused = true }
  }

  func refreshHighlights() {
    for card in mounted.values { card.refreshHighlights() }
  }
}

// MARK: - ProjectBoardCardView

/// Rebinds a visible card without restarting the preview until its head or activity changes.
final class ProjectBoardCardView: NativeLayoutView {
  private(set) var revision = -1
  private(set) weak var board: ProjectBoardPane?
  private(set) var card: ProjectBoardCard?
  private var metrics = BoardCardMetrics(.init(), details: true)
  private let title = contentLabel("", font: NativeViewContext().font(.body), lines: 1)
  private let summary = contentLabel(
    "", font: NativeViewContext().font(.callout),
    color: .secondaryText, lines: 2)
  private let detail = contentLabel(
    "", font: NativeViewContext().font(.caption1),
    color: .secondaryText, lines: 2)
  private let harness = NativeSlot(frame: .zero)
  private let badge = NativeSlot(frame: .zero)
  let more = ContentAction("Session actions", symbol: "ellipsis", iconOnly: true, in: .init()) {}
  let peek = ContentAction("Quick view", symbol: "sidebar.right", iconOnly: true, in: .init()) {}
  private var hovered = false
  private var previewKey: ProjectBoardCardMeta.PreviewKey?
  private var preview: Task<Void, Never>?
  var isCardFocused = false { didSet { if oldValue != isCardFocused { refreshHighlights() } } }
  #if os(macOS)
    var start: CGPoint?
    private let spinner = NSProgressIndicator()
  #else
    let surface = TouchPrimaryActionButton(type: .custom)
    private let spinner = UIActivityIndicatorView(style: .medium)
  #endif

  var rowMenu: SessionRowMenu? {
    guard let board, let card else { return nil }
    return board.model.menu(for: card, prompts: board.prompts)
  }

  override init(frame frameRect: CGRect) {
    super.init(frame: frameRect)
    for child in [harness, title, summary, detail, badge, spinner] as [NativeView] {
      addSubview(child)
    }
    #if os(macOS)
      wantsLayer = true
      spinner.style = .spinning
      spinner.controlSize = .small
      spinner.isDisplayedWhenStopped = false
      setAccessibilityElement(true)
      setAccessibilityRole(.button)
      addTrackingArea(
        NSTrackingArea(
          rect: .zero,
          options: [.activeInKeyWindow, .inVisibleRect, .mouseEnteredAndExited],
          owner: self, userInfo: nil))
    #else
      addSubview(surface)
      installInteractions()
    #endif
    addSubview(more)
    addSubview(peek)
    peek.invoke = { [weak self] in self?.openQuickView() }
    more.invoke = { [weak self] in self?.showActions() }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  isolated deinit { preview?.cancel() }

  func recycle() {
    revision = -1
    #if os(macOS)
      start = nil
    #endif
    board = nil
    card = nil
    hovered = false
    isCardFocused = false
    preview?.cancel()
    previewKey = nil
    setWorking(false)
  }

  func show(
    _ card: ProjectBoardCard, board: ProjectBoardPane,
    metrics: BoardCardMetrics, revision: Int
  ) {
    self.card = card
    self.board = board
    self.revision = revision
    self.metrics = metrics
    let context = board.context
    let session = card.session
    title.font = context.font(.body, weight: card.isUnread ? .semibold : .medium)
    title.setContent(session.title)
    summary.font = context.font(.callout)
    let working = session.attention == .working
    summary.setContent(working ? "" : card.preview ?? "")
    setWorking(working)
    spinner.identify("project-board-working-\(card.id)")
    let meta = ProjectBoardCardMeta.line(card, board: board)
    #if os(macOS)
      detail.attributedStringValue = meta
      toolTip = session.title
      spinner.setAccessibilityLabel("Working")
    #else
      detail.attributedText = meta
      spinner.accessibilityLabel = "Working"
    #endif
    let style = board.state.harnessIcon.resolved(
      isActive: SessionRow.isActive(session, info: card.info))
    harness.content =
      style == .hidden
      ? nil : HarnessIcon(harness: card.info.harness, style: style).makeView(in: context)
    badge.content = marker(card).map { SidebarMarkerView(marker: $0).makeView(in: context) }
    if session.attention == .failed, let reason = session.failureMessage {
      badge.explain("Failed: \(reason)")
    } else {
      badge.explain(nil)
    }
    more.identify("project-board-menu-\(card.id)")
    peek.identify("project-board-peek-\(card.id)")
    more.isEnabled = context.isEnabled
    peek.isEnabled = context.isEnabled
    updateAccessibility(card)
    refreshHighlights()
    loadPreview(card, actions: board.actions)
    requestLayout()
  }

  private func loadPreview(_ card: ProjectBoardCard, actions: ProjectBoardActions) {
    let key = ProjectBoardCardMeta.PreviewKey(card)
    guard key != previewKey else { return }
    preview?.cancel()
    guard let load = actions.loadPreview else { return }
    previewKey = key
    preview = Task {
      if !Task.isCancelled { await load(card) }
    }
  }

  private func setWorking(_ active: Bool) {
    spinner.isHidden = !active
    #if os(macOS)
      if active { spinner.startAnimation(nil) } else { spinner.stopAnimation(nil) }
    #else
      if active { spinner.startAnimating() } else { spinner.stopAnimating() }
    #endif
  }

  private func marker(_ card: ProjectBoardCard) -> SidebarMarker? {
    switch card.session.attention {
    case .needsYou: card.lane == .needsAttention ? nil : .needsYou(requests: card.requests)
    case .failed: .failed
    case .working: nil
    case .unread, .idle: card.isUnread ? .unread : nil
    }
  }

  func refreshHighlights() {
    guard let card, let board else { return }
    let context = board.context
    let selected = board.state.quickViewID == card.id && !board.isPaged
    let arriving = board.state.arrivals.contains(card.id)
    let border =
      hovered
      ? NativeColor.secondaryText.applyingOpacity(0.35) : ThemeColor.border.resolve(in: context)
    let color =
      isCardFocused
      ? Theme.focus.resolve(in: context) : selected || arriving ? context.controlAccent : border
    let opacity: CGFloat = board.dragging.value == card.id ? 0.4 : 1
    #if os(macOS)
      guard let decoration = layer else { return }
      alphaValue = opacity
      peek.contentTintColor = selected ? context.controlAccent : .secondaryLabelColor
    #else
      let decoration = layer
      alpha = opacity
      peek.tintColor = selected ? context.controlAccent : .secondaryLabel
    #endif
    decoration.backgroundColor = ThemeColor.surface.resolve(in: context).cgColor
    decoration.cornerRadius = Theme.Radius.medium
    decoration.cornerCurve = .continuous
    decoration.borderColor = color.cgColor
    decoration.borderWidth = isCardFocused || arriving ? 2 : selected ? 1.5 : 1
    decoration.shadowColor = NativeColor.black.cgColor
    decoration.shadowOpacity = hovered ? 0.12 : 0.06
    decoration.shadowRadius = hovered ? 6 : 2
    decoration.shadowOffset = CGSize(width: 0, height: 1)
    peek.isHidden = board.isPaged || board.actions.quickView == nil || (!hovered && !selected)
    more.isHidden = !hovered || board.actions.sessions.isEmpty
    badge.isHidden = !more.isHidden
    requestLayout()
  }

  override func arrange(in rect: CGRect) {
    let rtl = board?.context.isRightToLeft == true
    let content = ContentInsets(metrics.padding).inset(rect, rtl: rtl)
    let (top, rest) = content.divided(atDistance: metrics.title, from: .minYEdge)
    let size = badge.contentSizeThatFits()
    let endWidth = more.isHidden ? min(top.width * 0.6, size.width) : Theme.Control.icon
    let mark = harness.content == nil ? 0 : 16 + metrics.gap
    let start: CGRectEdge = rtl ? .maxXEdge : .minXEdge
    let end: CGRectEdge = rtl ? .minXEdge : .maxXEdge
    let endBox = top.divided(atDistance: endWidth, from: end).slice
    let icon = top.divided(atDistance: 16, from: start).slice
    harness.place(in: CGRect(x: icon.minX, y: icon.midY - 8, width: 16, height: 16))
    title.place(
      in: ContentInsets(leading: mark, trailing: endWidth + metrics.gap).inset(top, rtl: rtl))
    more.place(in: endBox)
    badge.place(
      in: CGRect(
        x: endBox.minX, y: endBox.midY - size.height / 2,
        width: endBox.width, height: size.height))
    let reply = CGRect(
      x: rest.minX, y: rest.minY + metrics.gap, width: rest.width, height: metrics.reply)
    summary.place(in: reply)
    spinner.place(
      in: CGRect(x: rtl ? reply.maxX - 16 : reply.minX, y: reply.midY - 8, width: 16, height: 16))
    let details = rest.divided(atDistance: metrics.details, from: .maxYEdge).slice
    let trailing = board?.actions.quickView == nil ? 0 : Theme.Control.icon + metrics.gap
    detail.place(in: ContentInsets(trailing: trailing).inset(details, rtl: rtl))
    #if os(iOS)
      surface.place(in: rect)
    #endif
    let square = rect.divided(atDistance: Theme.Control.icon + 2 * metrics.gap, from: end).slice
    peek.place(in: square.divided(atDistance: square.width, from: .maxYEdge).slice)
  }

  func setHover(_ inside: Bool) {
    guard hovered != inside else { return }
    hovered = inside
    refreshHighlights()
  }

  @discardableResult
  func open() -> Bool {
    guard let board, board.context.isEnabled, let card else { return false }
    board.actions.open(card.id)
    return true
  }

  func openQuickView() {
    guard let board, let card, !board.isPaged else { return }
    board.actions.quickView?(card.id)
  }
}

// MARK: - ProjectBoardCardInteractions

#if os(macOS)

  extension ProjectBoardCardView: NSDraggingSource {
    func updateAccessibility(_ card: ProjectBoardCard) {
      let id = card.id
      identify("project-board-card-\(id)")
      setAccessibilityLabel(ProjectBoardCardMeta.label(card))
      more.setAccessibilityLabel("Actions for \(card.session.title)")
      peek.setAccessibilityLabel("Quick view \(card.session.title)")
      var actions = (rowMenu?.accessibleActions ?? []).filter(\.enabled)
      if board?.actions.quickView != nil {
        actions.append(
          .init(title: "Quick view", perform: { [weak self] in self?.openQuickView() }))
      }
      setAccessibilityCustomActions(
        actions.map { action in
          NSAccessibilityCustomAction(name: action.title) { [weak self] in
            MainActor.assumeIsolated {
              guard self?.card?.id == id, self?.board?.context.isEnabled == true else {
                return false
              }
              action.perform()
              return true
            }
          }
        })
    }

    override func accessibilityPerformPress() -> Bool { open() }

    override func menu(for event: NSEvent) -> NSMenu? {
      guard let board else { return nil }
      return rowMenu?.nativeMenu(in: board.context, includesGadgets: false)
    }

    func showActions() {
      guard let board, let rowMenu else { return }
      rowMenu.nativeMenu(in: board.context, includesGadgets: false).popUp(
        positioning: nil,
        at: CGPoint(x: 0, y: more.bounds.maxY), in: more)
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
      guard let hit = super.hitTest(point) else { return nil }
      return hit === more || hit === peek ? hit : self
    }

    override func mouseEntered(with event: NSEvent) { setHover(true) }
    override func mouseExited(with event: NSEvent) { setHover(false) }

    override func mouseDown(with event: NSEvent) {
      guard let board, let card, board.context.isEnabled else { return }
      _ = unsafe window?.makeFirstResponder(board)
      board.moveFocus(to: card.id)
      start = event.locationInWindow
    }

    override func mouseUp(with event: NSEvent) {
      defer { start = nil }
      if start != nil, bounds.contains(convert(event.locationInWindow, from: nil)) { open() }
    }

    override func mouseDragged(with event: NSEvent) {
      let point = event.locationInWindow
      guard let start, hypot(point.x - start.x, point.y - start.y) >= 4,
        let board, let card
      else { return }
      self.start = nil
      let pasteboard = NSPasteboardItem()
      pasteboard.setString(ProjectBoardDrag.payload(card.id), forType: .string)
      let item = NSDraggingItem(pasteboardWriter: pasteboard)
      let image = NSImage(size: bounds.size)
      if let bitmap = bitmapImageRepForCachingDisplay(in: bounds) {
        cacheDisplay(in: bounds, to: bitmap)
        image.addRepresentation(bitmap)
      }
      item.setDraggingFrame(bounds, contents: image)
      board.drag(card.id)
      _ = beginDraggingSession(with: [item], event: event, source: self)
    }

    func draggingSession(
      _ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext
    ) -> NSDragOperation { context == .withinApplication ? .move : [] }

    func draggingSession(
      _ session: NSDraggingSession, endedAt point: NSPoint,
      operation: NSDragOperation
    ) {
      board?.finishDrag()
    }
  }
#else

  extension ProjectBoardCardView: UIDragInteractionDelegate, UIContextMenuInteractionDelegate {
    func installInteractions() {
      surface.addTarget(self, action: #selector(activate), for: .primaryActionTriggered)
      surface.addInteraction(UIContextMenuInteraction(delegate: self))
      let drag = UIDragInteraction(delegate: self)
      drag.isEnabled = true
      surface.addInteraction(drag)
      addGestureRecognizer(UIHoverGestureRecognizer(target: self, action: #selector(hover(_:))))
      more.showsMenuAsPrimaryAction = true
    }

    @objc private func activate() {
      if let card {
        _ = board?.becomeFirstResponder()
        board?.moveFocus(to: card.id)
      }
      open()
    }

    @objc private func hover(_ gesture: UIHoverGestureRecognizer) {
      setHover(gesture.state == .began || gesture.state == .changed)
    }

    func updateAccessibility(_ card: ProjectBoardCard) {
      let id = card.id
      surface.identify("project-board-card-\(id)")
      surface.accessibilityLabel = ProjectBoardCardMeta.label(card)
      surface.isEnabled = board?.context.isEnabled == true
      more.accessibilityLabel = "Actions for \(card.session.title)"
      peek.accessibilityLabel = "Quick view \(card.session.title)"
      var actions = (rowMenu?.accessibleActions ?? []).filter(\.enabled)
      if board?.actions.quickView != nil, board?.isPaged == false {
        actions.append(
          .init(title: "Quick view", perform: { [weak self] in self?.openQuickView() }))
      }
      surface.accessibilityCustomActions = actions.map { action in
        UIAccessibilityCustomAction(name: action.title) { [weak self] _ in
          guard self?.card?.id == id, self?.board?.context.isEnabled == true else { return false }
          action.perform()
          return true
        }
      }
      showActions()
    }

    func showActions() {
      more.menu = UIMenu(children: [
        UIDeferredMenuElement.uncached { [weak self] complete in
          MainActor.assumeIsolated { complete(self?.actionsMenu()?.children ?? []) }
        }
      ])
    }

    private func actionsMenu() -> UIMenu? {
      guard let board, let card else { return nil }
      return rowMenu?.nativeMenu(in: board.context, includesGadgets: false) { [weak self] in
        self?.card?.id == card.id
      }
    }

    func contextMenuInteraction(
      _ interaction: UIContextMenuInteraction, configurationForMenuAtLocation location: CGPoint
    ) -> UIContextMenuConfiguration? {
      UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { [weak self] _ in
        self?.actionsMenu()
      }
    }

    func dragInteraction(
      _ interaction: UIDragInteraction, itemsForBeginning session: any UIDragSession
    ) -> [UIDragItem] {
      guard let card, let board, board.context.isEnabled else { return [] }
      let payload = ProjectBoardDrag.payload(card.id)
      let provider = NSItemProvider()
      provider.registerDataRepresentation(
        forTypeIdentifier: UTType.utf8PlainText.identifier,
        visibility: .ownProcess
      ) { completion in
        completion(Data(payload.utf8), nil)
        return nil
      }
      let item = UIDragItem(itemProvider: provider)
      item.localObject = payload
      board.drag(card.id)
      return [item]
    }

    func dragInteraction(
      _ interaction: UIDragInteraction, session: any UIDragSession,
      didEndWith operation: UIDropOperation
    ) {
      board?.finishDrag()
    }
  }
#endif

// MARK: - ProjectBoardCardMeta

enum ProjectBoardCardMeta {
  struct Part {
    let systemImage: String?
    let text: String
  }

  /// Wrap between parts while keeping a symbol with the text that follows it.
  static func line(_ card: ProjectBoardCard, board: ProjectBoardPane) -> NSAttributedString {
    let style = board.context.font(.caption1)
    let font = NativeFont.monospacedDigitSystemFont(ofSize: style.pointSize, weight: .regular)
    let attributes: [NSAttributedString.Key: Any] = [
      .font: font, .foregroundColor: NativeColor.secondaryText,
    ]
    let line = NSMutableAttributedString()
    for part in parts(card, in: board.state) {
      if line.length != 0 { line.append(NSAttributedString(string: " · ", attributes: attributes)) }
      var text = part.text.replacingOccurrences(of: " ", with: "\u{00A0}")
      if let symbol = part.systemImage {
        let attachment = NSTextAttachment()
        #if os(macOS)
          attachment.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        #else
          attachment.image = UIImage(systemName: symbol)?.withTintColor(.secondaryLabel)
        #endif
        let side = font.pointSize
        attachment.bounds = CGRect(x: 0, y: (font.capHeight - side) / 2, width: side, height: side)
        line.append(NSAttributedString(attachment: attachment))
        text = "\u{00A0}" + text
      }
      line.append(NSAttributedString(string: text, attributes: attributes))
    }
    return line
  }

  /// Updated, nested agents, environment, repository and branch, as the sidebar's Show choice
  /// asks.
  static func parts(_ card: ProjectBoardCard, in state: ProjectBoardViewState) -> [Part] {
    let details = state.details
    let now = state.now
    var parts: [Part] = []
    if details.contains(.updated) {
      let age = RelativeTime.short(card.session.updatedDate, now: now ?? Date())
      parts.append(.init(systemImage: nil, text: age))
    }
    if card.nestedCount > 0 {
      parts.append(
        .init(systemImage: "square.stack", text: "\(card.nestedCount) nested"))
    }
    if details.contains(.environment), let environment = card.info.environment {
      parts.append(.init(systemImage: "laptopcomputer", text: environment))
    }
    if details.contains(.repo), let repo = card.info.repo {
      parts.append(.init(systemImage: "folder", text: repo))
    }
    if details.contains(.branch), let branch = card.info.branch {
      parts.append(.init(systemImage: "arrow.triangle.branch", text: branch))
    }
    return parts
  }

  static func label(_ card: ProjectBoardCard) -> String {
    var parts = [card.session.title, card.lane.title]
    if card.nestedCount > 0 { parts.append("\(card.nestedCount) nested") }
    if let preview = card.preview, card.session.attention != .working { parts.append(preview) }
    return parts.joined(separator: ", ")
  }

  /// What a card's reply preview is read for: its head as it is now, once a turn ends.
  struct PreviewKey: Hashable {
    let id: String
    let updatedAt: Int64
    let isWorking: Bool

    init(_ card: ProjectBoardCard) {
      id = card.id
      updatedAt = card.session.updatedAt
      isWorking = card.session.attention == .working
    }
  }
}

extension SessionListActions {
  /// Whether any of a row menu's actions is offered.
  var isEmpty: Bool {
    fork == nil && rename == nil && setUnread == nil && moveToProject == nil && stop == nil
      && setArchived == nil && delete == nil && leave == nil
  }
}
