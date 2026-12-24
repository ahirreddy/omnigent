#if os(macOS)
  import AppKit
  import OmnigentCoreFFI
  import OmnigentPlatform

  /// The reusable AppKit face for a session in the sidebar table.
  final class MacSidebarSessionFace: NSView {
    var editing = MacSidebarSessionEditing()
    let labels = MacSessionRowTextView(frame: .zero)
    private(set) var family = MacSidebarFamilyGutter()
    var hasNestTarget = false
    var dropTarget: NSColor? {
      didSet { if dropTarget != oldValue { needsDisplay = true } }
    }
    private let harness = NSImageView()
    private let marker = NSImageView()
    private(set) var sharingMark: NSImageView?
    private(set) var activity: MacSidebarSessionActivity?
    private let age = NSTextField(labelWithString: "")
    private var height = Theme.Control.sidebarRow
    var projectBox: SidebarBoxPart? {
      didSet { if projectBox != oldValue { needsDisplay = true } }
    }
    private var display: Display?
    private var updatedAt: Int64?
    private var referenceDate: Date?
    private var sessionMenu: SessionRowMenu?
    private(set) var controls: MacSidebarSessionControls?
    private var highlight: MacSidebarRowHighlight?
    private var hasAge = false
    private var markKey: AgentHarnessImageKey?
    private var tail: Tail?
    private var tailColor: NSColor?

    override init(frame: NSRect) {
      super.init(frame: frame)
      for child in [harness, labels, marker, age] as [NSView] {
        child.setAccessibilityElement(false)
        addSubview(child)
      }
      age.textColor = .secondaryLabelColor
      age.alignment = .center
      marker.contentTintColor = .secondaryLabelColor
      marker.imageScaling = .scaleProportionallyDown
      setAccessibilityElement(true)
      setAccessibilityRole(.group)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var isFlipped: Bool { true }
    override var intrinsicContentSize: NSSize {
      NSSize(width: NSView.noIntrinsicMetric, height: height)
    }

    func show(_ row: SessionRow, in environment: NativeViewContext) {
      editing.update(row, in: self)
      sessionMenu = row.menu
      family.show(row, in: self, environment: environment)
      family.disclosure?.willToggle = willReadActions
      let session = row.session
      let appearance = row.activityMarker.map {
        MacSidebarSessionActivity.Appearance($0, in: environment)
      }
      let next = Display(
        sessionID: session.id, title: session.title, attention: session.attention,
        failure: session.failureMessage, archived: session.isArchived, pinned: session.isPinned,
        muted: session.isMuted, representative: session.family?.representativeID,
        info: row.info, isUnread: row.isUnread, requests: row.attention, details: row.details,
        projectName: row.project?.name, projectIcon: row.project?.icon, family: row.familyDetail,
        harness: row.harnessIcon, dark: environment.colorScheme == .dark,
        scale: environment.displayScale, contrast: environment.colorSchemeContrast,
        direction: environment.layoutDirection, size: environment.dynamicTypeSize,
        bold: environment.legibilityWeight == .bold,
        unread: Theme.unread.resolve(in: environment), appearance: appearance)
      guard next != display else {
        if updatedAt != row.session.updatedAt || referenceDate != row.now { updateAge(row) }
        return
      }
      updateLabels(row, display: next, in: environment)
      updateHarness(row, in: environment)
      if let status = row.activityMarker, let appearance {
        let mark = activity ?? MacSidebarSessionActivity(frame: .zero)
        if activity == nil {
          activity = mark
          addSubview(mark)
        }
        mark.show(status, appearance: appearance, help: row.help(for: status))
        marker.isHidden = true
        age.isHidden = true
        hasAge = false
        tail = nil
      } else {
        activity?.removeFromSuperview()
        activity = nil
        updateTail(row, in: environment)
      }
      setAccessibilityIdentifier("session-row-\(row.session.id)")
      updateAge(row)
      needsLayout = true
    }

    var creatorTitle: String?
    var willReadActions: (() -> Void)?
    var selectSession: (() -> Bool)?

    override func accessibilityPerformPress() -> Bool {
      willReadActions?()
      guard editing.field == nil else { return false }
      return selectSession?() ?? false
    }

    // AppKit declares the collection optional.
    // swiftlint:disable:next discouraged_optional_collection
    override func accessibilityCustomActions() -> [NSAccessibilityCustomAction]? {
      willReadActions?()
      guard let menu = sessionMenu else { return nil }
      return menu.accessibleActions.filter(\.enabled).map { action in
        let title = action.title
        let id = menu.session.id
        return NSAccessibilityCustomAction(name: title) { [weak self] in
          MainActor.assumeIsolated {
            self?.willReadActions?()
            guard let menu = self?.sessionMenu, menu.session.id == id,
              let current = menu.accessibleActions.first(where: { $0.title == title && $0.enabled })
            else { return false }
            current.perform()
            return true
          }
        }
      }
    }

    private func updateHarness(_ row: SessionRow, in environment: NativeViewContext) {
      let style = row.harnessIcon.resolved(
        isActive: SessionRow.isActive(row.session, info: row.info))
      harness.isHidden = style == .hidden
      guard !harness.isHidden else {
        markKey = nil
        return
      }
      let key = AgentHarnessImageKey(
        identifier: row.info.harness, style: style, scheme: environment.colorScheme,
        scale: environment.displayScale)
      guard key != markKey else { return }
      markKey = key
      harness.image = key.image()
    }

    private func updateTail(_ row: SessionRow, in environment: NativeViewContext) {
      let next = Tail(row.quietIndicator)
      let color: NSColor? =
        switch row.quietIndicator {
        case .unread: Theme.unread.resolve(in: environment)
        case .disconnected where row.info.isSandboxOff:
          SidebarMarker.sandboxOff.disconnectedTint(contrast: environment.colorSchemeContrast)
        default: nil
        }
      guard next != tail || tailColor != color else { return }
      tail = next
      tailColor = color
      hasAge = next == .time
      age.isHidden = !hasAge
      switch next {
      case .time, .none: marker.isHidden = true
      case .unread, .symbol:
        let symbol = if case .symbol(let name) = next { name } else { "circle.fill" }
        marker.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        marker.contentTintColor = color ?? .secondaryLabelColor
        marker.isHidden = false
      }
    }

    override func viewDidChangeEffectiveAppearance() {
      super.viewDidChangeEffectiveAppearance()
      if projectBox != nil { needsDisplay = true }
    }

    override func draw(_ dirtyRect: NSRect) {
      super.draw(dirtyRect)
      if let projectBox, let context = NSGraphicsContext.current?.cgContext {
        projectBox.draw(in: bounds, context: context)
      }
      let mirrored =
        userInterfaceLayoutDirection == .rightToLeft ? NSGraphicsContext.current?.cgContext : nil
      mirrored?.saveGState()
      mirrored?.translateBy(x: bounds.width, y: 0)
      mirrored?.scaleBy(x: -1, y: 1)
      highlight?.draw(in: bounds, box: projectBox, indent: family.indent)
      let turn =
        harness.isHidden ? labels.frame.minY + labels.firstLineHeight / 2 : bounds.midY
      family.draw(in: bounds, inset: SidebarBoxMetrics.contentInset, turn: turn)
      mirrored?.restoreGState()
      if let dropTarget {
        let outline = NSBezierPath(
          roundedRect: bounds.insetBy(dx: 0.75, dy: 0.75),
          xRadius: Theme.Radius.small, yRadius: Theme.Radius.small)
        outline.lineWidth = 1.5
        if hasNestTarget {
          dropTarget.withAlphaComponent(0.12).setFill()
          outline.fill()
        }
        dropTarget.setStroke()
        outline.stroke()
      }
    }

    override func layout() {
      super.layout()
      let inset = SidebarBoxMetrics.contentInset
      let rtl = userInterfaceLayoutDirection == .rightToLeft
      func slot(_ leading: CGFloat, _ width: CGFloat, _ height: CGFloat) -> CGRect {
        CGRect(
          x: rtl ? bounds.maxX - leading - width : leading,
          y: bounds.midY - height / 2, width: width, height: height)
      }
      family.layout(in: bounds, inset: inset)
      var leading = editing.placeCheck(
        at: inset + family.indent + SessionFamilyMetrics.lead, in: bounds, rtl: rtl)
      let end = max(leading, bounds.maxX - inset)
      if !harness.isHidden {
        let width = SessionFamilyMetrics.markWidth
        harness.frame = slot(leading, width, width)
        leading += width + Theme.Spacing.small
      }
      var trailing = end
      if let controls, !controls.isHidden {
        let width = min(controls.width, max(0, end - leading))
        trailing -= width
        controls.frame = slot(trailing, width, bounds.height)
      } else if let activity {
        let size = activity.idealSize
        let width = min(size.width, max(0, end - leading))
        trailing -= width
        activity.frame = slot(trailing, width, size.height)
      } else if hasAge {
        let size = age.intrinsicContentSize
        let width = max(Theme.Control.icon, ceil(size.width))
        trailing -= width
        age.frame = slot(trailing, width, size.height)
      } else if !marker.isHidden {
        let width = Theme.Control.icon
        trailing -= width
        marker.frame = MacSidebarSessionActivity.symbolFrame(
          in: slot(trailing, width, width), unread: tail == .unread)
      }
      if let sharingMark, !sharingMark.isHidden {
        if trailing < end { trailing -= Theme.Spacing.extraSmall }
        let size = min(
          NSFont.preferredFont(forTextStyle: .caption2).pointSize, max(0, trailing - leading))
        trailing -= size
        sharingMark.frame = slot(trailing, size, size)
      }
      labels.frame = slot(leading, max(0, trailing - leading - 4), labels.idealHeight)
      editing.placeField(in: labels)
    }
  }

  extension MacSidebarSessionFace {
    private enum Tail: Equatable {
      case symbol(String)
      case unread, time, none

      init(_ indicator: SessionQuietIndicator) {
        self =
          switch indicator {
          case .disconnected: .symbol(SidebarMarker.disconnectedSymbol)
          case .unread: .unread
          case .draft: .symbol("pencil")
          case .muted: .symbol("bell.slash")
          case .age: .time
          case .none: .none
          }
      }
    }

    private func updateLabels(
      _ row: SessionRow, display next: Display, in environment: NativeViewContext
    ) {
      if display?.size != next.size || display?.bold != next.bold {
        let font = environment.font(.caption1)
        age.font = .monospacedDigitSystemFont(
          ofSize: font.pointSize, weight: next.bold ? .semibold : .regular)
      }
      display = next
      showSharingMark(row.info.isShared)
      labels.show(row.nativeText(row.visibleDetails), environment: environment)
      userInterfaceLayoutDirection = next.direction == .rightToLeft ? .rightToLeft : .leftToRight
      let nextHeight = max(Theme.Control.sidebarRow, labels.idealHeight)
      if height != nextHeight {
        height = nextHeight
        invalidateIntrinsicContentSize()
      }
    }

    /// Only the row's labels, marks and help affect this face. Its timestamp ticks separately.
    private struct Display: Equatable {
      let sessionID: String
      let title: String
      let attention: SessionAttentionState
      let failure: String?
      let archived: Bool
      let pinned: Bool
      let muted: Bool
      let representative: String?
      let info: SessionRowInfo
      let isUnread: Bool
      let requests: Int
      let details: Set<SessionRowDetail>
      let projectName: String?
      let projectIcon: String?
      let family: String?
      let harness: HarnessIconStyle
      let dark: Bool
      let scale: CGFloat
      let contrast: InterfaceContrast
      let direction: InterfaceDirection
      let size: InterfaceTextSize
      let bold: Bool
      let unread: NativeColor
      let appearance: MacSidebarSessionActivity.Appearance?
    }

    func updateAge(_ row: SessionRow) {
      updatedAt = row.session.updatedAt
      referenceDate = row.now
      let now = row.now ?? Date()
      if hasAge {
        let next = RelativeTime.short(row.session.updatedDate, now: now)
        if age.stringValue != next {
          age.stringValue = next
          needsLayout = true
        }
      }
      let help = SessionRowTooltip.text(
        row.session, info: row.info, now: now, family: row.familyDetail, creatorTitle: creatorTitle)
      if toolTip != help { toolTip = help }
      let label = row.accessibilityText(for: row.visibleDetails)
      if accessibilityLabel() != label { setAccessibilityLabel(label) }
    }

    private func showSharingMark(_ shared: Bool) {
      if shared, sharingMark == nil {
        let icon = NSImageView()
        icon.image = NSImage(systemSymbolName: "person.2", accessibilityDescription: nil)
        icon.contentTintColor = .secondaryLabelColor
        icon.imageScaling = .scaleProportionallyDown
        icon.setAccessibilityElement(false)
        addSubview(icon)
        sharingMark = icon
      }
      sharingMark?.isHidden = !shared
    }

    func updateInteraction(
      selected: Bool, hovered: Bool, quickActions: Bool, in environment: NativeViewContext
    ) {
      let selected = editing.isSelecting ? editing.checked : selected
      let paint = MacSidebarRowHighlight(selected: selected, hovered: hovered, in: environment)
      if paint != highlight {
        highlight = paint
        setAccessibilitySelected(selected)
        needsDisplay = true
      }
      let showsControls = editing.showsControls && hovered && sessionMenu?.showsHoverActions == true
      if showsControls, let sessionMenu {
        let view = controls ?? MacSidebarSessionControls(frame: .zero)
        if controls == nil {
          controls = view
          addSubview(view)
        }
        let wasHidden = view.isHidden
        let oldWidth = view.width
        view.show(sessionMenu, quickActions: quickActions, in: environment)
        if wasHidden { view.isHidden = false }
        if wasHidden || oldWidth != view.width || view.frame.isEmpty { needsLayout = true }
      } else if let controls, !controls.isHidden {
        controls.isHidden = true
        needsLayout = true
      }
      sharingMark?.isHidden = showsControls || display?.info.isShared != true
      activity?.isHidden = showsControls
      age.isHidden = showsControls || !hasAge
      switch tail {
      case .some(.unread), .some(.symbol): marker.isHidden = showsControls
      default: marker.isHidden = true
      }
    }
  }

  // MARK: - MacSessionRowText

  /// Draws up to three single-line labels, reusing their measurements while the sidebar resizes.
  final class MacSessionRowTextView: NSView {
    private static let titleFont = NSFont.preferredFont(forTextStyle: .callout)
    private static let unreadFont = NSFont.systemFont(
      ofSize: titleFont.pointSize, weight: .semibold)
    private static let captionFont = NSFont.preferredFont(forTextStyle: .caption1)
    private static let rightAligned: NSParagraphStyle = {
      let paragraph = NSMutableParagraphStyle()
      paragraph.lineBreakMode = .byTruncatingTail
      paragraph.alignment = .right
      return paragraph
    }()
    private static let truncating: NSParagraphStyle = {
      let paragraph = NSMutableParagraphStyle()
      paragraph.lineBreakMode = .byTruncatingTail
      paragraph.alignment = .natural
      return paragraph
    }()

    static let titleHeight = lineHeight(titleFont)
    var isEditingTitle = false {
      didSet { if isEditingTitle != oldValue { needsDisplay = true } }
    }
    private var content: SessionRowLabels?
    private var style: Style?
    private(set) var currentTitleFont = MacSessionRowTextView.titleFont
    var firstLineHeight: CGFloat { lines.first?.height ?? Self.titleHeight }
    private struct Style: Equatable {
      var size: InterfaceTextSize
      var bold: Bool
      var rtl: Bool
    }
    private var lines: [Line] = []
    private(set) var idealHeight: CGFloat = 0
    // The table assigns the width. Only measure glyphs for callers asking for a natural width.
    var idealSize: CGSize {
      let width = lines.reduce(CGFloat.zero) { max($0, ceil($1.inset + $1.text.size().width)) }
      return CGSize(width: width, height: idealHeight)
    }
    @objc var drawnText: String { lines.map(\.text.string).joined(separator: "\n") }

    private struct Line {
      var text: NSAttributedString
      var symbol: NSImage?
      var height: CGFloat
      var inset: CGFloat { symbol.map { $0.size.width + Theme.Spacing.tiny } ?? 0 }
    }

    private struct Symbol: Hashable {
      let name: String
      let size: CGFloat
      let color: NSColor
    }
    private static var symbols = BoundedCache<Symbol, NSImage?>(limit: 32)

    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func show(
      _ next: SessionRowLabels, environment: NativeViewContext = NativeViewContext()
    ) {
      let nextStyle = Style(
        size: environment.dynamicTypeSize, bold: environment.legibilityWeight == .bold,
        rtl: environment.layoutDirection == .rightToLeft)
      guard next != content || nextStyle != style else { return }
      content = next
      style = nextStyle
      userInterfaceLayoutDirection = nextStyle.rtl ? .rightToLeft : .leftToRight
      let captionFont: NSFont
      if nextStyle.size == .large && !nextStyle.bold {
        currentTitleFont = next.unread ? Self.unreadFont : Self.titleFont
        captionFont = Self.captionFont
      } else {
        let font = environment.font(
          .callout, weight: next.unread || nextStyle.bold ? .semibold : .regular)
        currentTitleFont = font
        captionFont =
          environment.font(.caption1, weight: nextStyle.bold ? .semibold : .regular)
      }
      let title = line(
        .init(text: next.title), font: currentTitleFont,
        color: next.muted ? .secondaryLabelColor : .labelColor)
      lines = [title]
      for caption in [next.goal, next.metadata].compactMap({ $0 }) {
        lines.append(line(caption, font: captionFont, color: .secondaryLabelColor))
      }
      idealHeight = lines.reduce(CGFloat(lines.count - 1)) { $0 + $1.height }
      needsDisplay = true
    }

    private static func lineHeight(_ font: NSFont) -> CGFloat {
      ceil(font.ascender - font.descender + font.leading)
    }

    private func line(_ caption: SessionRowLabels.Caption, font: NSFont, color: NSColor) -> Line {
      let paragraph = style?.rtl == true ? Self.rightAligned : Self.truncating
      let text = NSAttributedString(
        string: caption.text,
        attributes: [.font: font, .foregroundColor: color, .paragraphStyle: paragraph])
      let image = caption.symbol.flatMap { name in
        Self.symbols.value(for: Symbol(name: name, size: font.pointSize, color: color)) {
          NSImage(systemSymbolName: name, accessibilityDescription: nil)?
            .withSymbolConfiguration(
              NSImage.SymbolConfiguration(pointSize: font.pointSize, weight: .regular)
                .applying(.init(paletteColors: [color])))
        }
      }
      return Line(text: text, symbol: image, height: Self.lineHeight(font))
    }

    override func draw(_ dirtyRect: NSRect) {
      var top: CGFloat = 0
      let rightToLeft = userInterfaceLayoutDirection == .rightToLeft
      for (index, line) in lines.enumerated() {
        if index == 0 && isEditingTitle {
          top += line.height + 1
          continue
        }
        var frame = CGRect(x: 0, y: top, width: bounds.width, height: line.height)
        if let image = line.symbol {
          let size = image.size
          let leading = rightToLeft ? bounds.maxX - size.width : bounds.minX
          let icon = CGRect(
            x: leading, y: frame.midY - size.height / 2, width: size.width, height: size.height)
          image.draw(
            in: icon, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true,
            hints: nil)
          let inset = line.inset
          if !rightToLeft { frame.origin.x += inset }
          frame.size.width = max(0, frame.width - inset)
        }
        line.text.draw(with: frame, options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
        top += line.height + 1
      }
    }

    override func viewDidChangeEffectiveAppearance() {
      super.viewDidChangeEffectiveAppearance()
      needsDisplay = true
    }
  }
#endif
