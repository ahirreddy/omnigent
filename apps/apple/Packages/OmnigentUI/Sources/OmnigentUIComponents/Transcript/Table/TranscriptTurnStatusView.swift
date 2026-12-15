import Observation
import OmnigentPlatform

#if os(macOS)
  import AppKit
  typealias TranscriptNativeTextStyle = TranscriptTableTextStyle
#elseif os(iOS)
  import UIKit
  typealias TranscriptNativeTextStyle = TranscriptCollectionTextStyle
#endif

#if os(macOS) || os(iOS)
  /// The glyph leads a fixed column while the caption takes the remaining proposed width.
  struct TranscriptTurnStatusColumn {
    static let columnWidth: CGFloat = 26
    let glyphX: CGFloat
    let glyphWidth: CGFloat
    let captionX: CGFloat
    let captionWidth: CGFloat

    init(originX: CGFloat, width: CGFloat, glyphWidth: CGFloat, rightToLeft: Bool) {
      let width = max(0, width)
      let column = min(width, Self.columnWidth)
      let gap = min(Theme.Spacing.small, width - column)
      self.glyphWidth = min(glyphWidth, column)
      glyphX = originX + (rightToLeft ? width - self.glyphWidth : 0)
      captionX = originX + (rightToLeft ? 0 : column + gap)
      captionWidth = width - column - gap
    }
  }

  /// The native callout and animated glyph shared by the working footer and a streaming reply.
  class TranscriptTurnStatusView: LoopingPlatformView {
    enum Content: Equatable {
      case working(String)
      case preparing
      case responding

      var showsElapsedTime: Bool {
        if case .working = self { return true }
        return false
      }
    }

    let style: TranscriptNativeTextStyle
    private(set) var lineHeight: CGFloat = 0
    private let indicator = LoopingLayerHost()
    private var content: Content?
    private var originX: CGFloat = 0
    private var width: CGFloat = 0
    private var serial = -1
    private var observing = false
    #if os(macOS)
      private let caption = NSTextField(wrappingLabelWithString: "")
      override var isFlipped: Bool { true }
    #else
      private let caption = UILabel()
    #endif

    init(style: TranscriptNativeTextStyle) {
      self.style = style
      super.init(frame: .zero)
      #if os(macOS)
        setAccessibilityRole(.staticText)
        setAccessibilityElement(false)
        caption.textColor = .secondaryLabelColor
        caption.setAccessibilityElement(false)
        indicator.setAccessibilityElement(false)
      #else
        accessibilityTraits = .staticText
        caption.numberOfLines = 0
        caption.textColor = .secondaryLabel
        caption.isAccessibilityElement = false
        indicator.isAccessibilityElement = false
      #endif
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func showLine(_ next: Content?, originX: CGFloat, width: CGFloat) {
      guard
        next != content || self.originX != originX || self.width != width || serial != style.serial
      else {
        return
      }
      let wasVisible = content != nil
      content = next
      self.originX = originX
      self.width = max(0, width)
      serial = style.serial
      guard next != nil else {
        caption.removeFromSuperview()
        indicator.removeFromSuperview()
        lineHeight = 0
        setAccessibleTitle(nil, identifier: nil)
        return
      }
      if !wasVisible {
        addSubview(caption)
        addSubview(indicator)
      }
      refreshAppearance()
    }

    private func refreshAppearance() {
      guard let content else { return }
      let values: NativeViewContext?
      if isAttached && !observing {
        observing = true
        values = withObservationTracking {
          style.environment.values
        } onChange: { [weak self] in
          Task { @MainActor in
            guard let self else { return }
            self.observing = false
            if self.isAttached { self.refreshLineHeight() }
          }
        }
      } else {
        values = style.environment.values
      }
      guard let values else { return }
      configure(content, in: values)
    }

    private func configure(_ content: Content, in values: NativeViewContext) {
      let title: String
      let glyph: CGSize
      let shape: LoopingShape
      let motion: LoopingMotion
      let color: ThemeColor
      let minimumHeight: CGFloat
      let identifier: String?
      switch content {
      case .working(let elapsed):
        title = elapsed
        glyph = TypingIndicator.size
        shape = TypingIndicator.shape
        motion = TypingIndicator.motion
        color = .secondary
        minimumHeight = Theme.Control.target
        identifier = WorkingIndicator.identifier
      case .preparing, .responding:
        let preparing = content == .preparing
        var resource = preparing ? RespondingLabel.preparingTitle : RespondingLabel.title
        resource.locale = values.locale
        title = String(localized: resource)
        glyph = preparing ? TypingIndicator.size : LiveIndicator.size
        shape = preparing ? TypingIndicator.shape : LiveIndicator.shape
        motion = preparing ? TypingIndicator.motion : LiveIndicator.motion
        color = preparing ? .secondary : Theme.running
        minimumHeight = glyph.height
        identifier = nil
      }
      indicator.configure(
        shape: shape, motion: motion, colors: LoopingColors(color, for: shape, in: values),
        isAnimating: !values.accessibilityReduceMotion && values.appearsActive
          && values.windowIsActive)
      setAccessibleTitle(title, identifier: identifier)

      layoutLine(
        title: title, glyph: glyph, minimumHeight: minimumHeight, content: content, in: values)
    }

    private func layoutLine(
      title: String, glyph: CGSize, minimumHeight: CGFloat, content: Content,
      in values: NativeViewContext
    ) {
      let rtl = values.layoutDirection == .rightToLeft
      let column = TranscriptTurnStatusColumn(
        originX: originX, width: width, glyphWidth: glyph.width, rightToLeft: rtl)
      let available = column.captionWidth
      let proposal = CGSize(width: max(1, available), height: .greatestFiniteMagnitude)
      #if os(macOS)
        let callout = values.font(.callout)
        let font =
          content.showsElapsedTime
          ? NSFont.monospacedDigitSystemFont(
            ofSize: callout.pointSize,
            weight: values.legibilityWeight == .bold ? .semibold : .regular)
          : callout
        caption.font = font
        if caption.stringValue != title { caption.stringValue = title }
        caption.alignment = rtl ? .right : .left
        let inset = TranscriptTableFoldButton.labelInset
        let bounds = CGRect(x: 0, y: 0, width: proposal.width + 2 * inset, height: proposal.height)
        let measured =
          available > 0
          ? caption.cell?.cellSize(forBounds: bounds).height ?? caption.intrinsicContentSize.height
          : caption.intrinsicContentSize.height
      #else
        let traits = UITraitCollection(
          preferredContentSizeCategory: values.dynamicTypeSize.category)
        let size = UIFont.preferredFont(forTextStyle: .callout, compatibleWith: traits).pointSize
        let weight: UIFont.Weight = values.legibilityWeight == .bold ? .semibold : .regular
        caption.font =
          content.showsElapsedTime
          ? .monospacedDigitSystemFont(ofSize: size, weight: weight)
          : .systemFont(ofSize: size, weight: weight)
        if caption.text != title { caption.text = title }
        caption.textAlignment = rtl ? .right : .left
        let inset: CGFloat = 0
        let measured =
          available > 0 ? caption.sizeThatFits(proposal).height : caption.font.lineHeight
      #endif
      let captionHeight = ceil(measured)
      lineHeight = max(minimumHeight, captionHeight)
      indicator.frame = CGRect(
        x: column.glyphX, y: floor((lineHeight - glyph.height) / 2),
        width: column.glyphWidth, height: glyph.height)
      indicator.isHidden = column.glyphWidth < glyph.width
      caption.isHidden = available == 0
      caption.frame = CGRect(
        x: column.captionX - inset, y: floor((lineHeight - captionHeight) / 2),
        width: available + 2 * inset, height: captionHeight)
    }

    private func setAccessibleTitle(_ title: String?, identifier: String?) {
      #if os(macOS)
        setAccessibilityElement(title != nil)
        setAccessibilityLabel(title ?? "")
        setAccessibilityIdentifier(identifier ?? "")
      #else
        isAccessibilityElement = title != nil
        accessibilityLabel = title
        accessibilityIdentifier = identifier
      #endif
    }

    var isAttached: Bool {
      #if os(macOS)
        unsafe window != nil
      #else
        window != nil
      #endif
    }

    private func refreshLineHeight() {
      let previous = lineHeight
      refreshAppearance()
      if lineHeight != previous { lineHeightChanged() }
    }

    func lineHeightChanged() {}

    func attachmentChanged() {
      if isAttached { refreshLineHeight() }
    }

    #if os(macOS)
      override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        attachmentChanged()
      }
    #else
      override func didMoveToWindow() {
        super.didMoveToWindow()
        attachmentChanged()
      }
    #endif
  }

  final class TranscriptRespondingView: TranscriptTurnStatusView {
    var sizeChanged: (() -> Void)?
    private(set) var offeredWidth: CGFloat = 0
    private(set) var accessory: TranscriptTableAccessory?

    func show(width: CGFloat, preparing: Bool) {
      offeredWidth = width
      accessory = preparing ? .preparing : .responding
      showLine(preparing ? .preparing : .responding, originX: 0, width: width)
    }

    override func lineHeightChanged() { sizeChanged?() }

    #if os(macOS)
      var onToggle: (@MainActor () -> Void)?
    #endif
  }
#endif

#if os(macOS)
  extension TranscriptRespondingView: TranscriptTableAccessorySurface {
    var idealSize: CGSize { CGSize(width: offeredWidth, height: lineHeight) }

    func show(_ accessory: TranscriptTableAccessory, rowID: String, width: CGFloat) {
      show(width: width, preparing: accessory == .preparing)
    }
  }
#endif
