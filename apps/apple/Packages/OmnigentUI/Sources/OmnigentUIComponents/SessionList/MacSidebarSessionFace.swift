#if os(macOS)
  import AppKit
  import SwiftUI

  /// The reusable AppKit face for a session in the sidebar table.
  final class MacSidebarSessionFace: NSView {
    private static var marks: [String: NSImage] = [:]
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

    func show(_ row: SessionRow, in environment: EnvironmentValues) {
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
        scale: environment.displayScale,
        unread: Theme.unread.resolve(in: environment), appearance: appearance)
      guard next != display else {
        if updatedAt != row.session.updatedAt || referenceDate != row.now { updateAge(row) }
        return
      }
      display = next
      showSharingMark(row.info.isShared)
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

    var creatorTitle: String?
    var willReadActions: (() -> Void)?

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
      if let projectBox, let context = NSGraphicsContext.current?.cgContext {
        projectBox.draw(in: bounds, context: context)
      }
      highlight?.draw(in: bounds, box: projectBox, indent: family.indent)
      let turn =
        harness.isHidden ? labels.frame.minY + MacSessionRowTextView.titleHeight / 2 : bounds.midY
      family.draw(in: bounds, inset: Theme.Spacing.medium, turn: turn)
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
      let inset = Theme.Spacing.medium
      family.layout(in: bounds, inset: inset)
      var left = editing.placeCheck(
        at: inset + family.indent + SessionFamilyMetrics.lead, middle: bounds.midY)
      let right = max(left, bounds.maxX - inset)
      let mid = bounds.midY
      if !harness.isHidden {
        let width = SessionFamilyMetrics.markWidth
        harness.frame = CGRect(x: left, y: mid - width / 2, width: width, height: width)
        left += width + Theme.Spacing.small
      }
      var tailWidth: CGFloat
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
      if let sharingMark, !sharingMark.isHidden {
        let gap = tailWidth > 0 ? Theme.Spacing.extraSmall : 0
        let size = min(
          NSFont.preferredFont(forTextStyle: .caption2).pointSize,
          max(0, right - left - tailWidth - gap))
        tailWidth += size + gap
        sharingMark.frame = CGRect(
          x: right - tailWidth, y: mid - size / 2, width: size, height: size)
      }
      labels.frame = CGRect(
        x: left, y: mid - labels.idealSize.height / 2,
        width: max(0, right - left - tailWidth - 4), height: labels.idealSize.height)
      editing.placeField(in: labels.frame)
    }
  }

  extension MacSidebarSessionFace {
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
      let unread: Color
      let appearance: MacSidebarSessionActivity.Appearance?
    }

    func supports(_ environment: EnvironmentValues) -> Bool {
      environment.layoutDirection == .leftToRight && environment.dynamicTypeSize == .large
        && environment.legibilityWeight != .bold && !environment.accessibilityVoiceOverEnabled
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
      selected: Bool, hovered: Bool, quickActions: Bool, in environment: EnvironmentValues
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
#endif
