import CoreGraphics
import Foundation
import Observation
import OmnigentCoreFFI
import OmnigentPlatform
import QuartzCore

#if os(macOS)
  import AppKit
  typealias TranscriptNativeRowProtocol = TranscriptTableCell
#else
  import UIKit
  typealias TranscriptNativeRowProtocol = TranscriptCollectionRowView
#endif
extension MainRunLoop {
  nonisolated static func onMain(
    after seconds: TimeInterval, _ work: @escaping @MainActor @Sendable () -> Void
  ) { perform(after: seconds) { MainActor.assumeIsolated { work() } } }
}
extension CATransaction {
  static func withoutActions(_ body: () -> Void) {
    begin()
    setDisableActions(true)
    defer { commit() }
    body()
  }
}
@MainActor @Observable final class TranscriptTableEnvironment {
  @ObservationIgnored private(set) var unobservedValues: NativeViewContext?
  @ObservationIgnored private(set) var version: UInt64 = 0
  var values: NativeViewContext? {
    get {
      access(keyPath: \.values)
      return unobservedValues
    }
    set {
      withMutation(keyPath: \.values) {
        unobservedValues = newValue
        version &+= 1
      }
    }
  }
  func openLink(_ url: URL) {
    guard let values else { return }
    Self.openURLAction(in: values)(url)
  }
  static func openURLAction(in values: NativeViewContext) -> @MainActor (URL) -> Void {
    let action =
      values.workspaceFileLinks?.openURLAction(fallback: values.openURL) ?? values.openURL
    return { action($0) }
  }
  #if os(macOS)
    var toolCodeWraps = true
    @ObservationIgnored var saveToolCodeWrap: (Bool) -> Void = {
      UserDefaults.standard.set($0, forKey: codeBlockWordWrapKey)
    }
    var toolCodeWrapBinding: NativeValue<Bool> {
      NativeValue(
        get: { self.toolCodeWraps },
        set: {
          self.toolCodeWraps = $0
          self.saveToolCodeWrap($0)
        })
    }
    func onNextCodeWrapChange(_ action: @escaping @MainActor @Sendable () -> Void) {
      _ = withObservationTracking {
        toolCodeWraps
      } onChange: {
        Task { @MainActor in action() }
      }
    }
  #else
    var toolCodeWraps: Bool { true }
    func onNextCodeWrapChange(_ action: @escaping @MainActor @Sendable () -> Void) {}
  #endif
}
@MainActor final class TranscriptCodeWrapWatcher {
  private var observing = false
  func watch(
    in environment: TranscriptTableEnvironment, onChange: @escaping @MainActor @Sendable () -> Void
  ) {
    guard !observing else { return }
    observing = true
    environment.onNextCodeWrapChange { [weak self] in
      guard let self else { return }
      self.observing = false
      onChange()
    }
  }
  func watch(
    details: [DetailSection], in environment: TranscriptTableEnvironment,
    onChange: @escaping @MainActor @Sendable () -> Void
  ) { if details.contains(where: \.isCode) { watch(in: environment, onChange: onChange) } }
}
@MainActor final class TranscriptObservation {
  private(set) var isActive = false
  private var generation = 0
  func reset() {
    isActive = false
    generation &+= 1
  }
  func track<Value>(
    when shouldTrack: Bool = true, _ read: () -> Value,
    onChange: @escaping @MainActor @Sendable () -> Void
  ) -> Value {
    guard shouldTrack, !isActive else { return read() }
    isActive = true
    generation &+= 1
    let token = generation
    return withObservationTracking(read) { [weak self] in
      MainRunLoop.onMain {
        guard let self, self.generation == token else { return }
        self.isActive = false
        onChange()
      }
    }
  }
  func retrack<Value>(
    _ read: () -> Value, onChange: @escaping @MainActor @Sendable () -> Void
  ) -> Value {
    reset()
    return track(read, onChange: onChange)
  }
}
@MainActor final class TranscriptLinkWatcher {
  private var checkTask: Task<Void, Never>?
  private let observer = TranscriptObservation()
  func linkedPaths(
    for cited: [CitedPath], links: WorkspaceFileLinks?,
    onChange: @escaping @MainActor @Sendable (Bool) -> Void
  ) -> [URL?] {
    guard let links, !cited.isEmpty else { return [] }
    let scope = links.scope
    let linked = observer.retrack {
      cited.map { links.link(for: $0) }
    } onChange: { [weak links] in
      onChange(links?.scope != scope)
    }
    return linked.contains { $0 != nil } ? linked : []
  }
  func restart(attached: Bool, cited: [CitedPath], links: WorkspaceFileLinks?) {
    stop()
    start(attached: attached, cited: cited, links: links)
  }
  func stop() {
    checkTask?.cancel()
    checkTask = nil
  }
  func start(attached: Bool, cited: [CitedPath], links: WorkspaceFileLinks?) {
    guard checkTask == nil, attached, !cited.isEmpty, let links else { return }
    checkTask = Task { await links.check(cited) }
  }
}
struct TranscriptStatusPresentation {
  let title: String
  let symbol: String
  let identifier: String
  let isInterrupted: Bool
  let tint: ThemeColor?
  let isEmphasized: Bool
  init?(_ accessory: TranscriptTableAccessory, rowID: String, locale: Locale) {
    switch accessory {
    case .interrupted:
      var resource = InterruptedLabel.title
      resource.locale = locale
      (title, symbol, identifier, isInterrupted, tint, isEmphasized) = (
        String(localized: resource), InterruptedLabel.symbol,
        InterruptedLabel(rowID: rowID).identifier, true, nil, false
      )
    case .startupDelivery(let outcome):
      let delivery = StartupDeliveryLabel(outcome: outcome, rowID: rowID)
      var resource = delivery.title
      resource.locale = locale
      (title, symbol, identifier, isInterrupted, tint, isEmphasized) = (
        String(localized: resource), StartupDeliveryLabel.symbol, delivery.identifier, false, nil,
        false
      )
    case .promptState(let state):
      (title, symbol, identifier, isInterrupted, tint, isEmphasized) = (
        state.title(locale: locale), state.symbol, "prompt-state-\(rowID)", false, state.color, true
      )
    default: return nil
    }
  }
}
class TranscriptFlippedView: NativeView { @objc dynamic func attachmentChanged() {} }
class TranscriptNativeCellView: TranscriptFlippedView {
  var shown: TranscriptTableShown?
  var idealHeight: CGFloat = 0
  var flashView: NativeView?
  var flashingRowID: String?
  var flashFading: Task<Void, Never>?
  #if os(macOS)
    var idealSizeChanged: ((any TranscriptTableCell) -> Void)?
    @objc dynamic func settle() {}
    func notifyRowSizeChanged() {
      if let cell = self as? any TranscriptTableCell { idealSizeChanged?(cell) }
    }
    func setRowSizeChanged(_ handler: @escaping () -> Void) {
      idealSizeChanged = { _ in handler() }
    }
  #else
    var sizeChanged: ((any TranscriptCollectionRowView) -> Void)?
    var rowView: UIView { self }
    func idealHeight(at width: CGFloat) -> CGFloat { idealHeight }
    func notifyRowSizeChanged() {
      if let row = self as? any TranscriptCollectionRowView { sizeChanged?(row) }
    }
    func setRowSizeChanged(_ handler: @escaping () -> Void) { sizeChanged = { _ in handler() } }
  #endif
  func didLeaveScreen() { (self as? any TranscriptFlashRow)?.endFlash() }
}
@MainActor protocol TranscriptFlashRow: TranscriptNativeRowProtocol
where Self: TranscriptNativeCellView {
  var style: TranscriptNativeTextStyle { get }
  var flashFrame: CGRect { get }
}
extension TranscriptFlashRow {
  static var flashHold: Duration { .seconds(0.6) }
  static var flashFade: TimeInterval { 0.9 }
  func showFlash(_ flashedRowID: String?) {
    guard let id = shown?.id, flashedRowID == id else {
      endFlash()
      return
    }
    guard flashingRowID != id else { return }
    flashingRowID = id
    let view = flashView ?? makeFlashView()
    let warning = style.environment.values.map { values in
      ThemeColor.warning.resolve(in: values).withAlphaComponent(
        values.colorScheme == .dark ? 0.24 : 0.16)
    }
    view.setSurface(background: warning, cornerRadius: Theme.Radius.medium)
    view.frame = flashFrame
    view.setOpacity(1)
    view.isHidden = false
    flashFading?.cancel()
    flashFading = Task { [weak self] in
      do { try await Task.sleep(for: Theme.Timing.pause(Self.flashHold)) } catch { return }
      self?.fadeFlash()
    }
  }
  func endFlash() {
    flashFading?.cancel()
    (flashFading, flashingRowID) = (nil, nil)
    flashView?.isHidden = true
  }
  func fadeFlash() {
    guard let view = flashView else { return }
    let reduceMotion = style.environment.values?.accessibilityReduceMotion ?? false
    view.fadeOpacity(to: 0, duration: Self.flashFade, animated: !reduceMotion)
  }
  func makeFlashView() -> NativeView {
    let view = TranscriptFlashBackdropView(frame: .zero)
    view.setSurface(cornerRadius: Theme.Radius.medium)
    insertAtBack(view)
    flashView = view
    return view
  }
}
final class TranscriptFlashBackdropView: NativeView {
  override init(frame: CGRect) {
    super.init(frame: frame)
    setInteractionEnabled(false)
    configureAccessibility(isElement: false)
  }
  required init?(coder: NSCoder) { nil }
}
@MainActor final class TranscriptSecondClock {
  private var task: Task<Void, Never>?
  func update(running: Bool, immediate: Bool = false, tick: @escaping @MainActor () -> Void) {
    guard running else {
      stop()
      return
    }
    if immediate { tick() }
    guard task == nil else { return }
    task = Task {
      while !Task.isCancelled {
        do { try await Task.sleep(for: .seconds(1)) } catch { return }
        tick()
      }
    }
  }
  func stop() {
    task?.cancel()
    task = nil
  }
}
@MainActor final class TranscriptCopyReset {
  private var task: Task<Void, Never>?
  func cancel() {
    task?.cancel()
    task = nil
  }
  func schedule(_ reset: @escaping @MainActor () -> Void) {
    task?.cancel()
    task = Task {
      do { try await Task.sleep(for: Theme.Timing.pause(.seconds(1.5))) } catch { return }
      reset()
    }
  }
}
nonisolated enum TranscriptChevron {
  static func symbol(expanded: Bool, rtl: Bool) -> String {
    expanded ? "chevron.down" : (rtl ? "chevron.left" : "chevron.right")
  }
}
nonisolated extension CGRect {
  static func rtl(
    leading: CGFloat, top: CGFloat, width: CGFloat, height: CGFloat, in containerWidth: CGFloat,
    rtl: Bool
  ) -> CGRect {
    CGRect(
      x: rtl ? containerWidth - leading - width : leading, y: top, width: width, height: height)
  }
}
extension NativeSlot {
  func apply(update: (NativeView) -> Void, make: () -> NativeView) {
    if let mounted = content { update(mounted) } else { content = make() }
  }
}
extension NativeView {
  func applyCardSurface(
    in values: NativeViewContext, radius: CGFloat = Theme.Radius.medium, border: NativeColor? = nil,
    continuous: Bool = true
  ) {
    setSurface(
      background: ThemeColor.surface.resolve(in: values),
      border: border ?? ThemeColor.border.resolve(in: values),
      borderWidth: values.colorSchemeContrast == .increased ? 1.5 : 0.5, cornerRadius: radius,
      continuous: continuous)
  }
  func fadeOpacity(
    to value: CGFloat, duration: TimeInterval, animated: Bool,
    completion: (@MainActor @Sendable () -> Void)? = nil
  ) {
    guard animated, Theme.Motion.isEnabled else {
      setOpacity(value)
      completion?()
      return
    }
    animateOpacity(to: value, duration: duration, completion: completion)
  }
  func mount<View: NativeView>(_ slot: inout View?, make: () -> View) -> View {
    if let existing = slot {
      if existing.parentView !== self { addSubview(existing) }
      return existing
    }
    let created = make()
    slot = created
    addSubview(created)
    return created
  }
}
@discardableResult func detachView<View: NativeView>(_ slot: inout View?) -> Bool {
  guard let view = slot else { return false }
  view.removeFromSuperview()
  slot = nil
  return true
}
extension NativeIcon {
  func showSymbol(
    _ name: String, pointSize: CGFloat, weight: NativeFont.Weight = .regular,
    tint: NativeColor? = nil
  ) {
    image = NativeImage.symbol(name, pointSize: pointSize, weight: weight)
    if let tint { applyIconTint(tint) }
  }
  var symbolSize: CGSize { image?.size ?? .zero }
}
final class TranscriptRowColumn: NativeSlot {
  var context = NativeViewContext()
  var bottom: CGFloat = 0
  var alwaysInset = false
  private var flash: ThemeBackdrop?
  func setFlash(_ active: Bool) {
    guard active != (flash != nil) else { return }
    detachView(&flash)
    if active {
      let highlight = ThemeBackdrop(.card(tint: .warning), in: context, radius: 8)
      highlight.setOpacity(0.22)
      addSubview(highlight)
      flash = highlight
    }
  }
  private func column(_ width: CGFloat) -> (x: CGFloat, width: CGFloat) {
    if context.transcriptAppearance.isCLI && !alwaysInset { return (0, width) }
    let metrics = TranscriptTableTextMetrics(
      width: width, layoutWidth: context.layoutWidth,
      maxWidth: context.transcriptAppearance.contentWidth.maxWidth,
      hasHinge: context.hasDeviceHinge, isRightToLeft: context.isRightToLeft)
    return (metrics.columnX, metrics.columnWidth)
  }
  override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    let width = limit.width ?? bounds.width
    let height = content?.contentSizeThatFits(width: column(width).width).height ?? 0
    return CGSize(width: width, height: height + bottom)
  }
  override func arrange(in rect: CGRect) {
    let metrics = column(rect.width)
    let area = CGRect(
      x: rect.minX + metrics.x, y: rect.minY, width: metrics.width,
      height: max(0, rect.height - bottom))
    content?.place(in: area)
    flash?.place(in: area)
  }
}
@MainActor private func banner(_ view: NativeView, in context: NativeViewContext) -> NativeView {
  guard context.transcriptAppearance.isCLI else { return view }
  let column = TranscriptRowColumn(content: view)
  (column.context, column.alwaysInset) = (context, true)
  return column
}
@MainActor struct TranscriptTableHeaderView {
  let header: TranscriptTableHeader
  func makeView(in context: NativeViewContext) -> NativeView {
    let isCLI = context.transcriptAppearance.isCLI
    let spacing = Self.rowGap(isCLI: isCLI)
    let stack = NativeStack(
      .vertical, spacing: spacing,
      insets: .init(
        top: Self.topPadding(isCLI: isCLI, hasHinge: context.hasDeviceHinge),
        bottom: hasContent ? spacing : 0))
    if header.history != .none {
      let centered = NativeStack(.horizontal)
      centered.appendSpace()
      switch header.history {
      case .loading:
        centered.append(
          LoadingCaptionView(title: TranscriptTableHeader.History.loadingTitle).named(
            TranscriptTableHeader.History.loadingIdentifier))
      case .offersOlder:
        centered.append(
          ContentAction(
            TranscriptTableHeader.History.loadTitle,
            symbol: TranscriptTableHeader.History.loadSymbol, in: context
          ) { context.conversationActions.loadOlder?() }.named(
            TranscriptTableHeader.History.loadIdentifier))
      case .none: break
      }
      centered.appendSpace()
      stack.append(centered)
    }
    if let plan = header.plan {
      stack.append(banner(PlanCard(section: plan).makeView(in: context), in: context))
    }
    if let superseded = header.superseded, let target = superseded.sessionId {
      let open =
        context.conversationActions.openSession.map { open in
          [ContentAction("Open", in: context) { open(target) }.named("session-open-successor")]
        } ?? []
      stack.append(
        banner(
          StatusBanner(
            kind: .notice, title: superseded.title, detail: superseded.summary,
            identifier: "session-superseded", actions: open
          ).makeView(in: context), in: context))
    }
    if let empty = header.empty {
      stack.append(banner(EmptyTranscriptView(state: empty).makeView(in: context), in: context))
    }
    return stack
  }
  static func topPadding(isCLI: Bool, hasHinge: Bool = false) -> CGFloat {
    hasHinge ? Theme.Spacing.small : Theme.Spacing.extraLarge + 1 + rowGap(isCLI: isCLI)
  }
  static func rowGap(isCLI: Bool) -> CGFloat { isCLI ? CLIMetrics.blockGap : Theme.Spacing.row }
  private var hasContent: Bool {
    header.history != .none || header.plan != nil || header.superseded != nil || header.empty != nil
  }
}
@MainActor struct TranscriptTableFooterView {
  let footer: TranscriptTableFooter
  func makeView(in context: NativeViewContext) -> NativeView {
    let actions = context.conversationActions
    let stack = NativeStack(
      .vertical, spacing: TranscriptTableHeaderView.rowGap(isCLI: footer.isCLI),
      insets: .init(
        bottom: Self.bottomPadding(
          isCLI: footer.isCLI, hasContent: hasContent, hasHinge: context.hasDeviceHinge)))
    if let decisions = footer.decisions {
      stack.append(
        banner(
          InlineDecisions(state: decisions, actions: actions).makeView(in: context), in: context))
    }
    if let startup = footer.startup {
      if startup.details.first?.text == "failed" {
        let error = startup.details.first { $0.id == "error" }?.text ?? ""
        stack.append(
          StatusBanner(
            kind: .failure, title: startup.summary, detail: error, copyText: error,
            identifier: "sandbox-failed"
          ).makeView(in: context))
      } else {
        stack.append(LoadingCaptionView(title: startup.summary).named("startup-line"))
      }
    }
    if let working = footer.working {
      stack.append(
        footer.isCLI
          ? CLIWorkingLine(isBlocked: working.isBlocked, startedAt: working.startedAt).makeView(
            in: context)
          : WorkingIndicator(isBlocked: working.isBlocked, startedAt: working.startedAt).makeView(
            in: context))
    }
    if let failure = footer.turnFailure {
      let resume =
        actions.resume.map {
          [ContentAction("Resume session", in: context, action: $0).named("turn-failure-resume")]
        } ?? []
      stack.append(
        banner(
          StatusBanner(
            kind: .failure, title: "The last turn failed", detail: failure, copyText: failure,
            identifier: "turn-failure", actions: resume
          ).makeView(in: context), in: context))
    }
    if let error = footer.sessionError {
      stack.append(
        banner(
          ErrorBanner(message: error, dismiss: actions.dismissError, retry: actions.retry).makeView(
            in: context), in: context))
    }
    return stack
  }
  static func bottomPadding(isCLI: Bool, hasContent: Bool, hasHinge: Bool = false) -> CGFloat {
    guard hasContent else { return 1 }
    return hasHinge ? Theme.Spacing.small : TranscriptTableHeaderView.rowGap(isCLI: isCLI) + 1
  }
  private var hasContent: Bool {
    footer.decisions != nil || footer.startup != nil || footer.working != nil
      || footer.turnFailure != nil || footer.sessionError != nil
  }
}
struct TranscriptTableShown: Equatable {
  var id: String
  var version: Int
  var width: CGFloat
}
enum TranscriptTableCellKind: Hashable {
  case hosted(TranscriptTableRowKind)
  case text(TranscriptTableRowKind)
  case cliText(TranscriptTableRowKind)
  case native(TranscriptTableRowKind)
  case toolSummary
  case smartRouting
  case sentMessage
  #if os(macOS)
    case systemNotice
    case retry
    case activityMarker
    case disclosure(MacActivityDisclosureKind)
  #endif
  var isHosted: Bool {
    if case .hosted = self { return true }
    return false
  }
}
@MainActor struct TranscriptTableCellPool<Cell> {
  var parkedLimit = 48
  var spareLimit = 4
  private var parked: [String: Cell] = [:]
  private var order: [String] = []
  private var spares: [TranscriptTableCellKind: [Cell]] = [:]
  private let shownID: (Cell) -> String?
  private let kindOf: (Cell) -> TranscriptTableCellKind?
  init(shownID: @escaping (Cell) -> String?, kind: @escaping (Cell) -> TranscriptTableCellKind?) {
    (self.shownID, kindOf) = (shownID, kind)
  }
  func parkedCell(for id: String) -> Cell? { parked[id] }
  mutating func take(id: String, kind: TranscriptTableCellKind) -> Cell? {
    if let cell = parked.removeValue(forKey: id) {
      order.removeAll { $0 == id }
      guard kindOf(cell) == kind else {
        spare(cell)
        return take(id: id, kind: kind)
      }
      return cell
    }
    if let cell = spares[kind]?.popLast() { return cell }
    guard parked.count >= parkedLimit,
      let oldest = order.first(where: { parked[$0].map(kindOf) == kind }),
      let cell = parked.removeValue(forKey: oldest)
    else { return nil }
    order.removeAll { $0 == oldest }
    return cell
  }
  mutating func park(_ cell: Cell) {
    guard let id = shownID(cell) else {
      spare(cell)
      return
    }
    if let other = parked[id], (other as AnyObject) !== (cell as AnyObject) { spare(other) }
    parked[id] = cell
    order.removeAll { $0 == id }
    order.append(id)
    while order.count > parkedLimit {
      if let cell = parked.removeValue(forKey: order.removeFirst()) { spare(cell) }
    }
  }
  mutating func keep(where contains: (String) -> Bool) {
    for id in order where !contains(id) {
      if let cell = parked.removeValue(forKey: id) { spare(cell) }
    }
    order.removeAll { !contains($0) }
  }
  private mutating func spare(_ cell: Cell) {
    guard let kind = kindOf(cell), spares[kind, default: []].count < spareLimit else { return }
    spares[kind, default: []].append(cell)
  }
}
#if os(macOS)
  typealias TranscriptOverlayToggle = TranscriptMessageActionButton
  extension TranscriptFlippedView {
    override var isFlipped: Bool { true }
    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      attachmentChanged()
    }
  }
  extension TranscriptFlashBackdropView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
  }
  extension NativeImage {
    static func symbol(_ name: String) -> NativeImage? {
      NSImage(systemSymbolName: name, accessibilityDescription: nil)
    }
  }
  extension NativeIcon {
    fileprivate func applyIconTint(_ tint: NativeColor) { contentTintColor = tint }
  }
  extension NativeView {
    func ensureHoverTracking(
      _ slot: inout NSTrackingArea?,
      options: NSTrackingArea.Options = [
        .mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect,
      ]
    ) {
      guard slot == nil else { return }
      let area = NSTrackingArea(rect: .zero, options: options, owner: self)
      addTrackingArea(area)
      slot = area
    }
    fileprivate func animateOpacity(
      to value: CGFloat, duration: TimeInterval, completion: (@MainActor @Sendable () -> Void)?
    ) {
      NSAnimationContext.runAnimationGroup { context in
        context.duration = duration
        context.timingFunction = CAMediaTimingFunction(name: .easeOut)
        animator().alphaValue = value
      } completionHandler: {
        MainActor.assumeIsolated { completion?() }
      }
    }
    func setAccessibilityLabelOptional(_ label: String?) {
      setAccessibilityLabel(label)
      (self as? NSControl)?.cell?.setAccessibilityLabel(label)
    }
    func setAccessibilityValueOptional(_ value: String?) {
      setAccessibilityValue(value)
      (self as? NSControl)?.cell?.setAccessibilityValue(value)
    }
    func setAccessibilityHelpOptional(_ help: String?) {
      setAccessibilityHelp(help)
      (self as? NSControl)?.cell?.setAccessibilityHelp(help)
    }
    func setTranscriptAccessibilityOrder(_ elements: [Any]?) {
      setAccessibilityChildrenInNavigationOrder(
        elements?.compactMap { $0 as? any NSAccessibilityElementProtocol })
    }
    func applyLayoutDirection(_ rtl: Bool) {}
  }
  extension NativeButtonBase {
    func setPrimaryAction(target: AnyObject, action: Selector) {
      (self.target, self.action) = (target, action)
    }
    func setAccessibilityExpandedState(_ expanded: Bool) {
      setAccessibilityExpanded(expanded)
      cell?.setAccessibilityExpanded(expanded)
    }
    func setLineBreakMode(_ mode: NSLineBreakMode) { cell?.lineBreakMode = mode }
    func styleCaptionLink(font: NativeFont) {
      (self.font, lineBreakMode, alignment) = (font, .byTruncatingTail, .left)
    }
  }
  extension NativeLabel {
    static var transcriptLabelInset: CGFloat { TranscriptTableFoldButton.labelInset }
  }
  extension NativeColor {
    static var transcriptQuaternaryLabel: NativeColor { .quaternaryLabelColor }
  }
  extension TranscriptOverlayToggle {
    static func makeOverlayToggle() -> TranscriptOverlayToggle {
      let button = TranscriptMessageActionButton()
      (button.title, button.isBordered) = ("", false)
      return button
    }
    func setToggleHover(_ color: NativeColor?) { hoverColor = color }
    func setPointerInteractive(_ enabled: Bool) {}
  }
  @MainActor protocol TranscriptTableCell: NSView {
    var shown: TranscriptTableShown? { get }
    var kind: TranscriptTableCellKind? { get }
    var idealSizeChanged: ((any TranscriptTableCell) -> Void)? { get set }
    func show(_ row: TranscriptTableRow, version: Int, width: CGFloat)
    var idealHeight: CGFloat { get }
    func settle()
  }
  extension TranscriptTableCellPool where Cell == any TranscriptTableCell {
    init() { self.init(shownID: { $0.shown?.id }, kind: { $0.kind }) }
  }
  final class TranscriptTableClipView: NSClipView {
    var reflectsScroll = false
    weak var owner: TranscriptTableController?
    override func constrainBoundsRect(_ proposedBounds: NSRect) -> NSRect {
      let constrained = super.constrainBoundsRect(proposedBounds)
      guard !reflectsScroll, proposedBounds.origin.y.isFinite, let owner else { return constrained }
      let origin = owner.clipWillMove(to: constrained.origin)
      guard origin != constrained.origin else { return constrained }
      return super.constrainBoundsRect(NSRect(origin: origin, size: constrained.size))
    }
    override func setFrameSize(_ newSize: NSSize) {
      owner?.viewportWillResize(to: newSize)
      super.setFrameSize(newSize)
      owner?.viewportResized()
    }
  }
  final class TranscriptTableScrollView: NSScrollView, RoutedScroller {
    weak var owner: TranscriptTableController?
    let edgeMask = CAGradientLayer()
    override func reflectScrolledClipView(_ clipView: NSClipView) {
      let clip = clipView as? TranscriptTableClipView
      let wasReflecting = clip?.reflectsScroll ?? false
      clip?.reflectsScroll = true
      defer { clip?.reflectsScroll = wasReflecting }
      super.reflectScrolledClipView(clipView)
    }
    override func scrollWheel(with event: NSEvent) { ScrollGestureRouter.deliver(event, to: self) }
    var isOutermost: Bool { true }
    func accepts(_ event: NSEvent) -> Bool { true }
    func scroll(for event: NSEvent) {
      owner?.readerScrolled()
      super.scrollWheel(with: event)
    }
    override func invalidateIntrinsicContentSize() {}
    override func viewWillMove(toWindow newWindow: NSWindow?) {
      if unsafe newWindow !== window { owner?.resumeCursorRects() }
      super.viewWillMove(toWindow: newWindow)
    }
    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      owner?.watchColumns()
    }
    override func viewWillStartLiveResize() {
      super.viewWillStartLiveResize()
      owner?.liveResizeChanged(true)
    }
    override func viewDidEndLiveResize() {
      super.viewDidEndLiveResize()
      owner?.liveResizeChanged(false)
    }
    override func tile() {
      super.tile()
      updateEdgeMask()
    }
    func updateEdgeMask() {
      let height = bounds.height
      let top = min(max(0, contentInsets.top), height / 2)
      let bottom = min(max(0, contentInsets.bottom), height / 2)
      guard height > 0, top > 0 || bottom > 0 else {
        layer?.mask = nil
        return
      }
      wantsLayer = true
      CATransaction.withoutActions {
        let (clear, opaque) = (CGColor(gray: 0, alpha: 0), CGColor(gray: 0, alpha: 1))
        let (first, last) = isFlipped ? (top, bottom) : (bottom, top)
        (edgeMask.frame, edgeMask.colors, edgeMask.startPoint, edgeMask.endPoint) = (
          bounds, [clear, opaque, opaque, clear], CGPoint(x: 0.5, y: 0), CGPoint(x: 0.5, y: 1)
        )
        edgeMask.locations = [0, first / height, 1 - last / height, 1].map {
          // swiftlint:disable:next legacy_objc_type
          NSNumber(value: Double($0))
        }
        if layer?.mask !== edgeMask { layer?.mask = edgeMask }
      }
    }
  }
  final class TranscriptTableNSView: NSTableView, MessageTextKeyScrolling {
    weak var owner: TranscriptTableController?
    var defersPrependViewport = false
    private(set) var isSettingFrameSize = false
    private var holdsKeyboard = false
    override func setFrameSize(_ newSize: NSSize) {
      let wasSettingSize = isSettingFrameSize
      isSettingFrameSize = true
      defer { isSettingFrameSize = wasSettingSize }
      super.setFrameSize(newSize)
    }
    override var visibleRect: NSRect { defersPrependViewport ? .zero : super.visibleRect }
    override func validateProposedFirstResponder(_ responder: NSResponder, for event: NSEvent?)
      -> Bool
    { true }
    override var acceptsFirstResponder: Bool {
      if holdsKeyboard { return true }
      guard let window = unsafe window, window.keyViewSelectionDirection != .directSelection else {
        return false
      }
      return shownRowViews.contains { $0.containsKeyView }
    }
    override func becomeFirstResponder() -> Bool {
      guard super.becomeFirstResponder() else { return false }
      guard !holdsKeyboard, let window = unsafe window else { return true }
      let direction = window.keyViewSelectionDirection
      MainRunLoop.onMain { [weak self] in
        guard let self, let window = unsafe self.window, window.firstResponder === self else {
          return
        }
        if !window.autorecalculatesKeyViewLoop { window.recalculateKeyViewLoop() }
        if direction == .selectingPrevious {
          if let last = self.shownRowViews.last { window.selectKeyView(preceding: last.loopEnd) }
        } else if let first = self.shownRowViews.first {
          window.selectKeyView(following: first)
        }
      }
      return true
    }
    override func resignFirstResponder() -> Bool {
      let resigned = super.resignFirstResponder()
      if resigned { holdsKeyboard = false }
      return resigned
    }
    override func keyDown(with event: NSEvent) {
      if owner?.scrolls(for: event) == true { return }
      super.keyDown(with: event)
    }
    func scrollsForKey(_ event: NSEvent) -> Bool { owner?.scrolls(for: event) == true }
    override func willRemoveSubview(_ subview: NSView) {
      super.willRemoveSubview(subview)
      guard let window = unsafe window, let responder = window.firstResponder as? NSView,
        responder !== self, responder.isDescendant(of: subview)
      else { return }
      holdsKeyboard = true
      if !window.makeFirstResponder(self) { holdsKeyboard = false }
    }
    override func accessibilityRole() -> NSAccessibility.Role? { .group }
    // swiftlint:disable:next discouraged_optional_collection
    override func accessibilityChildren() -> [Any]? {
      owner?.accessibilityRows() ?? super.accessibilityChildren()
    }
  }
  final class TranscriptTableRowView: NSTableRowView {
    static let identifier = NSUserInterfaceItemIdentifier("transcript-row")
    static let loopLimit = 500
    let loopStart = TranscriptTableKeyLoopEdge(.start)
    let loopEnd = TranscriptTableKeyLoopEdge(.end)
    override init(frame frameRect: NSRect) {
      super.init(frame: frameRect)
      identifier = Self.identifier
      addSubviews([loopStart, loopEnd])
    }
    required init?(coder: NSCoder) { nil }
    override func layout() {
      super.layout()
      let (top, bottom) =
        isFlipped ? (bounds.minY, bounds.maxY - 1) : (bounds.maxY - 1, bounds.minY)
      let start = NSRect(x: bounds.minX, y: top, width: 1, height: 1)
      let end = NSRect(x: bounds.maxX - 1, y: bottom, width: 1, height: 1)
      if loopStart.frame != start { loopStart.frame = start }
      if loopEnd.frame != end { loopEnd.frame = end }
    }
    var containsKeyView: Bool {
      func acceptsTab(_ view: NSView) -> Bool {
        !view.isHidden && !(view is TranscriptTableKeyLoopEdge)
          && (view.canBecomeKeyView || view.subviews.contains(where: acceptsTab))
      }
      return !isHidden && subviews.contains(where: acceptsTab)
    }
    var firstKeyView: NSView? { keyViews.first }
    var lastKeyView: NSView? { keyViews.last }
    private var keyViews: [NSView] {
      var found: [NSView] = []
      var view = unsafe nextKeyView
      for _ in 0..<Self.loopLimit {
        guard let current = view, current !== self, current.isDescendant(of: self) else { break }
        if !(current is TranscriptTableKeyLoopEdge), current.canBecomeKeyView {
          found.append(current)
        }
        view = unsafe current.nextKeyView
      }
      return found
    }
  }
  final class TranscriptTableKeyLoopEdge: NSView {
    enum Edge {
      case start
      case end
    }
    let edge: Edge
    init(_ edge: Edge) {
      self.edge = edge
      super.init(frame: .zero)
    }
    required init?(coder: NSCoder) { nil }
    override var acceptsFirstResponder: Bool {
      guard let window = unsafe window else { return false }
      return window.keyViewSelectionDirection != .directSelection
    }
    override func becomeFirstResponder() -> Bool {
      guard let window = unsafe window, super.becomeFirstResponder() else { return false }
      let direction = window.keyViewSelectionDirection
      MainRunLoop.onMain { [weak self] in self?.passOn(direction) }
      return true
    }
    private func passOn(_ direction: NSWindow.SelectionDirection) {
      guard let window = unsafe window, window.firstResponder === self,
        let rowView = unsafe superview as? TranscriptTableRowView,
        let table = unsafe rowView.superview as? TranscriptTableNSView,
        TranscriptTableKeyLoopHops.take()
      else { return }
      let forward = direction != .selectingPrevious
      let target: NSView? =
        switch (edge, forward) {
        case (.end, true): table.keyView(after: rowView)
        case (.start, false): table.keyView(before: rowView)
        case (.end, false): rowView.lastKeyView ?? table.keyView(before: rowView)
        case (.start, true): rowView.firstKeyView ?? table.keyView(after: rowView)
        }
      if let target {
        table.give(target)
      } else if forward {
        table.leaveForward(from: self)
      } else {
        window.selectKeyView(preceding: table)
      }
    }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
  }
  @MainActor enum TranscriptTableKeyLoopHops {
    static let limit = 8
    static let burst: CFTimeInterval = 0.02
    private static var last: CFTimeInterval = 0
    private static var hops = 0
    static func take() -> Bool {
      let now = CACurrentMediaTime()
      if now - last > burst { hops = 0 }
      (last, hops) = (now, hops + 1)
      return hops <= limit
    }
  }
  extension TranscriptTableNSView {
    var shownRowViews: [TranscriptTableRowView] {
      var rows: [(Int, TranscriptTableRowView)] = []
      enumerateAvailableRowViews { rowView, row in
        if let rowView = rowView as? TranscriptTableRowView { rows.append((row, rowView)) }
      }
      return rows.sorted { $0.0 < $1.0 }.map(\.1)
    }
    func keyView(after rowView: TranscriptTableRowView) -> NSView? {
      let rows = shownRowViews
      guard let index = rows.firstIndex(where: { $0 === rowView }) else { return nil }
      return rows[(index + 1)...].lazy.compactMap(\.firstKeyView).first
    }
    func keyView(before rowView: TranscriptTableRowView) -> NSView? {
      let rows = shownRowViews
      guard let index = rows.firstIndex(where: { $0 === rowView }) else { return nil }
      return rows[..<index].reversed().lazy.compactMap(\.lastKeyView).first
    }
    func give(_ view: NSView) {
      guard let window = unsafe window, window.makeFirstResponder(view) else { return }
      view.scrollToVisible(view.bounds)
    }
    func leaveForward(from edge: NSView) {
      guard let window = unsafe window else { return }
      let transcript: NSView = enclosingScrollView ?? self
      var view = unsafe edge.nextKeyView
      for _ in 0..<TranscriptTableRowView.loopLimit {
        guard let current = view else { break }
        if !current.isDescendant(of: transcript) {
          if current.canBecomeKeyView {
            window.makeFirstResponder(current)
          } else {
            window.selectKeyView(following: current)
          }
          return
        }
        view = unsafe current.nextKeyView
      }
      window.selectKeyView(following: self)
    }
  }
#else
  typealias TranscriptOverlayToggle = TouchPrimaryActionButton
  extension TranscriptFlippedView {
    override func didMoveToWindow() {
      super.didMoveToWindow()
      attachmentChanged()
    }
  }
  extension NativeImage {
    static func symbol(_ name: String) -> NativeImage? { UIImage(systemName: name) }
  }
  extension NativeIcon { fileprivate func applyIconTint(_ tint: NativeColor) { tintColor = tint } }
  extension NativeView {
    fileprivate func animateOpacity(
      to value: CGFloat, duration: TimeInterval, completion: (@MainActor @Sendable () -> Void)?
    ) {
      UIView.animate(
        withDuration: duration, delay: 0, options: .curveEaseOut,
        animations: { self.alpha = value }, completion: { _ in completion?() })
    }
    func setAccessibilityLabelOptional(_ label: String?) { accessibilityLabel = label }
    func setAccessibilityValueOptional(_ value: String?) { accessibilityValue = value }
    func setAccessibilityHelpOptional(_ help: String?) { accessibilityHint = help }
    func setTranscriptAccessibilityOrder(_ elements: [Any]?) { accessibilityElements = elements }
    func applyLayoutDirection(_ rtl: Bool) {
      semanticContentAttribute = rtl ? .forceRightToLeft : .forceLeftToRight
    }
  }
  extension NativeButtonBase {
    func setPrimaryAction(target: AnyObject, action: Selector) {
      addTarget(target, action: action, for: .primaryActionTriggered)
    }
    func setPrimaryAction(_ perform: @escaping @MainActor () -> Void) {
      addAction(UIAction { _ in perform() }, for: .primaryActionTriggered)
    }
    func setAccessibilityExpandedState(_ expanded: Bool) {}
    func setLineBreakMode(_ mode: NSLineBreakMode) { titleLabel?.lineBreakMode = mode }
    func styleCaptionLink(font: NativeFont) {
      contentHorizontalAlignment = .leading
      configuration?.titleLineBreakMode = .byTruncatingTail
      configuration?.titleTextAttributesTransformer = .init { incoming in
        var attributes = incoming
        attributes.font = font
        return attributes
      }
    }
  }
  extension NativeLabel { static var transcriptLabelInset: CGFloat { 0 } }
  extension NativeColor { static var transcriptQuaternaryLabel: NativeColor { .quaternaryLabel } }
  extension TranscriptOverlayToggle {
    static func makeOverlayToggle() -> TranscriptOverlayToggle {
      TouchPrimaryActionButton(type: .custom)
    }
    func setToggleHover(_ color: NativeColor?) {}
    func setPointerInteractive(_ enabled: Bool) { isPointerInteractionEnabled = enabled }
  }
#endif
