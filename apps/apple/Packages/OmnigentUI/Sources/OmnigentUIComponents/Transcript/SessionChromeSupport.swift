import CoreGraphics
import Foundation
public import OmnigentCoreFFI
public import OmnigentPlatform

#if os(macOS)
  public import AppKit
#else
  public import UIKit
#endif
typealias Space = Theme.Spacing
/// Workspace tool tab routed into split web tabs.
nonisolated public enum InspectorTab: String, Hashable, Sendable, CaseIterable, Identifiable {
  case files, changes, pullRequests, tasks, agents, search
  /// Tab identifier.
  public var id: Self { self }
  /// Display title for the tab.
  public var title: String {
    pick("Files", "Changes", "Pull Requests", "Tasks", "Agents", "Search")
  }
  /// SF Symbol name for the tab.
  public var systemImage: String {
    pick("folder", "plus.forwardslash.minus", "arrow.triangle.pull", "checklist", "cpu", "magnifyingglass")
  }
}
extension NativeView {
  func addSubviews(_ views: [NativeView]) { for view in views { addSubview(view) } }
  func addPassive(_ views: [NativeView], interactive: Bool = true) {
    for view in views {
      view.configureAccessibility(isElement: false)
      if !interactive { view.setInteractionEnabled(false) }
      addSubview(view)
    }
  }
  func ensure<View: NativeView>(_ slot: inout View?, _ make: () -> View) -> View {
    if let existing = slot { return existing }
    let created = make()
    addSubview(created)
    slot = created
    return created
  }
  func placeDirected(_ rect: CGRect, in width: CGFloat, inset: CGFloat = 0, rtl: Bool) {
    place(in: directedFrame(rect, in: width, inset: inset, rtl: rtl))
  }
  func placeDirected(
    _ originX: CGFloat, _ originY: CGFloat, _ span: CGFloat, _ height: CGFloat, in width: CGFloat,
    inset: CGFloat = 0, rtl: Bool
  ) {
    placeDirected(CGRect(x: originX, y: originY, width: span, height: height), in: width, inset: inset, rtl: rtl)
  }
}
extension NativeButton {
  func configureIcon(id: String, title: String, symbol: String? = nil, help: String? = nil) {
    if let symbol { setSymbol(symbol) }
    setTitle(title)
    if let help { setHelp(help) }
    configureAccessibility(id: id, label: title, help: help)
  }
}
extension NativeListView {
  func configureNonSelectable(separators: Bool) {
    (selectionMode, highlightStyle, showsSeparators) = (.none, .none, separators)
  }
}
func directedFrame(_ rect: CGRect, in width: CGFloat, inset: CGFloat = 0, rtl: Bool) -> CGRect {
  let span = max(0, rect.width)
  return CGRect(x: inset + (rtl ? width - rect.minX - span : rect.minX), y: rect.minY, width: span, height: max(0, rect.height))
}
func makeMainTimer(
  interval: TimeInterval, tolerance: TimeInterval? = nil, fire: @escaping @MainActor () -> Void
) -> Timer {
  let timer = Timer(timeInterval: interval, repeats: true) { _ in MainActor.assumeIsolated(fire) }
  timer.tolerance = tolerance ?? (interval * 0.1)
  RunLoop.main.add(timer, forMode: .common)
  return timer
}
nonisolated func platformValue<Value>(mac: Value, ios: Value) -> Value {
  #if os(macOS)
    mac
  #else
    ios
  #endif
}
func inspectorSpinner(compact: Bool = false) -> NativeView {
  let edge: CGFloat = compact ? 14 : 20
  return SizedContent(NativeSpinner(size: compact ? .mini : .small), width: edge, height: edge)
}
/// Creates selectable, read-only text for a sheet or alert message.
public func reviewText(_ text: String, font: NativeFont, color: NativeColor = .primaryText) -> NativeView {
  let view = NativeSelectableText(text, font: font)
  view.textColor = color
  return view
}
extension ContentInsets {
  static var small: Self { .init(Space.small) }
  static var medium: Self { .init(Space.medium) }
  static var large: Self { .init(Space.large) }
  static var toolbar: Self { .init(horizontal: Space.medium, vertical: Space.small) }
  static var compactBar: Self { .init(horizontal: Space.small, vertical: Space.extraSmall) }
  static var sheetBar: Self { .init(horizontal: Space.large, vertical: Space.medium) }
}
extension NativeStack {
  static func columnFilling(_ leading: [NativeView], fill: NativeView, trailing: [NativeView] = []) -> NativeStack {
    let stack = NativeStack(views: leading)
    stack.append(fill, share: 1)
    for view in trailing { stack.append(view) }
    return stack
  }
}
extension NativeSlot {
  func mountOrUpdate(keeping: Bool = true, make: () -> NativeView, update: (NativeView) -> Void) {
    if keeping, let existing = content { update(existing) } else { content = make() }
  }
  func reuse<View: NativeView>(_ make: () -> View) -> View {
    if let existing = content as? View { return existing }
    let created = make()
    content = created
    return created
  }
}
extension NativeViewContext {
  /// Task marker links connecting transcript markers to the Tasks tab.
  public var taskMarkerLinks: TaskMarkerLinks? {
    get { self[TypeKey<TaskMarkerLinks>.self] }
    set { self[TypeKey<TaskMarkerLinks>.self] = newValue }
  }
}
enum DisclosureChoice: Hashable, Sendable {
  case automatic, open, closed
  func isOpen(byDefault: Bool) -> Bool { self == .automatic ? byDefault : self == .open }
}
/// Holds a native popover open while its contents refresh.
public final class PullRequestPopover: NSObject {
  #if os(macOS)
    private let popover = NSPopover()
  #else
    private weak var controller: UIViewController?
  #endif
  /// Whether the popover is currently presented.
  public var isShown: Bool {
    #if os(macOS)
      popover.isShown
    #else
      controller != nil
    #endif
  }
  /// Sets the preferred size as the popover content changes.
  public func resize(_ size: CGSize) {
    #if os(macOS)
      if popover.contentSize != size { popover.contentSize = size }
    #else
      controller?.preferredContentSize = size
    #endif
  }
  /// Dismisses the popover.
  public func close() {
    #if os(macOS)
      popover.close()
    #else
      controller?.dismiss(animated: false)
    #endif
  }
  /// Presents a popover anchored to `button`, optionally keeping it compact on a phone.
  public func present(
    _ body: NativeView, size: CGSize, from button: NativeView, compact: Bool = false,
    in context: NativeViewContext
  ) {
    #if os(macOS)
      let host = NSViewController()
      host.view = body
      (popover.contentViewController, popover.contentSize) = (host, size)
      popover.behavior = .transient
      popover.show(relativeTo: button.bounds, of: button, preferredEdge: .maxY)
    #else
      let host = UIViewController()
      controller = host
      (host.view, body.backgroundColor) = (body, .systemBackground)
      (host.modalPresentationStyle, host.preferredContentSize) = (.popover, size)
      let presentation = host.popoverPresentationController
      (presentation?.sourceView, presentation?.sourceRect) = (button, button.bounds)
      if compact { presentation?.delegate = self }
      button.containingController?.present(host, animated: !context.accessibilityReduceMotion)
    #endif
  }
}
#if os(iOS)
  extension PullRequestPopover: UIPopoverPresentationControllerDelegate {
    /// Keeps a compact picker in its popover when the available width changes.
    public func adaptivePresentationStyle(
      for controller: UIPresentationController, traitCollection: UITraitCollection
    ) -> UIModalPresentationStyle { .none }
  }
#endif
/// Runs one watcher while the owning view is attached, foregrounded, and on the active tab.
public final class VisibleActivity: NSObject {
  private var watch: (@MainActor (Bool) async -> Void)?
  private var running: Task<Void, Never>?
  private var (wasHidden, visible, backgrounded) = (false, false, false)
  private weak var scene: AnyObject?
  /// Creates an activity watcher observing default application lifecycle notifications.
  public override convenience init() { self.init(notifications: .default) }
  init(notifications center: NotificationCenter) {
    super.init()
    #if os(macOS)
      backgrounded = NSApplication.shared.isHidden
      let names = [NSApplication.didHideNotification, NSApplication.didUnhideNotification]
    #else
      let names = [UIScene.didEnterBackgroundNotification, UIScene.willEnterForegroundNotification]
    #endif
    center.addObserver(self, selector: #selector(hide), name: names[0], object: nil)
    center.addObserver(self, selector: #selector(show), name: names[1], object: nil)
  }
  isolated deinit { running?.cancel() }
  /// Reconciles the watcher with the view's attachment, tab visibility, and foreground state.
  public func update(
    _ next: (@MainActor (Bool) async -> Void)?, attached: Bool, in context: NativeViewContext
  ) {
    (watch, visible) = (next, attached && !context.isTabContentHidden)
    #if os(iOS)
      if let windowScene = context.presentationAnchor?.window?.windowScene, scene !== windowScene {
        (scene, backgrounded) = (windowScene, windowScene.activationState == .background)
      }
    #endif
    if !attached && running == nil && !wasHidden { return }
    apply()
  }
  @objc private func hide(_ note: Notification) { setBackgrounded(true, for: note) }
  @objc private func show(_ note: Notification) { setBackgrounded(false, for: note) }
  private func setBackgrounded(_ value: Bool, for note: Notification) {
    #if os(iOS)
      guard let scene, (note.object as? UIWindowScene) === scene else { return }
    #endif
    backgrounded = value
    apply()
  }
  private func apply() {
    guard let watch, visible, !backgrounded else {
      wasHidden = watch != nil && (wasHidden || running != nil || backgrounded)
      running?.cancel()
      running = nil
      return
    }
    guard running == nil else { return }
    let resumed = wasHidden
    wasHidden = false
    running = Task { if !Task.isCancelled { await watch(resumed) } }
  }
}
nonisolated enum SectionReading {
  enum TodoState: Hashable, CaseIterable { case pending, inProgress, completed }
  struct Todo: Hashable, Identifiable {
    let (id, text): (String, String)
    let state: TodoState
  }
  struct Usage: Hashable {
    var contextTokens: Int?
    var contextWindow: Int?
    var totalCost: Double?
    var byModel: [String]
    var fraction: Double? {
      guard let contextTokens, let contextWindow, contextWindow > 0 else { return nil }
      return min(1, Double(contextTokens) / Double(contextWindow))
    }
  }
  struct Viewer: Hashable, Identifiable {
    let (id, name): (String, String)
    let isIdle: Bool
    var initials: String {
      let local = name.split(separator: "@").first.map(String.init) ?? name
      return local.split(whereSeparator: { " ._-+".contains($0) }).prefix(2).compactMap(\.first)
        .map(String.init).joined().uppercased()
    }
  }
  static func todos(_ section: EventSection) -> [Todo] {
    section.details.map { detail in
      let prefix = detail.title.split(separator: ":", maxSplits: 1).first?.lowercased() ?? ""
      let state: TodoState =
        prefix == "completed" ? .completed : (prefix == "in progress" ? .inProgress : .pending)
      return Todo(id: detail.id, text: detail.text, state: state)
    }
  }
  static func usage(_ section: EventSection) -> Usage {
    func detail(_ id: String) -> String? { section.details.first { $0.id == id }?.text }
    return Usage(
      contextTokens: detail("context_tokens").flatMap(Int.init),
      contextWindow: detail("context_window").flatMap(Int.init),
      totalCost: detail("total_cost_usd").flatMap(Double.init),
      byModel: detail("usage_by_model")?.split(separator: "\n").map(String.init) ?? [])
  }
  static func viewers(_ section: EventSection) -> [Viewer] {
    section.details.map { Viewer(id: $0.id, name: $0.title, isIdle: $0.text == "Idle") }
  }
}
/// One-line conversation status summary in precedence order.
nonisolated public struct SessionStatusLine: Hashable, Sendable {
  /// Precedence-ordered session status categories.
  public enum Kind: Hashable, Sendable { case waiting, failed, running, finished, ready }
  /// Current status category.
  public var kind: Kind
  /// Formatted one-line status text.
  public var text: String
  /// Summarizes the current conversation status into one line.
  public init(_ state: ConversationViewState) {
    let header = state.header
    let transcript = state.transcriptStatus ?? TranscriptStatus(rows: state.rows)
    let pending = state.decisions.count {
      if case .answered = state.phase(of: $0) { false } else { true }
    }
    let waitingLabel = header.readOnly ? "Waiting for a response" : "Waiting for you"
    func count(_ value: Int, _ noun: String) -> String {
      value == 1 ? "1 \(noun)" : "\(value) \(noun)s"
    }
    if pending > 0 {
      (kind, text) = (.waiting, "\(waitingLabel) \u{00B7} \(count(pending, "request"))")
    } else if header.status == .needsResponse {
      (kind, text) = (.waiting, waitingLabel)
    } else if let failure = header.failureMessage {
      (kind, text) = (.failed, "Failed \u{00B7} \(failure)")
    } else if header.status == .running {
      let active =
        state.section("todos").flatMap {
          SectionReading.todos($0).first { $0.state == .inProgress && !$0.text.isEmpty }?.text
        }
        ?? transcript.activityTitle
      (kind, text) = (.running, active.map { "Running \u{00B7} \($0)" } ?? "Running")
    } else if transcript.isEmpty {
      (kind, text) = (.ready, "Ready")
    } else if transcript.lastInterrupted {
      (kind, text) = (.finished, "Stopped")
    } else {
      let counts = state.sections.filter { $0.id.hasPrefix("files-") }.compactMap { section -> Int? in
        guard
          let num = section.summary.split(separator: " ", maxSplits: 2).first.flatMap({ Int($0) }),
          ["files in ", "file in "].contains(where: { section.summary.hasPrefix("\(num) \($0)") })
        else { return nil }
        return num
      }
      let changed =
        counts.isEmpty ? nil : "Finished \u{00B7} \(count(counts.reduce(0, +), "file")) changed"
      (kind, text) = (.finished, changed ?? "Finished")
    }
  }
}
#if os(macOS)
  extension NativeColor { static var disabledLabel: NativeColor { .disabledControlTextColor } }
  extension NativeView {
    func setAccessibilityActive(_ enabled: Bool) { setAccessibilityEnabled(enabled) }
    var isCompactHorizontalSizeClass: Bool { false }
    func onHorizontalSizeClassChange(_ handler: @escaping @MainActor () -> Void) {}
    func makeTransparentDrawing(redraw: Bool = false) {}
  }
  extension NativeButtonBase {
    func configurePlainPress(target: AnyObject, action: Selector, transparent: Bool = false) {
      (title, isBordered, self.target, self.action) = ("", false, target, action)
    }
    func setButtonTint(_ color: NativeColor?) { contentTintColor = color }
    func setButtonImage(_ image: NativeImage?) { self.image = image }
    func setLeadingAlignment() { alignment = .left }
  }
  extension NativeIconBase { func setIconTint(_ color: NativeColor?) { contentTintColor = color } }
  extension NativeControl { func setSmallControlSize() { controlSize = .small } }
  extension NativeLabel { func truncatesLastLine() { cell?.truncatesLastVisibleLine = true } }
  extension ContentButton {
    func setImageOnly(_ imageOnly: Bool) { imagePosition = imageOnly ? .imageOnly : .noImage }
  }
  extension ContentAction {
    func setTrailingImageTitle(_ title: String) {
      (self.title, imagePosition) = (title, .imageTrailing)
    }
    func setFilledTint(_ tint: NativeColor) {
      (isBordered, bezelColor, contentTintColor) = (true, tint, nil)
    }
  }
  typealias PlanChecklistScrollBase = InnerScrollView
#else
  extension NativeColor { static var disabledLabel: NativeColor { .tertiaryLabel } }
  extension NativeView {
    func setAccessibilityActive(_ enabled: Bool) {
      if enabled { accessibilityTraits.remove(.notEnabled) } else { accessibilityTraits.insert(.notEnabled) }
    }
    var isCompactHorizontalSizeClass: Bool { traitCollection.horizontalSizeClass == .compact }
    func onHorizontalSizeClassChange(_ handler: @escaping @MainActor () -> Void) {
      registerForTraitChanges([UITraitHorizontalSizeClass.self]) { (_: NativeView, _) in handler() }
    }
    func makeTransparentDrawing(redraw: Bool = false) {
      (isOpaque, backgroundColor) = (false, .clear)
      if redraw { contentMode = .redraw }
    }
  }
  extension NativeButtonBase {
    func configurePlainPress(target: AnyObject, action: Selector, transparent: Bool = false) {
      if transparent { isOpaque = false }
      backgroundColor = .clear
      addTarget(target, action: action, for: .primaryActionTriggered)
    }
    func setButtonTint(_ color: NativeColor?) { tintColor = color }
    func setButtonImage(_ image: NativeImage?) { setImage(image, for: .normal) }
    func setLeadingAlignment() { contentHorizontalAlignment = .leading }
  }
  extension NativeIconBase { func setIconTint(_ color: NativeColor?) { tintColor = color } }
  extension NativeControl { func setSmallControlSize() {} }
  extension NativeLabel { func truncatesLastLine() {} }
  extension ContentButton { func setImageOnly(_ imageOnly: Bool) {} }
  extension ContentAction {
    func setTrailingImageTitle(_ title: String) {
      (configuration?.title, configuration?.imagePlacement) = (title, .trailing)
    }
    func setFilledTint(_ tint: NativeColor) {
      configuration?.background.backgroundColor = tint
      configuration?.baseForegroundColor = .white
    }
  }
  typealias PlanChecklistScrollBase = UIScrollView
#endif
struct PlanAccordion {
  let section: EventSection
  func makeView(in context: NativeViewContext = .init()) -> NativeView {
    let view = PlanContent()
    update(view, in: context)
    return view
  }
  func update(_ view: NativeView, in context: NativeViewContext) {
    (view as? PlanContent)?.show(SectionReading.todos(section), in: context)
  }
}
private final class PlanContent: NativeLayoutView {
  private let (stack, card) = (NativeStack(), NativeStack())
  private let (divider, steps) = (contentDivider(), NativeSlot())
  private var (todos, context, expanded) = ([SectionReading.Todo](), NativeViewContext(), false)
  private lazy var toggle = PressableContent(NativeSlot(), label: "Plan", in: context) {
    [weak self] in
    self?.expanded.toggle()
    self?.refresh()
  }
  override init(frame: CGRect) {
    super.init(frame: frame)
    identify("plan-accordion")
    toggle.button.identify("plan-accordion-toggle")
    card.setViews([toggle, divider, steps])
    stack.append(card)
    addSubview(stack)
  }
  func show(_ todos: [SectionReading.Todo], in context: NativeViewContext) {
    (self.todos, self.context) = (todos, context)
    let margin: CGFloat = context.layoutWidth == .compact ? 10 : 16
    stack.insets = .init(top: Space.small, leading: margin, trailing: margin)
    card.backdrop = ThemeBackdrop(.card(), in: context, radius: Theme.Radius.large)
    refresh()
  }
  private func refresh() {
    let done = todos.count { $0.state == .completed }
    let progress = "\(done) of \(todos.count) done"
    let active =
      expanded
      ? nil
      : todos.first { $0.state == .inProgress }.map {
        contentLabel($0.text, font: context.font(.caption1), color: .secondaryText, lines: 1)
      }
    let text = NativeStack.column(
      spacing: 1,
      [contentLabel("Plan · \(progress)", font: context.font(.callout, weight: .semibold)), active])
    let ring = ProgressRing(fraction: todos.isEmpty ? 0 : Double(done) / Double(todos.count))
    let chevron = contentIcon(expanded ? "chevron.down" : "chevron.up", size: 12)
    let line = NativeStack.iconRow(
      ring.makeView(in: context), text, trailing: [chevron], spacing: Space.medium,
      insets: .toolbar, alignment: .center)
    (toggle.content, toggle.button.isEnabled) = (line, context.isEnabled)
    toggle.button.configureAccessibility(
      label: "Plan, \(progress)", value: expanded ? "Expanded" : "Collapsed",
      help: expanded ? "Hides the plan steps" : "Shows the plan steps")
    toggle.button.setToolTip(expanded ? "Hide the plan" : "Show the plan")
    (divider.isHidden, steps.isHidden) = (!expanded, !expanded)
    if expanded {
      let list = PlanChecklist(
        todos: todos, maxHeight: 240, horizontalInset: Space.medium, verticalInset: Space.medium)
      steps.mount(list, in: context)
    }
    invalidateMeasurement()
  }
  override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    stack.preferredSize(in: .init(width: min(limit.width ?? Theme.transcriptWidth, Theme.transcriptWidth)))
  }
  override func arrange(in rect: CGRect) {
    let width = min(rect.width, Theme.transcriptWidth)
    let height = stack.preferredSize(in: .init(width: width)).height
    stack.place(x: rect.midX - width / 2, y: 0, width: width, height: height)
  }
}
struct ProgressRing {
  let fraction: Double
  var size: CGFloat = 18
  var warnsNearFull = false
  func makeView(in context: NativeViewContext = .init()) -> NativeView {
    let stroke: NativeColor =
      warnsNearFull && fraction > 0.85
      ? context.tint(Theme.warning)
      : (fraction >= 1 ? context.tint(Theme.running) : .secondaryText)
    let view = NativeLayoutView()
    view.setInteractionEnabled(false)
    let circle = CGMutablePath()
    circle.addArc(
      center: CGPoint(x: size / 2, y: size / 2), radius: max(0, size / 2 - 1.25),
      startAngle: -.pi / 2, endAngle: .pi * 1.5, clockwise: false)
    func ring(_ end: CGFloat, _ color: CGColor, round: Bool) -> CAShapeLayer {
      let layer = CAShapeLayer()
      (layer.path, layer.lineWidth, layer.fillColor) = (circle, 2.5, nil)
      (layer.strokeColor, layer.strokeEnd) = (color, end)
      if round { layer.lineCap = .round }
      return layer
    }
    let trackColor = NativeColor.secondaryText.resolved(in: context).withAlphaComponent(0.25)
    view.addSublayer(ring(1, trackColor.cgColor, round: false))
    view.addSublayer(ring(min(1, max(0, fraction)), stroke.resolved(in: context).cgColor, round: true))
    return SizedContent(view, width: size, height: size)
  }
}
struct PlanChecklist: NativeControlConfiguration {
  typealias Control = PlanChecklistScroll
  typealias Coordinator = Void
  let todos: [SectionReading.Todo]
  let maxHeight: CGFloat
  let horizontalInset: CGFloat
  let verticalInset: CGFloat
  func makeControl(context: Context) -> PlanChecklistScroll { PlanChecklistScroll() }
  func refresh(_ view: PlanChecklistScroll, context: Context) {
    view.update(self, style: PlanChecklistStyle(context.environment))
  }
  func measure(_ proposal: ControlSizeLimit, control view: PlanChecklistScroll, context: Context) -> CGSize? {
    view.size(at: proposal.width)
  }
}
private final class PlanChecklistDocument: NativeLayoutView {
  override func arrange(in rect: CGRect) {}
}
final class PlanChecklistScroll: PlanChecklistScrollBase {
  private let document = PlanChecklistDocument()
  private var (checklist, style): (PlanChecklist?, PlanChecklistStyle?) = (nil, nil)
  private var appearances: [SectionReading.TodoState: PlanStepAppearance] = [:]
  private(set) var rows: [PlanChecklistStep] = []
  private var (fittedSize, measurement): (CGSize?, (width: CGFloat, height: CGFloat)?) = (nil, nil)
  override init(frame: CGRect) {
    super.init(frame: frame)
    #if os(macOS)
      (drawsBackground, contentView.drawsBackground, documentView) = (false, false, document)
      (hasVerticalScroller, autohidesScrollers, horizontalScrollElasticity) = (true, true, .none)
    #else
      (contentInsetAdjustmentBehavior, showsHorizontalScrollIndicator) = (.never, false)
      addSubview(document)
    #endif
  }
  @available(*, unavailable) required init?(coder: NSCoder) {
    fatalError("init(coder:) is not supported")
  }
  #if os(macOS)
    override func layout() {
      super.layout()
      fit(to: contentView.bounds.size)
    }
  #else
    override func layoutSubviews() {
      super.layoutSubviews()
      fit(to: bounds.size)
    }
  #endif
  func update(_ checklist: PlanChecklist, style: PlanChecklistStyle) {
    let (old, styleChanged) = (self.checklist, self.style != style)
    (self.checklist, self.style) = (checklist, style)
    guard
      old?.todos != checklist.todos || styleChanged
        || old?.horizontalInset != checklist.horizontalInset
        || old?.verticalInset != checklist.verticalInset || old?.maxHeight != checklist.maxHeight
    else { return }
    var available = Dictionary(grouping: zip(old?.todos ?? [], rows).reversed(), by: { $0.0.id })
    if styleChanged { appearances.removeAll(keepingCapacity: true) }
    rows = checklist.todos.map { todo in
      let match = available[todo.id]?.popLast()
      let row = match?.1 ?? PlanChecklistStep()
      if styleChanged || match?.0 != todo {
        let appearance = appearances[todo.state] ?? PlanStepAppearance(todo.state, style: style)
        appearances[todo.state] = appearance
        row.configure(todo, appearance: appearance)
      }
      if match == nil { document.addSubview(row) }
      return row
    }
    for group in available.values { for (_, row) in group { row.removeFromSuperview() } }
    (measurement, fittedSize) = (nil, nil)
    document.setAccessibleElements(rows)
    requestLayout()
  }
  func size(at proposedWidth: CGFloat?) -> CGSize {
    let width =
      proposedWidth.flatMap { $0.isFinite ? max(0, $0) : nil }
      ?? rows.reduce(0) { max($0, $1.idealWidth) } + 2 * (checklist?.horizontalInset ?? 0)
    return CGSize(width: width, height: min(documentHeight(at: width), checklist?.maxHeight ?? 0))
  }
  private func documentHeight(at width: CGFloat) -> CGFloat {
    if let measurement, measurement.width == width { return measurement.height }
    guard let checklist else { return 0 }
    let rowWidth = max(0, width - 2 * checklist.horizontalInset)
    let gaps = CGFloat(max(0, rows.count - 1)) * Space.small
    let height = rows.reduce(2 * checklist.verticalInset + gaps) { $0 + $1.height(at: rowWidth) }
    measurement = (width, height)
    return height
  }
  private func fit(to viewport: CGSize) {
    guard let checklist, viewport.width > 0, fittedSize != viewport else { return }
    fittedSize = viewport
    let size = CGSize(width: viewport.width, height: documentHeight(at: viewport.width))
    let width = max(0, viewport.width - 2 * checklist.horizontalInset)
    var top = checklist.verticalInset
    for row in rows {
      let frame = CGRect(x: checklist.horizontalInset, y: top, width: width, height: row.height(at: width))
      row.place(in: frame)
      top = frame.maxY + Space.small
    }
    #if os(macOS)
      if document.frame.size != size { document.setFrameSize(size) }
    #else
      document.frame = CGRect(origin: .zero, size: size)
      (contentSize, isScrollEnabled) = (size, size.height > viewport.height)
      let limit = max(0, size.height - viewport.height)
      if contentOffset.y > limit { contentOffset.y = limit }
    #endif
  }
}
extension SectionReading.TodoState {
  var accessibilityValue: String {
    switch self {
    case .completed: sloc("Done")
    case .inProgress: sloc("In progress")
    case .pending: sloc("Not started")
    }
  }
  var symbolName: String { pick("circle", "circle.dotted.circle", "checkmark.circle.fill") }
}
struct PlanChecklistStyle: Equatable {
  let (font, activeFont): (PlatformFont, PlatformFont)
  let (primary, secondary, tertiary, completed): (PlatformColor, PlatformColor, PlatformColor, PlatformColor)
  let rtl: Bool
  init(_ environment: NativeViewContext) {
    let (size, bold) = (environment.font(.callout).pointSize, environment.legibilityWeight == .bold)
    font = .systemFont(ofSize: size, weight: bold ? .semibold : .regular)
    activeFont = .systemFont(ofSize: size, weight: bold ? .bold : .medium)
    primary = NativeColor.primaryText.resolved(in: environment)
    secondary = NativeColor.secondaryText.resolved(in: environment)
    (completed, rtl) = (environment.tint(Theme.running), environment.isRightToLeft)
    tertiary = MessageTextPlatform.labelColors(isDark: environment.colorScheme == .dark).tertiary
  }
}
struct PlanStepAppearance {
  let (attributes, symbol, symbolWidth, rtl, accessibilityValue):
    ([NSAttributedString.Key: Any], NativeImage?, CGFloat, Bool, String)
  init(_ state: SectionReading.TodoState, style: PlanChecklistStyle) {
    let (completed, paragraph) = (state == .completed, NSMutableParagraphStyle())
    paragraph.alignment = style.rtl ? .right : .left
    var attributes: [NSAttributedString.Key: Any] = [
      .font: state == .inProgress ? style.activeFont : style.font,
      .foregroundColor: completed ? style.secondary : style.primary, .paragraphStyle: paragraph,
    ]
    if completed { attributes[.strikethroughStyle] = NSUnderlineStyle.single.rawValue }
    (self.attributes, rtl, symbolWidth) = (attributes, style.rtl, ceil(style.font.pointSize))
    accessibilityValue = state.accessibilityValue
    let tint = completed ? style.completed : (state == .pending ? style.tertiary : style.primary)
    symbol = NativeImage.symbol(state.symbolName, pointSize: style.font.pointSize, tint: tint)
  }
}
final class PlanChecklistStep: NativeLayoutView {
  private var title = NSAttributedString(string: "")
  private var (stepAppearance, measuredWidth): (PlanStepAppearance?, CGFloat?) = (nil, nil)
  private var (measuredHeight, naturalSize): (CGFloat, CGSize?) = (0, nil)
  @objc var drawnText: String { title.string }
  func configure(_ todo: SectionReading.Todo, appearance: PlanStepAppearance) {
    stepAppearance = appearance
    title = NSAttributedString(string: todo.text, attributes: appearance.attributes)
    (measuredWidth, naturalSize) = (nil, nil)
    makeTransparentDrawing(redraw: true)
    configureAccessibility(label: todo.text, value: appearance.accessibilityValue, role: .staticText, isElement: true)
    setNeedsRedraw()
  }
  private var symbolWidth: CGFloat { stepAppearance?.symbolWidth ?? 0 }
  private var textStart: CGFloat { symbolWidth + Space.small }
  var idealWidth: CGFloat {
    if naturalSize == nil { naturalSize = title.size() }
    return textStart + ceil(naturalSize?.width ?? 0)
  }
  func height(at width: CGFloat) -> CGFloat {
    if measuredWidth != width {
      let rect = title.boundingRect(
        with: CGSize(width: max(1, width - textStart), height: .greatestFiniteMagnitude),
        options: [.usesLineFragmentOrigin, .usesFontLeading], context: nil)
      (measuredHeight, measuredWidth) = (max(symbolWidth + 1, ceil(rect.height)), width)
    }
    return measuredHeight
  }
  override func draw(_ rect: CGRect) {
    guard let appearance = stepAppearance else { return }
    let width = bounds.width
    appearance.symbol?.draw(in: CGRect(x: appearance.rtl ? width - symbolWidth : 0, y: 1, width: symbolWidth, height: symbolWidth))
    title.draw(
      with: CGRect(x: appearance.rtl ? 0 : textStart, y: 0, width: max(0, width - textStart), height: bounds.height),
      options: [.usesLineFragmentOrigin, .usesFontLeading], context: nil)
  }
}
