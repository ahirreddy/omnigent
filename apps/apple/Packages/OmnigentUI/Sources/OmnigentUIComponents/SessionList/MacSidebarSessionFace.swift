#if os(macOS)
  import AppKit
  import SwiftUI

  /// The reusable AppKit face for a standalone session.
  final class MacSidebarSessionFace: NSView {
    private static var marks: [String: NSImage] = [:]
    let labels = MacSessionRowTextView(frame: .zero)
    private let harness = NSImageView()
    private let marker = NSImageView()
    private(set) var activity: MacSidebarSessionActivity?
    private let age = NSTextField(labelWithString: "")
    private var height = Theme.Control.sidebarRow
    var projectBox: SidebarBoxPart? {
      didSet { if projectBox != oldValue { needsDisplay = true } }
    }
    private struct Display: Equatable {
      var content: SidebarRowContent
      var details: Set<SessionRowDetail>
      var project: SessionProject?
      var family: String?
      var now: Date?
      var harness: HarnessIconStyle
      var dark: Bool
      var scale: CGFloat
      var unread: Color
      var appearance: MacSidebarSessionActivity.Appearance?
    }
    private var display: Display?
    private var sessionMenu: SessionRowMenu?
    private(set) var controls: MacSidebarSessionControls?
    private var highlight: MacSidebarRowHighlight?
    private var hasAge = false
    private var markKey: String?
    private var tail: Tail?
    private var unreadColor: NSColor?
    private enum Tail: Equatable {
      case symbol(String)
      case unread, time, none
    }

    override init(frame: NSRect) {
      super.init(frame: frame)
      for child in [harness, labels, marker, age] as [NSView] {
        child.setAccessibilityElement(false)
        addSubview(child)
      }
      age.font = .monospacedDigitSystemFont(
        ofSize: NSFont.preferredFont(forTextStyle: .caption1).pointSize, weight: .regular)
      age.textColor = .secondaryLabelColor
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

    func supports(_ row: SessionRow, in environment: EnvironmentValues) -> Bool {
      guard case .standalone = row.family, row.inlineRename == nil, !row.isSelecting,
        !row.info.isShared,
        environment.layoutDirection == .leftToRight, environment.dynamicTypeSize == .large,
        environment.legibilityWeight != .bold, !environment.accessibilityVoiceOverEnabled
      else { return false }
      return true
    }

    func show(_ row: SessionRow, in environment: EnvironmentValues) {
      sessionMenu = row.menu
      let appearance = row.activityMarker.map {
        MacSidebarSessionActivity.Appearance($0, in: environment)
      }
      let next = Display(
        content: SidebarRowContent(
          session: row.session, info: row.info, isUnread: row.isUnread, requests: row.attention),
        details: row.details, project: row.project, family: row.familyDetail, now: row.now,
        harness: row.harnessIcon, dark: environment.colorScheme == .dark,
        scale: environment.displayScale,
        unread: Theme.unread.resolve(in: environment), appearance: appearance)
      guard next != display else { return }
      display = next
      labels.show(row.nativeText(row.visibleDetails))
      let nextHeight = max(Theme.Control.sidebarRow, labels.idealSize.height)
      if height != nextHeight {
        height = nextHeight
        invalidateIntrinsicContentSize()
      }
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

    func updateAge(_ row: SessionRow) {
      let now = row.now ?? Date()
      if hasAge {
        let next = RelativeTime.short(row.session.updatedDate, now: now)
        if age.stringValue != next {
          age.stringValue = next
          needsLayout = true
        }
      }
      let help = SessionRowTooltip.text(
        row.session, info: row.info, now: now, family: row.familyDetail)
      if toolTip != help { toolTip = help }
      let label = row.accessibilityText(for: row.visibleDetails)
      if accessibilityLabel() != label { setAccessibilityLabel(label) }
    }

    // AppKit declares the collection optional.
    // swiftlint:disable:next discouraged_optional_collection
    override func accessibilityCustomActions() -> [NSAccessibilityCustomAction]? {
      sessionMenu?.accessibleActions.filter(\.enabled).map { action in
        NSAccessibilityCustomAction(name: action.title) {
          MainActor.assumeIsolated { action.perform() }
          return true
        }
      }
    }

    private func updateHarness(_ row: SessionRow, in environment: EnvironmentValues) {
      let style = row.harnessIcon.resolved(
        isActive: SessionRow.isActive(row.session, info: row.info))
      harness.isHidden = style == .hidden
      guard !harness.isHidden else {
        markKey = nil
        return
      }
      let key =
        "\(style.rawValue):\(environment.colorScheme == .dark):\(environment.displayScale):\(row.info.harness ?? "")"
      guard key != markKey else { return }
      markKey = key
      if let image = Self.marks[key] {
        harness.image = image
      } else {
        let renderer = ImageRenderer(
          content: HarnessIcon(harness: row.info.harness, style: style)
            .environment(\.colorScheme, environment.colorScheme))
        renderer.scale = environment.displayScale
        harness.image = renderer.nsImage
        if Self.marks.count >= 64 { Self.marks.removeAll(keepingCapacity: true) }
        Self.marks[key] = harness.image
      }
    }

    private func updateTail(_ row: SessionRow, in environment: EnvironmentValues) {
      let next: Tail =
        switch row.quietIndicator {
        case .disconnected: .symbol("bolt.horizontal.circle")
        case .unread: .unread
        case .draft: .symbol("pencil")
        case .muted: .symbol("bell.slash")
        case .age: .time
        case .none: .none
        }
      let color: NSColor? = next == .unread ? NSColor(Theme.unread.resolve(in: environment)) : nil
      guard next != tail || unreadColor != color else { return }
      tail = next
      unreadColor = color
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
      defer { highlight?.draw(in: bounds, box: projectBox) }
      guard let part = projectBox, let context = NSGraphicsContext.current?.cgContext else {
        return
      }
      let inset = Theme.Spacing.medium + SidebarBoxMetrics.inset
      let top = part.opens ? SidebarBoxMetrics.gap : 0
      let bottom = part.closes ? SidebarBoxMetrics.gap : 0
      let fill = CGRect(
        x: inset, y: top, width: bounds.width - 2 * inset, height: bounds.height - top - bottom)
      guard !fill.isEmpty else { return }
      context.saveGState()
      defer { context.restoreGState() }
      context.clip(to: fill)
      context.setFillColor(NSColor(SidebarBoxMetrics.fill).cgColor)
      context.addPath(part.shape.path(in: fill).cgPath)
      context.fillPath()
      guard let edge = SidebarBoxMetrics.edge else { return }
      let reach = SidebarBoxMetrics.radius
      let start = part.opens ? 0 : reach
      let end = part.closes ? 0 : reach
      let border = CGRect(
        x: fill.minX, y: fill.minY - start, width: fill.width, height: fill.height + start + end)
      context.setStrokeColor(NSColor(edge).cgColor)
      context.setLineWidth(1)
      context.addPath(part.shape.inset(by: 0.5).path(in: border).cgPath)
      context.strokePath()
    }

    override func layout() {
      super.layout()
      let inset = Theme.Spacing.medium
      var left = inset + SessionFamilyMetrics.lead
      let right = max(left, bounds.maxX - inset)
      let mid = bounds.midY
      if !harness.isHidden {
        let width = SessionFamilyMetrics.markWidth
        harness.frame = CGRect(x: left, y: mid - width / 2, width: width, height: width)
        left += width + Theme.Spacing.small
      }
      let tailWidth: CGFloat
      if let controls, !controls.isHidden {
        tailWidth = min(controls.width, max(0, right - left))
        controls.frame = CGRect(x: right - tailWidth, y: 0, width: tailWidth, height: bounds.height)
      } else if let activity {
        let size = activity.idealSize
        tailWidth = min(size.width, right - left)
        activity.frame = CGRect(
          x: right - tailWidth, y: mid - size.height / 2, width: tailWidth, height: size.height)
      } else if hasAge {
        tailWidth = ceil(age.intrinsicContentSize.width)
        let height = age.intrinsicContentSize.height
        age.frame = CGRect(
          x: right - tailWidth, y: mid - height / 2, width: tailWidth, height: height)
      } else if !marker.isHidden {
        tailWidth = tail == .unread ? 6 : 13
        marker.frame = CGRect(
          x: right - tailWidth, y: mid - tailWidth / 2, width: tailWidth, height: tailWidth)
      } else {
        tailWidth = 0
      }
      labels.frame = CGRect(
        x: left, y: mid - labels.idealSize.height / 2,
        width: max(0, right - left - tailWidth - 4), height: labels.idealSize.height)
    }
  }

  extension MacSidebarSessionFace {
    func updateInteraction(
      selected: Bool, hovered: Bool, quickActions: Bool, in environment: EnvironmentValues
    ) {
      let paint = MacSidebarRowHighlight(selected: selected, hovered: hovered, in: environment)
      if paint != highlight {
        highlight = paint
        setAccessibilitySelected(selected)
        needsDisplay = true
      }
      let showsControls = hovered && sessionMenu?.showsHoverActions == true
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
      activity?.isHidden = showsControls
      age.isHidden = showsControls || !hasAge
      switch tail {
      case .some(.unread), .some(.symbol): marker.isHidden = showsControls
      default: marker.isHidden = true
      }
    }
  }
#endif
