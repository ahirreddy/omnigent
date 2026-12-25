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

// MARK: - Shared Inspector Helpers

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

extension NativeSlot {
  func setOptional(_ view: NativeView?) {
    content = view
    isHidden = view == nil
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

func makeMainTimer(interval: TimeInterval, fire: @escaping @MainActor () -> Void) -> Timer {
  let timer = Timer(timeInterval: interval, repeats: true) { _ in MainActor.assumeIsolated(fire) }
  timer.tolerance = interval * 0.1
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
    (self.state, self.actions, self.slots, self.tab, self.maximized) = (
      state, actions, slots, tab, maximized
    )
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

protocol InspectorDestination {
  func makeView(in context: NativeViewContext) -> NativeView
  func update(_ view: NativeView, in context: NativeViewContext)
}

extension SessionInspectorView: InspectorDestination {}
extension ChangedFilesFallback: InspectorDestination {}
extension AgentsPanel: InspectorDestination {}
extension TasksPanel: InspectorDestination {}
extension PullRequestsPanel: InspectorDestination {}
extension PullRequestList: InspectorDestination {}

final class InspectorPanelView: NativeLayoutView {
  private let header = WorkspaceInspectorHeader(frame: .zero)
  private let surface = ThemeBackdrop(.card(tint: .surface), in: .init())
  private let observation = NativeObservation()
  private var session: String?
  private var destination: ObjectIdentifier?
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

// MARK: - InspectorChrome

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
      get: { [weak self] in self?.maximized ?? false }, set: { [weak self] in self?.maximize($0) })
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
      let panel = NativeSlot(frame: .zero)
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
      (env.showsInspectorSheetClose, env.dismiss) = (
        context.hasDeviceHinge, { [weak self] in self?.model.isPresented.value = false }
      )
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

// MARK: - InspectorColumnRelay, TabLabels & Presentation

@MainActor @Observable final class InspectorColumnRelay {
  @ObservationIgnored private var handed: NativeValue<Bool>?
  @ObservationIgnored private var handedValue = false
  @ObservationIgnored private var isSettled = true
  private var isShowingLeftover = false
  @ObservationIgnored private var leftoverShown = false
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
