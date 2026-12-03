#if os(macOS)
  import AppKit
  import OmnigentPlatform
  import SwiftUI

  protocol TranscriptAttachmentCard: NSView {
    var file: Attachment? { get }
    func show(_ file: Attachment, style: TranscriptTableTextStyle, fill: NSColor)
    func size(width: CGFloat) -> CGSize
    func retire()
  }

  /// A wrapping strip of message attachments. Only visible image cards load preview bytes.
  final class TranscriptTableFileCards: NSView, TranscriptTableAccessorySurface {
    private let style: TranscriptTableTextStyle
    private var cards: [any TranscriptAttachmentCard] = []
    private var rowID: String?
    private var shownWidth: CGFloat = -1
    private var styleSerial = -1
    private(set) var accessory: TranscriptTableAccessory?
    private(set) var idealSize = CGSize.zero
    var onToggle: (@MainActor () -> Void)?
    var sizeChanged: (() -> Void)?
    override var isFlipped: Bool { true }

    init(style: TranscriptTableTextStyle) {
      self.style = style
      super.init(frame: .zero)
      setAccessibilityElement(false)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    static func measure(_ files: [Attachment], width: CGFloat, previews: AttachmentPreviews? = nil)
      -> CGSize
    {
      var cursor = FlowLayout.Cursor(width: width, spacing: Theme.Spacing.small)
      for file in files {
        if let previews, let reference = file.previewableImage {
          _ = cursor.place(
            TranscriptAttachmentImage.size(previews.geometry.cached(reference), width: width))
        } else {
          _ = cursor.place(TranscriptAttachmentButton.size(file, width: width))
        }
      }
      return cursor.size
    }

    func show(_ accessory: TranscriptTableAccessory, rowID: String, width: CGFloat) {
      guard case .attachments(let files) = accessory, let values = style.environment.values else {
        return
      }
      guard
        self.rowID != rowID || self.accessory != accessory || shownWidth != width
          || styleSerial != style.serial
      else { return }
      let fill = NSColor(Color(ThemeColor.surface.resolve(in: values).resolve(in: values)))
      if self.rowID != rowID || self.accessory != accessory || styleSerial != style.serial {
        var available = Dictionary(grouping: cards.reversed()) { $0.file?.id }
        cards = files.map { file in
          let showsImage = values.attachmentPreviews != nil && file.previewableImage != nil
          let view: any TranscriptAttachmentCard
          let kept = self.rowID == rowID ? available[file.id]?.popLast() : nil
          if let kept, (kept is TranscriptAttachmentImage) == showsImage {
            view = kept
          } else {
            kept?.retire()
            if showsImage {
              let image = TranscriptAttachmentImage()
              image.sizeChanged = { [weak self] in self?.placeCards(notify: true) }
              view = image
            } else {
              view = TranscriptAttachmentButton(frame: .zero)
            }
            addSubview(view)
          }
          view.show(file, style: style, fill: fill)
          return view
        }
        for retired in available.values.joined() { retired.retire() }
        setAccessibilityChildren(cards)
      }
      self.rowID = rowID
      self.accessory = accessory
      shownWidth = width
      styleSerial = style.serial
      placeCards(notify: false)
    }

    private func placeCards(notify: Bool) {
      var cursor = FlowLayout.Cursor(width: shownWidth, spacing: Theme.Spacing.small)
      for card in cards {
        let size = card.size(width: shownWidth)
        let frame = CGRect(origin: cursor.place(size), size: size)
        if card.frame != frame { card.frame = frame }
      }
      if idealSize != cursor.size {
        idealSize = cursor.size
        if notify { sizeChanged?() }
      }
    }
  }

  final class TranscriptAttachmentButton: MacPressButton, TranscriptAttachmentCard {
    private(set) var file: Attachment?
    private weak var style: TranscriptTableTextStyle?
    private static let nameFont = NSFont.preferredFont(forTextStyle: .callout)
    private static let detailFont = NSFont.preferredFont(forTextStyle: .caption2)
    private static var symbols: [AttachmentKind: NSImage] = [:]
    private static var sizes = BoundedCache<Attachment, CGSize>(limit: 256)
    private static let paragraph: NSParagraphStyle = {
      let paragraph = NSMutableParagraphStyle()
      paragraph.lineBreakMode = .byTruncatingTail
      return paragraph.copy() as? NSParagraphStyle ?? .default
    }()

    private var glyph: NSImage?
    private var detail = ""
    private var ink = NSColor.labelColor
    private var secondary = NSColor.secondaryLabelColor
    private var border = NSColor.separatorColor
    private var fill = NSColor.controlBackgroundColor
    private var stroke: CGFloat = 0.5
    override var isFlipped: Bool { true }

    override init(frame: CGRect) {
      super.init(frame: frame)
      isBordered = false
      focusRingType = .exterior
      target = self
      action = #selector(activate)
      setAccessibilityElement(true)
      setAccessibilityRole(.button)
      cell?.setAccessibilityElement(false)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    static func size(_ file: Attachment, width: CGFloat) -> CGSize {
      let natural = sizes.value(for: file) {
        let name = NSAttributedString(string: file.title, attributes: [.font: nameFont]).size()
        let detail = NSAttributedString(string: file.cardSubtitle, attributes: [.font: detailFont])
          .size()
        return CGSize(
          width: ceil(max(name.width, detail.width)) + 2 * Theme.Spacing.medium
            + Theme.Spacing.small + (symbol(for: file)?.size.width ?? 0),
          height: ceil(name.height) + ceil(detail.height) + 2 * Theme.Spacing.small)
      }
      return CGSize(width: min(max(0, width), natural.width), height: natural.height)
    }

    private static func symbol(for file: Attachment) -> NSImage? {
      if let image = symbols[file.kind] { return image }
      let image = NSImage(systemSymbolName: file.cardSymbol, accessibilityDescription: nil)?
        .withSymbolConfiguration(.init(pointSize: NSFont.systemFontSize, weight: .regular))
      symbols[file.kind] = image
      return image
    }

    func show(_ next: Attachment, style: TranscriptTableTextStyle, fill: NSColor) {
      self.style = style
      let changed = file != next
      if changed {
        cancelPress()
        file = next
        title = next.title
        detail = next.cardSubtitle
        toolTip = next.reference ?? next.title
        setAccessibilityIdentifier("attachment-\(next.id)")
        setAccessibilityLabel(next.cardLabel)
      }
      let enabled = style.canOpenAttachments && next.copyableReference != nil
      if isEnabled != enabled || changed {
        isEnabled = enabled
        setAccessibilityHelp(enabled ? "Opens a preview" : nil)
      }
      let ink = style.palette?.text ?? .labelColor
      let secondary = style.palette?.secondary ?? .secondaryLabelColor
      let border = style.palette?.border ?? .separatorColor
      let stroke: CGFloat = style.increasedContrast ? 1.5 : 0.5
      guard
        changed || self.ink != ink || self.secondary != secondary || self.border != border
          || self.fill != fill || self.stroke != stroke
      else { return }
      self.ink = ink
      self.secondary = secondary
      self.border = border
      self.fill = fill
      self.stroke = stroke
      glyph = Self.symbol(for: next)?.withSymbolConfiguration(.init(paletteColors: [secondary]))
      needsDisplay = true
    }

    func size(width: CGFloat) -> CGSize {
      file.map { Self.size($0, width: width) } ?? .zero
    }

    func retire() {
      isEnabled = false
      style = nil
      removeFromSuperview()
    }

    @objc private func activate() {
      guard isEnabled, let file, file.copyableReference != nil else { return }
      style?.environment.values?.conversationActions.openAttachment?(file)
    }

    override func menu(for event: NSEvent) -> NSMenu? {
      guard let reference = file?.copyableReference else { return nil }
      let menu = NSMenu()
      let copy = menu.addItem(
        withTitle: "Copy Reference", action: #selector(copyReference(_:)), keyEquivalent: "")
      copy.image = NSImage(systemSymbolName: "doc.on.doc", accessibilityDescription: nil)
      copy.target = self
      copy.representedObject = reference
      return menu
    }

    @objc private func copyReference(_ sender: NSMenuItem) {
      if let reference = sender.representedObject as? String { Pasteboard.copy(reference) }
    }

    override func drawFocusRingMask() {
      NSBezierPath(roundedRect: bounds, xRadius: Theme.Radius.medium, yRadius: Theme.Radius.medium)
        .fill()
    }

    override func draw(_ dirtyRect: NSRect) {
      let radius = Theme.Radius.medium
      let shape = NSBezierPath(
        roundedRect: bounds.insetBy(dx: stroke / 2, dy: stroke / 2), xRadius: radius,
        yRadius: radius)
      (isHighlighted ? fill.blended(withFraction: 0.1, of: ink) ?? fill : fill).setFill()
      shape.fill()
      border.setStroke()
      shape.lineWidth = stroke
      shape.stroke()
      let opacity: CGFloat = isEnabled ? 1 : 0.5
      if let glyph {
        let rect = NSRect(
          x: Theme.Spacing.medium, y: (bounds.height - glyph.size.height) / 2,
          width: glyph.size.width, height: glyph.size.height)
        glyph.draw(
          in: rect, from: .zero, operation: .sourceOver, fraction: opacity, respectFlipped: true,
          hints: nil)
      }
      let leading = Theme.Spacing.medium + (glyph?.size.width ?? 0) + Theme.Spacing.small
      let width = max(0, bounds.width - leading - Theme.Spacing.medium)
      let nameHeight = ceil(
        Self.nameFont.ascender - Self.nameFont.descender + Self.nameFont.leading)
      let textRect = CGRect(x: leading, y: Theme.Spacing.small, width: width, height: nameHeight)
      label(title, font: Self.nameFont, color: ink, opacity: opacity).draw(in: textRect)
      let detailRect = CGRect(
        x: leading, y: textRect.maxY, width: width, height: bounds.height - textRect.maxY)
      label(detail, font: Self.detailFont, color: secondary, opacity: opacity).draw(in: detailRect)
    }

    private func label(_ text: String, font: NSFont, color: NSColor, opacity: CGFloat)
      -> NSAttributedString
    {
      NSAttributedString(
        string: text,
        attributes: [
          .font: font, .foregroundColor: color.withAlphaComponent(color.alphaComponent * opacity),
          .paragraphStyle: Self.paragraph,
        ])
    }
  }
#endif
