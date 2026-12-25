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
typealias Space = Theme.Spacing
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
    placeDirected(
      CGRect(x: originX, y: originY, width: span, height: height), in: width, inset: inset, rtl: rtl
    )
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
  return CGRect(
    x: inset + (rtl ? width - rect.minX - span : rect.minX), y: rect.minY, width: span,
    height: max(0, rect.height))
}
func copyPathListAction(_ path: String) -> [NativeListAction] {
  [
    NativeListAction(title: sloc("Copy Path"), symbol: "doc.on.doc") { Pasteboard.copy(path) }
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
  override func measure(width: CGFloat) {
    if width > 1 { setMeasuredHeight(rowHeight(for: width)) }
  }
  func refreshRow(width: CGFloat) {
    measure(width: width)
    invalidateMeasurement()
  }
  override func arrange(in rect: CGRect) {
    if rect.width > 1 { setMeasuredHeight(layoutRow(in: rect)) }
  }
}
class InspectorStackRow: InspectorAutoRow {
  let stack: NativeStack
  init(_ stack: NativeStack) {
    self.stack = stack
    super.init(frame: .zero)
    addSubview(stack)
  }
  override func rowHeight(for width: CGFloat) -> CGFloat {
    ceil(stack.preferredSize(in: .init(width: width)).height)
  }
  override func layoutRow(in rect: CGRect) -> CGFloat {
    let height = rowHeight(for: rect.width)
    stack.place(x: 0, y: 0, width: rect.width, height: height)
    return height
  }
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
  static func columnFilling(_ leading: [NativeView], fill: NativeView, trailing: [NativeView] = [])
    -> NativeStack
  {
    let stack = NativeStack(views: leading)
    stack.append(fill, share: 1)
    for view in trailing { stack.append(view) }
    return stack
  }
}
struct InspectorRenderKey: Equatable {
  let (theme, scheme, contrast, size):
    (OmnigentTheme, InterfaceScheme, InterfaceContrast, InterfaceTextSize)
  let (weight, direction, scale, locale):
    (InterfaceTextWeight?, InterfaceDirection, CGFloat, Locale)
  init(_ env: NativeViewContext) {
    (theme, scheme) = (env.omnigentTheme, env.colorScheme)
    (contrast, size) = (env.colorSchemeContrast, env.dynamicTypeSize)
    (weight, direction) = (env.legibilityWeight, env.layoutDirection)
    (scale, locale) = (env.displayScale, env.locale)
  }
}
extension NativeViewContext {
  private enum SheetCloseTag {}
  var showsInspectorSheetClose: Bool {
    get { self[FalseContextKey<SheetCloseTag>.self] }
    set { self[FalseContextKey<SheetCloseTag>.self] = newValue }
  }
}
public struct WorkspaceInspector {
  let (state, actions, slots): (ConversationViewState, ConversationActions, WorkspaceSlots)
  let tab: NativeValue<InspectorTab>
  public var maximized: NativeValue<Bool>?
  public init(
    state: ConversationViewState, actions: ConversationActions, slots: WorkspaceSlots,
    tab: NativeValue<InspectorTab>, maximized: NativeValue<Bool>? = nil
  ) {
    (self.state, self.actions, self.slots) = (state, actions, slots)
    (self.tab, self.maximized) = (tab, maximized)
  }
  public func makeView(in context: NativeViewContext = .init()) -> NativeView {
    let view = InspectorPanelView()
    update(view, in: context)
    return view
  }
  public func update(_ view: NativeView, in context: NativeViewContext) {
    (view as? InspectorPanelView)?.show(self, in: context)
  }
}
struct InspectorHeader {
  let (selection, documents, maximized): (InspectorTab?, InspectorDocuments?, NativeValue<Bool>?)
  let (panels, sections, heading): ([InspectorTab], [InspectorMenuSection], String?)
  let openNewSections: (@MainActor () -> [InspectorMenuSection])?
  let (label, select): ((InspectorTab) -> String, (InspectorTab) -> Void)
  var isMaximized: Bool { maximized?.value == true }
}
private protocol InspectorDestination {
  func makeView(in context: NativeViewContext) -> NativeView
  func update(_ view: NativeView, in context: NativeViewContext)
}
extension SessionInspectorView: InspectorDestination {}
extension AgentsPanel: InspectorDestination {}
extension TasksPanel: InspectorDestination {}
extension PullRequestsPanel: InspectorDestination {}
extension PullRequestList: InspectorDestination {}
private final class InspectorPanelView: NativeLayoutView {
  private let (header, body, surface, observation) = (
    WorkspaceInspectorHeader(), NativeSlot(),
    ThemeBackdrop(.card(tint: .surface), in: .init()), NativeObservation()
  )
  private var (session, destination): (String?, ObjectIdentifier?) = (nil, nil)
  override init(frame: CGRect) {
    super.init(frame: frame)
    addSubviews([surface, header, body])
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
        selection: selected, documents: documents, maximized: source.maximized, panels: tabs,
        sections: slots.openNew?() ?? [], heading: selected.map(labels.label(for:)),
        openNewSections: slots.openNew, label: labels.label(for:),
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
  private func show(_ tab: InspectorTab, source: WorkspaceInspector, in context: NativeViewContext)
  {
    let (slots, state, actions) = (source.slots, source.state, source.actions)
    switch tab {
    case .files:
      display(
        slots.files
          ?? inspectorEmpty(
            "Files", symbol: "folder",
            message: "The session's files appear here when its host is connected.", in: context))
    case .changes:
      if let changes = slots.changes {
        display(changes)
      } else {
        let files = state.sections.filter { $0.id.hasPrefix("files-") }.flatMap(
          SectionReading.changedFiles)
        if files.isEmpty {
          display(inspectorEmpty("No changes", symbol: "plus.forwardslash.minus", in: context))
        } else {
          destination = nil
          body.reuse { SessionChangedFilesView(scrolls: true) }.show(files)
        }
      }
    case .search:
      #if os(macOS)
        if let search = slots.contentSearch {
          let panel = body.content as? MacContentSearchView ?? MacContentSearchView(frame: .zero)
          search.update(panel, context: context)
          display(panel)
          return
        }
      #endif
      display(slots.search)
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
  private func display<Panel: InspectorDestination>(_ panel: Panel, in context: NativeViewContext) {
    let kind = ObjectIdentifier(Panel.self)
    if let current = body.content, destination == kind {
      panel.update(current, in: context)
    } else {
      display(panel.makeView(in: context))
      destination = kind
    }
  }
  private func display(_ next: NativeView?) {
    if body.content !== next { (destination, body.content) = (nil, next) }
  }
  override func arrange(in rect: CGRect) {
    surface.place(in: rect)
    let height = min(rect.height, header.contentSizeThatFits(width: rect.width).height)
    header.place(x: 0, y: 0, width: rect.width, height: height)
    body.place(x: 0, y: height, width: rect.width, height: rect.height - height)
  }
}
struct WorkspaceInspectorPresentation {
  let (state, actions, slots): (ConversationViewState, ConversationActions, WorkspaceSlots)
  let (isPresented, tab): (NativeValue<Bool>, NativeValue<InspectorTab>)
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
  private(set) var (model, context): (WorkspaceInspectorPresentation, NativeViewContext)
  private(set) var panel: NativeView?
  private var (maximized, session): (Bool, String?) = (false, nil)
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
    init(content: NativeView, model: WorkspaceInspectorPresentation, in context: NativeViewContext)
    {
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
      if handlesShortcuts,
        let target = model.shortcuts.first(where: {
          $0.1.modifiers == event.modifierFlags.intersection([.command, .option, .shift, .control])
            && $0.1.key.input == event.charactersIgnoringModifiers?.lowercased()
        })
      {
        model.select(target.0)
        return true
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
    let (conversation, divider): (UIView, NativeView)
    var sheet: InspectorSheet?
    init(content: NativeView, model: WorkspaceInspectorPresentation, in context: NativeViewContext)
    {
      (self.model, self.context) = (model, context)
      (conversation, divider) = (content, contentDivider(vertical: true))
      super.init(frame: .zero)
      addSubviews([conversation, divider])
      registerForTraitChanges([UITraitHorizontalSizeClass.self]) { (view: Self, _) in view.refresh()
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
      if handlesShortcuts,
        let target = model.shortcuts.first(where: {
          $0.1.key.input == command.input && $0.1.modifiers == command.modifierFlags
        })
      {
        model.select(target.0)
      }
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
        if let self { (self.isShowingLeftover, self.restore) = (false, nil) }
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
      count =
        if case .loaded(let pullRequests, _) = slots.pullRequests { pullRequests.count } else {
          slots.pullRequests == nil ? state.pullRequests.count : 0
        }
    case .agents:
      guard let group = SubagentGroup(state: state) else { return tab.title }
      return
        "\(tab.title) (\(group.children.count { $0.status == .working })/\(group.children.count))"
    default: return tab.title
    }
    return count > 0 ? "\(tab.title) (\(count))" : tab.title
  }
}
func inspectorSpinner(compact: Bool = false) -> NativeView {
  let edge: CGFloat = compact ? 14 : 20
  return SizedContent(NativeSpinner(size: compact ? .mini : .small), width: edge, height: edge)
}
func inspectorCentered(_ views: NativeView?...) -> NativeView {
  let stack = NativeStack(.vertical, spacing: Space.small, insets: .medium, alignment: .center)
  stack.appendSpace()
  for view in views.compactMap(\.self) { stack.append(view) }
  stack.appendSpace()
  return stack
}
func inspectorEmpty(
  _ title: String, symbol: String, message: String? = nil, in context: NativeViewContext
) -> NativeView {
  inspectorCentered(
    contentIcon(symbol, size: 34), contentLabel(title, font: context.font(.headline)),
    message.map { contentLabel($0, font: context.font(.body), color: .secondaryText) })
}
func inspectorBadge(
  _ title: String, symbol: String? = nil, tint: ThemeColor = .secondary,
  in context: NativeViewContext
) -> NativeView {
  let ink = context.tint(tint)
  let row = hRow(
    Space.extraSmall, insets: .init(horizontal: 7, vertical: 3),
    symbol.map { [contentIcon($0, size: 12, color: ink)] } ?? [])
  row.backdrop = ThemeBackdrop(.card(tint: tint.opacity(0.12)), in: context, radius: 12)
  row.append(contentLabel(title, font: context.font(.caption1), color: ink, lines: 1), share: 1)
  row.describeContent(title)
  row.explain(title)
  return row
}
struct SessionInspectorView {
  private let (sections, actions): (SessionInspectorSections, ConversationActions)
  init(state: ConversationViewState, actions: ConversationActions = ConversationActions()) {
    (sections, self.actions) = (SessionInspectorSections(state), actions)
  }
  func makeView(in context: NativeViewContext = .init()) -> NativeView {
    let view = SessionInspectorListView()
    update(view, in: context)
    return view
  }
  func update(_ view: NativeView, in context: NativeViewContext) {
    var environment = context
    environment.conversationActions = actions
    (view as? SessionInspectorListView)?.update(sections, environment: environment)
  }
}
struct SessionInspectorFact: Identifiable, Equatable {
  enum Face: Equatable {
    case text, active, failure, sessionID
    case status(StatusPresentation)
    case harness(String?)
    case dot(ThemeColor)
  }
  let (id, title, value): (String, String, String)
  var face = Face.text
  static func rows(_ state: ConversationViewState) -> [Self] {
    let (header, status) = (
      state.header, StatusPresentation.turn(state.header, pending: state.pendingDecisions.count)
    )
    var rows: [Self] = [
      Self(
        id: "status", title: sloc("Status"), value: status.label, face: .status(status))
    ]
    func add(_ id: String, _ title: String, _ value: String, _ face: Face = .text) {
      rows.append(Self(id: id, title: title, value: value, face: face))
    }
    if let settings = header.settings {
      add(
        "harness", sloc("Harness"), HarnessAppearance(harness: settings.harness).label,
        .harness(settings.harness))
      add("model", sloc("Model"), settings.modelLabel)
      let effort: String =
        switch settings.reasoningEffort {
        case .notReported: "Not reported"
        case .harnessDefault: "Harness default"
        case .value(let text): text.capitalized
        }
      add("reasoning", sloc("Reasoning"), state.effortTitle ?? effort)
      if let routing = settings.routingMode {
        add("routing", sloc("Routing"), routing.capitalized)
      }
      let (hostText, hostColor) = statusDot(settings.hostOnline)
      let (runnerText, runnerColor) = statusDot(settings.runnerOnline)
      add("host", sloc("Host"), hostText, .dot(hostColor))
      add(
        "runner", sloc("Runner"),
        settings.runnerBound == false ? "Not bound" : runnerText, .dot(runnerColor))
    }
    for id in ["permission", "approval", "collaboration"] {
      if let section = state.section(id) {
        add(
          id, section.title,
          id == "collaboration" ? section.summary : state.approvalModeTitle ?? section.summary)
      }
    }
    if let failure = header.failureMessage {
      add("failure", sloc("Last failure"), failure, .failure)
    }
    add("id", sloc("Session ID"), header.id, .sessionID)
    return rows
  }
  // swiftlint:disable:next discouraged_optional_boolean
  private static func statusDot(_ online: Bool?) -> (String, ThemeColor) {
    online == true
      ? ("Online", Theme.running)
      : (online == false ? ("Offline", Theme.failure) : ("Unknown", Theme.secondary))
  }
}
struct SessionInspectorSections: Equatable {
  let sessionID: String
  let facts: [SessionInspectorFact]
  let lifecycle: [Row]
  private(set) var usage: SectionReading.Usage?
  private(set) var todos: [SectionReading.Todo] = []
  private(set) var viewers: [SectionReading.Viewer] = []
  private(set) var (files, children, environment, others):
    ([EventSection], [EventSection], [EventSection], [EventSection]) = ([], [], [], [])
  init(_ state: ConversationViewState) {
    sessionID = state.header.id
    (facts, lifecycle) = (SessionInspectorFact.rows(state), state.lifecycleRows)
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
      lines.append(sloc("Failed"))
    } else if let status = activity.status, !status.isEmpty {
      lines.append(status.replacingOccurrences(of: "_", with: " ").capitalized)
    } else if row.isStreaming {
      lines.append(sloc("Running"))
    }
    var summary = lines.filter { !$0.isEmpty }.joined(separator: " · ")
    if expanded, !activity.details.isEmpty, [.browser, .clientTask].contains(activity.kind) {
      if !summary.isEmpty { summary += "\n" }
      summary += sloc("Recorded activity only. Nothing runs on this device.")
    }
    section = EventSection(
      id: row.id, title: activity.title.isEmpty ? activity.kind.displayName : activity.title,
      summary: summary, details: activity.details)
    activitySymbol = activity.kind.systemImage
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
  struct ChangedFile: Hashable, Identifiable {
    let (path, status): (String, String)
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
  static func changedFiles(_ section: EventSection) -> [ChangedFile] {
    section.details.map { ChangedFile(path: $0.title, status: $0.text) }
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
      let counts = state.sections.filter { $0.id.hasPrefix("files-") }.compactMap {
        section -> Int? in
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
      if let self, files.indices.contains(index), let cell = view as? SessionFileRowView {
        cell.show(files[index], width: state.width)
      }
    }
    list.contextMenu = { [weak self] index in
      guard let self, files.indices.contains(index) else { return [] }
      return copyPathListAction(files[index].path)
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
