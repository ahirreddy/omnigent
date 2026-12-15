public import OmnigentPlatform

#if os(macOS)
  public import AppKit
#else
  public import UIKit
#endif

/// The Canvas (the web's `/canvas`): every top-level session as a card on a board, one board per
/// project plus Main. Cards can be dragged and snap to the grid; the board pans, zooms and fits
/// itself to its cards until the user zooms by hand. A card's session opens beside the board
/// where there is room, as the web's split; "+" after the tabs makes a project.
public struct CanvasView {
  let state: CanvasViewState
  let actions: CanvasActions
  let quickView: ((String) -> NativeView)?
  let projectActions: SidebarActions?
  /// Creates the page.
  /// - Parameters:
  ///   - state: The boards and cards.
  ///   - actions: What the page does.
  ///   - quickView: A session's chat, beside the board when `state.quickViewID` names one.
  ///   - projectActions: New project, from the "+" after the tabs; `nil` hides it.
  public init(
    state: CanvasViewState, actions: CanvasActions, quickView: ((String) -> NativeView)? = nil,
    projectActions: SidebarActions? = nil
  ) {
    self.state = state
    self.actions = actions
    self.quickView = quickView
    self.projectActions = projectActions
  }

  /// Creates the native board, including the optional session panel.
  public func makeView(in context: NativeViewContext = .init()) -> NativeView {
    let page = CanvasPane(frame: .zero)
    update(page, in: context)
    return page
  }

  /// Applies a session update without recreating the user's view of each board.
  public func update(_ view: NativeView, in context: NativeViewContext) {
    (view as? CanvasPane)?.show(self, in: context)
  }
}

private final class CanvasPane: NativeLayoutView {
  private let header = NativeSlot()
  private let tabs = NativeStack(
    .horizontal, spacing: Theme.Spacing.extraSmall,
    insets: .init(horizontal: Theme.Spacing.gutter, vertical: Theme.Spacing.small),
    alignment: .center)
  private let failure = NativeSlot()
  private let board = NativeSlot()
  private let main = NativeStack()
  private let panel = ProjectBoardQuickView()
  private var width = UserDefaults.standard.double(forKey: ProjectBoardQuickView.widthKey)
  private var panelID: String?
  private var awaitedProject: String?
  private var previous: CanvasViewState?
  private var hasProjectButton = false
  private var context = NativeViewContext()
  private var model: CanvasView?

  override init(frame: CGRect) {
    super.init(frame: frame)
    let strip = NativeScrollPane(content: tabs, axis: .horizontal)
    strip.describeContent("Canvases")
    main.append(header)
    main.append(strip)
    main.append(failure)
    main.append(contentDivider())
    main.append(board, share: 1)
    addSubview(main)
    addSubview(panel)
    if width < ProjectBoardQuickView.minimum { width = 460 }
    panel.resize = { [weak self] delta in
      guard let self else { return }
      let changed = self.width + (self.context.isRightToLeft ? delta : -delta)
      self.width = max(ProjectBoardQuickView.minimum, min(changed, self.bounds.width - 120))
      UserDefaults.standard.set(self.width, forKey: ProjectBoardQuickView.widthKey)
      self.requestLayout()
    }
  }

  func show(_ input: CanvasView, in context: NativeViewContext) {
    let styleChanged =
      self.context.isDark != context.isDark
      || self.context.dynamicTypeSize != context.dynamicTypeSize
      || self.context.isEnabled != context.isEnabled
    self.context = context
    model = input
    let state = input.state
    if previous == nil || styleChanged {
      main.backdrop = ThemeBackdrop(.canvas, in: context)
    }
    if styleChanged || previous?.cards.count != state.cards.count
      || previous?.isRefreshing != state.isRefreshing
    {
      header.content = makeHeader(state)
    }
    let canCreate = input.projectActions?.createProject != nil
    let changed = previous?.boards != state.boards
    if changed || styleChanged || previous?.activeBoard != state.activeBoard
      || hasProjectButton != canCreate
    {
      hasProjectButton = canCreate
      refreshTabs(state)
    }
    if styleChanged || previous?.refreshError != state.refreshError {
      failure.content = state.refreshError.map { message in
        let warning = contentCaption(
          "Refresh failed: \(message)", symbol: "exclamationmark.triangle",
          in: context)
        return NativeStack(
          insets: .init(
            leading: Theme.Spacing.gutter,
            bottom: Theme.Spacing.small, trailing: Theme.Spacing.gutter),
          views: [warning]
        ).named("canvas-refresh-error")
      }
    }
    refreshBoard(input)
    refreshPanel(input)
    previous = state
    requestLayout()
    if changed, let name = awaitedProject, let board = state.boards.last(where: { $0.name == name })
    {
      awaitedProject = nil
      input.actions.selectBoard?(board.id)
    }
  }

  override func arrange(in rect: CGRect) {
    let side = min(width, max(0, rect.width - 120))
    let split = rect.divided(
      atDistance: panel.isHidden ? 0 : side,
      from: context.isRightToLeft ? .minXEdge : .maxXEdge)
    if !panel.isHidden { panel.place(in: split.slice) }
    main.place(in: split.remainder)
  }

  private func makeHeader(_ state: CanvasViewState) -> NativeView {
    let title = contentLabel("Canvas", font: context.font(.title2, weight: .semibold))
    #if os(macOS)
      title.setAccessibilityRole(.init(rawValue: "AXHeading"))
    #else
      title.accessibilityTraits.insert(.header)
    #endif
    let count = state.cards.count == 1 ? "1 session" : "\(state.cards.count) sessions"
    let row = NativeStack(.horizontal, spacing: Theme.Spacing.small, alignment: .center)
    row.append(
      contentLabel(count, font: context.font(.callout), color: .secondaryText).named("canvas-count")
    )
    if state.isRefreshing {
      let spinner = inspectorSpinner(compact: true)
      spinner.describeContent("Loading sessions")
      row.append(spinner)
    }
    return NativeStack(
      spacing: Theme.Spacing.tiny,
      insets: .init(
        top: Theme.Spacing.small,
        leading: Theme.Spacing.gutter, trailing: Theme.Spacing.gutter), views: [title, row])
  }

  private func refreshTabs(_ state: CanvasViewState) {
    tabs.reset()
    for item in state.boards {
      let selected = item.id == state.activeBoard
      let text = [item.icon, item.name].compactMap { $0 }.joined(separator: " ")
      let label = contentLabel(
        text, font: context.font(.body), color: selected ? .primaryText : .secondaryText,
        lines: 1)
      let tab = NativeStack(
        insets: .init(horizontal: Theme.Spacing.medium, vertical: Theme.Spacing.tiny),
        views: [label])
      if selected {
        tab.backdrop = ThemeBackdrop(
          .card(tint: Theme.selection), in: context, radius: Theme.Radius.small)
      }
      let button = PressableContent(tab, label: item.name, in: context) { [weak self] in
        self?.model?.actions.selectBoard?(item.id)
      }
      button.button.explain(item.name)
      button.button.identify("canvas-board-\(item.id)")
      #if os(macOS)
        button.button.setAccessibilitySelected(selected)
        button.button.state = selected ? .on : .off
      #else
        button.button.isSelected = selected
      #endif
      tabs.append(button, fixed: min(200, button.contentSizeThatFits().width))
    }
    if hasProjectButton {
      tabs.append(
        ContentAction(
          "New project", symbol: "plus", iconOnly: true,
          in: context
        ) { [weak self] in self?.makeProject() }.named("canvas-new-project"))
    }
  }

  private func makeProject() {
    guard var actions = model?.projectActions, let create = actions.createProject else { return }
    actions.createProject = { [weak self] name, icon, session in
      self?.awaitedProject = name
      create(name, icon, session)
    }
    let dialogs = ProjectDialogs(
      prompt: .local(.create(moving: nil)), name: .local(""),
      confirmingDelete: .local(nil), actions: actions)
    var anchor = context
    anchor.presentationAnchor = self
    dialogs.present(in: anchor)
  }

  private func refreshBoard(_ input: CanvasView) {
    if let error = input.state.loadError {
      let message = NativeStack(
        spacing: Theme.Spacing.medium, insets: .init(Theme.Spacing.large),
        alignment: .center)
      message.append(contentIcon("exclamationmark.triangle", size: 36))
      message.append(context.formHeading("Canvas could not load"))
      message.append(contentLabel(error, font: context.font(.body), color: .secondaryText))
      if let retry = input.actions.retry {
        message.append(ContentAction("Retry", in: context, action: retry))
      }
      board.content = NativeScrollPane(content: message, centersShortContent: true).named(
        "canvas-load-error")
    } else if input.state.isLoading {
      let spinner = inspectorSpinner()
      spinner.describeContent("Loading Canvas")
      board.content = inspectorCentered(spinner)
    } else {
      let surface = board.content as? CanvasBoardSurface ?? CanvasBoardSurface(frame: .zero)
      surface.show(input.state, actions: input.actions, in: context)
      if board.content !== surface { board.content = surface }
    }
  }

  private func refreshPanel(_ input: CanvasView) {
    let id =
      input.actions.quickView == nil || input.quickView == nil ? nil : input.state.quickViewID
    if panelID != id {
      panelID = id
      panel.content.content = id.flatMap { input.quickView?($0) }
    }
    panel.isHidden = id == nil
    if let id {
      panel.show(
        title: input.state.cards.first { $0.id == id }?.title ?? "Session", in: context,
        open: { input.actions.open?(id) }, close: { input.actions.quickView?(nil) })
    }
  }
}
