import Foundation
import Observation
import OmnigentCoreFFI
public import OmnigentPlatform
import OmnigentWorkspaceUI

#if os(macOS)
  public import AppKit
#else
  public import UIKit
#endif

extension NativeView {
  func addSubviews(_ views: [NativeView]) { for view in views { addSubview(view) } }
  func placeDirected(_ rect: CGRect, in width: CGFloat, inset: CGFloat = 0, rtl: Bool) {
    place(in: directedFrame(rect, in: width, inset: inset, rtl: rtl))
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
extension CGContext {
  func fillRoundedRect(_ rect: CGRect, radius: CGFloat, color: CGColor) {
    let path = unsafe CGPath(
      roundedRect: rect, cornerWidth: min(radius, rect.width / 2),
      cornerHeight: min(radius, rect.height / 2), transform: nil)
    addPath(path)
    setFillColor(color)
    fillPath()
  }
}
func directedFrame(_ rect: CGRect, in width: CGFloat, inset: CGFloat = 0, rtl: Bool) -> CGRect {
  let span = max(0, rect.width)
  return CGRect(
    x: inset + (rtl ? width - rect.minX - span : rect.minX), y: rect.minY,
    width: span, height: max(0, rect.height))
}
func copyPathListAction(_ path: String) -> [NativeListAction] {
  [
    NativeListAction(title: String(localized: "Copy Path"), symbol: "doc.on.doc") {
      Pasteboard.copy(path)
    }
  ]
}
func makeMainTimer(
  interval: TimeInterval, tolerance: TimeInterval? = nil, fire: @escaping @MainActor () -> Void
) -> Timer {
  let timer = Timer(timeInterval: interval, repeats: true) { _ in MainActor.assumeIsolated(fire) }
  timer.tolerance = tolerance ?? (interval * 0.1)
  RunLoop.main.add(timer, forMode: .common)
  return timer
}
class InspectorAutoRow: InspectorMeasuredRow {
  var defaultRowHeight: CGFloat { 28 }
  var usesMinimumHeight: Bool { false }
  func rowHeight(for width: CGFloat) -> CGFloat { defaultRowHeight }
  func layoutRow(in rect: CGRect) -> CGFloat { rowHeight(for: rect.width) }
  override init(frame: CGRect) {
    super.init(frame: frame)
    enableMeasuredHeight(defaultRowHeight, minimum: usesMinimumHeight)
  }
  override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    let width = limit.width ?? bounds.width
    return CGSize(width: width, height: width > 1 ? rowHeight(for: width) : defaultRowHeight)
  }
  func measure(width: CGFloat) { if width > 1 { setMeasuredHeight(rowHeight(for: width)) } }
  func refreshRow(width: CGFloat) {
    measure(width: width)
    invalidateMeasurement()
  }
  override func arrange(in rect: CGRect) {
    if rect.width > 1 { setMeasuredHeight(layoutRow(in: rect)) }
  }
}
extension NativeViewContext {
  var showsInspectorSheetClose: Bool {
    get { self[ShowsInspectorSheetCloseOption.self] }
    set { self[ShowsInspectorSheetCloseOption.self] = newValue }
  }
  private enum ShowsInspectorSheetCloseOption: NativeContextKey { static let defaultValue = false }
}
/// The right panel, with workspace tools and open documents above the selected content.
public struct WorkspaceInspector {
  fileprivate let state: ConversationViewState
  fileprivate let actions: ConversationActions
  fileprivate let slots: WorkspaceSlots
  fileprivate let tab: NativeValue<InspectorTab>
  fileprivate let maximized: NativeValue<Bool>?
  /// Creates the workspace inspector panel.
  public init(
    state: ConversationViewState, actions: ConversationActions, slots: WorkspaceSlots,
    tab: NativeValue<InspectorTab>, maximized: NativeValue<Bool>? = nil
  ) {
    (self.state, self.actions, self.slots) = (state, actions, slots)
    (self.tab, self.maximized) = (tab, maximized)
  }
  /// Builds the workspace inspector with the selected panel.
  public func makeView(in context: NativeViewContext = .init()) -> NativeView {
    let view = InspectorPanelView(frame: .zero)
    update(view, in: context)
    return view
  }
  /// Refreshes the inspector controls and the contents of the selected panel.
  public func update(_ view: NativeView, in context: NativeViewContext) {
    (view as? InspectorPanelView)?.show(self, in: context)
  }
}
struct InspectorHeader {
  let selection: InspectorTab?
  let openNewSections: (@MainActor () -> [InspectorMenuSection])?
  let panels: [InspectorTab]
  let documents: InspectorDocuments?
  let maximized: NativeValue<Bool>?
  let sections: [InspectorMenuSection]
  let heading: String?
  let label: (InspectorTab) -> String
  let select: (InspectorTab) -> Void
  var isMaximized: Bool { maximized?.value == true }
}
private protocol InspectorDestination {
  func makeView(in context: NativeViewContext) -> NativeView
  func update(_ view: NativeView, in context: NativeViewContext)
}
extension SessionInspectorView: InspectorDestination {}
extension ChangedFilesFallback: InspectorDestination {}
extension AgentsPanel: InspectorDestination {}
extension TasksPanel: InspectorDestination {}
extension PullRequestsPanel: InspectorDestination {}
extension PullRequestList: InspectorDestination {}
private final class InspectorPanelView: NativeLayoutView {
  private let header = WorkspaceInspectorHeader(frame: .zero)
  private let surface = ThemeBackdrop(.card(tint: .surface), in: .init())
  private let observation = NativeObservation()
  private var (session, destination): (String?, ObjectIdentifier?) = (nil, nil)
  private var active: NativeView?
  override init(frame: CGRect) {
    super.init(frame: frame)
    addSubviews([surface, header])
  }
  func suspend() { observation.cancel() }
  func show(_ source: WorkspaceInspector, in context: NativeViewContext) {
    if session != source.state.header.id {
      session = source.state.header.id
      display(nil)
    }
    var env = context
    (env.presentationAnchor, env.conversationActions) = (self, source.actions)
    surface.configure(.card(tint: .surface), in: env)
    observation.observe { [weak self] in self?.refresh(source, in: env) }
  }
  private func refresh(_ source: WorkspaceInspector, in context: NativeViewContext) {
    let (slots, documents) = (source.slots, source.slots.visibleDocuments)
    let labels = InspectorTabLabels(state: source.state, slots: slots)
    let tabs = labels.tabs
    let tab = tabs.contains(source.tab.value) ? source.tab.value : tabs.first ?? .agents
    let selected: InspectorTab? = documents?.selected == nil ? tab : nil
    header.show(
      InspectorHeader(
        selection: selected, openNewSections: slots.openNew, panels: tabs, documents: documents,
        maximized: source.maximized, sections: slots.openNew?() ?? [],
        heading: selected.map(labels.label(for:)), label: labels.label(for:),
        select: {
          documents?.showPanel()
          source.tab.value = $0
        }), environment: context)
    if let documents, documents.selected != nil {
      display(documents.content)
    } else {
      show(tab, source: source, in: context)
    }
    requestLayout()
  }
  private func show(
    _ tab: InspectorTab, source: WorkspaceInspector, in context: NativeViewContext
  ) {
    let (slots, state, actions) = (source.slots, source.state, source.actions)
    switch tab {
    case .files:
      display(
        slots.files
          ?? inspectorCentered(
            contentIcon("folder", size: 34), contentLabel("Files", font: context.font(.headline)),
            contentLabel(
              "The session's files appear here when its host is connected.",
              font: context.font(.body), color: .secondaryText)))
    case .changes:
      if let changes = slots.changes {
        display(changes)
      } else {
        display(ChangedFilesFallback(state: state), in: context)
      }
    case .search: showSearch(slots, in: context)
    case .pullRequests:
      if let linked = slots.pullRequests {
        display(
          PullRequestsPanel(
            state: linked, extras: slots.pullRequestPanel, open: actions.openURL,
            refresh: slots.refreshPullRequests), in: context)
      } else {
        display(
          PullRequestList(pullRequests: state.pullRequests, open: actions.openURL), in: context)
      }
    case .tasks:
      if let tasks = slots.tasks { display(TasksPanel(content: tasks.content()), in: context) }
    case .agents:
      if let agents = slots.agents {
        display(agents)
      } else {
        display(AgentsPanel(state: state, open: actions.openSession), in: context)
      }
    case .info: display(SessionInspectorView(state: state, actions: actions), in: context)
    }
  }
  private func showSearch(_ slots: WorkspaceSlots, in context: NativeViewContext) {
    #if os(macOS)
      if let search = slots.contentSearch {
        let panel = active as? MacContentSearchView ?? MacContentSearchView(frame: .zero)
        search.update(panel, context: context)
        display(panel)
        return
      }
    #endif
    display(slots.search)
  }
  private func display<Panel: InspectorDestination>(_ panel: Panel, in context: NativeViewContext) {
    let kind = ObjectIdentifier(Panel.self)
    if let active, destination == kind {
      panel.update(active, in: context)
    } else {
      display(panel.makeView(in: context))
      destination = kind
    }
  }
  private func display(_ next: NativeView?) {
    guard active !== next else { return }
    active?.removeFromSuperview()
    (destination, active) = (nil, next)
    if let next { addSubview(next) }
  }
  override func arrange(in rect: CGRect) {
    surface.place(in: rect)
    let height = min(rect.height, header.contentSizeThatFits(width: rect.width).height)
    header.place(x: 0, y: 0, width: rect.width, height: height)
    active?.place(x: 0, y: height, width: rect.width, height: rect.height - height)
  }
}
struct WorkspaceInspectorPresentation {
  let state: ConversationViewState
  let actions: ConversationActions
  let slots: WorkspaceSlots
  let isPresented: NativeValue<Bool>
  let tab: NativeValue<InspectorTab>
  var hasSession = true
  var holdsTabSize = true
  var preferredWidth: NativeValue<CGFloat?>?
  func makeView(content: NativeView, in context: NativeViewContext = .init()) -> NativeView {
    InspectorChrome(content: content, model: self, in: context)
  }
  func update(_ view: NativeView, in context: NativeViewContext) {
    (view as? InspectorChrome)?.show(self, in: context)
  }
  var shortcuts: [(InspectorTab, AppShortcut)] {
    let tabs = InspectorTab.shown(slots)
    let items = tabs.enumerated().map { ($0.element, AppShortcuts.rightPanelTab($0.offset)) }
    return tabs.contains(.search) ? items + [(.search, AppShortcuts.searchWorkspace)] : items
  }
  func select(_ panel: InspectorTab) {
    tab.value = panel
    slots.visibleDocuments?.showPanel()
    isPresented.value = true
  }
}
final class InspectorChrome: NativeLayoutView {
  private let observation = NativeObservation()
  private(set) var model: WorkspaceInspectorPresentation
  private(set) var context: NativeViewContext
  private var maximized = false
  private(set) var panel: NativeView?
  private var session: String?
  var handlesShortcuts: Bool {
    context.isActiveTabPane && !context.isTabContentHidden && model.hasSession
  }
  func show(_ source: WorkspaceInspectorPresentation, in context: NativeViewContext) {
    (model, self.context) = (source, context)
    observation.bind(
      { [weak self] in
        self.map { $0.model.isPresented.value && !$0.context.isTabContentHidden } ?? false
      }, update: { [weak self] _ in self?.refresh() })
  }
  private func maximize(_ value: Bool) {
    guard maximized != value else { return }
    maximized = value
    refresh()
  }
  private func refresh() {
    let presented = model.isPresented.value && !context.isTabContentHidden
    if !presented || session != model.state.header.id { maximized = false }
    refreshPlatform(presented: presented)
    requestLayout()
  }
  private func resetPanelIfNeeded(discard: Bool) {
    guard discard || session != model.state.header.id else { return }
    panel?.removeFromSuperview()
    (panel, session) = (nil, model.state.header.id)
  }
  func updatePanel(in context: NativeViewContext) -> NativeView {
    let setting = NativeValue(
      { [weak self] in self?.maximized ?? false }, { [weak self] in self?.maximize($0) })
    let source = WorkspaceInspector(
      state: model.state, actions: model.actions, slots: model.slots, tab: model.tab,
      maximized: setting)
    if let panel {
      source.update(panel, in: context)
      return panel
    }
    let view = source.makeView(in: context)
    panel = view
    return view
  }
  #if os(macOS)
    let split: BoundControl<MacInspectorSplit>
    private let escape = FullScreenEscapeWatcher.WatcherView()
    init(
      content: NativeView, model: WorkspaceInspectorPresentation, in context: NativeViewContext
    ) {
      (self.model, self.context) = (model, context)
      split = MacInspectorSplit(content: content).makeView(in: context)
      super.init(frame: .zero)
      addSubviews([split, split.control.sizing, escape])
      escape.exit = { [weak self] in self?.maximize(false) }
      attachmentDidChange = { [weak self] attached in
        if !attached { self?.split.control.stopSlide() }
      }
      show(model, in: context)
    }
    private func refreshPlatform(presented: Bool) {
      let controller = split.control
      controller.main.hiddenTab = model.holdsTabSize && context.isTabContentHidden
      controller.setColumn(
        in: self, visible: presented && !maximized,
        allowsSlide: model.hasSession && !context.isTabContentHidden && !maximized)
      if !presented, let panel, panel.parentView != nil {
        (panel as? InspectorPanelView)?.suspend()
        if controller.outgoingPanel !== panel { panel.removeFromSuperview() }
      }
      resetPanelIfNeeded(discard: !presented && (!model.hasSession || context.isTabContentHidden))
      escape.isActive =
        maximized && handlesShortcuts && model.slots.visibleDocuments?.selected != nil
      guard presented else { return }
      let view = updatePanel(in: context)
      let parent: NativeView = maximized ? self : controller.inspector
      if view.parentView !== parent {
        parent.addSubview(view)
        parent.requestLayout()
      }
    }
    override func arrange(in rect: CGRect) {
      split.place(in: rect)
      if maximized { panel?.place(in: rect) }
    }
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
      if handlesShortcuts {
        let flags = event.modifierFlags.intersection([.command, .option, .shift, .control])
        let key = event.charactersIgnoringModifiers?.lowercased()
        if let target = model.shortcuts.first(where: {
          $0.1.modifiers == flags && $0.1.key.input == key
        }) {
          model.select(target.0)
          return true
        }
      }
      return super.performKeyEquivalent(with: event)
    }
  #else
    final class InspectorSheet: UIViewController, UIAdaptivePresentationControllerDelegate {
      let panel = NativeSlot()
      var didDismiss: (() -> Void)?
      override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground
        view.addSubview(panel)
      }
      override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        panel.place(in: view.safeAreaLayoutGuide.layoutFrame)
      }
      func presentationControllerDidDismiss(_ presentationController: UIPresentationController) {
        didDismiss?()
      }
    }
    let conversation: UIView
    let divider = contentDivider(vertical: true)
    var sheet: InspectorSheet?
    init(
      content: NativeView, model: WorkspaceInspectorPresentation, in context: NativeViewContext
    ) {
      (self.model, self.context, conversation) = (model, context, content)
      super.init(frame: .zero)
      addSubviews([conversation, divider])
      registerForTraitChanges([UITraitHorizontalSizeClass.self]) { (view: Self, _) in
        view.refresh()
      }
      attachmentDidChange = { [weak self] _ in self?.refresh() }
      show(model, in: context)
    }
    private func refreshPlatform(presented: Bool) {
      resetPanelIfNeeded(discard: !presented)
      updatePresentation(presented: presented, compact: isCompactWidth && !maximized)
    }
    override func arrange(in rect: CGRect) {
      let inline = panel != nil && !isCompactWidth && !maximized
      let width =
        inline ? min(rect.width, min(360, max(260, (rect.width * 0.45).rounded(.down)))) : 0
      let frames = rect.divided(
        atDistance: width, from: context.isRightToLeft ? .minXEdge : .maxXEdge)
      conversation.place(in: frames.remainder)
      if maximized { panel?.place(in: rect) }
      divider.isHidden = !inline
      if inline {
        let split = frames.slice.divided(
          atDistance: 1, from: context.isRightToLeft ? .maxXEdge : .minXEdge)
        divider.place(in: split.slice)
        panel?.place(in: split.remainder)
      }
    }
    override var keyCommands: [UIKeyCommand] {
      guard handlesShortcuts else { return super.keyCommands ?? [] }
      return model.shortcuts.map { $1.command($0.title, action: #selector(showPanel(_:))) }
    }
    @objc private func showPanel(_ command: UIKeyCommand) {
      guard handlesShortcuts,
        let target = model.shortcuts.first(where: {
          $0.1.key.input == command.input && $0.1.modifiers == command.modifierFlags
        })
      else { return }
      model.select(target.0)
    }
    func updatePresentation(presented: Bool, compact: Bool) {
      guard presented, isAttachedToWindow else {
        closeSheet()
        return
      }
      guard compact else {
        closeSheet()
        let view = updatePanel(in: context)
        if view.parentView !== self { addSubview(view) }
        return
      }
      var env = context
      env.showsInspectorSheetClose = context.hasDeviceHinge
      env.dismiss = { [weak self] in self?.model.isPresented.value = false }
      let view = updatePanel(in: env)
      if let sheet {
        sheet.panel.content = view
        return
      }
      guard let presenter = containingController ?? window?.rootViewController,
        presenter.presentedViewController == nil, !presenter.isBeingDismissed
      else { return }
      let sheet = InspectorSheet()
      (self.sheet, sheet.modalPresentationStyle, sheet.panel.content) = (sheet, .pageSheet, view)
      sheet.sheetPresentationController?.detents = [.medium(), .large()]
      sheet.sheetPresentationController?.prefersGrabberVisible = true
      sheet.presentationController?.delegate = sheet
      sheet.didDismiss = { [weak self, weak sheet] in
        guard let self, self.sheet === sheet else { return }
        (self.sheet, self.model.isPresented.value) = (nil, false)
      }
      presenter.present(sheet, animated: !context.accessibilityReduceMotion)
    }
    private func closeSheet() {
      guard let sheet else { return }
      (self.sheet, sheet.didDismiss, sheet.panel.content) = (nil, nil, nil)
      sheet.dismiss(animated: false)
    }
  #endif
}
@MainActor @Observable final class InspectorColumnRelay {
  @ObservationIgnored private var handed: NativeValue<Bool>?
  @ObservationIgnored private var handedValue = false
  @ObservationIgnored private var isSettled = true
  @ObservationIgnored private var leftoverShown = false
  private var isShowingLeftover = false
  @ObservationIgnored private var restore: Task<Void, Never>?
  func hand(_ binding: NativeValue<Bool>) {
    let value = binding.wrappedValue
    if handed != nil, value != handedValue { isSettled = false }
    (handed, handedValue) = (binding, value)
    if isShowingLeftover, restore == nil {
      restore = Task { @MainActor [weak self] in
        guard let self else { return }
        (self.isShowingLeftover, self.restore) = (false, nil)
      }
    }
  }
  var isPresented: Bool {
    get { isShowingLeftover ? leftoverShown : handed?.wrappedValue ?? false }
    set { report(newValue) }
  }
  func report(_ isShown: Bool) {
    if isShown == handedValue {
      isSettled = true
    } else if isSettled {
      handedValue = isShown
      handed?.wrappedValue = isShown
    } else {
      (leftoverShown, isShowingLeftover) = (isShown, true)
    }
  }
}
struct InspectorTabLabels {
  let state: ConversationViewState
  let slots: WorkspaceSlots
  var tabs: [InspectorTab] { InspectorTab.shown(slots) }
  func label(for tab: InspectorTab) -> String {
    let count: Int
    switch tab {
    case .changes:
      count = state.sections.reduce(into: 0) {
        if $1.id.hasPrefix("files-") { $0 += $1.details.count }
      }
    case .pullRequests:
      if case .loaded(let pullRequests, _) = slots.pullRequests {
        count = pullRequests.count
      } else {
        count = slots.pullRequests == nil ? state.pullRequests.count : 0
      }
    case .agents:
      guard let group = SubagentGroup(state: state) else { return tab.title }
      let working = group.children.count { $0.status == .working }
      return "\(tab.title) (\(working)/\(group.children.count))"
    default: return tab.title
    }
    return count > 0 ? "\(tab.title) (\(count))" : tab.title
  }
}
func inspectorSpinner(compact: Bool = false) -> NativeView {
  let edge: CGFloat = compact ? 14 : 20
  return SizedContent(NativeSpinner(size: compact ? .mini : .small), width: edge, height: edge)
}
func inspectorCentered(_ views: NativeView...) -> NativeView {
  let stack = NativeStack(
    .vertical, spacing: Theme.Spacing.small, insets: .init(Theme.Spacing.medium), alignment: .center
  )
  stack.appendSpace()
  for view in views { stack.append(view) }
  stack.appendSpace()
  return stack
}
func inspectorEmpty(_ title: String, symbol: String, in context: NativeViewContext) -> NativeView {
  inspectorCentered(
    contentIcon(symbol, size: 34), contentLabel(title, font: context.font(.headline)))
}
func inspectorBadge(
  _ title: String, symbol: String? = nil, tint: ThemeColor = .secondary,
  in context: NativeViewContext
) -> NativeView {
  let ink = tint.resolve(in: context)
  let row = NativeStack(
    .horizontal, spacing: Theme.Spacing.extraSmall, insets: .init(horizontal: 7, vertical: 3),
    views: symbol.map { [contentIcon($0, size: 12, color: ink)] } ?? [])
  row.backdrop = ThemeBackdrop(.card(tint: tint.opacity(0.12)), in: context, radius: 12)
  row.append(contentLabel(title, font: context.font(.caption1), color: ink, lines: 1), share: 1)
  row.describeContent(title)
  row.explain(title)
  return row
}
/// Session inspector showing configuration, usage, plan, viewers, files, subagents, and lifecycle.
public struct SessionInspectorView {
  private let sections: SessionInspectorSections
  private let actions: ConversationActions
  /// Creates the session inspector for `state` and `actions`.
  public init(state: ConversationViewState, actions: ConversationActions = ConversationActions()) {
    (sections, self.actions) = (SessionInspectorSections(state), actions)
  }
  /// Builds the session information panel from its sections.
  public func makeView(in context: NativeViewContext = .init()) -> NativeView {
    let view = SessionInspectorListView(frame: .zero)
    update(view, in: context)
    return view
  }
  /// Refreshes the displayed session details and their available actions.
  public func update(_ view: NativeView, in context: NativeViewContext) {
    var environment = context
    environment.conversationActions = actions
    (view as? SessionInspectorListView)?.update(sections, environment: environment)
  }
}
struct SessionInspectorFact: Identifiable, Equatable {
  enum Face: Equatable {
    case text, active
    case status(StatusPresentation)
    case harness(String?)
    case dot(ThemeColor)
    case failure, sessionID
  }
  let id: String
  let title: String
  let value: String
  var face = Face.text
  static func rows(_ state: ConversationViewState) -> [Self] {
    let header = state.header
    let status = StatusPresentation.turn(header, pending: state.pendingDecisions.count)
    var rows: [Self] = []
    func add(_ id: String, _ title: String, _ value: String, _ face: Face = .text) {
      rows.append(Self(id: id, title: title, value: value, face: face))
    }
    add("status", String(localized: "Status"), status.label, .status(status))
    if let settings = header.settings {
      add(
        "harness", String(localized: "Harness"),
        HarnessAppearance(harness: settings.harness).label, .harness(settings.harness))
      add("model", String(localized: "Model"), settings.modelLabel)
      add(
        "reasoning", String(localized: "Reasoning"),
        state.effortTitle ?? reported(settings.reasoningEffort))
      if let routing = settings.routingMode {
        add("routing", String(localized: "Routing"), routing.capitalized)
      }
      add(
        "host", String(localized: "Host"), connectivity(settings.hostOnline),
        .dot(dotColor(settings.hostOnline)))
      add(
        "runner", String(localized: "Runner"),
        settings.runnerBound == false ? "Not bound" : connectivity(settings.runnerOnline),
        .dot(dotColor(settings.runnerOnline)))
    }
    for id in ["permission", "approval", "collaboration"] {
      if let section = state.section(id) {
        add(
          id, section.title,
          id == "collaboration" ? section.summary : state.approvalModeTitle ?? section.summary)
      }
    }
    if let failure = header.failureMessage {
      add("failure", String(localized: "Last failure"), failure, .failure)
    }
    add("id", String(localized: "Session ID"), header.id, .sessionID)
    return rows
  }
  private static func reported(_ value: ReportedValue) -> String {
    switch value {
    case .notReported: "Not reported"
    case .harnessDefault: "Harness default"
    case .value(let text): text.capitalized
    }
  }
  // swiftlint:disable:next discouraged_optional_boolean
  private static func connectivity(_ online: Bool?) -> String {
    online == true ? "Online" : (online == false ? "Offline" : "Unknown")
  }
  // swiftlint:disable:next discouraged_optional_boolean
  private static func dotColor(_ online: Bool?) -> ThemeColor {
    online == true ? Theme.running : (online == false ? Theme.failure : Theme.secondary)
  }
}
struct SessionInspectorSections: Equatable {
  let sessionID: String
  let facts: [SessionInspectorFact]
  let lifecycle: [Row]
  private(set) var usage: SectionReading.Usage?
  private(set) var todos: [SectionReading.Todo] = []
  private(set) var viewers: [SectionReading.Viewer] = []
  private(set) var files: [EventSection] = []
  private(set) var children: [EventSection] = []
  private(set) var environment: [EventSection] = []
  private(set) var others: [EventSection] = []
  init(_ state: ConversationViewState) {
    sessionID = state.header.id
    facts = SessionInspectorFact.rows(state)
    lifecycle = state.lifecycleRows
    for section in state.sections {
      switch section.id {
      case "status", "collaboration", "permission", "approval", "superseded", "startup": continue
      case "usage": usage = SectionReading.usage(section)
      case "todos": todos = SectionReading.todos(section)
      case "presence": viewers = SectionReading.viewers(section)
      case "sandbox", "mcp", "terminal-pending": environment.append(section)
      case let id where id.hasPrefix("files-"): files.append(section)
      case let id where id.hasPrefix("child-"): children.append(section)
      case let id where id.hasPrefix("resource-"): environment.append(section)
      default: others.append(section)
      }
    }
  }
}
extension SectionReading.Usage {
  var contextLabel: String {
    "\(contextTokens?.formatted() ?? "?") of \(contextWindow?.formatted() ?? "?") context tokens"
  }
  var costLabel: String? { totalCost?.formatted(.currency(code: "USD")) }
}
struct SessionInspectorResource: Equatable {
  let section: EventSection
  let activitySymbol: String?
  init(_ section: EventSection) { (self.section, activitySymbol) = (section, nil) }
  init(activity row: Row, expanded: Bool) {
    let activity = row.activity ?? Activity(kind: .unknown, title: "", summary: row.text)
    var lines = [activity.summary]
    if activity.isFailure {
      lines.append(String(localized: "Failed"))
    } else if let status = activity.status, !status.isEmpty {
      lines.append(status.replacingOccurrences(of: "_", with: " ").capitalized)
    } else if row.isStreaming {
      lines.append(String(localized: "Running"))
    }
    var summary = lines.filter { !$0.isEmpty }.joined(separator: " · ")
    if expanded, !activity.details.isEmpty, [.browser, .clientTask].contains(activity.kind) {
      if !summary.isEmpty { summary += "\n" }
      summary += String(localized: "Recorded activity only. Nothing runs on this device.")
    }
    section = EventSection(
      id: row.id, title: activity.title.isEmpty ? activity.kind.displayName : activity.title,
      summary: summary, details: activity.details)
    activitySymbol = activity.kind.systemImage
  }
}
nonisolated enum SectionReading {
  enum TodoState: Hashable {
    case pending, inProgress, completed
  }
  struct Todo: Hashable, Identifiable {
    let id: String
    let state: TodoState
    let text: String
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
  struct ChangedFile: Hashable, Identifiable {
    let path: String
    let status: String
    var id: String { path }
    var letter: String {
      switch status.lowercased() {
      case "added", "new", "created", "untracked": "A"
      case "deleted", "removed": "D"
      case "renamed": "R"
      case "modified", "changed", "updated": "M"
      default: String(status.prefix(1)).uppercased()
      }
    }
  }
  struct Viewer: Hashable, Identifiable {
    let id: String
    let name: String
    let isIdle: Bool
    var initials: String {
      let local = name.split(separator: "@").first.map(String.init) ?? name
      return local.split(whereSeparator: { " ._-+".contains($0) })
        .prefix(2).compactMap(\.first).map(String.init).joined().uppercased()
    }
  }
  static func todos(_ section: EventSection) -> [Todo] {
    section.details.map { detail in
      let prefix = detail.title.split(separator: ":", maxSplits: 1).first?.lowercased() ?? ""
      let state: TodoState =
        prefix == "completed" ? .completed : (prefix == "in progress" ? .inProgress : .pending)
      return Todo(id: detail.id, state: state, text: detail.text)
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
  static func changedFiles(_ section: EventSection) -> [ChangedFile] {
    section.details.map { ChangedFile(path: $0.title, status: $0.text) }
  }
  static func viewers(_ section: EventSection) -> [Viewer] {
    section.details.map { Viewer(id: $0.id, name: $0.title, isIdle: $0.text == "Idle") }
  }
}
/// Session title, status and metadata share one row when space allows.
public struct SessionHeaderView {
  private let state: ConversationViewState
  private let showsTitle: Bool
  /// Configures a session header and whether it includes the title.
  public init(state: ConversationViewState, showsTitle: Bool = true) {
    (self.state, self.showsTitle) = (state, showsTitle)
  }
  /// Builds a header for the session title, status and metadata.
  public func makeView(in context: NativeViewContext = .init()) -> NativeView {
    let view = SessionHeaderContent(frame: .zero)
    update(view, in: context)
    return view
  }
  /// Updates the header as session status or available space changes.
  public func update(_ view: NativeView, in context: NativeViewContext) {
    (view as? SessionHeaderContent)?.show(
      primary: primary(context), secondary: secondary(context), in: context)
  }
  private func primary(_ context: NativeViewContext) -> NativeStack {
    let row = NativeStack(.horizontal, spacing: Theme.Spacing.small)
    if showsTitle {
      let title = contentLabel(state.header.title, font: context.font(.headline), lines: 1)
      title.configureAccessibility(role: .header)
      let text = NativeStack.column(
        spacing: Theme.Spacing.tiny,
        [
          title,
          state.projectName.map {
            contentLabel($0, font: Theme.Typography.section, color: .secondaryText, lines: 1)
          },
        ])
      row.append(text, share: 1)
    }
    let status = SessionStatusLine(state)
    row.append(
      inspectorBadge(status.text, symbol: status.systemImage, tint: status.tint, in: context)
        .named("session-status-line"), share: showsTitle ? 0 : 1)
    if state.header.readOnly { row.append(inspectorBadge("Read only", symbol: "eye", in: context)) }
    if state.header.archived {
      row.append(inspectorBadge("Archived", symbol: "archivebox", in: context))
    }
    return row
  }
  private func secondary(_ context: NativeViewContext) -> NativeStack? {
    let row = NativeStack(.horizontal, spacing: Theme.Spacing.small)
    if let settings = state.header.settings {
      let model = NativeStack.iconRow(
        HarnessGlyph(harness: settings.harness, size: 16).makeView(in: context),
        contentLabel(
          settings.modelLabel, font: context.font(.caption1), color: .secondaryText, lines: 1),
        spacing: Theme.Spacing.extraSmall, alignment: .center)
      model.describeContent(
        "\(HarnessAppearance(harness: settings.harness).label), \(settings.modelLabel)")
      row.append(model, share: 1)
    }
    if let usage = state.section("usage").map(SectionReading.usage), let fraction = usage.fraction {
      row.append(gauge(usage, fraction: fraction, in: context))
    }
    if let presence = state.section("presence") {
      let viewers = SectionReading.viewers(presence)
      if !viewers.isEmpty { row.append(avatars(viewers, in: context)) }
    }
    return row.subviews.isEmpty ? nil : row
  }
  private func gauge(_ usage: SectionReading.Usage, fraction: Double, in context: NativeViewContext)
    -> NativeView
  {
    let help = usage.contextLabel
    let gauge = NativeStack.row(
      spacing: Theme.Spacing.extraSmall,
      [
        ProgressRing(fraction: fraction, size: 14, warnsNearFull: true).makeView(in: context),
        contentLabel(
          fraction.formatted(.percent.precision(.fractionLength(0))),
          font: .monospacedDigit(size: context.font(.caption1).pointSize), color: .secondaryText),
      ])
    gauge.explain(help)
    gauge.configureAccessibility(label: "Context used", value: help, isElement: true)
    #if os(macOS)
      gauge.setAccessibilityRole(.levelIndicator)
    #endif
    return gauge
  }
  private func avatars(_ viewers: [SectionReading.Viewer], in context: NativeViewContext)
    -> NativeView
  {
    let stack = NativeStack(.horizontal, spacing: -6)
    for viewer in viewers.prefix(4) {
      let avatar = AuthorAvatar(
        name: viewer.name, initials: viewer.initials, size: 24, isIdle: viewer.isIdle
      ).makeView(in: context)
      avatar.setSurface(
        border: .windowBackground, borderWidth: 1.5, cornerRadius: 12, continuous: false)
      stack.append(avatar)
    }
    if viewers.count > 4 {
      stack.append(
        NativeStack(
          insets: .init(leading: Theme.Spacing.medium),
          views: [
            contentLabel(
              "+\(viewers.count - 4)", font: context.font(.caption2, weight: .semibold),
              color: .secondaryText)
          ]))
    }
    let names = viewers.map(\.name).joined(separator: ", ")
    stack.explain(names)
    stack.describeContent("\(viewers.count) viewers: \(names)")
    return stack
  }
}
private final class SessionHeaderContent: NativeLayoutView {
  private let (primary, secondary) = (NativeSlot(), NativeSlot())
  private var margin: CGFloat = 18
  private var rtl = false
  override init(frame: CGRect) {
    super.init(frame: frame)
    addSubviews([primary, secondary])
    identify("session-header")
  }
  func show(primary: NativeView, secondary: NativeView?, in context: NativeViewContext) {
    (margin, rtl) = (context.layoutWidth == .compact ? 14 : 18, context.isRightToLeft)
    (self.primary.content, self.secondary.content) = (primary, secondary)
  }
  override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    measure(width: limit.width, placing: false)
  }
  override func arrange(in rect: CGRect) { _ = measure(width: rect.width, placing: true) }
  private func measure(width: CGFloat?, placing: Bool) -> CGSize {
    let inset = Theme.Spacing.small
    let (first, second) = (primary.preferredSize(in: .init()), secondary.preferredSize(in: .init()))
    let ideal = first.width + (second.width > 0 ? second.width + Theme.Spacing.medium : 0)
    let available = max(0, width.map { $0 - 2 * margin } ?? ideal)
    let stacked = second.width > 0 && ideal > available
    let height = stacked ? first.height + inset + second.height : max(first.height, second.height)
    if placing {
      let (leading, trailing) = (min(available, first.width), min(available, second.width))
      primary.place(
        x: margin + (rtl ? available - leading : 0),
        y: inset + (stacked ? 0 : (height - first.height) / 2), width: leading,
        height: first.height)
      secondary.place(
        x: margin + (rtl == stacked ? available - trailing : 0),
        y: inset + (stacked ? first.height + inset : (height - second.height) / 2),
        width: trailing, height: second.height)
    }
    return CGSize(width: available + 2 * margin, height: height + 2 * inset)
  }
}
/// One-line conversation status summary in precedence order.
nonisolated public struct SessionStatusLine: Hashable, Sendable {
  /// Precedence-ordered session status categories.
  public enum Kind: Hashable, Sendable {
    /// Pending decisions or reported needs-response state.
    case waiting
    /// The last turn failed.
    case failed
    /// A turn is in progress.
    case running
    /// The last turn finished.
    case finished
    /// Nothing has run yet.
    case ready
  }
  /// Current status category.
  public var kind: Kind
  /// Formatted one-line status text.
  public var text: String
  var systemImage: String {
    switch kind {
    case .waiting: "hand.raised.fill"
    case .failed: "exclamationmark.triangle.fill"
    case .running: "circle.dotted.circle"
    case .finished: "checkmark.circle"
    case .ready: "circle"
    }
  }
  @MainActor var tint: ThemeColor {
    switch kind {
    case .waiting: Theme.attention
    case .failed: Theme.failure
    case .running: Theme.running
    case .finished, .ready: Theme.secondary
    }
  }
  /// Summarizes the current conversation status into one line.
  public init(_ state: ConversationViewState) {
    let header = state.header
    let transcript = state.transcriptStatus ?? TranscriptStatus(rows: state.rows)
    let pending = state.decisions.count {
      if case .answered = state.phase(of: $0) { false } else { true }
    }
    let waitingLabel = header.readOnly ? "Waiting for a response" : "Waiting for you"
    if pending > 0 {
      (kind, text) = (.waiting, "\(waitingLabel) \u{00B7} \(Self.count(pending, "request"))")
    } else if header.status == .needsResponse {
      (kind, text) = (.waiting, waitingLabel)
    } else if let failure = header.failureMessage {
      (kind, text) = (.failed, "Failed \u{00B7} \(failure)")
    } else if header.status == .running {
      let active = Self.activity(state, transcript)
      (kind, text) = (.running, active.map { "Running \u{00B7} \($0)" } ?? "Running")
    } else if transcript.isEmpty {
      (kind, text) = (.ready, "Ready")
    } else if transcript.lastInterrupted {
      (kind, text) = (.finished, "Stopped")
    } else {
      let changed = Self.changedFiles(state).map {
        "Finished \u{00B7} \(Self.count($0, "file")) changed"
      }
      (kind, text) = (.finished, changed ?? "Finished")
    }
  }
  private static func activity(
    _ state: ConversationViewState, _ transcript: TranscriptStatus
  ) -> String? {
    if let todos = state.section("todos"),
      let task = SectionReading.todos(todos).first(where: { $0.state == .inProgress }),
      !task.text.isEmpty
    {
      return task.text
    }
    return transcript.activityTitle
  }
  private static func changedFiles(_ state: ConversationViewState) -> Int? {
    let counts = state.sections.filter { $0.id.hasPrefix("files-") }.compactMap { section -> Int? in
      guard
        let count = section.summary.split(separator: " ", maxSplits: 2).first.flatMap({ Int($0) }),
        ["files in ", "file in "].contains(where: { section.summary.hasPrefix("\(count) \($0)") })
      else { return nil }
      return count
    }
    return counts.isEmpty ? nil : counts.reduce(0, +)
  }
  private static func count(_ value: Int, _ noun: String) -> String {
    value == 1 ? "1 \(noun)" : "\(value) \(noun)s"
  }
}
final class SessionChangedFilesView: NativeLayoutView {
  let list: NativeListView<Int, Int>
  private var files: [SectionReading.ChangedFile] = []
  init(scrolls: Bool) {
    let height = max(28, ceil(NativeFont.preferredFont(forTextStyle: .body).pointSize) + 16)
    list = NativeListView(style: .plain, scrolls: scrolls, rowHeight: .fixed(height))
    super.init(frame: .zero)
    addSubview(list)
    list.configureNonSelectable(separators: true)
    list.tableView.configureAccessibility(label: "Changed Files")
    #if os(macOS)
      list.tableView.gridColor = .separatorColor
    #endif
    list.reuseID = { _ in "session-file" }
    list.makeRow = { _ in SessionFileRowView() }
    list.configureRow = { [weak self] view, index, state in
      guard let self, self.files.indices.contains(index), let cell = view as? SessionFileRowView
      else { return }
      cell.show(self.files[index], width: state.width)
    }
    list.contextMenu = { [weak self] index in
      guard let self, self.files.indices.contains(index) else { return [] }
      return copyPathListAction(self.files[index].path)
    }
  }
  override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    list.scrolls ? super.preferredSize(in: limit) : list.preferredSize(in: limit)
  }
  func show(_ next: [SectionReading.ChangedFile]) {
    guard files != next else { return }
    files = next
    list.apply(rows: Array(next.indices))
    invalidateMeasurement()
  }
}
