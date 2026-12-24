import OmnigentCoreFFI
import OmnigentPlatform

#if os(macOS) || os(iOS)
  import Foundation
  import Observation
#endif

#if os(macOS)
  import AppKit
#elseif os(iOS)
  import UIKit
#endif

#if os(macOS)
  typealias TranscriptNativeTextStyle = TranscriptTableTextStyle
#elseif os(iOS)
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

// MARK: - TranscriptWorkedContent

#if os(macOS) || os(iOS)
  /// An expanded mixed Worked fold shares the same tool members and disclosures as the chat.
  final class TranscriptWorkedContent: LoopingPlatformView {
    enum Step {
      case thought(Row)
      case summary(TranscriptTableRow)
      case tool(TranscriptToolMember)
      #if os(macOS)
        case disclosure(MacActivityDisclosureKind, Row)
        case retry(TranscriptTableRow)
        case marker(TranscriptTableRow)
      #endif

      init?(_ item: TranscriptItem) {
        if case .activity(let row) = item, row.activity?.kind == .reasoning {
          self = .thought(row)
          return
        }
        let row = TranscriptTableRow(
          .segment(.init(segment: .item(item), decorations: [:], duration: nil)))
        #if os(macOS)
          if let activity = row.activityRow, let kind = MacActivityDisclosureKind(activity) {
            self = .disclosure(kind, activity)
            return
          }
          if row.retryActivity != nil {
            self = .retry(row)
            return
          }
          if item.isActivityMarker {
            self = .marker(row)
            return
          }
        #endif
        if row.toolGroup != nil {
          self = .summary(row)
        } else if let tool = row.toolMember {
          self = .tool(tool)
        } else {
          return nil
        }
      }
    }

    private let style: TranscriptNativeTextStyle
    private let disclosures: TranscriptDisclosures
    #if os(macOS)
      private let rule = TranscriptTableRuleView()
      override var isFlipped: Bool { true }
    #else
      private let rule = UIView()
    #endif
    private var id: String?
    private var version = -1
    private var steps: [(id: String, step: Step)] = []
    private var views: [String: LoopingPlatformView] = [:]
    private var updating = false
    private(set) var height: CGFloat = 0
    var changed: (() -> Void)?

    init(style: TranscriptNativeTextStyle, disclosures: TranscriptDisclosures) {
      self.style = style
      self.disclosures = disclosures
      super.init(frame: .zero)
      #if os(macOS)
        rule.setAccessibilityElement(false)
      #else
        rule.isAccessibilityElement = false
        rule.backgroundColor = .separator
      #endif
      addSubview(rule)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    /// An unfamiliar item keeps the complete WorkedFoldItems renderer, with all its actions.
    func show(
      _ items: [TranscriptItem], id: String, version: Int, width: CGFloat, rightToLeft: Bool = false
    ) -> Bool {
      if self.id != id || self.version != version {
        let next = items.compactMap { item in Step(item).map { (item.id, $0) } }
        guard next.count == items.count else { return false }
        steps = next
        self.id = id
        self.version = version
      }
      updating = true
      defer { updating = false }
      let inset = min(width, Theme.Spacing.medium)
      let contentWidth = max(0, width - inset)
      var top: CGFloat = 0
      var remaining = views
      var ordered: [LoopingPlatformView] = []
      for (id, step) in steps {
        let prior = remaining.removeValue(forKey: id)
        let (view, height) = render(
          step, keeping: prior, version: version, width: contentWidth, rightToLeft: rightToLeft)
        if prior !== view {
          prior?.removeFromSuperview()
          addSubview(view)
          views[id] = view
        }
        if !ordered.isEmpty { top += Theme.Spacing.medium }
        ordered.append(view)
        view.frame = CGRect(x: rightToLeft ? 0 : inset, y: top, width: contentWidth, height: height)
        top += height
      }
      for (id, view) in remaining {
        view.removeFromSuperview()
        views.removeValue(forKey: id)
      }
      let line = min(1, width)
      rule.frame = CGRect(x: rightToLeft ? width - line : 0, y: 0, width: line, height: top)
      height = top
      #if os(macOS)
        setAccessibilityChildrenInNavigationOrder(ordered)
      #else
        accessibilityElements = ordered
      #endif
      return true
    }

    fileprivate func render(
      _ step: Step, keeping prior: LoopingPlatformView?, version: Int, width: CGFloat,
      rightToLeft: Bool
    ) -> (
      LoopingPlatformView, CGFloat
    ) {
      switch step {
      #if os(macOS)
        case .disclosure(let kind, let row):
          let view = disclosure(kind, row: row, keeping: prior, width: width)
          return (view, view.height)
        case .marker(let row):
          let view =
            prior as? MacActivityMarkerCell ?? MacActivityMarkerCell(style: style, grouped: true)
          view.idealSizeChanged = { [weak self] _ in self?.childResized() }
          view.show(row, version: version, width: width)
          return (view, view.idealHeight)
        case .retry(let row):
          let view = prior as? MacRetryCell ?? MacRetryCell(style: style, grouped: true)
          view.show(row, version: version, width: width)
          return (view, view.idealHeight)
      #endif
      case .thought(let row):
        #if os(macOS)
          let view = disclosure(.reasoning, row: row, keeping: prior, width: width)
        #else
          let view =
            prior as? MobileReasoningFold
            ?? MobileReasoningFold(style: style, disclosures: disclosures, showsLeadingRule: false)
          view.changed = { [weak self] in self?.childResized() }
          view.show(row, width: width, rightToLeft: rightToLeft)
        #endif
        return (view, view.height)
      case .summary(let row):
        let view =
          prior as? TranscriptToolSummaryCell
          ?? TranscriptToolSummaryCell(
            style: style, disclosures: disclosures, inWorkedFold: true)
        #if os(macOS)
          view.idealSizeChanged = { [weak self] _ in self?.childResized() }
        #else
          view.sizeChanged = { [weak self] _ in self?.childResized() }
        #endif
        view.show(row, version: version, width: width)
        return (view, view.idealHeight)
      case .tool(let member):
        let card = member.card(
          keeping: prior as? any TranscriptGroupCard, style: style, disclosures: disclosures
        ) { [weak self] in
          self?.childResized()
        }
        card.show(member, as: .init(id: member.id, version: version, width: width))
        return (card, card.memberHeight)
      }
    }

    #if os(macOS)
      private func disclosure(
        _ kind: MacActivityDisclosureKind, row: Row, keeping prior: NSView?, width: CGFloat
      ) -> any MacActivityDisclosure {
        let view = kind.make(keeping: prior, style: style, disclosures: disclosures)
        view.changed = { [weak self] in self?.childResized() }
        view.show(row, width: width)
        return view
      }
    #endif

    private func childResized() {
      if !updating { changed?() }
    }
  }
#endif

extension TranscriptTableEnvironment {
  static func styled(_ context: NativeViewContext, disclosures: TranscriptDisclosures)
    -> TranscriptNativeTextStyle
  {
    let environment = TranscriptTableEnvironment()
    environment.values = context
    #if os(macOS)
      let style = TranscriptNativeTextStyle(environment: environment)
    #else
      let style = TranscriptNativeTextStyle(environment: environment, disclosures: disclosures)
    #endif
    _ = style.refresh()
    return style
  }
}

/// Standalone and mixed groups use the same step controls as a fully native worked fold.
final class TranscriptInlineStep: NativeSlot {
  private let renderer: TranscriptWorkedContent
  private let step: TranscriptWorkedContent.Step
  private let rtl: Bool
  private var renderedWidth: CGFloat?

  init(_ step: TranscriptWorkedContent.Step, in context: NativeViewContext) {
    self.step = step
    let disclosures = context.transcriptDisclosures ?? TranscriptDisclosures()
    renderer = TranscriptWorkedContent(
      style: TranscriptTableEnvironment.styled(context, disclosures: disclosures),
      disclosures: disclosures)
    rtl = context.isRightToLeft
    super.init(frame: .zero)
    renderer.changed = { [weak self] in self?.invalidateMeasurement() }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    let width = limit.width ?? Theme.transcriptWidth
    let (view, height) = renderer.render(
      step, keeping: content, version: 1, width: width, rightToLeft: rtl)
    if content !== view { content = view }
    renderedWidth = width
    return CGSize(width: width, height: height)
  }

  override func arrange(in rect: CGRect) {
    // Fixed-size containers can place a step without asking for its preferred size.
    if renderedWidth != rect.width { _ = preferredSize(in: .init(width: rect.width)) }
    super.arrange(in: rect)
  }
}

// MARK: - TranscriptWorkingFooterView

#if os(macOS) || os(iOS)
  /// The bottom spacer and the live working line share a cell as the answer starts and stops.
  final class TranscriptWorkingFooterView: TranscriptTurnStatusView {
    private(set) var shown: TranscriptTableShown?
    var kind: TranscriptTableCellKind? { .native(.footer) }
    private(set) var idealHeight: CGFloat = 1
    private var working: TranscriptTableFooter.Working?
    private var clock: Timer?
    #if os(macOS)
      var idealSizeChanged: ((any TranscriptTableCell) -> Void)?
    #else
      var sizeChanged: ((any TranscriptCollectionRowView) -> Void)?
    #endif

    func show(_ row: TranscriptTableRow, version: Int, width: CGFloat) {
      guard case .footer(let footer) = row.content, footer.usesNativeWorkingLine else { return }
      shown = .init(id: row.id, version: version, width: width)
      working = footer.working
      if working == nil {
        showLine(nil, originX: 0, width: width)
        idealHeight = TranscriptTableFooterView.bottomPadding(
          isCLI: footer.isCLI, hasContent: false)
      } else {
        layoutWorkingLine()
      }
      updateClock()
    }

    private func layoutWorkingLine() {
      guard let working, let shown else { return }
      let column = style.metrics(width: shown.width)
      showLine(
        .working(TurnElapsed.label(since: working.startedAt, now: Date())),
        originX: column.columnX, width: column.columnWidth)
      let padding = TranscriptTableFooterView.bottomPadding(
        isCLI: false, hasContent: true, hasHinge: style.environment.values?.hasDeviceHinge ?? false)
      idealHeight = lineHeight + padding
    }

    override func lineHeightChanged() {
      let previous = idealHeight
      layoutWorkingLine()
      if idealHeight != previous {
        #if os(macOS)
          idealSizeChanged?(self)
        #else
          sizeChanged?(self)
        #endif
      }
    }

    private func updateClock() {
      guard isAttached, working?.startedAt != nil else {
        clock?.invalidate()
        clock = nil
        return
      }
      guard clock == nil else { return }
      let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
        MainActor.assumeIsolated { self?.lineHeightChanged() }
      }
      timer.tolerance = 0.1
      RunLoop.main.add(timer, forMode: .common)
      clock = timer
    }

    override func attachmentChanged() {
      super.attachmentChanged()
      if isAttached { lineHeightChanged() }
      updateClock()
    }
  }
#endif

#if os(macOS)
  extension TranscriptWorkingFooterView: TranscriptTableCell {
    func settle() {}
  }
#elseif os(iOS)
  extension TranscriptWorkingFooterView: TranscriptCollectionRowView {
    var rowView: UIView { self }
    func idealHeight(at width: CGFloat) -> CGFloat { idealHeight }
    func didLeaveScreen() {}
  }
#endif
