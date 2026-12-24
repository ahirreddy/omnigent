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

#if os(iOS)
  extension NativeViewContext {
    var showsInspectorSheetClose: Bool {
      get { self[ShowsInspectorSheetCloseOption.self] }
      set { self[ShowsInspectorSheetCloseOption.self] = newValue }
    }

    private enum ShowsInspectorSheetCloseOption: NativeContextKey {
      static let defaultValue: Bool = false
    }
  }
#endif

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
    self.state = state
    self.actions = actions
    self.slots = slots
    self.tab = tab
    self.maximized = maximized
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
  let commands: InspectorTrailingControls
  let sections: [InspectorMenuSection]
  let isMaximized: Bool
  let heading: String?
}

/// The tab row's trailing controls, as on the web: "Open new" (+), the panel picker that also
/// lists the open files, and Full Screen.
struct InspectorTrailingControls {
  let openNewSections: (@MainActor () -> [InspectorMenuSection])?
  let panels: [InspectorTab]
  let documents: InspectorDocuments?
  let maximized: NativeValue<Bool>?
  let label: (InspectorTab) -> String
  let select: (InspectorTab) -> Void

}

/// Each built-in panel owns the update that preserves its controls and scroll position.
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
    addSubview(surface)
    addSubview(header)
  }

  #if os(macOS)
    /// Keep the tab buttons for the next toggle without updating a closed panel.
    func suspend() {
      observation.cancel()
    }
  #endif

  func show(_ source: WorkspaceInspector, in context: NativeViewContext) {
    if session != source.state.header.id {
      session = source.state.header.id
      display(nil)
    }
    var environment = context
    environment.presentationAnchor = self
    environment.conversationActions = source.actions
    surface.configure(.card(tint: .surface), in: environment)
    observation.observe { [weak self] in self?.refresh(source, in: environment) }
  }

  private func refresh(_ source: WorkspaceInspector, in context: NativeViewContext) {
    let slots = source.slots
    let documents = slots.visibleDocuments
    let labels = InspectorTabLabels(state: source.state, slots: slots)
    let tabs = labels.tabs
    let current = source.tab.value
    let tab = tabs.contains(current) ? current : tabs.first ?? .agents
    let selected: InspectorTab? = documents?.selected == nil ? tab : nil
    let commands = InspectorTrailingControls(
      openNewSections: slots.openNew, panels: tabs, documents: documents,
      maximized: source.maximized, label: labels.label(for:),
      select: { panel in
        documents?.showPanel()
        source.tab.value = panel
      })
    let model = InspectorHeader(
      selection: selected, commands: commands, sections: slots.openNew?() ?? [],
      isMaximized: source.maximized?.value == true, heading: selected.map(labels.label(for:)))
    header.show(model, environment: context)
    if let documents, documents.selected != nil {
      display(documents.content)
    } else {
      show(tab, source: source, in: context)
    }
    requestLayout()
  }

  private func show(_ tab: InspectorTab, source: WorkspaceInspector, in context: NativeViewContext)
  {
    let slots = source.slots
    let state = source.state
    let actions = source.actions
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
    case .pullRequests: showPullRequests(source, in: context)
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

  private func showPullRequests(_ source: WorkspaceInspector, in context: NativeViewContext) {
    let slots = source.slots
    let state = source.state
    let actions = source.actions
    if let linked = slots.pullRequests {
      display(
        PullRequestsPanel(
          state: linked, extras: slots.pullRequestPanel, open: actions.openURL,
          refresh: slots.refreshPullRequests), in: context)
    } else {
      display(
        PullRequestList(pullRequests: state.pullRequests, open: actions.openURL), in: context)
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
    destination = nil
    active = next
    if let next { addSubview(next) }
  }

  override func arrange(in rect: CGRect) {
    surface.place(in: rect)
    let height = min(rect.height, header.contentSizeThatFits(width: rect.width).height)
    header.place(in: CGRect(x: 0, y: 0, width: rect.width, height: height))
    active?.place(in: CGRect(x: 0, y: height, width: rect.width, height: rect.height - height))
  }
}

// MARK: - InspectorChrome

/// Owns the panel and leaves the conversation mounted through changes to its presentation.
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
    var items = tabs.enumerated().map { ($0.element, AppShortcuts.rightPanelTab($0.offset)) }
    if tabs.contains(.search) { items.append((.search, AppShortcuts.searchWorkspace)) }
    return items
  }

  func select(_ panel: InspectorTab) {
    tab.value = panel
    slots.visibleDocuments?.showPanel()
    isPresented.value = true
  }
}

enum PanelColumnLayout {
  static let panelWidth: ClosedRange<CGFloat> = 260...360
  static let panelShare: CGFloat = 0.45

  static func panelWidth(in width: CGFloat) -> CGFloat {
    min(panelWidth.upperBound, max(panelWidth.lowerBound, (width * panelShare).rounded(.down)))
  }

  static func frames(in bounds: CGRect, presented: Bool, rtl: Bool) -> (
    content: CGRect, panel: CGRect
  ) {
    let width = presented ? min(bounds.width, panelWidth(in: bounds.width)) : 0
    let split = bounds.divided(atDistance: width, from: rtl ? .minXEdge : .maxXEdge)
    return (split.remainder, split.slice)
  }
}

final class InspectorChrome: NativeLayoutView {
  private let observation = NativeObservation()
  private(set) var model: WorkspaceInspectorPresentation
  private(set) var context: NativeViewContext
  private var maximized = false
  private(set) var panel: NativeView?
  private var session: String?
  #if os(macOS)
    let split: BoundControl<MacInspectorSplit>
    private let escape = FullScreenEscapeWatcher.WatcherView()
  #else
    let conversation: UIView
    let divider = contentDivider(vertical: true)
    var sheet: InspectorSheet?
    private var compact: Bool { traitCollection.horizontalSizeClass == .compact }
  #endif

  init(content: NativeView, model: WorkspaceInspectorPresentation, in context: NativeViewContext) {
    self.model = model
    self.context = context
    #if os(macOS)
      split = MacInspectorSplit(content: content).makeView(in: context)
    #else
      conversation = content
    #endif
    super.init(frame: .zero)
    #if os(macOS)
      addSubview(split)
      addSubview(split.control.sizing)
      addSubview(escape)
      escape.exit = { [weak self] in self?.maximize(false) }
      attachmentDidChange = { [weak self] attached in
        if !attached { self?.split.control.stopSlide() }
      }
    #else
      addSubview(conversation)
      addSubview(divider)
      registerForTraitChanges([UITraitHorizontalSizeClass.self]) { (view: Self, _) in
        view.refresh()
      }
      attachmentDidChange = { [weak self] _ in self?.refresh() }
    #endif
    show(model, in: context)
  }

  var handlesShortcuts: Bool {
    context.isActiveTabPane && !context.isTabContentHidden && model.hasSession
  }

  func show(_ source: WorkspaceInspectorPresentation, in context: NativeViewContext) {
    model = source
    self.context = context
    observation.bind { [weak self] in
      guard let self else { return false }
      return self.model.isPresented.value && !self.context.isTabContentHidden
    } update: { [weak self] _ in
      self?.refresh()
    }
  }

  private func maximize(_ value: Bool) {
    guard maximized != value else { return }
    maximized = value
    refresh()
  }

  private func refresh() {
    let presented = model.isPresented.value && !context.isTabContentHidden
    if !presented || session != model.state.header.id { maximized = false }
    #if os(macOS)
      let controller = split.control
      controller.main.hiddenTab = model.holdsTabSize && context.isTabContentHidden
      controller.setColumn(
        in: self, visible: presented && !maximized,
        allowsSlide: model.hasSession && !context.isTabContentHidden && !maximized)
      if !presented, let panel, unsafe panel.superview != nil {
        (panel as? InspectorPanelView)?.suspend()
        if controller.outgoingPanel !== panel { panel.removeFromSuperview() }
      }
      let discard = !presented && (!model.hasSession || context.isTabContentHidden)
    #else
      let discard = !presented
    #endif
    if discard || session != model.state.header.id {
      panel?.removeFromSuperview()
      panel = nil
      session = model.state.header.id
    }
    #if os(macOS)
      escape.isActive =
        maximized && handlesShortcuts && model.slots.visibleDocuments?.selected != nil
      if presented {
        let view = updatePanel(in: context)
        let parent: NativeView = maximized ? self : controller.inspector
        if unsafe view.superview !== parent {
          parent.addSubview(view)
          // Reopening or switching sessions can replace the panel without resizing its column.
          parent.needsLayout = true
        }
      }
    #else
      updatePresentation(presented: presented, compact: compact && !maximized)
    #endif
    requestLayout()
  }

  func updatePanel(in context: NativeViewContext) -> NativeView {
    let setting = NativeValue(
      get: { [weak self] in self?.maximized ?? false },
      set: { [weak self] in self?.maximize($0) })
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

  override func arrange(in rect: CGRect) {
    #if os(macOS)
      split.place(in: rect)
      if maximized { panel?.place(in: rect) }
    #else
      let inline = panel != nil && !compact && !maximized
      let frames = PanelColumnLayout.frames(in: rect, presented: inline, rtl: context.isRightToLeft)
      conversation.place(in: frames.content)
      if maximized { panel?.place(in: rect) }
      divider.isHidden = !inline
      if inline {
        let split = frames.panel.divided(
          atDistance: 1, from: context.isRightToLeft ? .maxXEdge : .minXEdge)
        divider.place(in: split.slice)
        panel?.place(in: split.remainder)
      }
    #endif
  }

  #if os(macOS)
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
      if handlesShortcuts {
        let flags = event.modifierFlags.intersection([.command, .option, .shift, .control])
        let key = event.charactersIgnoringModifiers?.lowercased()
        if let panel = model.shortcuts.first(where: {
          $0.1.modifiers == flags && $0.1.key.input == key
        }) {
          model.select(panel.0)
          return true
        }
      }
      return super.performKeyEquivalent(with: event)
    }
  #else
    override var keyCommands: [UIKeyCommand] {
      guard handlesShortcuts else { return super.keyCommands ?? [] }
      return model.shortcuts.map { panel, shortcut in
        shortcut.command(panel.title, action: #selector(showPanel(_:)))
      }
    }

    @objc private func showPanel(_ command: UIKeyCommand) {
      guard handlesShortcuts,
        let panel = model.shortcuts.first(where: {
          $0.1.key.input == command.input && $0.1.modifiers == command.modifierFlags
        })
      else { return }
      model.select(panel.0)
    }
  #endif
}

// MARK: - InspectorColumnRelay

/// A collapse or expansion can finish after a session switch. Report it only to the
/// current panel and ignore late notifications from an earlier hand-off.
@MainActor
@Observable
final class InspectorColumnRelay {
  /// The binding of the column's latest update.
  @ObservationIgnored private var handed: NativeValue<Bool>?
  /// What that binding handed out.
  @ObservationIgnored private var handedValue = false
  /// The column has reported what it was handed last, or was made with it.
  @ObservationIgnored private var isSettled = true
  /// Reflect the previous position for one update before restoring the requested one.
  private var isShowingLeftover = false
  /// Whether that hand-off left the column shown.
  @ObservationIgnored private var leftoverShown = false
  /// Ends the leftover's update.
  @ObservationIgnored private var restore: Task<Void, Never>?

  /// Notes what the column is handed in this update.
  func hand(_ binding: NativeValue<Bool>) {
    let value = binding.wrappedValue
    if handed != nil, value != handedValue { isSettled = false }
    handed = binding
    handedValue = value
    if isShowingLeftover, restore == nil {
      restore = Task { @MainActor [weak self] in
        self?.isShowingLeftover = false
        self?.restore = nil
      }
    }
  }

  /// Whether the column shows.
  var isPresented: Bool {
    get { isShowingLeftover ? leftoverShown : handed?.wrappedValue ?? false }
    set { report(newValue) }
  }

  /// Records the column's reported visibility, ignoring stale reports until settled.
  func report(_ isShown: Bool) {
    if isShown == handedValue {
      isSettled = true
    } else if isSettled {
      // The column shows this already: handing it back is no change to wait on.
      handedValue = isShown
      handed?.wrappedValue = isShown
    } else {
      leftoverShown = isShown
      isShowingLeftover = true
    }
  }
}

// MARK: - InspectorTabLabels

/// The right panel's tabs and their labels with counts ("Changes (3)", "Agents (1/2)"), shared by
/// the panel's tab bar and the compact header menu that lists each tab.
struct InspectorTabLabels {
  let state: ConversationViewState
  let slots: WorkspaceSlots

  /// The tabs the panel shows, in order.
  var tabs: [InspectorTab] { InspectorTab.shown(slots) }

  /// The tab's title with its count, when it has one.
  func label(for tab: InspectorTab) -> String {
    let count: Int
    switch tab {
    case .changes:
      count = state.sections.reduce(into: 0) { total, section in
        if section.id.hasPrefix("files-") { total += section.details.count }
      }
    case .pullRequests:
      count = pullRequestCount
    case .agents:
      guard let group = SubagentGroup(state: state) else { return tab.title }
      let working = group.children.count { $0.status == .working }
      return "\(tab.title) (\(working)/\(group.children.count))"
    default: return tab.title
    }
    return count > 0 ? "\(tab.title) (\(count))" : tab.title
  }

  private var pullRequestCount: Int {
    if case .loaded(let pullRequests, _) = slots.pullRequests { return pullRequests.count }
    return slots.pullRequests == nil ? state.pullRequests.count : 0
  }
}

// MARK: - InspectorPresentation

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
    contentIcon(symbol, size: 34),
    contentLabel(title, font: context.font(.headline)))
}

func inspectorBadge(
  _ title: String, symbol: String? = nil, tint: ThemeColor = .secondary,
  in context: NativeViewContext
) -> NativeView {
  let ink = tint.resolve(in: context)
  let row = NativeStack(
    .horizontal, spacing: Theme.Spacing.extraSmall,
    insets: .init(horizontal: 7, vertical: 3))
  row.backdrop = ThemeBackdrop(.card(tint: tint.opacity(0.12)), in: context, radius: 12)
  if let symbol { row.append(contentIcon(symbol, size: 12, color: ink)) }
  row.append(contentLabel(title, font: context.font(.caption1), color: ink, lines: 1), share: 1)
  row.describeContent(title)
  row.explain(title)
  return row
}

#if os(iOS)
  // MARK: - MobileInspectorSheet

  extension InspectorChrome {
    /// Reparent the panel only. The conversation, editor and transcript stay in the same viewport.
    func updatePresentation(presented: Bool, compact: Bool) {
      guard presented, window != nil else {
        closeSheet()
        return
      }
      guard compact else {
        closeSheet()
        let view = updatePanel(in: context)
        if view.superview !== self { addSubview(view) }
        return
      }
      var environment = context
      environment.showsInspectorSheetClose = context.hasDeviceHinge
      environment.dismiss = { [weak self] in self?.model.isPresented.value = false }
      let view = updatePanel(in: environment)
      if let sheet {
        sheet.panel.content = view
        return
      }
      guard let presenter = containingController ?? window?.rootViewController,
        presenter.presentedViewController == nil, !presenter.isBeingDismissed
      else { return }
      let sheet = InspectorSheet()
      self.sheet = sheet
      sheet.modalPresentationStyle = .pageSheet
      sheet.sheetPresentationController?.detents = [.medium(), .large()]
      sheet.sheetPresentationController?.prefersGrabberVisible = true
      sheet.presentationController?.delegate = sheet
      sheet.panel.content = view
      sheet.didDismiss = { [weak self, weak sheet] in
        guard let self, self.sheet === sheet else { return }
        self.sheet = nil
        self.model.isPresented.value = false
      }
      presenter.present(sheet, animated: !context.accessibilityReduceMotion)
    }

    private func closeSheet() {
      guard let sheet else { return }
      self.sheet = nil
      sheet.didDismiss = nil
      sheet.panel.content = nil
      sheet.dismiss(animated: false)
    }
  }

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
#endif
