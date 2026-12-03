#if os(macOS)
  import AppKit
  import Observation
  import SwiftUI

  /// The sender link and independent disclosure in an incoming session message.
  final class TranscriptTableSessionOrigin: NSView, TranscriptTableAccessorySurface {
    private(set) var accessory: TranscriptTableAccessory?
    var onToggle: (@MainActor () -> Void)?
    var sizeChanged: (() -> Void)?
    private(set) var idealSize = CGSize.zero
    let sender: MacPressButton = OriginButton()
    let disclosure: MacPressButton = OriginButton()
    private var geometry: Geometry?
    private var rowID: String?
    override var isFlipped: Bool { true }
    private let style: TranscriptTableTextStyle
    private var offeredWidth: CGFloat = 0
    private var displayed: Content?
    private var displayedWidth: CGFloat = -1
    private var displayedStyle = -1
    private var watchingID: String?
    private var observation = 0
    private static let font = TranscriptTableCaptionLabel.font
    private static let tint = NSImage.SymbolConfiguration(paletteColors: [.secondaryLabelColor])
    private static let rightImage = TranscriptTableFoldButton.chevronImage?.withSymbolConfiguration(
      tint)
    private static let originImage = NSImage(
      systemSymbolName: "arrow.turn.down.right", accessibilityDescription: nil
    )?.withSymbolConfiguration(
      .init(pointSize: NSFont.preferredFont(forTextStyle: .caption2).pointSize, weight: .regular))?
      .withSymbolConfiguration(tint)
    private static let upImage = NSImage(
      systemSymbolName: "chevron.up", accessibilityDescription: nil)?
      .withSymbolConfiguration(.init(pointSize: font.pointSize, weight: .semibold))?
      .withSymbolConfiguration(tint)

    init(style: TranscriptTableTextStyle) {
      self.style = style
      super.init(frame: .zero)
      for button in [sender, disclosure] {
        button.isBordered = false
        button.title = ""
        button.target = self
        button.setAccessibilityElement(true)
        button.cell?.setAccessibilityElement(false)
        addSubview(button)
      }
      sender.alignment = .left
      sender.cell?.lineBreakMode = .byTruncatingTail
      sender.action = #selector(open)
      disclosure.action = #selector(toggle)
      setAccessibilityRole(.group)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    private struct Content: Equatable {
      let id: String
      let detail: String?
      let name: String?
      let title: String
      let canOpen: Bool
      let enabled: Bool
      let locale: Locale

      init?(_ accessory: TranscriptTableAccessory?, environment: TranscriptTableEnvironment) {
        switch accessory {
        case .origin(let sessionID): (id, detail) = (sessionID, nil)
        case .collapsedOrigin(let sessionID, let preview): (id, detail) = (sessionID, preview)
        default: return nil
        }
        let values = environment.values
        let actions = values?.conversationActions
        name = SessionOrigin.name(actions?.sessionTitle?(id))
        locale = values?.locale ?? .current
        title = name.map { "@\($0)" } ?? String(localized: "another session", locale: locale)
        enabled = values?.isEnabled ?? true
        canOpen = name != nil && actions?.openSession != nil
      }
    }

    /// The same caption geometry serves mounted rows and the history height cache.
    private struct Geometry {
      let icon, from, sender, preview, arrow, disclosure: CGRect
      let size: CGSize

      init(_ content: Content, width: CGFloat) {
        let font = TranscriptTableSessionOrigin.font
        func textWidth(_ text: String) -> CGFloat {
          ceil(NSAttributedString(string: text, attributes: [.font: font]).size().width)
        }
        let tiny = Theme.Spacing.tiny
        let middle = content.detail == nil ? Theme.Spacing.medium : Theme.Spacing.small
        let image = content.detail == nil ? upImage : TranscriptTableFoldButton.chevronImage
        let height = TranscriptTableCaptionLabel.textHeight
        let iconWidth = originImage?.size.width ?? 0
        let arrowWidth = image?.size.width ?? 0
        let nameWidth = textWidth(content.title)
        let detailWidth = textWidth(content.detail ?? "")
        let previewGap = content.detail != nil ? tiny : 0
        let prefixWidth = iconWidth + 2 * tiny + textWidth("From")
        let available = max(0, width - prefixWidth - middle - previewGap - arrowWidth)
        // In a narrow split, give each action a line before its caption disappears.
        let stacked =
          width < prefixWidth + middle + arrowWidth + previewGap
          + min(nameWidth, 3 * font.pointSize) + min(detailWidth, 4 * font.pointSize)
        let name =
          stacked
          ? min(nameWidth, max(0, width - prefixWidth))
          : min(nameWidth, max(available / 2, available - detailWidth))
        let start = stacked ? 0 : prefixWidth + name + middle
        let detail = min(detailWidth, max(0, width - start - previewGap - arrowWidth))
        let limit = max(0, width)
        func rect(_ leading: CGFloat, _ length: CGFloat, top: CGFloat = 0) -> CGRect {
          CGRect(
            x: min(leading, limit), y: top, width: max(0, min(length, limit - leading)),
            height: height)
        }
        icon = rect(0, iconWidth)
        from = rect(iconWidth + tiny, prefixWidth - iconWidth - 2 * tiny)
        sender = rect(prefixWidth, name)
        let top = stacked ? height + tiny : 0
        preview = rect(start, detail, top: top)
        arrow = rect(start + detail + previewGap, arrowWidth, top: top)
        disclosure = rect(start, detail + previewGap + arrowWidth, top: top)
        size = CGSize(width: max(sender.maxX, arrow.maxX), height: top + height)
      }
    }

    static func measure(
      _ accessory: TranscriptTableAccessory, width: CGFloat, environment: TranscriptTableEnvironment
    ) -> CGSize {
      guard let content = Content(accessory, environment: environment) else { return .zero }
      return Geometry(content, width: width).size
    }

    func show(_ accessory: TranscriptTableAccessory, rowID: String, width: CGFloat) {
      if self.rowID != rowID || self.accessory != accessory {
        sender.cancelPress()
        disclosure.cancelPress()
      }
      self.rowID = rowID
      self.accessory = accessory
      offeredWidth = width
      refresh()
    }

    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      watchingID = nil
      observation += 1
      if unsafe window != nil { refresh() }
    }

    private func refresh() {
      let id: String
      switch accessory {
      case .origin(let sessionID), .collapsedOrigin(let sessionID, _): id = sessionID
      default: return
      }
      let content: Content?
      if unsafe window != nil && watchingID != id {
        watchingID = id
        observation += 1
        let token = observation
        content = withObservationTracking {
          Content(accessory, environment: style.environment)
        } onChange: { [weak self] in
          MainRunLoop.perform {
            MainActor.assumeIsolated {
              guard let self, self.observation == token else { return }
              self.watchingID = nil
              let previous = self.idealSize
              self.refresh()
              if previous != self.idealSize { self.sizeChanged?() }
            }
          }
        }
      } else {
        content = Content(accessory, environment: style.environment)
      }
      guard let content,
        displayed != content || displayedWidth != offeredWidth || displayedStyle != style.serial
      else { return }
      displayed = content
      displayedWidth = offeredWidth
      displayedStyle = style.serial
      render(content)
    }

    private func render(_ content: Content) {
      let values = style.environment.values ?? EnvironmentValues()
      let link = NSColor(Color(Theme.link.resolve(in: values).resolve(in: values)))
      sender.attributedTitle = NSAttributedString(
        string: content.title,
        attributes: [
          .font: Self.font, .foregroundColor: content.canOpen ? link : NSColor.secondaryLabelColor,
        ])
      sender.isEnabled = content.enabled && content.canOpen
      sender.setAccessibilityRole(content.canOpen ? .button : .staticText)
      sender.setAccessibilityLabel("From \(content.title)")
      sender.setAccessibilityIdentifier(content.canOpen ? "message-origin-open-\(content.id)" : nil)
      sender.toolTip = content.canOpen ? content.name.map { "Open \($0)" } : nil
      let collapsed = content.detail != nil
      disclosure.isEnabled = content.enabled
      disclosure.setAccessibilityLabel(
        collapsed
          ? String(localized: "Show message", locale: content.locale)
          : String(localized: "Collapse message", locale: content.locale))
      disclosure.setAccessibilityValue(content.detail)
      disclosure.setAccessibilityIdentifier(
        collapsed ? "expand-session-message" : "collapse-session-message")
      setAccessibilityIdentifier(collapsed ? "collapsed-session-message" : "message-origin")
      let geometry = Geometry(content, width: offeredWidth)
      self.geometry = geometry
      sender.frame = geometry.sender
      disclosure.frame = geometry.disclosure
      idealSize = geometry.size
      needsDisplay = true
    }

    private static let captionAttributes: [NSAttributedString.Key: Any] = {
      let paragraph = NSMutableParagraphStyle()
      paragraph.lineBreakMode = .byTruncatingTail
      return [
        .font: font, .foregroundColor: NSColor.secondaryLabelColor, .paragraphStyle: paragraph,
      ]
    }()

    override func draw(_ dirtyRect: NSRect) {
      guard let geometry, let displayed else { return }
      func drawSymbol(_ image: NSImage?, in frame: CGRect) {
        guard let image, frame.width > 0 else { return }
        let rect = CGRect(
          x: frame.minX, y: frame.midY - image.size.height / 2, width: frame.width,
          height: image.size.height)
        image.draw(
          in: rect, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true,
          hints: nil)
      }
      drawSymbol(Self.originImage, in: geometry.icon)
      "From".draw(in: geometry.from, withAttributes: Self.captionAttributes)
      displayed.detail?.draw(in: geometry.preview, withAttributes: Self.captionAttributes)
      drawSymbol(
        displayed.detail == nil ? Self.upImage : Self.rightImage,
        in: geometry.arrow)
    }

    @objc private func open() {
      guard let id = displayed?.id, let values = style.environment.values, values.isEnabled,
        values.conversationActions.sessionTitle?(id) != nil
      else { return }
      values.conversationActions.openSession?(id)
    }

    @objc private func toggle() {
      if style.environment.values?.isEnabled != false { onToggle?() }
    }
  }

  /// A focused transcript action consumes Space before the table treats it as Page Down.
  private final class OriginButton: MacPressButton {
    private func activates(_ event: NSEvent) -> Bool {
      guard event.keyCode == 49,
        event.modifierFlags.isDisjoint(with: [.command, .option, .control, .shift]),
        unsafe window?.firstResponder === self, isEnabled
      else { return false }
      if !event.isARepeat { _ = accessibilityPerformPress() }
      return true
    }

    override func keyDown(with event: NSEvent) {
      if !activates(event) { super.keyDown(with: event) }
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
      activates(event) || super.performKeyEquivalent(with: event)
    }
  }
#endif
