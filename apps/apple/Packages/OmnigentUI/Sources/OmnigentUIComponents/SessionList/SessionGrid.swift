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
  static var deleteTitle: String { sloc("Delete Grid") }
  @MainActor func deleteAction(in actions: SidebarActions) -> (@MainActor () -> Void)? {
    actions.deleteGrid.map { delete in { @MainActor [id] in delete(id) } }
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
  private var (account, grid, acceptsSessions): (String?, String?, Bool) = (nil, nil, false)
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
  /// Configures accepted drops for this grid and account.
  public func configure(
    account: String?, grid: String? = nil, acceptsSessions: Bool = true,
    move: (@MainActor (String, TabPaneEdge?) -> Void)? = nil,
    split: @escaping @MainActor (String, TabPaneEdge) -> Void
  ) {
    (self.account, self.grid, self.acceptsSessions) = (account, grid, acceptsSessions)
    (self.move, self.split) = (move, split)
    updateDropRegistration()
  }
  private func target(at location: CGPoint) -> TabTileDrop? {
    TabTileDrop.find(in: .pane("cell"), size: bounds.size, at: location)
  }
  @discardableResult func perform(_ cell: GridCellDrag, at location: CGPoint) -> Bool {
    guard cell.account == account, cell.grid == grid, let move, let drop = target(at: location)
    else { return false }
    move(cell.id, drop.isCenter ? nil : drop.edge)
    return true
  }
  @discardableResult func perform(_ row: GridSessionDrag, at location: CGPoint) -> Bool {
    guard acceptsSessions, row.account == account, let split, let drop = target(at: location)
    else { return false }
    split(row.id, drop.edge)
    return true
  }
  private func preview(cell: Bool, at location: CGPoint) -> Bool {
    guard let drop = target(at: location) else {
      highlight.isHidden = true
      return false
    }
    let tint = NativeColor.systemAccent
    withoutLayerAnimations {
      highlight.backgroundColor = tint.withAlphaComponent(0.18).cgColor
      highlight.borderColor = tint.cgColor
      (highlight.frame, highlight.isHidden) = (cell ? drop.highlight : drop.preview, false)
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
      let sessTypes = acceptsSessions ? [Self.sessionType] : []
      let cellTypes = grid != nil && move != nil ? [Self.cellType] : []
      let types = account == nil ? [] : sessTypes + cellTypes
      guard registeredDraggedTypes != types else { return }
      unregisterDraggedTypes()
      if !types.isEmpty { registerForDraggedTypes(types) }
    }
    /// Updates split or swap preview when a drag enters the view.
    public override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
      draggingUpdated(sender)
    }
    /// Updates split or swap preview as a drag moves across edges.
    public override func draggingUpdated(_ sender: any NSDraggingInfo) -> NSDragOperation {
      let types = sender.draggingPasteboard.types ?? []
      let cell = types.contains(Self.cellType)
      let allowed =
        cell ? grid != nil && move != nil : acceptsSessions && types.contains(Self.sessionType)
      let loc = convert(sender.draggingLocation, from: nil)
      return account != nil && allowed && preview(cell: cell, at: loc) ? (cell ? .move : .copy) : []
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
/// Title and actions at the top of one conversation in a saved session grid.
public struct SessionGridPaneBar {
  let (cell, number, grid, account, focused, mode):
    (
      SidebarGrid, Int?, String, String?, Bool, SessionViewMode?
    )
  let (select, switchMode, expand, remove):
    (
      () -> Void, (SessionViewMode) -> Void, () -> Void, () -> Void
    )
  /// Creates the controls for a grid pane; a nil mode hides the terminal toggle.
  public init(
    cell: SidebarGrid, number: Int?, grid: String, account: String?, focused: Bool,
    mode: SessionViewMode?, select: @escaping () -> Void,
    switchMode: @escaping (SessionViewMode) -> Void, expand: @escaping () -> Void,
    remove: @escaping () -> Void
  ) {
    (self.cell, self.number, self.grid) = (cell, number, grid)
    (self.account, self.focused, self.mode) = (account, focused, mode)
    (self.select, self.switchMode, self.expand, self.remove) = (select, switchMode, expand, remove)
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
    let (id, symbol, label): (String, String, String)
    var help: String?
  }
  fileprivate func specs(in ctx: NativeViewContext) -> (
    mode: ButtonSpec?, expand: ButtonSpec, remove: ButtonSpec
  ) {
    let modeSpec = mode.map { cur in
      let sym = cur == .terminal ? "bubble.left" : "terminal"
      let lbl = cur == .terminal ? "Chat" : "Terminal"
      return ButtonSpec(id: "grid-pane-mode-\(cell.id)", symbol: sym, label: ctx.loc(.init(lbl)))
    }
    let exp = ButtonSpec(
      id: "grid-pane-expand-\(cell.id)", symbol: "arrow.up.left.and.arrow.down.right",
      label: ctx.loc("Open Full Screen"))
    let rem = ButtonSpec(
      id: "grid-pane-remove-\(cell.id)", symbol: "xmark",
      label: ctx.loc("Remove \(cell.title) from Grid"),
      help: ctx.loc("Remove \(cell.title) from this grid"))
    return (modeSpec, exp, rem)
  }
}
private final class SessionGridPaneBarView: NativeLayoutView {
  private let (title, mode) = (GridPaneTitleButton(), GridPaneActionButton())
  private let (expand, remove) = (GridPaneActionButton(), GridPaneActionButton())
  private var (source, rtl): (SessionGridPaneBar, Bool)
  init(source: SessionGridPaneBar, context: NativeViewContext) {
    (self.source, rtl) = (source, false)
    super.init(frame: .zero)
    mode.onPress = { [weak self] in
      if let src = self?.source, let cur = src.mode {
        src.switchMode(cur == .terminal ? .chat : .terminal)
      }
    }
    expand.onPress = { [weak self] in self?.source.expand() }
    remove.onPress = { [weak self] in self?.source.remove() }
    let children: [NativeView] = [title, mode, expand, remove]
    addSubviews(children)
    configureAccessibility(isElement: false)
    #if os(macOS)
      setAccessibleElements(children)
    #endif
    show(source, in: context)
  }
  func show(_ next: SessionGridPaneBar, in ctx: NativeViewContext) {
    source = next
    let accent = NativeColor.systemAccent.resolved(in: ctx)
    setSurface(background: next.focused ? accent.withAlphaComponent(0.16) : .clear)
    if rtl != ctx.isRightToLeft {
      rtl = ctx.isRightToLeft
      requestLayout()
    }
    let specs = next.specs(in: ctx)
    if mode.isHidden != (specs.mode == nil) {
      mode.isHidden = specs.mode == nil
      requestLayout()
    }
    if let spec = specs.mode { mode.show(spec, accent: accent, enabled: ctx.isEnabled) }
    expand.show(specs.expand, accent: accent, enabled: ctx.isEnabled)
    remove.show(specs.remove, accent: accent, enabled: ctx.isEnabled)
    if title.show(next, in: ctx) { invalidateMeasurement() }
  }
  private var actions: [(GridPaneActionButton, CGSize)] {
    #if os(macOS)
      [
        (remove, .init(width: 15, height: 13)), (expand, .init(width: 17, height: 15)),
        (mode, .init(width: 19, height: 14)),
      ]
    #else
      [remove, expand, mode].map { ($0, $0.intrinsicContentSize) }
    #endif
  }
  override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    let visible = actions.filter { !$0.0.isHidden }
    let idealW = 16 + title.idealSize.width + visible.reduce(CGFloat(0)) { $0 + 8 + $1.1.width }
    let iosH = max(title.idealSize.height, visible.map(\.1.height).max() ?? 0) + 8
    let width = limit.width.flatMap { $0.isFinite ? $0 : nil } ?? idealW
    return CGSize(width: width, height: platformValue(mac: 24, ios: iosH))
  }
  override func arrange(in rect: CGRect) {
    var trailing = max(0, rect.width - 8)
    for (btn, size) in actions where !btn.isHidden {
      let width = min(size.width, trailing)
      trailing -= width
      btn.place(in: rect.hSlot(trailing, width, size.height, rtl: rtl))
      trailing = max(0, trailing - 8)
    }
    let titleW = min(title.idealSize.width, max(0, trailing - 8))
    title.place(in: rect.hSlot(min(8, rect.width), titleW, title.idealSize.height, rtl: rtl))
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
        let insets = NSDirectionalEdgeInsets(top: 6, leading: 4, bottom: 6, trailing: 4)
        configuration = .sidebarPlain(image: .sym(spec.symbol), insets: insets)
      }
      if tintColor != accent { tintColor = accent }
    #endif
  }
  @objc private func trigger() { onPress?() }
}
private final class GridPaneTitleButton: ContentButton {
  private let (badge, name) = (NativeLabel("", lines: 1), NativeLabel("", lines: 1))
  private var (cellID, grid, account) = ("", "", nil as String?)
  private var select: (() -> Void)?
  private var (rtl, badgeWidth) = (false, CGFloat(0))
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
  func show(_ source: SessionGridPaneBar, in ctx: NativeViewContext) -> Bool {
    select = source.select
    #if os(macOS)
      if cellID != source.cell.id || grid != source.grid || account != source.account {
        cancelPress()
        dragStart = nil
      }
    #endif
    (cellID, grid, account) = (source.cell.id, source.grid, source.account)
    isEnabled = ctx.isEnabled
    let (num, dir) = (source.number.map(String.init) ?? "", ctx.isRightToLeft)
    let bodyFont = ctx.font(.body)
    let capSize = ctx.font(.caption2).pointSize
    let badgeFont = NativeFont.monospacedDigitSystemFont(ofSize: capSize, weight: .semibold)
    let fill = NativeColor.primaryText.applyingOpacity(0.1).resolved(in: ctx)
    badge.setSurface(background: fill, cornerRadius: 3)
    let changed =
      name.value != source.cell.title || badge.value != num || name.font != bodyFont
      || badge.font != badgeFont || rtl != dir
    if changed {
      (name.value, badge.value) = (source.cell.title, num)
      (name.font, badge.font, rtl, badge.isHidden) = (bodyFont, badgeFont, dir, num.isEmpty)
      name.align(dir ? .right : .left)
      badgeWidth = num.isEmpty ? 0 : max(14, ceil(badge.contentSizeThatFits().width) + 6)
      let nameFit = name.contentSizeThatFits()
      let wide = (badgeWidth == 0 ? 0 : badgeWidth + 5) + ceil(nameFit.width)
      idealSize = CGSize(width: wide, height: max(16, ceil(nameFit.height)))
      #if os(macOS)
        needsLayout = true
      #else
        setNeedsLayout()
      #endif
    }
    let label =
      source.number.map { ctx.loc("Pane \($0)") + ", " + source.cell.title } ?? source.cell.title
    configureAccessibility(id: "grid-pane-title-\(cellID)", label: label)
    return changed
  }
  private func arrangeContent() {
    let span = min(badgeWidth, bounds.width)
    if span > 0 { badge.place(in: bounds.hSlot(0, span, 15, rtl: rtl)) }
    let start = span == 0 ? 0 : min(bounds.width, span + 5)
    let height = ceil(name.contentSizeThatFits().height)
    name.place(in: bounds.hSlot(start, max(0, bounds.width - start), height, rtl: rtl))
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
      let board = NSPasteboardItem()
      board.setData(data, forType: .init(UTType.gridCell.identifier))
      let (item, image) = (NSDraggingItem(pasteboardWriter: board), NSImage(size: bounds.size))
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
      let ok = preview(cell: cell, at: session.location(in: self))
      return UIDropProposal(operation: ok ? (cell ? .move : .copy) : .cancel)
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
      func load<Item: Transferable & Sendable>(
        _ provider: NSItemProvider, _ apply: @escaping @MainActor (Item) -> Void
      ) {
        _ = provider.loadTransferable(type: Item.self) { result in
          if case .success(let value) = result { Task { @MainActor in apply(value) } }
        }
      }
      if let cellProvider = provider(session, type: .gridCell) {
        load(cellProvider) { [weak self] (cell: GridCellDrag) in self?.perform(cell, at: point) }
      } else if let rowProvider = provider(session, type: .gridSession) {
        load(rowProvider) { [weak self] (row: GridSessionDrag) in self?.perform(row, at: point) }
      }
    }
  }
#endif
