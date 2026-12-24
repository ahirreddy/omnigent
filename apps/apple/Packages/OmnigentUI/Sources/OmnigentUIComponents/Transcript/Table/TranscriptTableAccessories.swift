#if os(macOS) || os(iOS)
  import OmnigentCoreFFI
  import OmnigentPlatform
#endif

#if os(macOS)
  import AppKit
#endif

#if os(macOS) || os(iOS)
  /// A part of a settled message beside its text that a text cell draws beside the message.
  enum TranscriptTableAccessory: Hashable {
    /// The message's attachments: uploaded images inline, everything else as chips.
    case attachments([Attachment])
    /// A prompt's @-mentioned workspace files and folders, as chips above its text.
    case mentions([UserPrompt.Mention])
    /// A long prompt's "Show full prompt" button, or "Collapse prompt" once it shows whole.
    case promptToggle(title: String, collapses: Bool)
    /// What a design-tool message was about, under its words.
    case designSubject(DesignRequest)
    /// "Interrupted": under an answer's text, or under a prompt's bubble.
    case interrupted
    case preparing
    case responding
    /// The server could not deliver the prompt.
    case startupDelivery(StartupDelivery)
    /// A content part this app can't show: one quiet line that opens to any safe text.
    case unsupported(Activity)
    /// "From @sender" over an open message another session sent, with its collapse button.
    case origin(sessionID: String)
    /// A collapsed message from another session: its sender and first line.
    case collapsedOrigin(sessionID: String, preview: String)

    /// Whether its button opens or closes a message from another session, not a long prompt.
    var togglesOrigin: Bool {
      switch self {
      case .origin, .collapsedOrigin: true
      default: false
      }
    }
  }
#endif

#if os(macOS)
  /// One accessory at the width its stack offers it, sized as that stack sizes it: as wide as
  /// it lays out there, and as tall.
  struct TranscriptTableAccessoryRoot: TranscriptTablePieceContent {
    var accessory: TranscriptTableAccessory?
    /// The message it belongs to; a view reused for another message starts its state afresh.
    var rowID: String
    var width: CGFloat
    /// What a button in it does.
    var action: (@MainActor () -> Void)?
    let environment: TranscriptTableEnvironment

    func makeView(reusing previous: NativeView?) -> NativeView {
      guard let accessory else { return NativeSlot(frame: .zero) }
      return makeAccessory(accessory, in: environment.values ?? NativeViewContext())
    }

    private func makeAccessory(_ accessory: TranscriptTableAccessory, in context: NativeViewContext)
      -> NativeView
    {
      switch accessory {
      case .attachments(let attachments):
        AttachmentStrip(attachments: attachments).makeView(in: context)
      case .mentions(let mentions):
        AttachedPathChips(mentions: mentions).makeView(in: context)
      case .promptToggle(let title, let collapses):
        UserPromptToggle(title: title, collapses: collapses) { action?() }.makeView(in: context)
      case .designSubject(let request):
        DesignRequestSubject(request: request).makeView(in: context)
      case .interrupted:
        InterruptedLabel(rowID: rowID).makeView(in: context)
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

  /// A reusable part of a message, sized at the width offered by its bubble or column.
  @MainActor
  protocol TranscriptTableAccessorySurface: NSView {
    var accessory: TranscriptTableAccessory? { get }
    var idealSize: CGSize { get }
    var onToggle: (@MainActor () -> Void)? { get set }
    var sizeChanged: (() -> Void)? { get set }
    func show(_ accessory: TranscriptTableAccessory, rowID: String, width: CGFloat)
  }

  /// A reusable AppKit container for one message accessory.
  final class TranscriptTableAccessoryView: TranscriptTablePieceView<TranscriptTableAccessoryRoot>,
    TranscriptTableAccessorySurface
  {
    static func make(environment: TranscriptTableEnvironment) -> TranscriptTableAccessoryView {
      TranscriptTableAccessoryView(
        rootView: TranscriptTableAccessoryRoot(
          accessory: nil, rowID: "", width: 0, environment: environment))
    }

    var accessory: TranscriptTableAccessory? { rootView.accessory }
    /// What a button in it does: set once by the cell, which knows the message it shows.
    var onToggle: (@MainActor () -> Void)?

    /// Shows message `rowID`'s `accessory` offered `width`, unless it shows it already.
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
#endif

// MARK: - TranscriptTableNativeAccessories

#if os(macOS)
  /// The visible row and its offscreen measurement choose the same control.
  enum TranscriptTableAccessoryRenderer: Hashable {
    case hosted, promptToggle, status, responding, fileAttachments, mentions, sessionOrigin,
      annotation

    init(_ accessory: TranscriptTableAccessory, style: TranscriptTableTextStyle, width _: CGFloat) {
      switch accessory {
      case .promptToggle:
        self = .promptToggle
      case .interrupted, .startupDelivery:
        self = .status
      case .responding, .preparing:
        self = .responding
      case .designSubject, .unsupported:
        self = .annotation
      case .origin, .collapsedOrigin:
        self = Self.usesFixedMetrics(style) ? .sessionOrigin : .hosted
      case .attachments:
        self = Self.usesFixedMetrics(style) ? .fileAttachments : .hosted
      case .mentions:
        self = Self.usesFixedMetrics(style) ? .mentions : .hosted
      }
    }

    private static func usesFixedMetrics(_ style: TranscriptTableTextStyle) -> Bool {
      style.usesNativeTableGrid && style.environment.values?.legibilityWeight != .bold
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

  /// Places a table accessory in a standalone message. Adaptive chips and cards keep their
  /// regular stack layout when the fixed AppKit metrics do not apply.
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
      self.rowID = rowID
      rtl = context.isRightToLeft
      super.init(frame: .zero)
      surface.onToggle = onToggle
      surface.sizeChanged = { [weak self] in self?.invalidateMeasurement() }
      addSubview(surface)
    }

    @available(*, unavailable)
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

  /// The borderless Show full prompt / Collapse prompt action inside a message bubble.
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
      target = self
      action = #selector(toggle)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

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
        setAccessibilityLabel(title)
        setAccessibilityIdentifier(collapses ? nil : "user-prompt-show-more")
      }
      idealSize = attributedTitle.accessorySize(width: width)
    }

    @objc private func toggle() { onToggle?() }
  }

  /// A read-only status with one VoiceOver label and a decorative SF Symbol.
  final class TranscriptTableStatusLabel: NSView, TranscriptTableAccessorySurface {
    private(set) var accessory: TranscriptTableAccessory?
    var onToggle: (@MainActor () -> Void)?
    var sizeChanged: (() -> Void)?
    private(set) var idealSize = CGSize.zero
    private let environment: TranscriptTableEnvironment
    private let glyph = NSImageView()
    let label = NSTextField(wrappingLabelWithString: "")
    private var symbol: TranscriptTableCaptionLabel?
    private var symbolWeight: NSFont.Weight?

    init(environment: TranscriptTableEnvironment) {
      self.environment = environment
      super.init(frame: .zero)
      label.textColor = .secondaryLabelColor
      label.isSelectable = false
      label.setAccessibilityElement(false)
      glyph.imageAlignment = .alignLeft
      glyph.contentTintColor = .secondaryLabelColor
      glyph.setAccessibilityElement(false)
      addSubview(glyph)
      addSubview(label)
      setAccessibilityElement(true)
      setAccessibilityRole(.staticText)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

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
      let face = font
      let weight: NSFont.Weight = values.legibilityWeight == .bold ? .semibold : .regular
      if self.accessory != accessory || label.font != face || symbolWeight != weight {
        label.font = face
        symbolWeight = weight
        symbol = TranscriptTableCaptionLabel(symbol: image, font: face, weight: weight)
        glyph.image = symbol?.image
      }
      self.accessory = accessory
      if label.stringValue != title { label.stringValue = title }
      setAccessibilityLabel(title)
      setAccessibilityIdentifier(identifier)
      place(width: max(0, width), font: face, rtl: values.layoutDirection == .rightToLeft)
    }

    private func place(width: CGFloat, font: NSFont, rtl: Bool) {
      guard let symbol else { return }
      let interrupted = accessory == .interrupted
      let imageWidth = symbol.imageFrame.width
      let column = interrupted ? TranscriptTurnStatusColumn.columnWidth : imageWidth
      let leading = min(max(0, width - 1), column + Theme.Spacing.small)
      let imageSpan = min(leading, imageWidth)
      label.alignment = rtl ? .right : .left
      let text = label.attributedStringValue.accessorySize(width: width - leading)
      let height: CGFloat
      if interrupted {
        height = max(text.height, symbol.imageFrame.height)
      } else {
        // The delivery symbol aligns with the first baseline, rounding its two sides separately.
        let line = ceil(font.ascender - font.descender + font.leading)
        let first = max(symbol.height, ceil(font.ascender) + ceil(font.leading - font.descender))
        height = ceil(first + text.height - line)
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

    override var isFlipped: Bool { true }
  }
#endif
