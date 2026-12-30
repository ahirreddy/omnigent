import CoreGraphics
import Foundation
import Observation
import OmnigentCoreFFI
import OmnigentPlatform
import QuartzCore

#if os(macOS)
  import AppKit
  typealias TranscriptNativeRowProtocol = TranscriptTableCell
  private typealias RowView = TranscriptTableRowView
  private typealias LoopEdge = TranscriptTableKeyLoopEdge
#else
  import UIKit
  typealias TranscriptNativeRowProtocol = TranscriptCollectionRowView
#endif

private typealias CellKind = TranscriptTableCellKind
private typealias Header = TranscriptTableHeader

nonisolated func alignRTL(_ rtl: Bool) -> NSTextAlignment { rtl ? .right : .left }
func cancelTask(_ slot: inout Task<Void, Never>?) {
  slot?.cancel()
  slot = nil
}
extension MainRunLoop {
  nonisolated static func onMain(
    after seconds: TimeInterval, _ work: @escaping @MainActor @Sendable () -> Void
  ) { perform(after: seconds) { MainActor.assumeIsolated { work() } } }
}
@MainActor @Observable final class TranscriptTableEnvironment {
  @ObservationIgnored private(set) var unobservedValues: TabCtx?
  @ObservationIgnored private(set) var version: UInt64 = 0
  var values: TabCtx? {
    get {
      access(keyPath: \.values)
      return unobservedValues
    }
    set {
      withMutation(keyPath: \.values) { (unobservedValues, version) = (newValue, version &+ 1) }
    }
  }
  func openLink(_ url: URL) { if let values { Self.openURLAction(in: values)(url) } }
  static func openURLAction(in ctx: TabCtx) -> @MainActor (URL) -> Void {
    let act = ctx.workspaceFileLinks?.openURLAction(fallback: ctx.openURL) ?? ctx.openURL
    return { act($0) }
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
    func onNextCodeWrapChange(_ act: @escaping @MainActor @Sendable () -> Void) {
      _ = withObservationTracking({ toolCodeWraps }, onChange: { Task { @MainActor in act() } })
    }
  #else
    var toolCodeWraps: Bool { true }
    func onNextCodeWrapChange(_ act: @escaping @MainActor @Sendable () -> Void) {}
  #endif
}
@MainActor final class TranscriptCodeWrapWatcher {
  private var observing = false
  func watch(in env: TranscriptTableEnvironment, onChange: @escaping @MainActor @Sendable () -> Void) {
    guard !observing else { return }
    observing = true
    env.onNextCodeWrapChange { [weak self] in
      self?.observing = false
      if self != nil { onChange() }
    }
  }
  func watch(
    details: [DetailSection], in env: TranscriptTableEnvironment,
    onChange: @escaping @MainActor @Sendable () -> Void
  ) { if details.contains(where: \.isCode) { watch(in: env, onChange: onChange) } }
}
@MainActor final class TranscriptObservation {
  private(set) var isActive = false
  private var generation = 0
  func reset() { (isActive, generation) = (false, generation &+ 1) }
  func track<Value>(
    when shouldTrack: Bool = true, _ read: () -> Value,
    onChange: @escaping @MainActor @Sendable () -> Void
  ) -> Value {
    guard shouldTrack, !isActive else { return read() }
    (isActive, generation) = (true, generation &+ 1)
    let tok = generation
    return withObservationTracking(
      read,
      onChange: { [weak self] in
        MainRunLoop.onMain {
          guard let self, self.generation == tok else { return }
          self.isActive = false
          onChange()
        }
      })
  }
  func retrack<Value>(_ read: () -> Value, onChange: @escaping @MainActor @Sendable () -> Void) -> Value {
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
    let linked = observer.retrack(
      { cited.map { links.link(for: $0) } },
      onChange: { [weak links] in onChange(links?.scope != scope) })
    return linked.contains { $0 != nil } ? linked : []
  }
  func syncAttachment(_ attached: Bool, cited: [CitedPath], links: WorkspaceFileLinks?) {
    if attached { start(attached: true, cited: cited, links: links) } else { stop() }
  }
  func restart(attached: Bool, cited: [CitedPath], links: WorkspaceFileLinks?) {
    stop()
    start(attached: attached, cited: cited, links: links)
  }
  func stop() { cancelTask(&checkTask) }
  func start(attached: Bool, cited: [CitedPath], links: WorkspaceFileLinks?) {
    guard checkTask == nil, attached, !cited.isEmpty, let links else { return }
    checkTask = Task { await links.check(cited) }
  }
}
struct TranscriptStatusPresentation {
  let (title, symbol, identifier): (String, String, String)
  let (isInterrupted, isEmphasized): (Bool, Bool)
  let tint: ThemeColor?
  init?(_ acc: TranscriptTableAccessory, rowID: String, locale: Locale) {
    switch acc {
    case .interrupted:
      (title, symbol, identifier, isInterrupted, tint, isEmphasized) = (
        locale.locRes(InterruptedLabel.title), InterruptedLabel.symbol,
        InterruptedLabel(rowID: rowID).identifier, true, nil, false)
    case .startupDelivery(let outcome):
      let del = StartupDeliveryLabel(outcome: outcome, rowID: rowID)
      (title, symbol, identifier, isInterrupted, tint, isEmphasized) = (
        locale.locRes(del.title), StartupDeliveryLabel.symbol, del.identifier, false, nil, false)
    case .promptState(let state):
      (title, symbol, identifier, isInterrupted, tint, isEmphasized) = (
        state.title(locale: locale), state.symbol, "prompt-state-\(rowID)", false, state.color, true)
    default: return nil
    }
  }
}
class TranscriptFlippedView: NativeView {
  @objc dynamic func attachmentChanged() {}
  #if os(macOS)
    nonisolated override var isFlipped: Bool { true }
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
class TranscriptPassiveView: TranscriptFlippedView {
  #if os(macOS)
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
  #endif
}
class TranscriptNativeCellView: TranscriptFlippedView {
  var (shown, idealHeight, flashView, flashingRowID, flashFading) = (
    nil as TranscriptTableShown?, CGFloat(0), nil as NativeView?, nil as String?,
    nil as Task<Void, Never>?)
  #if os(macOS)
    var idealSizeChanged: ((any TranscriptTableCell) -> Void)?
    @objc dynamic func settle() {}
    func notifyRowSizeChanged() {
      if let cell = self as? any TranscriptTableCell { idealSizeChanged?(cell) }
    }
    func setRowSizeChanged(_ handler: @escaping () -> Void) { idealSizeChanged = { _ in handler() } }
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
@MainActor protocol TranscriptFlashRow: TranscriptNativeRowProtocol where Self: TranscriptNativeCellView {
  var style: TranscriptNativeTextStyle { get }
  var flashFrame: CGRect { get }
}
extension TranscriptFlashRow {
  static var flashHold: Duration { .seconds(0.6) }
  static var flashFade: TimeInterval { 0.9 }
  func showCurrentFlash(grouped: Bool = false) {
    if !grouped { showFlash(style.environment.values?.transcriptFocus?.flashedRowID) }
  }
  func syncFlashFrame() { if flashingRowID != nil { flashView?.frame = flashFrame } }
  func showFlash(_ flashedRowID: String?) {
    guard let id = shown?.id, flashedRowID == id else {
      endFlash()
      return
    }
    guard flashingRowID != id else { return }
    flashingRowID = id
    let view = flashView ?? {
      let backdrop = TranscriptPassiveView(frame: .zero)
      backdrop.setInteractionEnabled(false)
      backdrop.configureAccessibility(isElement: false)
      backdrop.setSurface(cornerRadius: Theme.Radius.medium)
      insertAtBack(backdrop)
      flashView = backdrop
      return backdrop
    }()
    let warn = style.environment.values.map {
      ThemeColor.warning.resolve(in: $0).withAlphaComponent($0.colorScheme == .dark ? 0.24 : 0.16)
    }
    view.setSurface(background: warn, cornerRadius: Theme.Radius.medium)
    (view.frame, view.isHidden) = (flashFrame, false)
    view.setOpacity(1)
    flashFading?.cancel()
    flashFading = Task { [weak self] in
      guard await pauseFor(Self.flashHold), let self, let view = flashView else { return }
      view.fadeOpacity(
        to: 0, duration: Self.flashFade,
        animated: !(style.environment.values?.accessibilityReduceMotion ?? false))
    }
  }
  func endFlash() {
    cancelTask(&flashFading)
    flashingRowID = nil
    flashView?.isHidden = true
  }
}
@MainActor final class TranscriptSecondClock {
  private var task: Task<Void, Never>?
  #if os(macOS)
    private var occlusionObserver: (any NSObjectProtocol)?
    private weak var observedWindow: NSWindow?
  #else
    private var visibilityObserver: VisibilityObserver?
    private weak var observedView: UIView?
  #endif
  isolated deinit { stop() }
  func update(
    running: Bool, in view: NativeView? = nil, immediate: Bool = false,
    tick: @escaping @MainActor () -> Void
  ) {
    guard running else {
      stop()
      return
    }
    #if os(macOS)
      if let view {
        let win = unsafe view.window
        if observedWindow !== win {
          if let occlusionObserver { NotificationCenter.default.removeObserver(occlusionObserver) }
          observedWindow = win
          occlusionObserver = win.map { window in
            NotificationCenter.default.addObserver(
              forName: NSWindow.didChangeOcclusionStateNotification, object: window, queue: .main
            ) { [weak self, weak view] _ in
              MainActor.assumeIsolated {
                guard let self, let view else { return }
                let visible = !view.isHiddenOrHasHiddenAncestor
                  && (unsafe view.window?.occlusionState.contains(.visible)) == true
                if visible {
                  self.startTask(immediate: true, tick: tick)
                } else {
                  cancelTask(&self.task)
                }
              }
            }
          }
        }
        let visible = !view.isHiddenOrHasHiddenAncestor
          && win?.occlusionState.contains(.visible) == true
        guard visible else {
          cancelTask(&task)
          return
        }
      }
    #else
      if let view {
        if observedView !== view || visibilityObserver == nil {
          observedView = view
          visibilityObserver = VisibilityObserver { [weak self, weak view] in
            guard let self, let view else { return }
            if view.isVisibleInWindow {
              self.startTask(immediate: true, tick: tick)
            } else {
              cancelTask(&self.task)
            }
          }
        }
        guard view.isVisibleInWindow else {
          cancelTask(&task)
          return
        }
      }
    #endif
    startTask(immediate: immediate, tick: tick)
  }
  private func startTask(immediate: Bool, tick: @escaping @MainActor () -> Void) {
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
    cancelTask(&task)
    #if os(macOS)
      if let occlusionObserver { NotificationCenter.default.removeObserver(occlusionObserver) }
      (occlusionObserver, observedWindow) = (nil, nil)
    #else
      (visibilityObserver, observedView) = (nil, nil)
    #endif
  }
}
@MainActor final class TranscriptCopyReset {
  private var task: Task<Void, Never>?
  func cancel() { cancelTask(&task) }
  func schedule(_ reset: @escaping @MainActor () -> Void) {
    task?.cancel()
    task = Task { if await pauseFor(.seconds(1.5)) { reset() } }
  }
}
extension TranscriptDisclosures {
  func isOpen(_ key: String, default fallback: Bool = false) -> Bool { madeChoice(key) ?? fallback }
  func setOpen(_ open: Bool, for key: String, notify: Bool = false) {
    choice(key).isExpanded = open
    if notify { changed() }
  }
}
extension TranscriptTableTextMessage {
  func promptBubbleAppearance(in ctx: TabCtx) -> (
    tintFill: NativeColor?, border: NativeColor?, borderWidth: CGFloat
  ) {
    let (tint, dark) = (decoration.promptState?.color.resolve(in: ctx), ctx.colorScheme == .dark)
    return (
      tint?.withAlphaComponent(dark ? 0.14 : 0.08), tint?.withAlphaComponent(dark ? 0.6 : 0.5),
      tint == nil ? 0 : 1.25)
  }
  func submitPendingIfEnabled(in ctx: TabCtx?) {
    guard row.awaitingAgentSince != nil, let ctx, ctx.isEnabled,
      let cur = ctx.conversationActions.pendingSubmission?(row.id), cur.isEnabled
    else { return }
    cur.submit()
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
  ) -> CGRect { cgRect(rtl ? containerWidth - leading - width : leading, top, width, height) }
}
extension NativeLayoutView {
  @discardableResult func fitAndLayout(x: CGFloat = 0, y: CGFloat = 0, width: CGFloat) -> CGFloat {
    let hgt = ceil(preferredSize(in: .init(width: width)).height)
    frame = cgRect(x, y, width, hgt)
    layoutNow()
    return hgt
  }
}
extension NativeView {
  func applyCardSurface(
    in ctx: TabCtx, radius: CGFloat = Theme.Radius.medium, border: NativeColor? = nil,
    continuous: Bool = true
  ) {
    setSurface(
      background: ThemeColor.surface.resolve(in: ctx),
      border: border ?? ThemeColor.border.resolve(in: ctx),
      borderWidth: ctx.colorSchemeContrast == .increased ? 1.5 : 0.5, cornerRadius: radius,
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
    #if os(macOS)
      NSAnimationContext.runAnimationGroup(
        {
          ($0.duration, $0.timingFunction) = (duration, CAMediaTimingFunction(name: .easeOut))
          animator().alphaValue = value
        }, completionHandler: { MainActor.assumeIsolated { completion?() } })
    #else
      UIView.animate(
        withDuration: duration, delay: 0, options: .curveEaseOut,
        animations: { self.alpha = value }, completion: { _ in completion?() })
    #endif
  }
}
extension NativeIcon {
  func showSymbol(
    _ name: String, pointSize: CGFloat, weight: NativeFont.Weight = .regular,
    tint: NativeColor? = nil
  ) {
    image = NativeImage.symbol(name, pointSize: pointSize, weight: weight)
    if let tint {
      #if os(macOS)
        contentTintColor = tint
      #else
        tintColor = tint
      #endif
    }
  }
  var symbolSize: CGSize { image?.size ?? .zero }
}
final class TranscriptRowColumn: NativeSlot {
  var (context, bottom, alwaysInset) = (TabCtx(), CGFloat(0), false)
  private var flash: ThemeBackdrop?
  func setFlash(_ active: Bool) {
    guard active != (flash != nil) else { return }
    detachView(&flash)
    guard active else { return }
    let highlight = ThemeBackdrop(.card(tint: .warning), in: context, radius: 8)
    highlight.setOpacity(0.22)
    addSubview(highlight)
    flash = highlight
  }
  private func column(_ width: CGFloat) -> (posX: CGFloat, width: CGFloat) {
    if context.transcriptAppearance.isCLI && !alwaysInset { return (0, width) }
    let metrics = TranscriptTableTextMetrics(
      width: width, layoutWidth: context.layoutWidth,
      maxWidth: context.transcriptAppearance.contentWidth.maxWidth,
      hasHinge: context.hasDeviceHinge, isRightToLeft: context.isRightToLeft)
    return (metrics.columnX, metrics.columnWidth)
  }
  override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    let wid = limit.width ?? bounds.width
    return cgSize(wid, (content?.contentSizeThatFits(width: column(wid).width).height ?? 0) + bottom)
  }
  override func arrange(in rect: CGRect) {
    let col = column(rect.width)
    let area = cgRect(rect.minX + col.posX, rect.minY, col.width, max(0, rect.height - bottom))
    content?.place(in: area)
    flash?.place(in: area)
  }
}
@MainActor private func appendBanner(_ view: NativeView, to stack: NativeStack, in ctx: TabCtx) {
  guard ctx.transcriptAppearance.isCLI else {
    stack.append(view)
    return
  }
  let col = TranscriptRowColumn(content: view)
  (col.context, col.alwaysInset) = (ctx, true)
  stack.append(col)
}
@MainActor struct TranscriptTableHeaderView {
  let header: TranscriptTableHeader
  func makeView(in ctx: TabCtx) -> NativeView {
    let (cli, gap) = (ctx.transcriptAppearance.isCLI, Self.rowGap(isCLI: ctx.transcriptAppearance.isCLI))
    let stack = NativeStack(
      .vertical, spacing: gap,
      insets: .init(
        top: Self.topPadding(isCLI: cli, hasHinge: ctx.hasDeviceHinge), bottom: hasContent ? gap : 0))
    if header.history != .none {
      let row = NativeStack(.horizontal)
      row.appendSpace()
      row.append(
        header.history == .loading
          ? LoadingCaptionView(title: Header.History.loadingTitle).named(Header.History.loadingIdentifier)
          : ContentAction(Header.History.loadTitle, symbol: Header.History.loadSymbol, in: ctx) {
            ctx.conversationActions.loadOlder?()
          }.named(Header.History.loadIdentifier))
      row.appendSpace()
      stack.append(row)
    }
    if let plan = header.plan {
      appendBanner(PlanCard(section: plan).makeView(in: ctx), to: stack, in: ctx)
    }
    if let sup = header.superseded, let target = sup.sessionId {
      let open = ctx.conversationActions.openSession.map { open in
        [ContentAction("Open", in: ctx) { open(target) }.named("session-open-successor")]
      } ?? []
      appendBanner(
        StatusBanner(
          kind: .notice, title: sup.title, detail: sup.summary, identifier: "session-superseded",
          actions: open
        ).makeView(in: ctx), to: stack, in: ctx)
    }
    if let empty = header.empty {
      appendBanner(EmptyTranscriptView(state: empty).makeView(in: ctx), to: stack, in: ctx)
    }
    return stack
  }
  static func topPadding(isCLI: Bool, hasHinge: Bool = false) -> CGFloat {
    hasHinge ? Gap.small : Gap.extraLarge + 1 + rowGap(isCLI: isCLI)
  }
  static func rowGap(isCLI: Bool) -> CGFloat { isCLI ? CLIMetrics.blockGap : Gap.row }
  private var hasContent: Bool {
    header.history != .none || header.plan != nil || header.superseded != nil || header.empty != nil
  }
}
@MainActor struct TranscriptTableFooterView {
  let footer: TranscriptTableFooter
  func makeView(in ctx: TabCtx) -> NativeView {
    let actions = ctx.conversationActions
    let stack = NativeStack(
      .vertical, spacing: TranscriptTableHeaderView.rowGap(isCLI: footer.isCLI),
      insets: .init(
        bottom: Self.bottomPadding(
          isCLI: footer.isCLI, hasContent: hasContent, hasHinge: ctx.hasDeviceHinge)))
    if let decs = footer.decisions {
      appendBanner(InlineDecisions(state: decs, actions: actions).makeView(in: ctx), to: stack, in: ctx)
    }
    if let start = footer.startup {
      if start.details.first?.text == "failed" {
        let err = start.details.first { $0.id == "error" }?.text ?? ""
        stack.append(
          StatusBanner(
            kind: .failure, title: start.summary, detail: err, copyText: err,
            identifier: "sandbox-failed"
          ).makeView(in: ctx))
      } else {
        stack.append(LoadingCaptionView(title: start.summary).named("startup-line"))
      }
    }
    if let work = footer.working {
      stack.append(
        footer.isCLI
          ? CLIWorkingLine(isBlocked: work.isBlocked, startedAt: work.startedAt).makeView(in: ctx)
          : WorkingIndicator(isBlocked: work.isBlocked, startedAt: work.startedAt).makeView(in: ctx))
    }
    if let fail = footer.turnFailure {
      let resume = actions.resume.map {
        [ContentAction("Resume session", in: ctx, action: $0).named("turn-failure-resume")]
      } ?? []
      appendBanner(
        StatusBanner(
          kind: .failure, title: "The last turn failed", detail: fail, copyText: fail,
          identifier: "turn-failure", actions: resume
        ).makeView(in: ctx), to: stack, in: ctx)
    }
    if let err = footer.sessionError {
      appendBanner(
        ErrorBanner(message: err, dismiss: actions.dismissError, retry: actions.retry).makeView(in: ctx),
        to: stack, in: ctx)
    }
    return stack
  }
  static func bottomPadding(isCLI: Bool, hasContent: Bool, hasHinge: Bool = false) -> CGFloat {
    guard hasContent else { return 1 }
    return hasHinge ? Gap.small : TranscriptTableHeaderView.rowGap(isCLI: isCLI) + 1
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
  case hosted(TranscriptTableRowKind), text(TranscriptTableRowKind), cliText(TranscriptTableRowKind)
  case native(TranscriptTableRowKind), toolSummary, smartRouting, sentMessage
  #if os(macOS)
    case systemNotice, disclosure(MacActivityDisclosureKind)
  #endif
  var isHosted: Bool { if case .hosted = self { true } else { false } }
  #if os(iOS)
    static var allCollectionKinds: [Self] {
      let rows = TranscriptTableRowKind.allCases
      return rows.map(Self.hosted) + rows.map(Self.text) + rows.map(Self.cliText)
        + rows.map(Self.native) + [.toolSummary, .smartRouting, .sentMessage]
    }
    var reuseIdentifier: String {
      switch self {
      case .hosted(let row): "hosted.\(row.rawValue)"
      case .text(let row): "text.\(row.rawValue)"
      case .cliText(let row): "cliText.\(row.rawValue)"
      case .native(let row): "native.\(row.rawValue)"
      case .toolSummary: "toolSummary"
      case .smartRouting: "smartRouting"
      case .sentMessage: "sentMessage"
      }
    }
  #endif
}
@MainActor struct TranscriptTableCellPool<Cell> {
  var (parkedLimit, spareLimit) = (48, 4)
  private var (parked, order, spares) = ([:] as [String: Cell], [] as [String], [:] as [CellKind: [Cell]])
  private let (shownID, kindOf): ((Cell) -> String?, (Cell) -> CellKind?)
  init(shownID: @escaping (Cell) -> String?, kind: @escaping (Cell) -> TranscriptTableCellKind?) {
    (self.shownID, kindOf) = (shownID, kind)
  }
  func parkedCell(for id: String) -> Cell? { parked[id] }
  mutating func takeExact(id: String, kind: TranscriptTableCellKind) -> Cell? {
    guard let cell = parked[id], kindOf(cell) == kind else { return nil }
    return removeParked(id)
  }
  private mutating func removeParked(_ id: String) -> Cell? {
    guard let cell = parked.removeValue(forKey: id) else { return nil }
    order.removeAll { $0 == id }
    return cell
  }
  mutating func take(id: String, kind: TranscriptTableCellKind) -> Cell? {
    if let cell = removeParked(id) {
      if kindOf(cell) == kind { return cell }
      spare(cell)
      return take(id: id, kind: kind)
    }
    if let cell = spares[kind]?.popLast() { return cell }
    guard parked.count >= parkedLimit,
      let oldest = order.first(where: { parked[$0].map(kindOf) == kind })
    else { return nil }
    return removeParked(oldest)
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
  extension NativeImage {
    static func symbol(_ name: String) -> NativeImage? {
      NSImage(systemSymbolName: name, accessibilityDescription: nil)
    }
  }
  extension NativeView {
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
    func setPrimaryAction(target: AnyObject, action: Selector) { (self.target, self.action) = (target, action) }
    func setAccessibilityExpandedState(_ expanded: Bool) {
      setAccessibilityExpanded(expanded)
      cell?.setAccessibilityExpanded(expanded)
    }
    func setLineBreakMode(_ mode: NSLineBreakMode) { cell?.lineBreakMode = mode }
    func styleCaptionLink(font: NativeFont) {
      (self.font, lineBreakMode, alignment) = (font, .byTruncatingTail, .left)
    }
  }
  extension NativeLabel { static var transcriptLabelInset: CGFloat { TranscriptTableFoldButton.labelInset } }
  extension NativeColor { static var transcriptQuaternaryLabel: NativeColor { .quaternaryLabelColor } }
  extension TranscriptOverlayToggle {
    static func makeOverlayToggle() -> TranscriptOverlayToggle {
      let btn = TranscriptMessageActionButton()
      (btn.title, btn.isBordered) = ("", false)
      return btn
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
    override func constrainBoundsRect(_ proposed: NSRect) -> NSRect {
      let constrained = super.constrainBoundsRect(proposed)
      guard !reflectsScroll, proposed.origin.y.isFinite, let owner else { return constrained }
      let origin = owner.clipWillMove(to: constrained.origin)
      return origin == constrained.origin
        ? constrained : super.constrainBoundsRect(NSRect(origin: origin, size: constrained.size))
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
    var isOutermost: Bool { true }
    func accepts(_ event: NSEvent) -> Bool { true }
    override func invalidateIntrinsicContentSize() {}
    override func scrollWheel(with event: NSEvent) { ScrollGestureRouter.deliver(event, to: self) }
    override func reflectScrolledClipView(_ clipView: NSClipView) {
      let clip = clipView as? TranscriptTableClipView
      let prev = clip?.reflectsScroll ?? false
      clip?.reflectsScroll = true
      defer { clip?.reflectsScroll = prev }
      super.reflectScrolledClipView(clipView)
    }
    func scroll(for event: NSEvent) {
      owner?.readerScrolled()
      super.scrollWheel(with: event)
    }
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
      let hgt = bounds.height
      let (top, bot) = (min(max(0, contentInsets.top), hgt / 2), min(max(0, contentInsets.bottom), hgt / 2))
      guard hgt > 0, top > 0 || bot > 0 else {
        layer?.mask = nil
        return
      }
      wantsLayer = true
      withoutLayerAnimations {
        let (clear, opaque) = (CGColor(gray: 0, alpha: 0), CGColor(gray: 0, alpha: 1))
        let (first, last) = isFlipped ? (top, bot) : (bot, top)
        (edgeMask.frame, edgeMask.colors, edgeMask.startPoint, edgeMask.endPoint) = (
          bounds, [clear, opaque, opaque, clear], cgPoint(0.5, 0), cgPoint(0.5, 1))
        edgeMask.locations = [0, first / hgt, 1 - last / hgt, 1].map {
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
    override var visibleRect: NSRect { defersPrependViewport ? .zero : super.visibleRect }
    override func validateProposedFirstResponder(_ responder: NSResponder, for event: NSEvent?) -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .group }
    func scrollsForKey(_ event: NSEvent) -> Bool { owner?.scrolls(for: event) == true }
    // swiftlint:disable:next discouraged_optional_collection
    override func accessibilityChildren() -> [Any]? { owner?.accessibilityRows() ?? super.accessibilityChildren() }
    override func setFrameSize(_ newSize: NSSize) {
      let prev = isSettingFrameSize
      isSettingFrameSize = true
      defer { isSettingFrameSize = prev }
      super.setFrameSize(newSize)
    }
    override var acceptsFirstResponder: Bool {
      if holdsKeyboard { return true }
      guard let win = unsafe window, win.keyViewSelectionDirection != .directSelection else { return false }
      return shownRowViews.contains { $0.containsKeyView }
    }
    override func becomeFirstResponder() -> Bool {
      guard super.becomeFirstResponder() else { return false }
      guard !holdsKeyboard, let win = unsafe window else { return true }
      let dir = win.keyViewSelectionDirection
      MainRunLoop.onMain { [weak self] in
        guard let self, let win = unsafe window, win.firstResponder === self else { return }
        if !win.autorecalculatesKeyViewLoop { win.recalculateKeyViewLoop() }
        if dir == .selectingPrevious {
          if let last = shownRowViews.last { win.selectKeyView(preceding: last.loopEnd) }
        } else if let first = shownRowViews.first {
          win.selectKeyView(following: first)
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
      if owner?.scrolls(for: event) != true { super.keyDown(with: event) }
    }
    override func willRemoveSubview(_ subview: NSView) {
      super.willRemoveSubview(subview)
      guard let win = unsafe window, let responder = win.firstResponder as? NSView,
        responder !== self, responder.isDescendant(of: subview)
      else { return }
      holdsKeyboard = true
      if !win.makeFirstResponder(self) { holdsKeyboard = false }
    }
    var shownRowViews: [TranscriptTableRowView] {
      var rows: [(Int, TranscriptTableRowView)] = []
      enumerateAvailableRowViews { rowView, row in
        if let rowView = rowView as? RowView { rows.append((row, rowView)) }
      }
      return rows.sorted { $0.0 < $1.0 }.map(\.1)
    }
    func keyView(from rowView: TranscriptTableRowView, forward: Bool) -> NSView? {
      let rows = shownRowViews
      guard let idx = rows.firstIndex(where: { $0 === rowView }) else { return nil }
      return forward
        ? rows[(idx + 1)...].lazy.compactMap(\.keyViews.first).first
        : rows[..<idx].reversed().lazy.compactMap(\.keyViews.last).first
    }
    func give(_ view: NSView) {
      guard let win = unsafe window, win.makeFirstResponder(view) else { return }
      view.scrollToVisible(view.bounds)
    }
    func leaveForward(from edge: NSView) {
      guard let win = unsafe window else { return }
      let transcript: NSView = enclosingScrollView ?? self
      var view = unsafe edge.nextKeyView
      for _ in 0..<RowView.loopLimit {
        guard let cur = view else { break }
        if !cur.isDescendant(of: transcript) {
          if cur.canBecomeKeyView { win.makeFirstResponder(cur) } else { win.selectKeyView(following: cur) }
          return
        }
        view = unsafe cur.nextKeyView
      }
      win.selectKeyView(following: self)
    }
  }
  final class TranscriptTableRowView: NSTableRowView {
    static let (identifier, loopLimit) = (NSUserInterfaceItemIdentifier("transcript-row"), 500)
    let (loopStart, loopEnd) = (TranscriptTableKeyLoopEdge(.start), TranscriptTableKeyLoopEdge(.end))
    override init(frame frameRect: NSRect) {
      super.init(frame: frameRect)
      identifier = Self.identifier
      addSubviews([loopStart, loopEnd])
    }
    required init?(coder: NSCoder) { nil }
    override func layout() {
      super.layout()
      let (top, bot) = isFlipped ? (bounds.minY, bounds.maxY - 1) : (bounds.maxY - 1, bounds.minY)
      loopStart.place(in: cgRect(bounds.minX, top, 1, 1))
      loopEnd.place(in: cgRect(bounds.maxX - 1, bot, 1, 1))
    }
    var containsKeyView: Bool {
      func acceptsTab(_ view: NSView) -> Bool {
        !view.isHidden && !(view is LoopEdge)
          && (view.canBecomeKeyView || view.subviews.contains(where: acceptsTab))
      }
      return !isHidden && subviews.contains(where: acceptsTab)
    }
    var keyViews: [NSView] {
      var (found, view) = ([] as [NSView], unsafe nextKeyView)
      for _ in 0..<Self.loopLimit {
        guard let cur = view, cur !== self, cur.isDescendant(of: self) else { break }
        if !(cur is LoopEdge), cur.canBecomeKeyView { found.append(cur) }
        view = unsafe cur.nextKeyView
      }
      return found
    }
  }
  final class TranscriptTableKeyLoopEdge: NSView {
    enum Edge { case start, end }
    let edge: Edge
    init(_ edge: Edge) {
      self.edge = edge
      super.init(frame: .zero)
    }
    required init?(coder: NSCoder) { nil }
    override var acceptsFirstResponder: Bool {
      (unsafe window)?.keyViewSelectionDirection != .directSelection && (unsafe window != nil)
    }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func becomeFirstResponder() -> Bool {
      guard let win = unsafe window, super.becomeFirstResponder() else { return false }
      let dir = win.keyViewSelectionDirection
      MainRunLoop.onMain { [weak self] in
        guard let self, let win = unsafe window, win.firstResponder === self,
          let rowView = unsafe superview as? RowView,
          let tbl = unsafe rowView.superview as? TranscriptTableNSView,
          TranscriptTableKeyLoopHops.take()
        else { return }
        let fwd = dir != .selectingPrevious
        let target: NSView? = switch (edge, fwd) {
        case (.end, true): tbl.keyView(from: rowView, forward: true)
        case (.start, false): tbl.keyView(from: rowView, forward: false)
        case (.end, false): rowView.keyViews.last ?? tbl.keyView(from: rowView, forward: false)
        case (.start, true): rowView.keyViews.first ?? tbl.keyView(from: rowView, forward: true)
        }
        if let target { tbl.give(target) }
        else if fwd { tbl.leaveForward(from: self) }
        else { win.selectKeyView(preceding: tbl) }
      }
      return true
    }
  }
  @MainActor enum TranscriptTableKeyLoopHops {
    static let (limit, burst): (Int, CFTimeInterval) = (8, 0.02)
    private static var (last, hops): (CFTimeInterval, Int) = (0, 0)
    static func take() -> Bool {
      let now = CACurrentMediaTime()
      if now - last > burst { hops = 0 }
      (last, hops) = (now, hops + 1)
      return hops <= limit
    }
  }
#else
  typealias TranscriptOverlayToggle = TouchPrimaryActionButton
  extension NativeImage { static func symbol(_ name: String) -> NativeImage? { UIImage(systemName: name) } }
  extension NativeView {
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
      configuration?.titleTextAttributesTransformer = .init {
        var attrs = $0
        attrs.font = font
        return attrs
      }
    }
  }
  extension NativeLabel { static var transcriptLabelInset: CGFloat { 0 } }
  extension NativeColor { static var transcriptQuaternaryLabel: NativeColor { .quaternaryLabel } }
  extension TranscriptOverlayToggle {
    static func makeOverlayToggle() -> TranscriptOverlayToggle { TouchPrimaryActionButton(type: .custom) }
    func setToggleHover(_ color: NativeColor?) {}
    func setPointerInteractive(_ enabled: Bool) { isPointerInteractionEnabled = enabled }
  }
#endif
