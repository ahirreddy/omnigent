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
  /// A keyboard move between grid cells asks the new cell's editor to take input.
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
  /// The grid or session identifier.
  public var id: String
  /// Its displayed title.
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
  nonisolated static let gridSession = UTType(
    exportedAs: "ai.omnigent.session-grid-row")
  nonisolated static let gridCell = UTType(exportedAs: "ai.omnigent.session-grid-cell")
}

/// The text proxy keeps existing sidebar project, pin and nest destinations working.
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
    #if os(macOS)
      wantsLayer = true
      layer?.addSublayer(highlight)
    #else
      layer.addSublayer(highlight)
      addInteraction(UIDropInteraction(delegate: self))
    #endif
  }

  /// Use a content view when constructing a grid target.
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
    #if os(macOS)
      var types: [NSPasteboard.PasteboardType] = []
      if account != nil {
        if acceptsSessions { types.append(Self.sessionType) }
        if grid != nil, move != nil { types.append(Self.cellType) }
      }
      if registeredDraggedTypes != types {
        unregisterDraggedTypes()
        if !types.isEmpty { registerForDraggedTypes(types) }
      }
    #endif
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

    public override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
      draggingUpdated(sender)
    }

    public override func draggingUpdated(_ sender: any NSDraggingInfo) -> NSDragOperation {
      let types = sender.draggingPasteboard.types ?? []
      let cell = types.contains(Self.cellType)
      guard account != nil,
        cell ? grid != nil && move != nil : acceptsSessions && types.contains(Self.sessionType),
        preview(cell: cell, at: convert(sender.draggingLocation, from: nil))
      else { return [] }
      return cell ? .move : .copy
    }

    public override func draggingExited(_ sender: (any NSDraggingInfo)?) {
      highlight.isHidden = true
    }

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
  #endif
}

#if os(iOS)
  extension SessionGridDropView: UIDropInteractionDelegate {
    private func provider(_ session: any UIDropSession, type: UTType) -> NSItemProvider? {
      session.items.first { $0.itemProvider.hasItemConformingToTypeIdentifier(type.identifier) }?
        .itemProvider
    }

    /// Matches the session and sibling pane formats accepted by the current board.
    public func dropInteraction(
      _ interaction: UIDropInteraction, canHandle session: any UIDropSession
    ) -> Bool {
      guard account != nil else { return false }
      if grid != nil, move != nil, provider(session, type: .gridCell) != nil { return true }
      return acceptsSessions && provider(session, type: .gridSession) != nil
    }

    /// Updates the split or swap preview as the drag crosses an edge.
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

    /// Clears the edge highlight after a drag cancellation.
    public func dropInteraction(
      _ interaction: UIDropInteraction, sessionDidEnd session: any UIDropSession
    ) { highlight.isHidden = true }

    /// Loads the selected payload and checks the destination when the data arrives.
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
#endif

// MARK: - SessionGridPaneBar

/// The title and actions at the top of one conversation in a saved session grid.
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

  /// Creates the controls for a session. A missing mode hides the terminal switch.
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

  /// The grid pane header.
  public func makeView(in context: NativeViewContext = .init()) -> NativeView {
    #if os(macOS)
      MacGridPaneBar(source: self).makeView(in: context)
    #else
      MobileGridPaneBar(source: self, context: context)
    #endif
  }

  /// Keeps the controls and drag source current as focus and pane content change.
  public func update(_ view: NativeView, in context: NativeViewContext) {
    #if os(macOS)
      (view as? BoundControl<MacGridPaneBar>)?.apply(.init(source: self), in: context)
    #else
      (view as? MobileGridPaneBar)?.show(self, in: context)
    #endif
  }
}

#if os(iOS)
  private final class MobileGridPaneBar: NativeLayoutView, UIDragInteractionDelegate {
    private let row = NativeStack(
      .horizontal, spacing: 8, insets: .init(horizontal: 8, vertical: 4))
    private let title = TouchPrimaryActionButton(type: .custom)
    private let badge = NativeSlot(frame: .zero)
    private let mode = TouchPrimaryActionButton(type: .system)
    private let expand = TouchPrimaryActionButton(type: .system)
    private let remove = TouchPrimaryActionButton(type: .system)
    private var source: SessionGridPaneBar

    init(source: SessionGridPaneBar, context: NativeViewContext) {
      self.source = source
      super.init(frame: .zero)
      addSubview(row)
      row.append(badge)
      row.append(title, share: 1)
      for action in [mode, expand, remove] { row.append(action) }
      title.titleLabel?.lineBreakMode = .byTruncatingTail
      title.contentHorizontalAlignment = .leading
      title.addTarget(self, action: #selector(selected), for: .primaryActionTriggered)
      expand.addTarget(self, action: #selector(expanded), for: .primaryActionTriggered)
      remove.addTarget(self, action: #selector(removed), for: .primaryActionTriggered)
      mode.addTarget(self, action: #selector(toggled), for: .primaryActionTriggered)
      let drag = UIDragInteraction(delegate: self)
      drag.isEnabled = true
      title.addInteraction(drag)
      show(source, in: context)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    func show(_ next: SessionGridPaneBar, in context: NativeViewContext) {
      source = next
      let name = next.cell.title
      let locale = context.locale
      backgroundColor = next.focused ? context.controlAccent.withAlphaComponent(0.16) : .clear
      badge.isHidden = next.number == nil
      badge.content = next.number.map { PaneNumberBadge($0).makeView(in: context) }
      title.setTitle(name, for: .normal)
      title.setTitleColor(.label, for: .normal)
      title.titleLabel?.font = context.font(.body)
      title.accessibilityIdentifier = "grid-pane-title-\(next.cell.id)"
      title.isEnabled = context.isEnabled
      mode.isHidden = next.mode == nil
      let terminal = next.mode == .terminal
      func configure(_ button: UIButton, _ id: String, _ symbol: String, _ label: String) {
        var style = UIButton.Configuration.plain()
        style.image = UIImage(systemName: symbol)
        style.contentInsets = .init(top: 6, leading: 4, bottom: 6, trailing: 4)
        button.configuration = style
        button.accessibilityLabel = label
        button.accessibilityIdentifier = "grid-pane-\(id)-\(next.cell.id)"
        button.tintColor = context.controlAccent
        button.isEnabled = context.isEnabled
      }
      configure(
        mode, "mode", terminal ? "bubble.left" : "terminal",
        terminal
          ? String(localized: "Chat", locale: locale)
          : String(localized: "Terminal", locale: locale))
      configure(
        expand, "expand", "arrow.up.left.and.arrow.down.right",
        String(localized: "Open Full Screen", locale: locale))
      configure(
        remove, "remove", "xmark", String(localized: "Remove \(name) from Grid", locale: locale))
      remove.accessibilityHint = String(localized: "Remove \(name) from this grid", locale: locale)
      row.invalidateMeasurement()
    }

    @objc private func selected() { source.select() }
    @objc private func expanded() { source.expand() }
    @objc private func removed() { source.remove() }
    @objc private func toggled() { source.switchMode(source.mode == .terminal ? .chat : .terminal) }

    override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
      row.preferredSize(in: limit)
    }

    func dragInteraction(
      _ interaction: UIDragInteraction, itemsForBeginning session: any UIDragSession
    ) -> [UIDragItem] {
      guard let account = source.account, title.isEnabled else { return [] }
      let provider = NSItemProvider()
      let drag = GridCellDrag(id: source.cell.id, grid: source.grid, account: account)
      provider.register(drag)
      return [UIDragItem(itemProvider: provider)]
    }
  }
#endif

// MARK: - MacGridPaneBar

#if os(macOS)

  struct MacGridPaneBar: NativeControlConfiguration {
    let source: SessionGridPaneBar

    typealias Coordinator = Void
    typealias Control = Bar
    func makeControl(context: Context) -> Bar { Bar() }
    func refresh(_ view: Bar, context: Context) { view.show(source, in: context.environment) }
    func measure(_ proposal: ControlSizeLimit, control nsView: Bar, context: Context) -> CGSize? {
      let width = proposal.width.flatMap { $0.isFinite ? $0 : nil }
      return CGSize(width: width ?? nsView.intrinsicContentSize.width, height: 24)
    }

    final class Bar: NSView {
      private let title = MacGridPaneTitle()
      private let mode = ActionButton()
      private let expand = ActionButton()
      private let remove = ActionButton()
      private var rtl = false
      private var fill = NSColor.clear
      private var source: SessionGridPaneBar?

      override init(frame: NSRect) {
        super.init(frame: frame)
        for view in [title, mode, expand, remove] { addSubview(view) }
        mode.target = self
        mode.action = #selector(toggleMode)
        expand.target = self
        expand.action = #selector(openSession)
        remove.target = self
        remove.action = #selector(removeSession)
        setAccessibilityElement(false)
        setAccessibilityChildren([title, mode, expand, remove])
      }

      @available(*, unavailable)
      required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

      func show(_ source: SessionGridPaneBar, in environment: NativeViewContext) {
        self.source = source
        let oldWidth = intrinsicContentSize.width
        let locale = environment.locale
        let title = source.cell.title
        let accent = NativeColor.systemAccent.resolved(in: environment)
        self.title.show(source, in: environment)
        let newFill = source.focused ? accent.withAlphaComponent(0.16) : .clear
        if newFill != fill {
          fill = newFill
          needsDisplay = true
        }
        let direction = environment.layoutDirection == .rightToLeft
        if rtl != direction {
          rtl = direction
          needsLayout = true
        }
        if mode.isHidden != (source.mode == nil) {
          mode.isHidden = source.mode == nil
          needsLayout = true
        }
        if let current = source.mode {
          mode.show(
            current == .terminal ? "bubble.left" : "terminal",
            label: current == .terminal
              ? String(localized: "Chat", locale: locale)
              : String(localized: "Terminal", locale: locale),
            id: "grid-pane-mode-\(source.cell.id)", color: accent)
        }
        expand.show(
          "arrow.up.left.and.arrow.down.right",
          label: String(localized: "Open Full Screen", locale: locale),
          id: "grid-pane-expand-\(source.cell.id)", color: accent)
        remove.show(
          "xmark", label: String(localized: "Remove \(title) from Grid", locale: locale),
          id: "grid-pane-remove-\(source.cell.id)", color: accent)
        remove.toolTip = String(localized: "Remove \(title) from this grid", locale: locale)
        if oldWidth != intrinsicContentSize.width {
          invalidateIntrinsicContentSize()
          needsLayout = true
        }
      }

      override var intrinsicContentSize: NSSize {
        NSSize(
          width: 16 + title.idealWidth + 8 + 17 + 8 + 15 + (mode.isHidden ? 0 : 27), height: 24)
      }

      override func layout() {
        super.layout()
        var trailing = max(0, bounds.width - 8)
        func frame(leading: CGFloat, width: CGFloat, height: CGFloat) -> CGRect {
          CGRect(
            x: rtl ? bounds.width - leading - width : leading,
            y: floor((bounds.height - height) / 2), width: width, height: height)
        }
        for (button, width, height) in [
          (remove, CGFloat(15), CGFloat(13)), (expand, 17, 15), (mode, 19, 14),
        ] where !button.isHidden {
          let width = min(width, trailing)
          trailing -= width
          button.frame = frame(leading: trailing, width: width, height: height)
          trailing = max(0, trailing - 8)
        }
        let width = min(title.idealWidth, max(0, trailing - 8))
        title.frame = frame(leading: min(8, bounds.width), width: width, height: 16)
      }

      override func draw(_ dirtyRect: NSRect) {
        fill.setFill()
        bounds.fill()
      }

      @objc private func toggleMode() {
        guard let source, let mode = source.mode else { return }
        source.switchMode(mode == .terminal ? .chat : .terminal)
      }
      @objc private func openSession() { source?.expand() }
      @objc private func removeSession() { source?.remove() }
    }

    private final class ActionButton: MacPressButton {
      private var symbol: String?

      override init(frame: NSRect) {
        super.init(frame: frame)
        cell = AccessibleCell(textCell: "")
        isBordered = false
        imagePosition = .imageOnly
      }

      @available(*, unavailable)
      required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

      func show(_ name: String, label: String, id: String, color: NSColor) {
        if symbol != name {
          symbol = name
          image = MacTabFaceView.symbol(name, size: 13)
        }
        if contentTintColor != color { contentTintColor = color }
        if accessibilityLabel() != label {
          setAccessibilityLabel(label)
          cell?.setAccessibilityLabel(label)
        }
        if accessibilityIdentifier() != id {
          setAccessibilityIdentifier(id)
          cell?.setAccessibilityIdentifier(id)
        }
      }
    }
  }
#endif

// MARK: - MacGridPaneTitle

#if os(macOS)

  /// The pane title owns both its press and its scoped, in-app drag.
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
      setAccessibilityLabel(label)
      cell?.setAccessibilityLabel(label)
      let id = "grid-pane-title-\(cellID)"
      setAccessibilityIdentifier(id)
      cell?.setAccessibilityIdentifier(id)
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
#endif
