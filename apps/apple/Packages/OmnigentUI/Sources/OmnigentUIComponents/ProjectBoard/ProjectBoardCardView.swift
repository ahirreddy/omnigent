import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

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
