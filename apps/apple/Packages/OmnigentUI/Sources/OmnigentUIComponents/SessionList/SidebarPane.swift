import OmnigentAuthUI
import OmnigentPlatform
import OmnigentWorkspaceUI

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

/// Observe sidebar-level inputs only. Live status and draft changes are read by their cells.
private struct SidebarInputs: Equatable {
  let selection: SidebarDestination?
  let search: String
  let bulk: SidebarBulkSelection
  let editing: String?
  let pages: [String: Int]
  let held: [String: Int]
  let searchCollapsed: Set<String>
  let projects: String
  let collapsed: String
  let harnessIcon: HarnessIconStyle
  let boardsEnabled: Bool
  let pins: SidebarGadgets.Snapshot
  let platform: SidebarPane.PlatformInputs

  init(_ sidebar: SidebarView) {
    let memory = sidebar.memory
    selection = sidebar.selection
    search = sidebar.searchText
    bulk = memory.bulk
    editing = memory.inlineEdit.session?.id
    pages = memory.shownInProject
    held = memory.behavior.heldOrder
    searchCollapsed = memory.behavior.searchCollapsed
    projects = memory.expandedProjectIDs.value
    collapsed = memory.collapsedSections.value
    harnessIcon = memory.harnessIcon.value
    boardsEnabled = memory.boardsEnabled.value
    pins = memory.pins
    platform = SidebarPane.PlatformInputs(sidebar)
  }
}

final class SidebarPane: NativeLayoutView {
  private let observation = NativeObservation()
  private let stack = NativeStack()
  private let header = NativeSlot(frame: .zero)
  private let headerArea = NativeStack()
  private let search = NativeSlot(frame: .zero)
  private let list = NativeSlot(frame: .zero)
  private let selection = NativeSlot(frame: .zero)
  private let undo = NativeSlot(frame: .zero)
  private let notice = NativeSlot(frame: .zero)
  private let footer = NativeSlot(frame: .zero)
  var titlebarInset: CGFloat = 0 {
    didSet { if titlebarInset != oldValue { requestLayout() } }
  }
  private let backdrop = ThemeBackdrop(.sidebar, in: .init())
  private let forms = ProjectFormPresenter()
  private let relay = SearchTextRelay(.constant(""))
  private var context = NativeViewContext()
  private var current: SidebarView?
  private var wasSearching = false
  private var lastExpansion: String?
  private var shelf: OpenGadgetsAction.ShelfID?
  private var load: Task<Void, Never>?

  override init(frame: CGRect) {
    super.init(frame: frame)
    addSubview(backdrop)
    addSubview(stack)
    headerArea.append(header)
    stack.append(headerArea)
    configurePlatformSearch()
    stack.append(list, share: 1)
    for slot in [selection, undo, notice, footer] { stack.append(slot) }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  isolated deinit { load?.cancel() }

  func apply(_ source: SidebarView, in environment: NativeViewContext) {
    let previous = current
    var next = source
    if let previous, previous.memory.account == next.memory.account,
      previous.memory.store === environment.settingsDefaults
    {
      next.memory = previous.memory
      if previous.state.display.show != next.state.display.show { next.memory.bulk.end() }
      next.expandNewPins(from: previous.livePins, to: next.livePins)
    } else {
      previous?.memory.dialogs.present = {}
      next.memory = SidebarMemory(
        account: source.state.disclosureAccount, store: environment.settingsDefaults)
      lastExpansion = nil
      shelf = nil
      load?.cancel()
    }
    if !context.windowIsActive, environment.windowIsActive { environment.openGadgets?.refresh() }
    context = environment
    context.presentationAnchor = self
    next.openCommandPalette = environment.openCommandPalette
    next.openGadgets = environment.openGadgets
    current = next
    next.memory.dialogs.present = { [weak self] in
      guard let self else { return }
      self.current?.presentDialogs(in: self.context, presenter: self.forms)
    }
    context.pagePaletteActions(on: self) { [weak self] in
      self?.current?.paletteControls.sidebarCommands ?? []
    }
    refreshGadgets(next)
    forms.update(next.state.projectRunChoices)
    updateChrome(next)
    observation.bind {
      SidebarInputs(next)
    } update: { [weak self] inputs in
      self?.refresh(next, inputs: inputs)
    }
  }

  private func refreshGadgets(_ next: SidebarView) {
    guard shelf != next.openGadgets?.shelfID else { return }
    shelf = next.openGadgets?.shelfID
    load?.cancel()
    let memory = next.memory
    guard let action = next.openGadgets else {
      memory.pins = .init()
      return
    }
    load = Task { [weak memory, snapshot = memory.pins] in
      let updated = await snapshot.refreshed(using: action)
      if !Task.isCancelled, memory?.pins != updated { memory?.pins = updated }
    }
  }

  private func updateChrome(_ sidebar: SidebarView) {
    backdrop.isHidden = context.isSidebarPeek
    backdrop.configure(.sidebar, in: context)
    relay.latest = sidebar.$searchText
    if let account = sidebar.state.account {
      let view = (footer.content as? SidebarAccountFooter) ?? SidebarAccountFooter(frame: .zero)
      footer.content = view
      view.show(
        AccountChip(account: account, style: .sidebarFooter, signOut: sidebar.actions.signOut),
        in: context)
    } else {
      footer.content = nil
    }
    let actions = sidebar.actions
    undo.show(sidebar.state.undo.map { UndoBar(banner: $0, actions: actions).bar }, in: context)
    notice.show(sidebar.bottomBars.notice, in: context)
  }

  private func refresh(_ sidebar: SidebarView, inputs: SidebarInputs) {
    let searching = !inputs.search.isEmpty
    if searching, !wasSearching { sidebar.memory.behavior.searchCollapsed = [] }
    wasSearching = searching
    if inputs.projects != lastExpansion {
      lastExpansion = inputs.projects
      sidebar.actions.setOpenProjects?(sidebar.expandedProjects)
    }
    let standard = SidebarHeader(state: sidebar.state, actions: sidebar.actions)
    refreshPlatformContent(sidebar, inputs: inputs, standard: standard)
    selection.show(sidebar.bottomBars.selection?.bar, in: context)
    context.pagePaletteActions(on: selection) { [weak self] in
      self?.current?.bottomBars.selection?.paletteActions ?? []
    }
    stack.invalidateMeasurement()
  }

  #if os(macOS)
    fileprivate struct PlatformInputs: Equatable {
      let quickActions: Bool
      init(_ sidebar: SidebarView) { quickActions = sidebar.memory.quickActions.value }
    }

    private func configurePlatformSearch() {
      let searchArea = NativeStack(
        insets: .init(
          leading: Theme.Spacing.medium, bottom: Theme.Spacing.small,
          trailing: Theme.Spacing.medium), views: [search])
      stack.append(searchArea)
      addTrackingArea(
        NSTrackingArea(
          rect: .zero,
          options: [.activeInKeyWindow, .inVisibleRect, .mouseEnteredAndExited],
          owner: self, userInfo: nil))
    }

    private func refreshPlatformContent(
      _ sidebar: SidebarView, inputs: SidebarInputs, standard: SidebarHeader
    ) {
      headerArea.insets = standard.insets
      header.mount(standard, in: context)
      search.mount(SidebarSearchBox(text: relay.binding), in: context)
      list.mount(sidebar.table, in: context)
    }

    // Carry the sidebar material through the window controls without covering the header.
    override func arrange(in rect: CGRect) {
      backdrop.place(in: rect)
      stack.place(in: ContentInsets(top: titlebarInset).inset(rect, rtl: isLayoutRightToLeft))
    }

    override func mouseEntered(with event: NSEvent) { pointer(inside: true) }
    override func mouseExited(with event: NSEvent) { pointer(inside: false) }

    private func pointer(inside: Bool) {
      guard let current else { return }
      current.memory.behavior.pointer(inside: inside, sessions: current.state.list.sessions)
    }
  #else
    fileprivate struct PlatformInputs: Equatable {
      let section: PhoneSidebarSection?
      init(_ sidebar: SidebarView) { section = sidebar.phoneSection?.value }
    }

    private func configurePlatformSearch() {
      stack.append(search)
    }

    override func arrange(in rect: CGRect) {
      backdrop.place(in: rect)
      stack.place(in: rect.inset(by: safeAreaInsets))
    }

    override func safeAreaInsetsDidChange() {
      super.safeAreaInsetsDidChange()
      setNeedsLayout()
    }

    private func refreshPlatformContent(
      _ sidebar: SidebarView, inputs: SidebarInputs, standard: SidebarHeader
    ) {
      if let section = sidebar.phoneSection {
        headerArea.insets = .init(top: 12, bottom: 8, trailing: 20)
        header.mount(sidebar.phoneHeader(section: section), in: context)
      } else {
        headerArea.insets = standard.insets
        header.mount(standard, in: context)
      }
      if sidebar.openCommandPalette == nil, inputs.platform.section != .projects {
        search.mount(MobileSidebarSearchBar(text: inputs.search, relay: relay), in: context)
      } else {
        search.content = nil
      }
      switch inputs.platform.section {
      case .home:
        if let section = sidebar.phoneSection {
          list.mount(MobileSidebarHome(sidebar: sidebar, section: section), in: context)
        }
      case .projects:
        list.mount(MobileProjectDirectory(sidebar: sidebar), in: context)
      case .allSessions, nil:
        list.mount(sidebar.mobileSessionList, in: context)
      }
    }
  #endif
}

extension NativeSlot {
  func mount<Model: NativeControlConfiguration>(_ model: Model, in context: NativeViewContext) {
    if let existing = content as? BoundControl<Model> {
      existing.apply(model, in: context)
    } else {
      content = model.makeView(in: context)
    }
  }

  fileprivate func show(_ bar: SidebarNativeBar?, in context: NativeViewContext) {
    if let bar, let existing = content as? SidebarBarView {
      existing.show(bar, in: context)
    } else {
      content = bar?.makeView(in: context)
    }
  }
}

private final class SidebarAccountFooter: NativeLayoutView {
  private let divider = contentDivider()
  private let padding = ContentInsets(
    horizontal: Theme.Spacing.small, vertical: Theme.Spacing.extraSmall)
  private var chip: AuthView?

  func show(_ model: AccountChip, in context: NativeViewContext) {
    var options = AuthViewOptions()
    options.isEnabled = context.isEnabled
    options.direction = context.isRightToLeft ? .rightToLeft : .leftToRight
    options.locale = context.locale
    options.openURL = context.openURL
    if let chip {
      chip.options = options
      model.update(chip)
    } else {
      let view = model.makeView(options: options)
      chip = view
      addSubview(divider)
      addSubview(view)
    }
    invalidateMeasurement()
  }

  override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    let size =
      chip?.sizeThatFits(width: limit.width.map { max(0, $0 - padding.horizontal) }) ?? .zero
    return CGSize(
      width: limit.width ?? size.width + padding.horizontal,
      height: size.height + padding.vertical + 1)
  }

  override func arrange(in rect: CGRect) {
    let (rule, body) = rect.divided(atDistance: 1, from: .minYEdge)
    divider.place(in: rule)
    chip?.place(in: padding.inset(body, rtl: isLayoutRightToLeft))
  }
}
