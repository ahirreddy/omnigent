import CoreGraphics
import Foundation
import OmnigentCoreFFI
import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

/// Row data and actions shared by both platform session cells.
@MainActor
struct SessionRow {
  let session: SessionSummary
  let info: SessionRowInfo
  let isUnread: Bool
  let attention: Int
  let details: Set<SessionRowDetail>
  var project: SessionProject?
  var harnessIcon = HarnessIconStyle.hidden
  /// Timestamp reference; `nil` tracks the live clock.
  let now: Date?
  let menu: SessionRowMenu
  var creatorLookup: SessionCreatorLookup?
  var isSelecting = false
  var isChecked = false
  var inlineRename: InlineRename?
  var beginInlineRename: (() -> Void)?
  var family = SessionRowFamily.standalone
  var familyDetail: String?
  var standaloneSelection = false

  var standaloneSource: SidebarSessionSource {
    SidebarSessionSource(
      selected: standaloneSelection, drag: .init(id: session.id, payload: nil, joinsNest: false),
      snapshot: SidebarRowContent(session: session), row: { _ in self }, drop: { _, _ in false })
  }

  static func isActive(_ session: SessionSummary, info: SessionRowInfo) -> Bool {
    guard !session.isArchived else { return false }
    switch session.attention {
    case .needsYou, .working: return true
    case .failed, .unread, .idle: return info.hasLiveSandbox
    }
  }

  typealias Detail = (kind: SessionRowDetail, value: String)

  var visibleDetails: [Detail] {
    let fields: [(SessionRowDetail, String?)] = [
      (.environment, info.environment), (.repo, info.repo), (.branch, info.branch),
    ]
    return fields.compactMap { kind, value in
      guard details.contains(kind), let value, !value.isEmpty else { return nil }
      return (kind, value)
    }
  }
}

/// Inline title edit state: Return or focus loss commits, Escape cancels.
struct InlineRename {
  let text: NativeValue<String>
  let commit: () -> Void
  let cancel: () -> Void
}

/// "Needs you" capsule, including the request count when greater than one.
struct NeedsYouCapsule {
  static let title: LocalizedStringResource = "Needs you"
  static let verticalPadding: CGFloat = 1.5
  let requests: Int
  var showsHelp = true

  static func help(requests: Int) -> String {
    requests > 1 ? "\(requests) requests need your response" : "Needs your response"
  }

  func makeView(in context: NativeViewContext = .init()) -> NativeView {
    SidebarMarkerView(marker: .needsYou(requests: requests), isInButton: !showsHelp).makeView(
      in: context)
  }
}

/// Compact relative time: `now`, `5m`, `3h`, `2d`, `1w`, `2mo`, `1y`.
nonisolated enum RelativeTime {
  static func short(_ date: Date, now: Date) -> String {
    let seconds = max(0, now.timeIntervalSince(date))
    let minutes = Int(seconds / 60)
    let hours = minutes / 60
    let days = hours / 24
    switch true {
    case minutes < 1: return "now"
    case hours < 1: return "\(minutes)m"
    case days < 1: return "\(hours)h"
    case days < 7: return "\(days)d"
    case days < 30: return "\(days / 7)w"
    case days < 365: return "\(max(1, days / 30))mo"
    default: return "\(days / 365)y"
    }
  }
}

// MARK: - SessionRow+Accessibility

struct SessionRowAccessibilityText {
  let summary: String
  let updated: Date

  func label(at date: Date) -> String {
    "\(summary), updated \(RelativeTime.short(updated, now: date)) ago"
  }
}

extension SessionRow {
  func accessibilityText(for metadata: [Detail]) -> String {
    accessibilityDescription(for: metadata).label(at: now ?? Date())
  }

  func accessibilityDescription(for metadata: [Detail]) -> SessionRowAccessibilityText {
    var parts = [session.title]
    if let project { parts.append(project.name) }
    let status = accessibilityStatus
    if let status { parts.append(status) }
    if isUnread, status != SessionAttentionState.unread.label {
      parts.append(SessionAttentionState.unread.label)
    }
    if let goal = info.goal { parts.append(goal.detail) }
    if info.isDisconnected { parts.append(info.disconnectedLabel) }
    if session.isPinned { parts.append("Pinned") }
    if session.isMuted { parts.append("Muted") }
    if info.isShared { parts.append("Shared") }
    parts.append(contentsOf: metadata.map { "\($0.kind.title) \($0.value)" })
    return .init(summary: parts.joined(separator: ", "), updated: session.updatedDate)
  }

  var activityMarker: SidebarMarker? {
    SidebarMarker.activity(
      session.attention, backgroundOnly: info.backgroundOnly, unread: isUnread, requests: attention)
  }

  func help(for marker: SidebarMarker) -> String {
    switch marker {
    case .needsYou(let count): NeedsYouCapsule.help(requests: count)
    case .failed: session.failureMessage.map { "Failed: \($0)" } ?? marker.accessibilityText
    default: marker.accessibilityText
    }
  }

  private var accessibilityStatus: String? {
    if let marker = activityMarker { return marker.accessibilityText }
    if session.attention == .unread { return SessionAttentionState.unread.label }
    return info.hasDraft && !info.isDisconnected ? "Draft" : nil
  }
}

// MARK: - SessionRowLabels

struct SessionRowLabels: Equatable {
  struct Caption: Equatable {
    var text: String
    var symbol: String?
  }

  var title: String
  var unread: Bool
  var muted: Bool
  var goal: Caption?
  var metadata: Caption?
}

extension SessionRow {
  func nativeText(_ metadata: [Detail]) -> SessionRowLabels {
    let goal = info.goal.map {
      SessionRowLabels.Caption(text: "\($0.statusLabel) · \($0.objective)", symbol: $0.symbol)
    }
    let detail = metadata.map(\.value).joined(separator: " · ")
    let projectTitle = project.map { project in
      project.icon.map { "\($0) \(project.name)" } ?? project.name
    }
    let caption = [projectTitle, detail].compactMap { $0 }.filter { !$0.isEmpty }
      .joined(separator: " · ")
    return SessionRowLabels(
      title: session.title, unread: isUnread, muted: session.isMuted, goal: goal,
      metadata: caption.isEmpty
        ? nil
        : .init(
          text: caption, symbol: project != nil && project?.icon == nil ? "folder" : nil))
  }
}

enum SessionQuietIndicator {
  case disconnected, unread, draft, muted, age, none
}

extension SessionRow {
  var quietIndicator: SessionQuietIndicator {
    if info.isDisconnected { return .disconnected }
    if session.attention == .unread { return .unread }
    if info.hasDraft { return .draft }
    if session.isMuted { return .muted }
    return details.contains(.updated) ? .age : .none
  }
}

// MARK: - SessionActivityContent & SidebarActivityView

/// Resolved trailing activity or quiet status rendered identically across sidebar rows and headers.
enum SessionActivityContent: Equatable {
  struct Badge: Equatable {
    let title: String
    let count: String?
    let text: NativeColor
    let fill: NativeColor
    let surface: NativeColor
    let fontSize: CGFloat
    let bold: Bool
  }

  case badge(Badge)
  case working(animates: Bool, tint: NativeColor, fontSize: CGFloat)
  case symbol(String, tint: NativeColor, fontSize: CGFloat)
  case unread(NativeColor)
  case age(String, fontSize: CGFloat, bold: Bool)
  case none

  init(_ row: SessionRow, now: Date, in context: NativeViewContext) {
    if let marker = row.activityMarker {
      self.init(marker: marker, in: context)
      return
    }
    let captionSize = context.font(.caption1).pointSize
    let bold = context.legibilityWeight == .bold
    switch row.quietIndicator {
    case .unread: self.init(marker: .unread, in: context)
    case .disconnected: self.init(marker: row.info.disconnectedMarker, in: context)
    case .draft: self = .symbol("pencil", tint: .secondaryLabel, fontSize: captionSize)
    case .muted: self = .symbol("bell.slash", tint: .secondaryLabel, fontSize: captionSize)
    case .age:
      self = .age(
        RelativeTime.short(row.session.updatedDate, now: now), fontSize: captionSize, bold: bold)
    case .none: self = .none
    }
  }

  init(marker: SidebarMarker, in context: NativeViewContext, allowMotion: Bool = true) {
    let captionSize = context.font(.caption1).pointSize
    let workTint = SidebarActivityView.platformWorkTint(in: context)
    let badgeStyle = SidebarActivityView.platformBadgeStyle(in: context)
    switch marker {
    case .needsYou(let requests):
      var title = NeedsYouCapsule.title
      title.locale = context.locale
      self = .badge(
        .init(
          title: String(localized: title),
          count: requests > 1 ? requests.formatted(.number.locale(context.locale)) : nil,
          text: Theme.attention.resolve(in: context),
          fill: ThemeColor.attentionFill.resolve(in: context),
          surface: ThemeColor.surface.resolve(in: context),
          fontSize: badgeStyle.fontSize, bold: badgeStyle.bold))
    case .working:
      let animates =
        allowMotion && !context.accessibilityReduceMotion && context.appearsActive
        && context.windowIsActive
      self = .working(animates: animates, tint: workTint, fontSize: captionSize)
    case .background:
      self = .symbol("terminal", tint: workTint, fontSize: captionSize)
    case .failed:
      self = .symbol(
        SidebarActivityView.platformFailedSymbol, tint: Theme.failure.resolve(in: context),
        fontSize: captionSize)
    case .unread:
      self = .unread(Theme.unread.resolve(in: context))
    case .disconnected:
      self = .symbol(
        SidebarMarker.disconnectedSymbol, tint: .secondaryLabel, fontSize: captionSize)
    case .sandboxOff:
      self = .symbol(
        SidebarMarker.disconnectedSymbol,
        tint: marker.disconnectedTint(contrast: context.colorSchemeContrast).resolved(in: context),
        fontSize: captionSize)
    }
  }

  var isEmpty: Bool { self == .none }
}

/// Cross-platform trailing activity indicator (Needs you pill, spinner, symbol, unread dot, or age).
final class SidebarActivityView: NativeLayoutView {
  let symbol = NativeIcon()
  let ageLabel = NativeLabel("", lines: 1)
  private var pill: RequestBadgeView?
  private var unreadDot: NativeView?
  private var spinner: NativeSpinner?
  private(set) var marker: SidebarMarker?
  private(set) var content = SessionActivityContent.none
  private(set) var idealSize = CGSize.zero

  override init(frame: CGRect) {
    super.init(frame: frame)
    configureAccessibility(isElement: false)
    symbol.configureAccessibility(isElement: false)
    ageLabel.configureAccessibility(isElement: false)
    ageLabel.textColor = .secondaryLabel
    ageLabel.align(.center)
    configurePlatformViews()
    addSubview(symbol)
    addSubview(ageLabel)
    symbol.isHidden = true
    ageLabel.isHidden = true
    attachmentDidChange = { [weak self] _ in self?.refreshMotion() }
  }

  var isEmpty: Bool { content.isEmpty }

  func show(
    _ marker: SidebarMarker, in context: NativeViewContext, help: String? = nil,
    allowMotion: Bool = true
  ) {
    show(
      SessionActivityContent(marker: marker, in: context, allowMotion: allowMotion),
      marker: marker, help: help)
  }

  func show(
    _ next: SessionActivityContent, marker: SidebarMarker? = nil, help: String? = nil
  ) {
    setToolTip(help)
    self.marker = marker
    guard next != content else { return }
    content = next
    applyContent(next)
  }

  /// Updates the displayed relative age without rebuilding surrounding indicator state.
  @discardableResult
  func updateAgeText(_ text: String) -> Bool {
    guard case .age(let previous, let fontSize, let bold) = content, previous != text else {
      return false
    }
    content = .age(text, fontSize: fontSize, bold: bold)
    ageLabel.value = text
    updateIdealSize()
    requestLayout()
    return true
  }

  private func applyContent(_ next: SessionActivityContent) {
    symbol.isHidden = true
    ageLabel.isHidden = true
    pill?.isHidden = true
    unreadDot?.isHidden = true
    switch next {
    case .badge(let badge):
      let view = pill ?? RequestBadgeView(frame: .zero)
      if pill == nil {
        pill = view
        addSubview(view)
      }
      view.show(badge)
      view.isHidden = false
    case .working(_, let tint, let fontSize):
      showSymbol("progress.indicator", tint: tint, fontSize: fontSize)
    case .symbol(let name, let tint, let fontSize):
      showSymbol(name, tint: tint, fontSize: fontSize)
    case .unread(let tint):
      let dot = unreadDot ?? NativeView(frame: .zero)
      if unreadDot == nil {
        dot.configureAccessibility(isElement: false)
        unreadDot = dot
        addSubview(dot)
      }
      let radius = Self.unreadDiameter / 2
      dot.setSurface(background: tint, cornerRadius: radius, continuous: false)
      dot.isHidden = false
    case .age(let text, let fontSize, let bold):
      ageLabel.font = .monospacedDigit(size: fontSize, weight: bold ? .semibold : .regular)
      ageLabel.value = text
      ageLabel.isHidden = false
    case .none: break
    }
    refreshMotion()
    updateIdealSize()
    invalidateMeasurement()
  }

  private func showSymbol(_ name: String, tint: NativeColor, fontSize: CGFloat) {
    symbol.show(symbol: name, pointSize: Self.platformSymbolPointSize(fontSize), tintColor: tint)
    symbol.isHidden = false
  }

  private func updateIdealSize() {
    switch content {
    case .badge:
      idealSize = pill?.preferredSize(in: .init()) ?? .zero
    case .age:
      let size = ageLabel.intrinsicContentSize
      idealSize = CGSize(
        width: max(Self.platformAgeMinWidth, ceil(size.width)), height: ceil(size.height))
    case .unread:
      let side = Self.platformUnreadBoxSide
      idealSize = CGSize(width: side, height: side)
    case .symbol, .working:
      idealSize = platformSymbolIdealSize()
    case .none:
      idealSize = .zero
    }
  }

  override func preferredSize(in limit: ControlSizeLimit) -> CGSize { idealSize }

  override func arrange(in rect: CGRect) {
    if let pill, !pill.isHidden { pill.place(in: rect) }
    if !ageLabel.isHidden { ageLabel.place(in: rect) }
    if let unreadDot, !unreadDot.isHidden {
      let side = min(Self.unreadDiameter, rect.width, rect.height)
      unreadDot.place(x: rect.midX - side / 2, y: rect.midY - side / 2, width: side, height: side)
    }
    let frame = Self.platformSymbolFrame(in: rect)
    if !symbol.isHidden { symbol.place(in: frame) }
    if let spinner {
      let side = min(frame.width, frame.height)
      spinner.place(
        x: frame.midX - side / 2, y: frame.midY - side / 2, width: side, height: side)
    }
  }

  static func symbolFrame(in slot: CGRect, unread: Bool) -> CGRect {
    let side = min(unread ? 9 : 14, slot.width, slot.height)
    return CGRect(x: slot.midX - side / 2, y: slot.midY - side / 2, width: side, height: side)
  }

  @objc fileprivate func refreshMotion() {
    if shouldAnimate {
      symbol.isHidden = true
      let indicator = spinner ?? NativeSpinner(size: .mini, spinning: true)
      if spinner == nil {
        indicator.configureAccessibility(isElement: false)
        spinner = indicator
        addSubview(indicator)
        requestLayout()
      }
      indicator.isHidden = false
      indicator.isSpinning = true
    } else if let spinner {
      spinner.isSpinning = false
      spinner.removeFromSuperview()
      self.spinner = nil
      if case .working = content { symbol.isHidden = false }
    }
  }

  #if os(macOS)
    fileprivate static let platformFailedSymbol = "exclamationmark.circle.fill"
    private static let unreadDiameter: CGFloat = 9
    private static let platformAgeMinWidth = Theme.Control.icon
    private static let platformUnreadBoxSide = Theme.Control.icon

    fileprivate static func platformWorkTint(in context: NativeViewContext) -> NativeColor {
      Theme.success.resolve(in: context)
    }

    fileprivate static func platformBadgeStyle(in context: NativeViewContext) -> (
      fontSize: CGFloat, bold: Bool
    ) {
      (NativeFont.preferredFont(forTextStyle: .caption2).pointSize, false)
    }

    private static func platformSymbolPointSize(_ fontSize: CGFloat) -> CGFloat? { nil }

    private static func platformSymbolFrame(in rect: CGRect) -> CGRect {
      symbolFrame(in: rect, unread: false)
    }

    private func platformSymbolIdealSize() -> CGSize {
      CGSize(width: Theme.Control.icon, height: Theme.Control.icon)
    }

    private func configurePlatformViews() {
      symbol.imageScaling = .scaleProportionallyDown
    }

    private var shouldAnimate: Bool {
      guard case .working(true, _, _) = content else { return false }
      return unsafe window?.occlusionState.contains(.visible) == true && !isHiddenOrHasHiddenAncestor
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
      super.viewWillMove(toWindow: newWindow)
      let notice = NSWindow.didChangeOcclusionStateNotification
      NotificationCenter.default.removeObserver(self, name: notice, object: nil)
      if let newWindow {
        NotificationCenter.default.addObserver(
          self, selector: #selector(refreshMotion), name: notice, object: newWindow)
      }
    }

    override func viewDidHide() {
      super.viewDidHide()
      refreshMotion()
    }

    override func viewDidUnhide() {
      super.viewDidUnhide()
      refreshMotion()
    }
  #else
    fileprivate static let platformFailedSymbol = "exclamationmark.circle"
    private static let unreadDiameter: CGFloat = 6
    private static let platformAgeMinWidth: CGFloat = 0
    private static let platformUnreadBoxSide: CGFloat = 6

    fileprivate static func platformWorkTint(in context: NativeViewContext) -> NativeColor {
      .secondaryLabel
    }

    fileprivate static func platformBadgeStyle(in context: NativeViewContext) -> (
      fontSize: CGFloat, bold: Bool
    ) {
      (context.font(.caption2).pointSize, context.legibilityWeight == .bold)
    }

    private static func platformSymbolPointSize(_ fontSize: CGFloat) -> CGFloat? { fontSize }

    private static func platformSymbolFrame(in rect: CGRect) -> CGRect { rect }

    private func platformSymbolIdealSize() -> CGSize {
      let size = symbol.intrinsicContentSize
      return CGSize(width: ceil(max(0, size.width)), height: ceil(max(0, size.height)))
    }

    private func configurePlatformViews() {
      isUserInteractionEnabled = false
      symbol.setContentHuggingPriority(.required, for: .horizontal)
      symbol.setContentCompressionResistancePriority(.required, for: .horizontal)
    }

    private var shouldAnimate: Bool {
      guard case .working(true, _, _) = content else { return false }
      return isAttachedToWindow && !isHidden
    }
  #endif
}

private final class RequestBadgeView: NativeLayoutView {
  private let fill = NativeView(frame: .zero)
  private let title = NativeLabel("", lines: 1)
  private let count = NativeLabel("", lines: 1)
  private var badge: SessionActivityContent.Badge?
  private var size = CGSize.zero

  override init(frame: CGRect) {
    super.init(frame: frame)
    for view in [fill, title, count] as [NativeView] {
      view.configureAccessibility(isElement: false)
      addSubview(view)
    }
  }

  func show(_ next: SessionActivityContent.Badge) {
    badge = next
    let weight: NativeFontWeight = next.bold ? .bold : .semibold
    title.font = .systemFont(ofSize: next.fontSize, weight: weight)
    count.font = .monospacedDigit(size: next.fontSize, weight: weight)
    title.value = next.title
    count.value = next.count ?? ""
    count.isHidden = next.count == nil
    title.textColor = next.text
    count.textColor = next.text
    let titleSize = title.intrinsicContentSize
    let countSize = count.isHidden ? .zero : count.intrinsicContentSize
    let width =
      ceil(titleSize.width) + (count.isHidden ? 0 : Theme.Spacing.tiny + ceil(countSize.width))
    size = CGSize(
      width: ceil(width + Theme.Spacing.small * 2),
      height: ceil(max(titleSize.height, countSize.height) + NeedsYouCapsule.verticalPadding * 2))
    requestLayout()
  }

  override func preferredSize(in limit: ControlSizeLimit) -> CGSize { size }

  override func arrange(in rect: CGRect) {
    let radius = rect.height / 2
    if let badge {
      setSurface(background: badge.surface, cornerRadius: radius, continuous: false)
      fill.setSurface(background: badge.fill, cornerRadius: radius, continuous: false)
    }
    fill.place(in: rect)
    let titleSize = title.intrinsicContentSize
    let titleWidth = ceil(titleSize.width)
    let titleHeight = ceil(titleSize.height)
    let rtl = isLayoutRightToLeft
    let titleStart = Theme.Spacing.small
    title.place(
      x: rtl ? rect.maxX - titleStart - titleWidth : rect.minX + titleStart,
      y: floor(rect.midY - titleHeight / 2), width: titleWidth, height: titleHeight)
    guard !count.isHidden else { return }
    let countSize = count.intrinsicContentSize
    let countWidth = ceil(countSize.width)
    let countHeight = ceil(countSize.height)
    let countStart = titleStart + titleWidth + Theme.Spacing.tiny
    count.place(
      x: rtl ? rect.maxX - countStart - countWidth : rect.minX + countStart,
      y: floor(rect.midY - countHeight / 2), width: countWidth, height: countHeight)
  }
}

// MARK: - SessionCreatorTooltip

/// Reads metadata through the active connection, scoped to this account’s current access.
public struct SessionCreatorLookup {
  let owner: ObjectIdentifier
  let read: @MainActor (String) async -> String?

  /// Creates a reader that is invalidated when the connection replaces its store.
  public init(owner: AnyObject, read: @escaping @MainActor (String) async -> String?) {
    self.owner = ObjectIdentifier(owner)
    self.read = read
  }
}

extension SessionCreatorLookup {
  struct Request: Equatable {
    let owner: ObjectIdentifier
    let session: String
    let creator: String
  }

  func request(for session: String, creator: String?, hovered: Bool) -> Request? {
    guard hovered, let creator else { return nil }
    return Request(owner: owner, session: session, creator: creator)
  }

  @MainActor func title(afterHover request: Request) async -> String? {
    do { try await Task.sleep(for: .milliseconds(200)) } catch { return nil }
    return await read(request.creator)
  }
}

/// Manages hover-triggered creator session title lookups across platform session rows.
@MainActor final class SidebarCreatorTracker {
  private var active: SidebarCreatorTooltip?
  private(set) var title: String?

  @discardableResult func clear() -> Bool {
    guard active != nil || title != nil else { return false }
    active = nil
    title = nil
    return true
  }

  func update(for row: SessionRow, hovered: Bool, onChange: @escaping @MainActor () -> Void) {
    guard let lookup = row.creatorLookup,
      let request = lookup.request(
        for: row.session.id, creator: row.info.creatorSessionID, hovered: hovered)
    else {
      if clear() { onChange() }
      return
    }
    guard active?.request != request else { return }
    title = "…"
    onChange()
    active = SidebarCreatorTooltip(request, lookup: lookup) { [weak self] resolved in
      guard let self, self.active?.request == request else { return }
      self.title = resolved
      onChange()
    }
  }
}
