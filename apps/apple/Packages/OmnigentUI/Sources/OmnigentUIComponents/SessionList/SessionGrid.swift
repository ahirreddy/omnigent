import CoreGraphics
import CoreTransferable
import Foundation
public import OmnigentPlatform
import UniformTypeIdentifiers

#if os(macOS)
  public import AppKit
#else
  public import UIKit
#endif

extension NativeViewContext {
  /// Keyboard move between grid cells asks the new cell's editor to take focus.
  public var gridComposerFocusRequest: Int {
    get { self[GridComposerFocusRequestOption.self] }
    set { self[GridComposerFocusRequestOption.self] = newValue }
  }

  private enum GridComposerFocusRequestOption: NativeContextKey {
    static let defaultValue: Int = 0
  }
}

/// A saved grid or target session shown by its title.
nonisolated public struct SidebarGrid: Hashable, Sendable, Identifiable {
  /// Grid or session identifier.
  public var id: String
  /// Displayed title.
  public var title: String

  /// Creates a sidebar grid or session target.
  public init(id: String, title: String) {
    self.id = id
    self.title = title
  }
}

extension SidebarGrid {
  var labelInfo: SidebarNavigationItem.LabelInfo {
    .init(title: title, symbol: "square.grid.2x2", identifier: "sidebar-grid-\(id)")
  }

  static var deleteTitle: String { String(localized: "Delete Grid") }

  @MainActor func deleteAction(in actions: SidebarActions) -> (@MainActor () -> Void)? {
    guard let delete = actions.deleteGrid else { return nil }
    return { delete(id) }
  }
}

extension UTType {
  nonisolated static let gridSession = UTType(exportedAs: "ai.omnigent.session-grid-row")
  nonisolated static let gridCell = UTType(exportedAs: "ai.omnigent.session-grid-cell")
}

/// Text proxy keeps existing sidebar project, pin and nest destinations working.
nonisolated struct GridSessionDrag: Codable, Transferable {
  let id: String
  let account: String

  static var transferRepresentation: some TransferRepresentation {
    CodableRepresentation(contentType: .gridSession)
    ProxyRepresentation(exporting: { (row: Self) in SidebarDragItem.session(row.id).payload })
  }
}

nonisolated struct GridCellDrag: Codable, Transferable {
  let id: String
  let grid: String
  let account: String

  static var transferRepresentation: some TransferRepresentation {
    CodableRepresentation(contentType: .gridCell)
  }
}

/// A conversation can receive another session at an edge, or a sibling pane at its center.
public final class SessionGridDropView: NativeSlot {
  private var account: String?
  private var grid: String?
  private var acceptsSessions = false
  private var move: (@MainActor (String, TabPaneEdge?) -> Void)?
  private var split: (@MainActor (String, TabPaneEdge) -> Void)?
  private let highlight = CALayer()

  /// Installs the native drop surface around a conversation.
  public init(content: NativeView) {
    super.init(frame: .zero)
    self.content = content
    highlight.isHidden = true
    highlight.borderWidth = 2
    highlight.zPosition = 1
    installDropSurface()
  }

  /// Unavailable coder initializer.
  @available(*, unavailable)
  public required init?(coder: NSCoder) { nil }

  /// Only cells belonging to this grid and sessions belonging to this account can be dropped.
  public func configure(
    account: String?, grid: String? = nil, acceptsSessions: Bool = true,
    move: (@MainActor (String, TabPaneEdge?) -> Void)? = nil,
    split: @escaping @MainActor (String, TabPaneEdge) -> Void
  ) {
    self.account = account
    self.grid = grid
    self.acceptsSessions = acceptsSessions
    self.move = move
    self.split = split
    updateDropRegistration()
  }

  private func target(at location: CGPoint) -> TabTileDrop? {
    TabTileDrop.find(in: .pane("cell"), size: bounds.size, at: location)
  }

  @discardableResult
  func perform(_ cell: GridCellDrag, at location: CGPoint) -> Bool {
    guard cell.account == account, cell.grid == grid, let move, let target = target(at: location)
    else { return false }
    move(cell.id, target.isCenter ? nil : target.edge)
    return true
  }

  @discardableResult
  func perform(_ row: GridSessionDrag, at location: CGPoint) -> Bool {
    guard acceptsSessions, row.account == account, let split, let target = target(at: location)
    else { return false }
    split(row.id, target.edge)
    return true
  }

  private func preview(cell: Bool, at location: CGPoint) -> Bool {
    guard let target = target(at: location) else {
      highlight.isHidden = true
      return false
    }
    let tint = NativeColor.systemAccent
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    highlight.backgroundColor = tint.withAlphaComponent(0.18).cgColor
    highlight.borderColor = tint.cgColor
    highlight.frame = cell ? target.highlight : target.preview
    highlight.isHidden = false
    CATransaction.commit()
    return true
  }

  #if os(macOS)
    private static let cellType = NSPasteboard.PasteboardType(UTType.gridCell.identifier)
    private static let sessionType = NSPasteboard.PasteboardType(UTType.gridSession.identifier)

    private func installDropSurface() {
      wantsLayer = true
      layer?.addSublayer(highlight)
    }

    private func updateDropRegistration() {
      var types: [NSPasteboard.PasteboardType] = []
      if account != nil {
        if acceptsSessions { types.append(Self.sessionType) }
        if grid != nil, move != nil { types.append(Self.cellType) }
      }
      if registeredDraggedTypes != types {
        unregisterDraggedTypes()
        if !types.isEmpty { registerForDraggedTypes(types) }
      }
    }

    /// Updates split or swap preview when a drag enters the view.
    public override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
      draggingUpdated(sender)
    }

    /// Updates split or swap preview as a drag moves across edges.
    public override func draggingUpdated(_ sender: any NSDraggingInfo) -> NSDragOperation {
      let types = sender.draggingPasteboard.types ?? []
      let cell = types.contains(Self.cellType)
      guard account != nil,
        cell ? grid != nil && move != nil : acceptsSessions && types.contains(Self.sessionType),
        preview(cell: cell, at: convert(sender.draggingLocation, from: nil))
      else { return [] }
      return cell ? .move : .copy
    }

    /// Clears the edge highlight when a drag exits the view.
    public override func draggingExited(_ sender: (any NSDraggingInfo)?) {
      highlight.isHidden = true
    }

    /// Applies the dropped cell or session to the targeted edge.
    public override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
      highlight.isHidden = true
      let point = convert(sender.draggingLocation, from: nil)
      let board = sender.draggingPasteboard
      if let data = board.data(forType: Self.cellType),
        let cell = try? JSONDecoder().decode(GridCellDrag.self, from: data)
      {
        return perform(cell, at: point)
      }
      guard let data = board.data(forType: Self.sessionType),
        let row = try? JSONDecoder().decode(GridSessionDrag.self, from: data)
      else { return false }
      return perform(row, at: point)
    }
  #else
    private func installDropSurface() {
      layer.addSublayer(highlight)
      addInteraction(UIDropInteraction(delegate: self))
    }

    private func updateDropRegistration() {}
  #endif
}

// MARK: - SessionGridPaneBar

/// Title and actions at the top of one conversation in a saved session grid.
public struct SessionGridPaneBar {
  let cell: SidebarGrid
  let number: Int?
  let grid: String
  let account: String?
  let focused: Bool
  let mode: SessionViewMode?
  let select: () -> Void
  let switchMode: (SessionViewMode) -> Void
  let expand: () -> Void
  let remove: () -> Void

  /// Creates the controls for a grid pane; a nil mode hides the terminal toggle.
  public init(
    cell: SidebarGrid, number: Int?, grid: String, account: String?, focused: Bool,
    mode: SessionViewMode?, select: @escaping () -> Void,
    switchMode: @escaping (SessionViewMode) -> Void, expand: @escaping () -> Void,
    remove: @escaping () -> Void
  ) {
    self.cell = cell
    self.number = number
    self.grid = grid
    self.account = account
    self.focused = focused
    self.mode = mode
    self.select = select
    self.switchMode = switchMode
    self.expand = expand
    self.remove = remove
  }

  /// Creates the grid pane header view.
  public func makeView(in context: NativeViewContext = .init()) -> NativeView {
    SessionGridPaneBarView(source: self, context: context)
  }

  /// Updates the header controls and drag source in place.
  public func update(_ view: NativeView, in context: NativeViewContext) {
    (view as? SessionGridPaneBarView)?.show(self, in: context)
  }

  fileprivate struct ButtonSpec {
    let id: String
    let symbol: String
    let label: String
    var help: String?
  }

  fileprivate func modeSpec(locale: Locale) -> ButtonSpec? {
    guard let mode else { return nil }
    let terminal = mode == .terminal
    return ButtonSpec(
      id: "grid-pane-mode-\(cell.id)",
      symbol: terminal ? "bubble.left" : "terminal",
      label: terminal
        ? String(localized: "Chat", locale: locale)
        : String(localized: "Terminal", locale: locale))
  }

  fileprivate func expandSpec(locale: Locale) -> ButtonSpec {
    ButtonSpec(
      id: "grid-pane-expand-\(cell.id)", symbol: "arrow.up.left.and.arrow.down.right",
      label: String(localized: "Open Full Screen", locale: locale))
  }

  fileprivate func removeSpec(locale: Locale) -> ButtonSpec {
    ButtonSpec(
      id: "grid-pane-remove-\(cell.id)", symbol: "xmark",
      label: String(localized: "Remove \(cell.title) from Grid", locale: locale),
      help: String(localized: "Remove \(cell.title) from this grid", locale: locale))
  }
}

private final class SessionGridPaneBarView: NativeLayoutView {
  fileprivate let mode = GridPaneActionButton(frame: .zero)
  fileprivate let expand = GridPaneActionButton(frame: .zero)
  fileprivate let remove = GridPaneActionButton(frame: .zero)
  fileprivate var source: SessionGridPaneBar
  fileprivate var rtl = false
  fileprivate let platform = SessionGridPaneBarPlatform()

  init(source: SessionGridPaneBar, context: NativeViewContext) {
    self.source = source
    super.init(frame: .zero)
    mode.onPress = { [weak self] in
      guard let source = self?.source, let current = source.mode else { return }
      source.switchMode(current == .terminal ? .chat : .terminal)
    }
    expand.onPress = { [weak self] in self?.source.expand() }
    remove.onPress = { [weak self] in self?.source.remove() }
    platform.install(in: self)
    show(source, in: context)
  }

  func show(_ next: SessionGridPaneBar, in context: NativeViewContext) {
    source = next
    let locale = context.locale
    let accent = NativeColor.systemAccent.resolved(in: context)
    setSurface(background: next.focused ? accent.withAlphaComponent(0.16) : .clear)
    let direction = context.layoutDirection == .rightToLeft
    if rtl != direction {
      rtl = direction
      requestLayout()
    }
    let modeSpec = next.modeSpec(locale: locale)
    if mode.isHidden != (modeSpec == nil) {
      mode.isHidden = modeSpec == nil
      requestLayout()
    }
    if let modeSpec { mode.show(modeSpec, accent: accent, enabled: context.isEnabled) }
    expand.show(next.expandSpec(locale: locale), accent: accent, enabled: context.isEnabled)
    remove.show(next.removeSpec(locale: locale), accent: accent, enabled: context.isEnabled)
    platform.updateTitle(next, in: self, context: context)
  }

  override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    platform.preferredSize(in: self, limit: limit)
  }

  override func arrange(in rect: CGRect) {
    platform.arrange(in: self, rect: rect)
  }
}

private final class GridPaneActionButton: ContentButton {
  var onPress: (() -> Void)?
  private var symbolName: String?

  override init(frame: CGRect) {
    super.init(frame: frame)
    configurePlatform()
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  func show(_ spec: SessionGridPaneBar.ButtonSpec, accent: NativeColor, enabled: Bool) {
    isEnabled = enabled
    configureAccessibility(id: spec.id, label: spec.label, help: spec.help)
    setToolTip(spec.help)
    applyPlatformAppearance(symbol: spec.symbol, accent: accent)
  }

  @objc fileprivate func trigger() { onPress?() }
}

// MARK: - Platform Grid Chrome & Drag

#if os(macOS)
  private final class SessionGridPaneBarPlatform {
    let title = MacGridPaneTitle(frame: .zero)

    func install(in bar: SessionGridPaneBarView) {
      for view in [title, bar.mode, bar.expand, bar.remove] as [NSView] { bar.addSubview(view) }
      bar.setAccessibilityElement(false)
      bar.setAccessibilityChildren([title, bar.mode, bar.expand, bar.remove])
    }

    func updateTitle(
      _ next: SessionGridPaneBar, in bar: SessionGridPaneBarView, context: NativeViewContext
    ) {
      let oldWidth = title.idealWidth
      title.show(next, in: context)
      if oldWidth != title.idealWidth { bar.invalidateMeasurement() }
    }

    func preferredSize(in bar: SessionGridPaneBarView, limit: ControlSizeLimit) -> CGSize {
      let idealWidth = 16 + title.idealWidth + 8 + 17 + 8 + 15 + (bar.mode.isHidden ? 0 : 27)
      let width = limit.width.flatMap { $0.isFinite ? $0 : nil }
      return CGSize(width: width ?? idealWidth, height: 24)
    }

    func arrange(in bar: SessionGridPaneBarView, rect: CGRect) {
      var trailing = max(0, rect.width - 8)
      func frame(leading: CGFloat, width: CGFloat, height: CGFloat) -> CGRect {
        CGRect(
          x: bar.rtl ? rect.width - leading - width : leading,
          y: floor((rect.height - height) / 2), width: width, height: height)
      }
      for (button, width, height) in [
        (bar.remove, CGFloat(15), CGFloat(13)), (bar.expand, 17, 15), (bar.mode, 19, 14),
      ] where !button.isHidden {
        let clamped = min(width, trailing)
        trailing -= clamped
        button.place(in: frame(leading: trailing, width: clamped, height: height))
        trailing = max(0, trailing - 8)
      }
      let width = min(title.idealWidth, max(0, trailing - 8))
      title.place(in: frame(leading: min(8, rect.width), width: width, height: 16))
    }
  }

  extension GridPaneActionButton {
    fileprivate func configurePlatform() {
      cell = AccessibleCell(textCell: "")
      isBordered = false
      imagePosition = .imageOnly
      target = self
      action = #selector(trigger)
    }

    fileprivate func applyPlatformAppearance(symbol: String, accent: NSColor) {
      if symbolName != symbol {
        symbolName = symbol
        image = NativeImage.symbol(symbol, pointSize: 13)
      }
      if contentTintColor != accent { contentTintColor = accent }
    }
  }

  /// Pane title owns both its press and its scoped in-app drag.
  final class MacGridPaneTitle: MacPressButton, NSDraggingSource {
    private var cellID = ""
    private var grid = ""
    private var account: String?
    private var select: (() -> Void)?
    private var start: CGPoint?
    private var number = ""
    private var name = ""
    private var rtl = false
    private var textFont = NSFont.preferredFont(forTextStyle: .body)
    private var badgeFont = NSFont.monospacedDigitSystemFont(ofSize: 10, weight: .semibold)
    private var badgeWidth: CGFloat = 0
    private(set) var idealWidth: CGFloat = 0

    override init(frame: NSRect) {
      super.init(frame: frame)
      cell = AccessibleCell(textCell: "")
      isBordered = false
      target = self
      action = #selector(activate)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    func show(_ source: SessionGridPaneBar, in environment: NativeViewContext) {
      select = source.select
      if cellID != source.cell.id || grid != source.grid || account != source.account {
        cancelPress()
        start = nil
      }
      cellID = source.cell.id
      grid = source.grid
      account = source.account
      let name = source.cell.title
      let number = source.number.map(String.init) ?? ""
      let rtl = environment.layoutDirection == .rightToLeft
      let weight: NSFont.Weight = environment.legibilityWeight == .bold ? .semibold : .regular
      let font = NSFont.systemFont(
        ofSize: NSFont.preferredFont(forTextStyle: .body).pointSize, weight: weight)
      let badgeFont = NSFont.monospacedDigitSystemFont(
        ofSize: NSFont.preferredFont(forTextStyle: .caption2).pointSize, weight: .semibold)
      if self.name != name || self.number != number || self.textFont != font
        || self.badgeFont != badgeFont || self.rtl != rtl
      {
        self.name = name
        self.number = number
        self.textFont = font
        self.badgeFont = badgeFont
        self.rtl = rtl
        badgeWidth =
          number.isEmpty
          ? 0 : max(14, ceil(number.size(withAttributes: [.font: badgeFont]).width) + 6)
        idealWidth =
          (badgeWidth == 0 ? 0 : badgeWidth + 5)
          + ceil(name.size(withAttributes: [.font: font]).width)
        needsDisplay = true
      }
      let label =
        source.number.map {
          String(localized: "Pane \($0)", locale: environment.locale) + ", " + name
        } ?? name
      configureAccessibility(id: "grid-pane-title-\(cellID)", label: label)
    }

    override var isFlipped: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
      if isHighlighted {
        NSColor.selectedControlColor.withAlphaComponent(0.14).setFill()
        NSBezierPath(roundedRect: bounds, xRadius: 3, yRadius: 3).fill()
      }
      let badge = min(badgeWidth, bounds.width)
      if badge > 0 {
        let frame = CGRect(
          x: rtl ? bounds.width - badge : 0, y: floor((bounds.height - 15) / 2), width: badge,
          height: 15)
        NSColor.quaternaryLabelColor.setFill()
        NSBezierPath(roundedRect: frame, xRadius: 3, yRadius: 3).fill()
        draw(number, in: frame, font: badgeFont, alignment: .center)
      }
      let start = badge == 0 ? 0 : min(bounds.width, badge + 5)
      draw(
        name,
        in: CGRect(x: rtl ? 0 : start, y: 0, width: bounds.width - start, height: bounds.height),
        font: textFont, alignment: rtl ? .right : .left)
    }

    private func draw(_ text: String, in rect: CGRect, font: NSFont, alignment: NSTextAlignment) {
      guard !rect.isEmpty else { return }
      let paragraph = NSMutableParagraphStyle()
      paragraph.alignment = alignment
      paragraph.lineBreakMode = .byTruncatingTail
      let attributes: [NSAttributedString.Key: Any] = [
        .font: font, .foregroundColor: NSColor.labelColor, .paragraphStyle: paragraph,
      ]
      let height = ceil(font.ascender - font.descender)
      text.draw(
        in: CGRect(
          x: rect.minX, y: floor(rect.midY - height / 2), width: rect.width, height: height),
        withAttributes: attributes)
    }

    @objc private func activate() { select?() }

    override func mouseDown(with event: NSEvent) {
      start = event.locationInWindow
      super.mouseDown(with: event)
    }

    override func mouseDragged(with event: NSEvent) {
      let point = event.locationInWindow
      guard let start, hypot(point.x - start.x, point.y - start.y) >= 4,
        let item = draggingItem()
      else {
        super.mouseDragged(with: event)
        return
      }
      self.start = nil
      cancelPress()
      _ = beginDraggingSession(with: [item], event: event, source: self)
    }

    override func mouseUp(with event: NSEvent) {
      start = nil
      super.mouseUp(with: event)
    }

    func draggingItem() -> NSDraggingItem? {
      guard let account,
        let data = try? JSONEncoder().encode(GridCellDrag(id: cellID, grid: grid, account: account))
      else { return nil }
      let pasteboard = NSPasteboardItem()
      pasteboard.setData(data, forType: .init(UTType.gridCell.identifier))
      let item = NSDraggingItem(pasteboardWriter: pasteboard)
      let image = NSImage(size: bounds.size)
      if let bitmap = bitmapImageRepForCachingDisplay(in: bounds) {
        cacheDisplay(in: bounds, to: bitmap)
        image.addRepresentation(bitmap)
      }
      item.setDraggingFrame(bounds, contents: image)
      return item
    }

    func draggingSession(
      _ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext
    ) -> NSDragOperation {
      context == .withinApplication ? .move : []
    }
  }
#else
  extension SessionGridDropView: UIDropInteractionDelegate {
    private func provider(_ session: any UIDropSession, type: UTType) -> NSItemProvider? {
      session.items.first { $0.itemProvider.hasItemConformingToTypeIdentifier(type.identifier) }?
        .itemProvider
    }

    /// Matches session and sibling pane formats accepted by the current board.
    public func dropInteraction(
      _ interaction: UIDropInteraction, canHandle session: any UIDropSession
    ) -> Bool {
      guard account != nil else { return false }
      if grid != nil, move != nil, provider(session, type: .gridCell) != nil { return true }
      return acceptsSessions && provider(session, type: .gridSession) != nil
    }

    /// Updates split or swap preview as the drag crosses an edge.
    public func dropInteraction(
      _ interaction: UIDropInteraction, sessionDidUpdate session: any UIDropSession
    ) -> UIDropProposal {
      let cell = provider(session, type: .gridCell) != nil
      guard preview(cell: cell, at: session.location(in: self)) else {
        return UIDropProposal(operation: .cancel)
      }
      return UIDropProposal(operation: cell ? .move : .copy)
    }

    /// Clears the edge highlight when the pointer leaves.
    public func dropInteraction(
      _ interaction: UIDropInteraction, sessionDidExit session: any UIDropSession
    ) { highlight.isHidden = true }

    /// Clears the edge highlight after drag cancellation.
    public func dropInteraction(
      _ interaction: UIDropInteraction, sessionDidEnd session: any UIDropSession
    ) { highlight.isHidden = true }

    /// Loads the dragged payload and applies it to the targeted edge.
    public func dropInteraction(
      _ interaction: UIDropInteraction, performDrop session: any UIDropSession
    ) {
      highlight.isHidden = true
      let point = session.location(in: self)
      if let provider = provider(session, type: .gridCell) {
        _ = provider.loadTransferable(type: GridCellDrag.self) { [weak self] result in
          guard case .success(let cell) = result else { return }
          Task { @MainActor in self?.perform(cell, at: point) }
        }
      } else if let provider = provider(session, type: .gridSession) {
        _ = provider.loadTransferable(type: GridSessionDrag.self) { [weak self] result in
          guard case .success(let row) = result else { return }
          Task { @MainActor in self?.perform(row, at: point) }
        }
      }
    }
  }

  private final class SessionGridPaneBarPlatform: NSObject, UIDragInteractionDelegate {
    private let row = NativeStack(
      .horizontal, spacing: 8, insets: .init(horizontal: 8, vertical: 4))
    private let title = TouchPrimaryActionButton(type: .custom)
    private let badge = NativeSlot(frame: .zero)
    private weak var bar: SessionGridPaneBarView?

    func install(in bar: SessionGridPaneBarView) {
      self.bar = bar
      bar.addSubview(row)
      row.append(badge)
      row.append(title, share: 1)
      for action in [bar.mode, bar.expand, bar.remove] { row.append(action) }
      title.titleLabel?.lineBreakMode = .byTruncatingTail
      title.contentHorizontalAlignment = .leading
      title.addTarget(self, action: #selector(selectPane), for: .primaryActionTriggered)
      let drag = UIDragInteraction(delegate: self)
      drag.isEnabled = true
      title.addInteraction(drag)
    }

    @objc private func selectPane() { bar?.source.select() }

    func updateTitle(
      _ next: SessionGridPaneBar, in bar: SessionGridPaneBarView, context: NativeViewContext
    ) {
      badge.isHidden = next.number == nil
      badge.content = next.number.map { PaneNumberBadge($0).makeView(in: context) }
      title.setTitle(next.cell.title, for: .normal)
      title.setTitleColor(.label, for: .normal)
      title.titleLabel?.font = context.font(.body)
      title.accessibilityIdentifier = "grid-pane-title-\(next.cell.id)"
      title.isEnabled = context.isEnabled
      row.invalidateMeasurement()
    }

    func preferredSize(in bar: SessionGridPaneBarView, limit: ControlSizeLimit) -> CGSize {
      row.preferredSize(in: limit)
    }

    func arrange(in bar: SessionGridPaneBarView, rect: CGRect) { row.place(in: rect) }

    func dragInteraction(
      _ interaction: UIDragInteraction, itemsForBeginning session: any UIDragSession
    ) -> [UIDragItem] {
      guard let source = bar?.source, let account = source.account, title.isEnabled else {
        return []
      }
      let provider = NSItemProvider()
      provider.register(GridCellDrag(id: source.cell.id, grid: source.grid, account: account))
      return [UIDragItem(itemProvider: provider)]
    }
  }

  extension GridPaneActionButton {
    fileprivate func configurePlatform() {
      addTarget(self, action: #selector(trigger), for: .primaryActionTriggered)
    }

    fileprivate func applyPlatformAppearance(symbol: String, accent: UIColor) {
      var style = UIButton.Configuration.plain()
      style.image = UIImage(systemName: symbol)
      style.contentInsets = .init(top: 6, leading: 4, bottom: 6, trailing: 4)
      configuration = style
      tintColor = accent
    }
  }
#endif
