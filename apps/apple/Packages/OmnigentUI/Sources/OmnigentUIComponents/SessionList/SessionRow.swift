import CoreGraphics
import Foundation
import OmnigentCoreFFI
import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif
@MainActor struct SessionRow {
  let (session, info, isUnread, attention, details):
    (
      SessionSummary, SessionRowInfo, Bool, Int, Set<SessionRowDetail>
    )
  var project: SessionProject?
  var harnessIcon = HarnessIconStyle.hidden
  let (now, menu): (Date?, SessionRowMenu)
  var creatorLookup: SessionCreatorLookup?
  var isSelecting = false
  var isChecked = false
  var inlineRename: InlineRename?
  var beginInlineRename: (() -> Void)?
  var family = SessionRowFamily.standalone
  var familyDetail: String?
  var standaloneSelection = false
  var standaloneSource: SidebarSessionSource {
    .init(
      selected: standaloneSelection, drag: .init(id: session.id, payload: nil, joinsNest: false),
      snapshot: SidebarRowContent(session: session), row: { _ in self }, drop: { _, _ in false })
  }
  static func isActive(_ session: SessionSummary, info: SessionRowInfo) -> Bool {
    !session.isArchived
      && (session.attention == .needsYou || session.attention == .working || info.hasLiveSandbox)
  }
  func harnessImageKey(in env: NativeViewContext) -> AgentHarnessImageKey? {
    let style = harnessIcon.resolved(isActive: Self.isActive(session, info: info))
    return style == .hidden
      ? nil
      : .init(
        identifier: info.harness, style: style, scheme: env.colorScheme, scale: env.displayScale)
  }
  static func configureFamilyDisclosure(_ view: NativeView, sessionID: String, expanded: Bool) {
    let label = expanded ? "Collapse session family" : "Expand session family"
    view.setToolTip(label)
    let val = expanded ? "Expanded" : "Collapsed"
    view.configureAccessibility(id: "session-family-toggle-\(sessionID)", label: label, value: val)
  }
  typealias Detail = (kind: SessionRowDetail, value: String)
  var visibleDetails: [Detail] {
    [(.environment, info.environment), (.repo, info.repo), (.branch, info.branch)].compactMap {
      kind, val in
      details.contains(kind) ? val.flatMap { $0.isEmpty ? nil : (kind, $0) } : nil
    }
  }
}
struct InlineRename {
  let text: NativeValue<String>
  let commit: () -> Void
  let cancel: () -> Void
}
struct NeedsYouCapsule {
  static let (title, verticalPadding): (LocalizedStringResource, CGFloat) = ("Needs you", 1.5)
  let requests: Int
  var showsHelp = true
  static func help(requests: Int) -> String {
    requests > 1 ? "\(requests) requests need your response" : "Needs your response"
  }
  func makeView(in ctx: NativeViewContext = .init()) -> NativeView {
    SidebarMarkerView(marker: .needsYou(requests: requests), isInButton: !showsHelp).makeView(
      in: ctx)
  }
}
nonisolated enum RelativeTime {
  static func short(_ date: Date, now: Date) -> String {
    let mins = Int(max(0, now.timeIntervalSince(date)) / 60)
    let (hrs, days) = (mins / 60, mins / 1440)
    if mins < 1 { return "now" }
    if hrs < 1 { return "\(mins)m" }
    if days < 1 { return "\(hrs)h" }
    if days < 7 { return "\(days)d" }
    if days < 30 { return "\(days / 7)w" }
    return days < 365 ? "\(max(1, days / 30))mo" : "\(days / 365)y"
  }
}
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
    let (status, unread) = (accessibilityStatus, SessionAttentionState.unread.label)
    let parts =
      [
        session.title, project?.name, status, isUnread && status != unread ? unread : nil,
        info.goal?.detail, info.isDisconnected ? info.disconnectedLabel : nil,
        session.isPinned ? "Pinned" : nil, session.isMuted ? "Muted" : nil,
        info.isShared ? "Shared" : nil,
      ].compactMap(\.self) + metadata.map { "\($0.kind.title) \($0.value)" }
    return .init(summary: parts.joined(separator: ", "), updated: session.updatedDate)
  }
  var activityMarker: SidebarMarker? {
    .activity(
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
  func nativeText(_ metadata: [Detail]) -> SessionRowLabels {
    let goal = info.goal.map {
      SessionRowLabels.Caption(text: "\($0.statusLabel) · \($0.objective)", symbol: $0.symbol)
    }
    let projName = project.map { proj in proj.icon.map { "\($0) \(proj.name)" } ?? proj.name }
    let caption = [projName, metadata.map(\.value).joined(separator: " · ")].compactMap(\.self)
      .filter { !$0.isEmpty }.joined(separator: " · ")
    let sym = project != nil && project?.icon == nil ? "folder" : nil
    let meta = caption.isEmpty ? nil : SessionRowLabels.Caption(text: caption, symbol: sym)
    return .init(
      title: session.title, unread: isUnread, muted: session.isMuted, goal: goal, metadata: meta)
  }
  var quietIndicator: SessionQuietIndicator {
    if info.isDisconnected { return .disconnected }
    if session.attention == .unread { return .unread }
    if info.hasDraft { return .draft }
    if session.isMuted { return .muted }
    return details.contains(.updated) ? .age : .none
  }
}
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
enum SessionQuietIndicator { case disconnected, unread, draft, muted, age, none }
enum SessionActivityContent: Equatable {
  struct Badge: Equatable {
    let (title, count): (String, String?)
    let (text, fill, surface, fontSize, bold):
      (
        NativeColor, NativeColor, NativeColor, CGFloat, Bool
      )
  }
  case badge(Badge)
  case working(animates: Bool, tint: NativeColor, fontSize: CGFloat)
  case symbol(String, tint: NativeColor, fontSize: CGFloat)
  case unread(NativeColor)
  case age(String, fontSize: CGFloat, bold: Bool)
  case none
  init(_ row: SessionRow, now: Date, in ctx: NativeViewContext) {
    if let marker = row.activityMarker {
      self.init(marker: marker, in: ctx)
      return
    }
    let size = ctx.font(.caption1).pointSize
    switch row.quietIndicator {
    case .unread: self.init(marker: .unread, in: ctx)
    case .disconnected: self.init(marker: row.info.disconnectedMarker, in: ctx)
    case .draft: self = .symbol("pencil", tint: .secondaryLabel, fontSize: size)
    case .muted: self = .symbol("bell.slash", tint: .secondaryLabel, fontSize: size)
    case .age:
      let text = RelativeTime.short(row.session.updatedDate, now: now)
      self = .age(text, fontSize: size, bold: ctx.legibilityWeight == .bold)
    case .none: self = .none
    }
  }
  init(marker: SidebarMarker, in ctx: NativeViewContext, allowMotion: Bool = true) {
    let cap = ctx.font(.caption1).pointSize
    let work: NativeColor = platformValue(mac: ctx.tint(Theme.success), ios: .secondaryLabel)
    switch marker {
    case .needsYou(let requests):
      var title = NeedsYouCapsule.title
      title.locale = ctx.locale
      let macSize = NativeFont.preferredFont(forTextStyle: .caption2).pointSize
      let size: CGFloat = platformValue(mac: macSize, ios: ctx.font(.caption2).pointSize)
      let count = requests > 1 ? requests.formatted(.number.locale(ctx.locale)) : nil
      let bold = platformValue(mac: false, ios: ctx.legibilityWeight == .bold)
      self = .badge(
        .init(
          title: String(localized: title), count: count, text: ctx.tint(Theme.attention),
          fill: ctx.tint(.attentionFill),
          surface: ctx.tint(.surface), fontSize: size, bold: bold))
    case .working:
      let anim =
        allowMotion && !ctx.accessibilityReduceMotion && ctx.appearsActive && ctx.windowIsActive
      self = .working(animates: anim, tint: work, fontSize: cap)
    case .background: self = .symbol("terminal", tint: work, fontSize: cap)
    case .failed:
      let sym = platformValue(mac: "exclamationmark.circle.fill", ios: "exclamationmark.circle")
      self = .symbol(sym, tint: ctx.tint(Theme.failure), fontSize: cap)
    case .unread: self = .unread(ctx.tint(Theme.unread))
    case .disconnected:
      self = .symbol(SidebarMarker.disconnectedSymbol, tint: .secondaryLabel, fontSize: cap)
    case .sandboxOff:
      let tint = marker.disconnectedTint(contrast: ctx.colorSchemeContrast).resolved(in: ctx)
      self = .symbol(SidebarMarker.disconnectedSymbol, tint: tint, fontSize: cap)
    }
  }
  var isEmpty: Bool { self == .none }
}
final class SidebarActivityView: NativeLayoutView {
  private static let unreadDiameter: CGFloat = platformValue(mac: 9, ios: 6)
  private static let ageMinWidth: CGFloat = platformValue(mac: Theme.Control.icon, ios: 0)
  private static let unreadBoxSide: CGFloat = platformValue(mac: Theme.Control.icon, ios: 6)
  let (symbol, ageLabel) = (NativeIcon(), NativeLabel("", lines: 1))
  private var pill: RequestBadgeView?
  private var (unreadDot, spinner): (NativeView?, NativeSpinner?) = (nil, nil)
  private(set) var marker: SidebarMarker?
  private(set) var (content, idealSize) = (SessionActivityContent.none, CGSize.zero)
  override init(frame: CGRect) {
    super.init(frame: frame)
    for view in [self, symbol, ageLabel] as [NativeView] {
      view.configureAccessibility(isElement: false)
    }
    ageLabel.textColor = .secondaryLabel
    ageLabel.align(.center)
    #if os(macOS)
      symbol.imageScaling = .scaleProportionallyDown
    #else
      isUserInteractionEnabled = false
      symbol.setContentHuggingPriority(.required, for: .horizontal)
      symbol.setContentCompressionResistancePriority(.required, for: .horizontal)
    #endif
    (symbol.isHidden, ageLabel.isHidden) = (true, true)
    addSubviews([symbol, ageLabel])
    attachmentDidChange = { [weak self] _ in self?.refreshMotion() }
  }
  var isEmpty: Bool { content.isEmpty }
  func show(
    _ marker: SidebarMarker, in ctx: NativeViewContext, help: String? = nil,
    allowMotion: Bool = true
  ) { show(.init(marker: marker, in: ctx, allowMotion: allowMotion), marker: marker, help: help) }
  func show(_ next: SessionActivityContent, marker: SidebarMarker? = nil, help: String? = nil) {
    setToolTip(help)
    self.marker = marker
    guard next != content else { return }
    content = next
    applyContent(next)
  }
  @discardableResult func updateAgeText(_ text: String) -> Bool {
    guard case .age(let prev, let size, let bold) = content, prev != text else { return false }
    (content, ageLabel.value) = (.age(text, fontSize: size, bold: bold), text)
    updateIdealSize()
    requestLayout()
    return true
  }
  private func ensureChild<View: NativeView>(_ slot: inout View?, _ make: () -> View) -> View {
    ensure(&slot) {
      let view = make()
      view.configureAccessibility(isElement: false)
      return view
    }
  }
  private func applyContent(_ next: SessionActivityContent) {
    (symbol.isHidden, ageLabel.isHidden) = (true, true)
    pill?.isHidden = true
    unreadDot?.isHidden = true
    switch next {
    case .badge(let badge):
      let view = ensureChild(&pill) { RequestBadgeView() }
      view.show(badge)
      view.isHidden = false
    case .working(_, let tint, let size): showSymbol("progress.indicator", tint: tint, size: size)
    case .symbol(let name, let tint, let size): showSymbol(name, tint: tint, size: size)
    case .unread(let tint):
      let dot = ensureChild(&unreadDot) { NativeView() }
      dot.setSurface(background: tint, cornerRadius: Self.unreadDiameter / 2, continuous: false)
      dot.isHidden = false
    case .age(let text, let size, let bold):
      ageLabel.font = .monospacedDigit(size: size, weight: bold ? .semibold : .regular)
      (ageLabel.value, ageLabel.isHidden) = (text, false)
    case .none: break
    }
    refreshMotion()
    updateIdealSize()
    invalidateMeasurement()
  }
  private func showSymbol(_ name: String, tint: NativeColor, size: CGFloat) {
    symbol.show(symbol: name, pointSize: platformValue(mac: nil, ios: size), tintColor: tint)
    symbol.isHidden = false
  }
  private func updateIdealSize() {
    switch content {
    case .badge: idealSize = pill?.preferredSize(in: .init()) ?? .zero
    case .age:
      let size = ageLabel.intrinsicContentSize
      idealSize = CGSize(width: max(Self.ageMinWidth, ceil(size.width)), height: ceil(size.height))
    case .unread: idealSize = CGSize(width: Self.unreadBoxSide, height: Self.unreadBoxSide)
    case .symbol, .working:
      #if os(macOS)
        idealSize = CGSize(width: Theme.Control.icon, height: Theme.Control.icon)
      #else
        let size = symbol.intrinsicContentSize
        idealSize = CGSize(width: ceil(max(0, size.width)), height: ceil(max(0, size.height)))
      #endif
    case .none: idealSize = .zero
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
    let frame = platformValue(mac: Self.symbolFrame(in: rect, unread: false), ios: rect)
    if !symbol.isHidden { symbol.place(in: frame) }
    if let spinner {
      let side = min(frame.width, frame.height)
      spinner.place(x: frame.midX - side / 2, y: frame.midY - side / 2, width: side, height: side)
    }
  }
  static func symbolFrame(in slot: CGRect, unread: Bool) -> CGRect {
    let side = min(unread ? 9 : 14, slot.width, slot.height)
    return CGRect(x: slot.midX - side / 2, y: slot.midY - side / 2, width: side, height: side)
  }
  @objc private func refreshMotion() {
    if shouldAnimate {
      symbol.isHidden = true
      if spinner == nil { requestLayout() }
      let indicator = ensureChild(&spinner) { NativeSpinner(size: .mini, spinning: true) }
      (indicator.isHidden, indicator.isSpinning) = (false, true)
    } else if let spinner {
      spinner.isSpinning = false
      spinner.removeFromSuperview()
      self.spinner = nil
      if case .working = content { symbol.isHidden = false }
    }
  }
  #if os(macOS)
    private var shouldAnimate: Bool {
      guard case .working(true, _, _) = content else { return false }
      return unsafe window?.occlusionState.contains(.visible) == true
        && !isHiddenOrHasHiddenAncestor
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
    private var shouldAnimate: Bool {
      guard case .working(true, _, _) = content else { return false }
      return isAttachedToWindow && !isHidden
    }
  #endif
}
private final class RequestBadgeView: NativeLayoutView {
  private let (fill, title) = (NativeView(), NativeLabel("", lines: 1))
  private let count = NativeLabel("", lines: 1)
  private var (badge, size): (SessionActivityContent.Badge?, CGSize) = (nil, .zero)
  override init(frame: CGRect) {
    super.init(frame: frame)
    for view in [fill, title, count] as [NativeView] {
      view.configureAccessibility(isElement: false)
    }
    addSubviews([fill, title, count])
  }
  func show(_ next: SessionActivityContent.Badge) {
    badge = next
    let weight: NativeFontWeight = next.bold ? .bold : .semibold
    title.font = .systemFont(ofSize: next.fontSize, weight: weight)
    count.font = .monospacedDigit(size: next.fontSize, weight: weight)
    (title.value, count.value, count.isHidden) = (next.title, next.count ?? "", next.count == nil)
    (title.textColor, count.textColor) = (next.text, next.text)
    let titleSize = title.intrinsicContentSize
    let countSize = count.isHidden ? .zero : count.intrinsicContentSize
    let gap = count.isHidden ? 0 : Space.tiny + ceil(countSize.width)
    let wide = ceil(ceil(titleSize.width) + gap + Space.small * 2)
    let tall = ceil(max(titleSize.height, countSize.height) + NeedsYouCapsule.verticalPadding * 2)
    size = CGSize(width: wide, height: tall)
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
    let (rtl, pad) = (isLayoutRightToLeft, Space.small)
    let titleSize = title.intrinsicContentSize
    let titleW = ceil(titleSize.width)
    title.place(in: rect.hSlot(pad, titleW, ceil(titleSize.height), rtl: rtl))
    guard !count.isHidden else { return }
    let countSize = count.intrinsicContentSize
    let start = pad + titleW + Space.tiny
    count.place(in: rect.hSlot(start, ceil(countSize.width), ceil(countSize.height), rtl: rtl))
  }
}
/// Reads metadata through the active connection, scoped to the current account.
public struct SessionCreatorLookup {
  let owner: ObjectIdentifier
  let read: @MainActor (String) async -> String?
  /// Creates a creator lookup invalidated when the connection replaces its store.
  public init(owner: AnyObject, read: @escaping @MainActor (String) async -> String?) {
    (self.owner, self.read) = (ObjectIdentifier(owner), read)
  }
  struct Request: Equatable {
    let owner: ObjectIdentifier
    let session: String
    let creator: String
  }
  func request(for session: String, creator: String?, hovered: Bool) -> Request? {
    hovered ? creator.map { Request(owner: owner, session: session, creator: $0) } : nil
  }
  @MainActor func title(afterHover request: Request) async -> String? {
    do { try await Task.sleep(for: .milliseconds(200)) } catch { return nil }
    return await read(request.creator)
  }
}
@MainActor final class SidebarCreatorTracker {
  private var (activeRequest, task): (SessionCreatorLookup.Request?, Task<Void, Never>?) = (
    nil, nil
  )
  private(set) var title: String?
  deinit { task?.cancel() }
  @discardableResult func clear() -> Bool {
    guard activeRequest != nil || title != nil else { return false }
    task?.cancel()
    (activeRequest, task, title) = (nil, nil, nil)
    return true
  }
  func update(for row: SessionRow, hovered: Bool, onChange: @escaping @MainActor () -> Void) {
    guard let lookup = row.creatorLookup,
      let req = lookup.request(
        for: row.session.id, creator: row.info.creatorSessionID, hovered: hovered)
    else {
      if clear() { onChange() }
      return
    }
    guard activeRequest != req else { return }
    task?.cancel()
    (activeRequest, title) = (req, "…")
    onChange()
    task = Task { @MainActor [weak self] in
      let resolved = await lookup.title(afterHover: req)
      guard !Task.isCancelled, let self, activeRequest == req else { return }
      title = resolved
      onChange()
    }
  }
}
