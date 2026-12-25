import CoreGraphics
import Foundation
import Observation
import OmnigentCoreFFI
import OmnigentPlatform

#if os(macOS)
  import AppKit
#endif

enum TranscriptTableAccessory: Hashable {
  case attachments([Attachment])
  case mentions([UserPrompt.Mention])
  case promptToggle(title: String, collapses: Bool)
  case designSubject(DesignRequest)
  case interrupted
  case preparing
  case responding
  case startupDelivery(StartupDelivery)
  case unsupported(Activity)
  case origin(sessionID: String)
  case collapsedOrigin(sessionID: String, preview: String)
  var togglesOrigin: Bool {
    switch self {
    case .origin, .collapsedOrigin: true
    default: false
    }
  }
}

#if os(macOS)
  struct TranscriptTableAccessoryRoot: TranscriptTablePieceContent {
    var accessory: TranscriptTableAccessory?
    var rowID: String
    var width: CGFloat
    var action: (@MainActor () -> Void)?
    let environment: TranscriptTableEnvironment
    func makeView(reusing previous: NativeView?) -> NativeView {
      guard let accessory else { return NativeSlot(frame: .zero) }
      let context = environment.values ?? NativeViewContext()
      return switch accessory {
      case .attachments(let attachments):
        AttachmentStrip(attachments: attachments).makeView(in: context)
      case .mentions(let mentions): AttachedPathChips(mentions: mentions).makeView(in: context)
      case .promptToggle(let title, let collapses):
        UserPromptToggle(title: title, collapses: collapses) { action?() }.makeView(in: context)
      case .designSubject(let request):
        DesignRequestSubject(request: request).makeView(in: context)
      case .interrupted: InterruptedLabel(rowID: rowID).makeView(in: context)
      case .preparing, .responding:
        RespondingLabel(preparing: accessory == .preparing).makeView(in: context)
      case .startupDelivery(let outcome):
        StartupDeliveryLabel(outcome: outcome, rowID: rowID).makeView(in: context)
      case .unsupported(let activity):
        UnsupportedContentView(activity: activity, rowID: rowID).makeView(in: context)
      case .origin(let sessionID):
        SessionOriginHeader(sessionID: sessionID) { action?() }.makeView(in: context)
      case .collapsedOrigin(let sessionID, let preview):
        CollapsedSessionMessage(sessionID: sessionID, preview: preview) { action?() }
          .makeView(in: context)
      }
    }
  }
  @MainActor
  protocol TranscriptTableAccessorySurface: NSView {
    var accessory: TranscriptTableAccessory? { get }
    var idealSize: CGSize { get }
    var onToggle: (@MainActor () -> Void)? { get set }
    var sizeChanged: (() -> Void)? { get set }
    func show(_ accessory: TranscriptTableAccessory, rowID: String, width: CGFloat)
  }

  final class TranscriptTableAccessoryView: TranscriptTablePieceView<TranscriptTableAccessoryRoot>,
    TranscriptTableAccessorySurface
  {
    static func make(environment: TranscriptTableEnvironment) -> TranscriptTableAccessoryView {
      TranscriptTableAccessoryView(
        rootView: TranscriptTableAccessoryRoot(
          accessory: nil, rowID: "", width: 0, environment: environment))
    }
    var accessory: TranscriptTableAccessory? { rootView.accessory }
    var onToggle: (@MainActor () -> Void)?
    func show(_ accessory: TranscriptTableAccessory, rowID: String, width: CGFloat) {
      let root = rootView
      guard accessory != root.accessory || rowID != root.rowID || width != root.width else {
        return
      }
      present(
        TranscriptTableAccessoryRoot(
          accessory: accessory, rowID: rowID, width: width, action: onToggle,
          environment: root.environment))
    }
  }

  enum TranscriptTableAccessoryRenderer: Hashable {
    case hosted
    case promptToggle
    case status
    case responding
    case fileAttachments
    case mentions
    case sessionOrigin
    case annotation
    init(_ accessory: TranscriptTableAccessory, style: TranscriptTableTextStyle, width _: CGFloat) {
      let fixed = style.usesNativeTableGrid && style.environment.values?.legibilityWeight != .bold
      switch accessory {
      case .promptToggle: self = .promptToggle
      case .interrupted, .startupDelivery: self = .status
      case .responding, .preparing: self = .responding
      case .designSubject, .unsupported: self = .annotation
      case .origin, .collapsedOrigin: self = fixed ? .sessionOrigin : .hosted
      case .attachments: self = fixed ? .fileAttachments : .hosted
      case .mentions: self = fixed ? .mentions : .hosted
      }
    }
    func accepts(_ view: any TranscriptTableAccessorySurface) -> Bool {
      switch self {
      case .annotation: view is MacMessageAnnotation
      case .sessionOrigin: view is TranscriptTableSessionOrigin
      case .mentions: view is TranscriptTableMentionChips
      case .fileAttachments: view is TranscriptTableFileCards
      case .hosted: view is TranscriptTableAccessoryView
      case .promptToggle: view is TranscriptTablePromptToggle
      case .status: view is TranscriptTableStatusLabel
      case .responding: view is TranscriptRespondingView
      }
    }
    func surface(
      keeping prior: (any TranscriptTableAccessorySurface)?, in parent: NSView,
      style: TranscriptTableTextStyle, changed: @escaping () -> Void
    ) -> any TranscriptTableAccessorySurface {
      if let prior, accepts(prior) { return prior }
      prior?.removeFromSuperview()
      let surface = make(style: style)
      parent.addSubview(surface)
      surface.sizeChanged = changed
      return surface
    }
    func make(style: TranscriptTableTextStyle) -> any TranscriptTableAccessorySurface {
      switch self {
      case .annotation: MacMessageAnnotation(style: style)
      case .sessionOrigin: TranscriptTableSessionOrigin(style: style)
      case .mentions: TranscriptTableMentionChips(style: style)
      case .fileAttachments: TranscriptTableFileCards(style: style)
      case .hosted: TranscriptTableAccessoryView.make(environment: style.environment)
      case .promptToggle: TranscriptTablePromptToggle(environment: style.environment)
      case .status: TranscriptTableStatusLabel(environment: style.environment)
      case .responding: TranscriptRespondingView(style: style)
      }
    }
  }

  final class MacMessageAccessory: NativeLayoutView {
    private let surface: any TranscriptTableAccessorySurface
    private let accessory: TranscriptTableAccessory
    private let rowID: String
    private let rtl: Bool
    private var offeredWidth: CGFloat?
    init?(
      _ accessory: TranscriptTableAccessory, rowID: String = "", in context: NativeViewContext,
      onToggle: (@MainActor () -> Void)? = nil
    ) {
      let environment = TranscriptTableEnvironment()
      environment.values = context
      let style = TranscriptTableTextStyle(environment: environment)
      style.refresh()
      let renderer = TranscriptTableAccessoryRenderer(accessory, style: style, width: 0)
      guard renderer != .hosted else { return nil }
      surface = renderer.make(style: style)
      self.accessory = accessory
      (self.rowID, rtl) = (rowID, context.isRightToLeft)
      super.init(frame: .zero)
      surface.onToggle = onToggle
      surface.sizeChanged = { [weak self] in self?.invalidateMeasurement() }
      addSubview(surface)
    }
    required init?(coder: NSCoder) { nil }
    override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
      measure(width: limit.width ?? Theme.transcriptWidth)
    }
    override func arrange(in rect: CGRect) {
      let size = measure(width: rect.width)
      surface.place(
        in: CGRect(
          x: rtl ? rect.maxX - size.width : rect.minX, y: rect.minY,
          width: size.width, height: size.height))
    }
    private func measure(width: CGFloat) -> CGSize {
      if offeredWidth != width {
        offeredWidth = width
        surface.show(accessory, rowID: rowID, width: width)
      }
      return surface.idealSize
    }
  }

  extension NSAttributedString {
    fileprivate func accessorySize(width: CGFloat) -> CGSize {
      let measured = boundingRect(
        with: CGSize(width: max(1, width), height: .greatestFiniteMagnitude),
        options: [.usesFontLeading, .usesLineFragmentOrigin])
      return CGSize(width: min(max(0, width), ceil(measured.width)), height: ceil(measured.height))
    }
  }

  final class TranscriptTablePromptToggle: NSButton, TranscriptTableAccessorySurface {
    private(set) var accessory: TranscriptTableAccessory?
    var onToggle: (@MainActor () -> Void)?
    var sizeChanged: (() -> Void)?
    private(set) var idealSize = CGSize.zero
    private let environment: TranscriptTableEnvironment
    init(environment: TranscriptTableEnvironment) {
      self.environment = environment
      super.init(frame: .zero)
      isBordered = false
      cell?.wraps = true
      lineBreakMode = .byWordWrapping
      setPrimaryAction(target: self, action: #selector(toggle))
    }
    required init?(coder: NSCoder) { nil }
    func show(_ accessory: TranscriptTableAccessory, rowID: String, width: CGFloat) {
      guard case .promptToggle(let title, let collapses) = accessory else { return }
      let values = environment.values ?? NativeViewContext()
      let labelFont = values.font(.callout)
      let rtl = values.layoutDirection == .rightToLeft
      let direction: NSUserInterfaceLayoutDirection = rtl ? .rightToLeft : .leftToRight
      if self.accessory != accessory || font != labelFont || isEnabled != values.isEnabled
        || userInterfaceLayoutDirection != direction
      {
        self.accessory = accessory
        font = labelFont
        isEnabled = values.isEnabled
        userInterfaceLayoutDirection = direction
        alignment = rtl ? .right : .left
        let color = isEnabled ? NSColor.controlAccentColor : .disabledControlTextColor
        attributedTitle = NSAttributedString(
          string: title, attributes: [.font: labelFont, .foregroundColor: color])
        configureAccessibility(label: title)
        identify(collapses ? nil : "user-prompt-show-more")
      }
      idealSize = attributedTitle.accessorySize(width: width)
    }
    @objc private func toggle() { onToggle?() }
  }

  final class TranscriptTableStatusLabel: TranscriptFlippedView, TranscriptTableAccessorySurface {
    private(set) var accessory: TranscriptTableAccessory?
    var onToggle: (@MainActor () -> Void)?
    var sizeChanged: (() -> Void)?
    private(set) var idealSize = CGSize.zero
    private let environment: TranscriptTableEnvironment
    private let glyph = NativeIcon(tintColor: .secondaryLabel)
    let label = NativeLabel("", secondary: true)
    private var symbol: TranscriptTableCaptionLabel?
    private var symbolWeight: NSFont.Weight?
    init(environment: TranscriptTableEnvironment) {
      self.environment = environment
      super.init(frame: .zero)
      label.isSelectable = false
      label.configureAccessibility(isElement: false)
      glyph.imageAlignment = .alignLeft
      addSubview(glyph)
      addSubview(label)
      configureAccessibility(role: .staticText, isElement: true)
    }
    required init?(coder: NSCoder) { nil }
    func show(_ accessory: TranscriptTableAccessory, rowID: String, width: CGFloat) {
      let values = environment.values ?? NativeViewContext()
      var resource: LocalizedStringResource
      let identifier: String
      let image: String
      let font: NSFont
      switch accessory {
      case .interrupted:
        resource = InterruptedLabel.title
        identifier = InterruptedLabel(rowID: rowID).identifier
        image = InterruptedLabel.symbol
        font = values.font(.callout)
      case .startupDelivery(let outcome):
        let delivery = StartupDeliveryLabel(outcome: outcome, rowID: rowID)
        resource = delivery.title
        identifier = delivery.identifier
        image = StartupDeliveryLabel.symbol
        font = values.font(.caption1)
      default: return
      }
      resource.locale = values.locale
      let title = String(localized: resource)
      let weight: NSFont.Weight = values.legibilityWeight == .bold ? .semibold : .regular
      if self.accessory != accessory || label.font != font || symbolWeight != weight {
        label.font = font
        symbolWeight = weight
        symbol = TranscriptTableCaptionLabel(symbol: image, font: font, weight: weight)
        glyph.image = symbol?.image
      }
      self.accessory = accessory
      label.value = title
      configureAccessibility(id: identifier, label: title)
      place(width: max(0, width), font: font, rtl: values.layoutDirection == .rightToLeft)
    }
    private func place(width: CGFloat, font: NSFont, rtl: Bool) {
      guard let symbol else { return }
      let interrupted = accessory == .interrupted
      let imageWidth = symbol.imageFrame.width
      let column = interrupted ? TranscriptTurnStatusColumn.columnWidth : imageWidth
      let leading = min(max(0, width - 1), column + Theme.Spacing.small)
      let imageSpan = min(leading, imageWidth)
      label.align(rtl ? .right : .left)
      let text = label.attributedStringValue.accessorySize(width: width - leading)
      let height: CGFloat
      if interrupted {
        height = max(text.height, symbol.imageFrame.height)
      } else {
        let first = max(symbol.height, ceil(font.ascender) + ceil(font.leading - font.descender))
        height = ceil(first + text.height - font.lineHeight)
      }
      idealSize = CGSize(width: leading + text.width, height: height)
      let textTop = interrupted ? (height - text.height) / 2 : symbol.textTop
      label.frame = label.frame(
        forAlignmentRect: CGRect(
          x: rtl ? 0 : leading, y: textTop, width: text.width, height: text.height))
      glyph.frame = CGRect(
        x: rtl ? idealSize.width - imageSpan : 0, y: interrupted ? 0 : symbol.imageFrame.minY,
        width: imageSpan, height: interrupted ? height : symbol.imageFrame.height)
    }
  }

  final class TranscriptTableSessionOrigin: TranscriptFlippedView, TranscriptTableAccessorySurface {
    private(set) var accessory: TranscriptTableAccessory?
    var onToggle: (@MainActor () -> Void)?
    var sizeChanged: (() -> Void)?
    private(set) var idealSize = CGSize.zero
    let sender: MacPressButton = TranscriptLinkButton()
    let disclosure: MacPressButton = TranscriptLinkButton()
    private var geometry: Geometry?
    private var rowID: String?
    private let style: TranscriptTableTextStyle
    private var offeredWidth: CGFloat = 0
    private var displayed: Content?
    private var displayedWidth: CGFloat = -1
    private var displayedStyle = -1
    private var watchingID: String?
    private var observation = 0
    private static let font = TranscriptTableCaptionLabel.font
    private static let rightImage = TranscriptTableFoldButton.chevronImage?.withSymbolConfiguration(
      .init(paletteColors: [.secondaryLabelColor]))
    private static let originImage = NativeImage.symbol(
      "arrow.turn.down.right", pointSize: NSFont.preferredFont(forTextStyle: .caption2).pointSize,
      tint: .secondaryLabel)
    private static let upImage = NativeImage.symbol(
      "chevron.up", pointSize: font.pointSize, weight: .semibold, tint: .secondaryLabel)
    init(style: TranscriptTableTextStyle) {
      self.style = style
      super.init(frame: .zero)
      for button in [sender, disclosure] {
        button.isBordered = false
        button.title = ""
        button.configureAccessibility(isElement: true)
        button.cell?.setAccessibilityElement(false)
        addSubview(button)
      }
      sender.alignment = .left
      sender.cell?.lineBreakMode = .byTruncatingTail
      sender.setPrimaryAction(target: self, action: #selector(open))
      disclosure.setPrimaryAction(target: self, action: #selector(toggle))
      configureAccessibility(role: .group)
    }
    required init?(coder: NSCoder) { nil }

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

    private struct Geometry {
      let icon: CGRect
      let from: CGRect
      let sender: CGRect
      let preview: CGRect
      let arrow: CGRect
      let disclosure: CGRect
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
    override func attachmentChanged() {
      watchingID = nil
      observation += 1
      if isAttachedToWindow { refresh() }
    }
    private func refresh() {
      let id: String
      switch accessory {
      case .origin(let sessionID), .collapsedOrigin(let sessionID, _): id = sessionID
      default: return
      }
      let content: Content?
      if isAttachedToWindow && watchingID != id {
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
      (displayed, displayedWidth, displayedStyle) = (content, offeredWidth, style.serial)
      render(content)
    }
    private func render(_ content: Content) {
      let values = style.environment.values ?? NativeViewContext()
      let link = Theme.link.resolve(in: values)
      sender.attributedTitle = NSAttributedString(
        string: content.title,
        attributes: [
          .font: Self.font, .foregroundColor: content.canOpen ? link : NSColor.secondaryLabelColor,
        ])
      sender.isEnabled = content.enabled && content.canOpen
      sender.configureAccessibility(
        label: "From \(content.title)", role: content.canOpen ? .button : .staticText)
      sender.identify(content.canOpen ? "message-origin-open-\(content.id)" : nil)
      sender.setToolTip(content.canOpen ? content.name.map { "Open \($0)" } : nil)
      let collapsed = content.detail != nil
      disclosure.isEnabled = content.enabled
      disclosure.configureAccessibility(
        id: collapsed ? "expand-session-message" : "collapse-session-message",
        label: collapsed
          ? String(localized: "Show message", locale: content.locale)
          : String(localized: "Collapse message", locale: content.locale))
      disclosure.setAccessibilityValueOptional(content.detail)
      identify(collapsed ? "collapsed-session-message" : "message-origin")
      let geometry = Geometry(content, width: offeredWidth)
      self.geometry = geometry
      sender.frame = geometry.sender
      disclosure.frame = geometry.disclosure
      idealSize = geometry.size
      setNeedsRedraw()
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
      drawSymbol(displayed.detail == nil ? Self.upImage : Self.rightImage, in: geometry.arrow)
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

  final class TranscriptLinkButton: MacPressButton {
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
