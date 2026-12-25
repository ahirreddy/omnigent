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
  private enum GridComposerFocusRequestOption: NativeContextKey { static let defaultValue = 0 }
}

/// A saved grid or target session shown by its title.
nonisolated public struct SidebarGrid: Hashable, Sendable, Identifiable {
  /// Grid or session identifier.
  public var id: String
  /// Displayed title.
  public var title: String
  /// Creates a sidebar grid or session target.
  public init(id: String, title: String) { (self.id, self.title) = (id, title) }
}

extension SidebarGrid {
  var labelInfo: SidebarNavigationItem.LabelInfo {
    .init(title: title, symbol: "square.grid.2x2", identifier: "sidebar-grid-\(id)")
  }
  static var deleteTitle: String { String(localized: "Delete Grid") }
  @MainActor func deleteAction(in actions: SidebarActions) -> (@MainActor () -> Void)? {
    guard let delete = actions.deleteGrid else { return nil }
    let gridID = id
    return { delete(gridID) }
  }
}

extension UTType {
  nonisolated static let gridSession = UTType(exportedAs: "ai.omnigent.session-grid-row")
  nonisolated static let gridCell = UTType(exportedAs: "ai.omnigent.session-grid-cell")
}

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

/// Drop target surface allowing a conversation to split with a session or swap with a sibling pane.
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
    (highlight.isHidden, highlight.borderWidth, highlight.zPosition) = (true, 2, 1)
    installDropSurface()
  }

  /// Unavailable coder initializer.
  @available(*, unavailable) public required init?(coder: NSCoder) { nil }

  /// Configures accepted drops for this grid and account.
  public func configure(
    account: String?, grid: String? = nil, acceptsSessions: Bool = true,
    move: (@MainActor (String, TabPaneEdge?) -> Void)? = nil,
    split: @escaping @MainActor (String, TabPaneEdge) -> Void
  ) {
    (self.account, self.grid, self.acceptsSessions) = (account, grid, acceptsSessions)
    self.move = move
    self.split = split
    updateDropRegistration()
  }

  private func target(at location: CGPoint) -> TabTileDrop? {
    TabTileDrop.find(in: .pane("cell"), size: bounds.size, at: location)
  }

  @discardableResult func perform(_ cell: GridCellDrag, at location: CGPoint) -> Bool {
    guard cell.account == account, cell.grid == grid, let move, let target = target(at: location)
    else { return false }
    move(cell.id, target.isCenter ? nil : target.edge)
    return true
  }

  @discardableResult func perform(_ row: GridSessionDrag, at location: CGPoint) -> Bool {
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
    withoutLayerAnimations {
      (highlight.backgroundColor, highlight.borderColor, highlight.frame, highlight.isHidden) = (
        tint.withAlphaComponent(0.18).cgColor, tint.cgColor, cell ? target.highlight : target.preview,
        false
      )
    }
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
      let (point, board) = (convert(sender.draggingLocation, from: nil), sender.draggingPasteboard)
      if let data = board.data(forType: Self.cellType),
        let cell = try? JSONDecoder().decode(GridCellDrag.self, from: data)
      { return perform(cell, at: point) }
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
    (self.cell, self.number, self.grid, self.account, self.focused, self.mode) = (
      cell, number, grid, account, focused, mode
    )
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
    mode.map { current in
      let terminal = current == .terminal
      return ButtonSpec(
        id: "grid-pane-mode-\(cell.id)", symbol: terminal ? "bubble.left" : "terminal",
        label: terminal
          ? String(localized: "Chat", locale: locale)
          : String(localized: "Terminal", locale: locale))
    }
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
  private let title = GridPaneTitleButton(frame: .zero)
  private let mode = GridPaneActionButton(frame: .zero)
  private let expand = GridPaneActionButton(frame: .zero)
  private let remove = GridPaneActionButton(frame: .zero)
  private var source: SessionGridPaneBar
  private var rtl = false

  init(source: SessionGridPaneBar, context: NativeViewContext) {
    self.source = source
    super.init(frame: .zero)
    mode.onPress = { [weak self] in
      if let source = self?.source, let current = source.mode {
        source.switchMode(current == .terminal ? .chat : .terminal)
      }
    }
    expand.onPress = { [weak self] in self?.source.expand() }
    remove.onPress = { [weak self] in self?.source.remove() }
    let children: [NativeView] = [title, mode, expand, remove]
    for view in children { addSubview(view) }
    configureAccessibility(isElement: false)
    #if os(macOS)
      setAccessibleElements(children)
    #endif
    show(source, in: context)
  }

  func show(_ next: SessionGridPaneBar, in context: NativeViewContext) {
    source = next
    let (locale, accent) = (context.locale, NativeColor.systemAccent.resolved(in: context))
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
    if title.show(next, in: context) { invalidateMeasurement() }
  }

  private var actions: [(GridPaneActionButton, CGSize)] {
    #if os(macOS)
      [
        (remove, CGSize(width: 15, height: 13)), (expand, CGSize(width: 17, height: 15)),
        (mode, CGSize(width: 19, height: 14)),
      ]
    #else
      [remove, expand, mode].map { ($0, $0.intrinsicContentSize) }
    #endif
  }

  override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    let visible = actions.filter { !$0.0.isHidden }
    let idealWidth = 16 + title.idealSize.width + visible.reduce(CGFloat(0)) { $0 + 8 + $1.1.width }
    #if os(macOS)
      let height: CGFloat = 24
    #else
      let height = max(title.idealSize.height, visible.map(\.1.height).max() ?? 0) + 8
    #endif
    return CGSize(
      width: limit.width.flatMap { $0.isFinite ? $0 : nil } ?? idealWidth, height: height)
  }

  override func arrange(in rect: CGRect) {
    var trailing = max(0, rect.width - 8)
    for (button, size) in actions where !button.isHidden {
      let width = min(size.width, trailing)
      trailing -= width
      button.place(in: rect.horizontalSlot(trailing, width: width, height: size.height, rtl: rtl))
      trailing = max(0, trailing - 8)
    }
    title.place(
      in: rect.horizontalSlot(
        min(8, rect.width), width: min(title.idealSize.width, max(0, trailing - 8)),
        height: title.idealSize.height, rtl: rtl))
  }
}

private final class GridPaneActionButton: ContentButton {
  var onPress: (() -> Void)?
  private var symbolName: String?

  override init(frame: CGRect) {
    super.init(frame: frame)
    #if os(macOS)
      (cell, isBordered, imagePosition) = (AccessibleCell(textCell: ""), false, .imageOnly)
    #endif
    bindSelfAction(#selector(trigger), press: true)
  }
  @available(*, unavailable) required init?(coder: NSCoder) { nil }

  func show(_ spec: SessionGridPaneBar.ButtonSpec, accent: NativeColor, enabled: Bool) {
    isEnabled = enabled
    configureAccessibility(id: spec.id, label: spec.label, help: spec.help)
    setToolTip(spec.help)
    #if os(macOS)
      if symbolName != spec.symbol {
        (symbolName, image) = (spec.symbol, NativeImage.symbol(spec.symbol, pointSize: 13))
      }
      if contentTintColor != accent { contentTintColor = accent }
    #else
      if symbolName != spec.symbol {
        symbolName = spec.symbol
        var style = UIButton.Configuration.plain()
        (style.image, style.contentInsets) = (
          UIImage(systemName: spec.symbol), .init(top: 6, leading: 4, bottom: 6, trailing: 4)
        )
        configuration = style
      }
      if tintColor != accent { tintColor = accent }
    #endif
  }
  @objc private func trigger() { onPress?() }
}

private final class GridPaneTitleButton: ContentButton {
  private let badge = NativeLabel("", lines: 1)
  private let name = NativeLabel("", lines: 1)
  private var cellID = ""
  private var grid = ""
  private var account: String?
  private var select: (() -> Void)?
  private var rtl = false
  private var badgeWidth: CGFloat = 0
  private(set) var idealSize = CGSize(width: 0, height: 16)
  #if os(macOS)
    private var dragStart: CGPoint?
  #endif

  override init(frame: CGRect) {
    super.init(frame: frame)
    badge.align(.center)
    (badge.textColor, name.textColor) = (.primaryLabel, .primaryLabel)
    for view in [badge, name] {
      view.configureAccessibility(isElement: false)
      #if os(iOS)
        view.isUserInteractionEnabled = false
      #endif
      addSubview(view)
    }
    #if os(macOS)
      (cell, isBordered) = (AccessibleCell(textCell: ""), false)
    #else
      let drag = UIDragInteraction(delegate: self)
      drag.isEnabled = true
      addInteraction(drag)
    #endif
    bindSelfAction(#selector(activate), press: true)
  }
  @available(*, unavailable) required init?(coder: NSCoder) { nil }

  func show(_ source: SessionGridPaneBar, in context: NativeViewContext) -> Bool {
    select = source.select
    #if os(macOS)
      if cellID != source.cell.id || grid != source.grid || account != source.account {
        cancelPress()
        dragStart = nil
      }
    #endif
    (cellID, grid, account, isEnabled) = (
      source.cell.id, source.grid, source.account, context.isEnabled
    )
    let (number, direction, bodyFont) = (
      source.number.map(String.init) ?? "", context.layoutDirection == .rightToLeft,
      context.font(.body)
    )
    let badgeFont = NativeFont.monospacedDigitSystemFont(
      ofSize: context.font(.caption2).pointSize, weight: .semibold)
    badge.setSurface(
      background: NativeColor.primaryText.applyingOpacity(0.1).resolved(in: context),
      cornerRadius: 3)
    let changed =
      name.value != source.cell.title || badge.value != number || name.font != bodyFont
      || badge.font != badgeFont || rtl != direction
    if changed {
      (name.value, badge.value, name.font, badge.font, rtl, badge.isHidden) = (
        source.cell.title, number, bodyFont, badgeFont, direction, number.isEmpty
      )
      name.align(direction ? .right : .left)
      let badgeFit = number.isEmpty ? .zero : badge.contentSizeThatFits()
      badgeWidth = number.isEmpty ? 0 : max(14, ceil(badgeFit.width) + 6)
      let nameFit = name.contentSizeThatFits()
      idealSize = CGSize(
        width: (badgeWidth == 0 ? 0 : badgeWidth + 5) + ceil(nameFit.width),
        height: max(16, ceil(nameFit.height)))
      #if os(macOS)
        needsLayout = true
      #else
        setNeedsLayout()
      #endif
    }
    let label =
      source.number.map {
        String(localized: "Pane \($0)", locale: context.locale) + ", " + source.cell.title
      } ?? source.cell.title
    configureAccessibility(id: "grid-pane-title-\(cellID)", label: label)
    return changed
  }

  private func arrangeContent() {
    let badgeSpan = min(badgeWidth, bounds.width)
    if badgeSpan > 0 {
      badge.place(in: bounds.horizontalSlot(0, width: badgeSpan, height: 15, rtl: rtl))
    }
    let start = badgeSpan == 0 ? 0 : min(bounds.width, badgeSpan + 5)
    name.place(
      in: bounds.horizontalSlot(
        start, width: max(0, bounds.width - start), height: ceil(name.contentSizeThatFits().height),
        rtl: rtl))
  }

  private func dragPayload() -> GridCellDrag? {
    account.map { GridCellDrag(id: cellID, grid: grid, account: $0) }
  }
  @objc private func activate() { select?() }

  #if os(macOS)
    override var isFlipped: Bool { true }
    override func layout() {
      super.layout()
      arrangeContent()
    }
    override func draw(_ dirtyRect: NSRect) {
      guard isHighlighted else { return }
      NSColor.selectedControlColor.withAlphaComponent(0.14).setFill()
      NSBezierPath(roundedRect: bounds, xRadius: 3, yRadius: 3).fill()
    }
    override func mouseDown(with event: NSEvent) {
      dragStart = event.locationInWindow
      super.mouseDown(with: event)
    }
    override func mouseUp(with event: NSEvent) {
      dragStart = nil
      super.mouseUp(with: event)
    }
    override func mouseDragged(with event: NSEvent) {
      let point = event.locationInWindow
      guard let start = dragStart, hypot(point.x - start.x, point.y - start.y) >= 4,
        let payload = dragPayload(), let data = try? JSONEncoder().encode(payload)
      else {
        super.mouseDragged(with: event)
        return
      }
      dragStart = nil
      cancelPress()
      let pasteboard = NSPasteboardItem()
      pasteboard.setData(data, forType: .init(UTType.gridCell.identifier))
      let (item, image) = (NSDraggingItem(pasteboardWriter: pasteboard), NSImage(size: bounds.size))
      if let bitmap = bitmapImageRepForCachingDisplay(in: bounds) {
        cacheDisplay(in: bounds, to: bitmap)
        image.addRepresentation(bitmap)
      }
      item.setDraggingFrame(bounds, contents: image)
      _ = beginDraggingSession(with: [item], event: event, source: self)
    }
  #else
    override func layoutSubviews() {
      super.layoutSubviews()
      arrangeContent()
    }
  #endif
}

#if os(macOS)
  extension GridPaneTitleButton: NSDraggingSource {
    func draggingSession(
      _ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext
    ) -> NSDragOperation { context == .withinApplication ? .move : [] }
  }
#else
  extension GridPaneTitleButton: UIDragInteractionDelegate {
    func dragInteraction(
      _ interaction: UIDragInteraction, itemsForBeginning session: any UIDragSession
    ) -> [UIDragItem] {
      guard isEnabled, let payload = dragPayload() else { return [] }
      let provider = NSItemProvider()
      provider.register(payload)
      return [UIDragItem(itemProvider: provider)]
    }
  }

  extension SessionGridDropView: UIDropInteractionDelegate {
    private func provider(_ session: any UIDropSession, type: UTType) -> NSItemProvider? {
      session.items.first { $0.itemProvider.hasItemConformingToTypeIdentifier(type.identifier) }?
        .itemProvider
    }

    /// Matches session and sibling pane formats accepted by the current board.
    public func dropInteraction(
      _ interaction: UIDropInteraction, canHandle session: any UIDropSession
    ) -> Bool {
      account != nil
        && ((grid != nil && move != nil && provider(session, type: .gridCell) != nil)
          || (acceptsSessions && provider(session, type: .gridSession) != nil))
    }

    /// Updates split or swap preview as the drag crosses an edge.
    public func dropInteraction(
      _ interaction: UIDropInteraction, sessionDidUpdate session: any UIDropSession
    ) -> UIDropProposal {
      let cell = provider(session, type: .gridCell) != nil
      return preview(cell: cell, at: session.location(in: self))
        ? UIDropProposal(operation: cell ? .move : .copy) : UIDropProposal(operation: .cancel)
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
          if case .success(let cell) = result {
            Task { @MainActor in self?.perform(cell, at: point) }
          }
        }
      } else if let provider = provider(session, type: .gridSession) {
        _ = provider.loadTransferable(type: GridSessionDrag.self) { [weak self] result in
          if case .success(let row) = result {
            Task { @MainActor in self?.perform(row, at: point) }
          }
        }
      }
    }
  }
#endif
