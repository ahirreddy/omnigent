#if os(macOS)
  import AppKit
  import OmnigentPlatform
  import UniformTypeIdentifiers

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
