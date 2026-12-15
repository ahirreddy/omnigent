import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

/// Owns the board's transient state. Descendants resolve every action against the current model.
final class ProjectBoardPane: NativeLayoutView {
  private(set) var model: ProjectBoardView
  private(set) var context: NativeViewContext
  let prompts = SessionDialogState()
  let dragging = NativeValue<String?>.local(nil)
  let targeted = NativeValue<ProjectBoardLane?>.local(nil)
  let lanes = ProjectBoardLanes()
  private let backdrop = ThemeBackdrop(.canvas, in: .init())
  private let header = ProjectBoardHeader()
  private let overlay = NativeSlot(frame: .zero)
  private let panel = ProjectBoardQuickView()
  private let status = NativeSlot(frame: .zero)
  private let more = ContentAction("Load More Sessions", in: .init()) {}
  private var panelID: String?
  private var focusedID: String?
  private var width = UserDefaults.standard.double(forKey: ProjectBoardQuickView.widthKey)

  var state: ProjectBoardViewState { model.state }
  var actions: ProjectBoardActions { model.actions }

  var isPaged: Bool {
    #if os(macOS)
      false
    #else
      traitCollection.horizontalSizeClass == .compact
    #endif
  }

  init(_ source: ProjectBoardView, in environment: NativeViewContext) {
    model = source
    context = environment
    super.init(frame: .zero)
    if width < ProjectBoardQuickView.minimum { width = 460 }
    addSubview(backdrop)
    addSubview(header)
    addSubview(lanes)
    addSubview(more)
    addSubview(overlay)
    addSubview(panel)
    addSubview(status)
    identify("project-board")
    more.identify("project-board-load-more")
    overlay.identify("project-board-composer")
    more.invoke = { [weak self] in self?.actions.loadMore?() }
    prompts.present = { [weak self] in
      guard let self else { return }
      self.prompts.show(
        in: self.context, rowInfo: self.model.rowInfo,
        sessions: self.actions.sessions, projects: self.model.projectActions)
    }
    panel.resize = { [weak self] delta in self?.resizePanel(delta) }
    #if os(iOS)
      registerForTraitChanges(
        [UITraitHorizontalSizeClass.self]
      ) { (view: Self, _: UITraitCollection) in
        view.updateContent()
      }
    #endif
    show(source, in: environment)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  func show(_ source: ProjectBoardView, in environment: NativeViewContext) {
    if model.state.project.id != source.state.project.id {
      overlay.content = nil
      panelID = nil
      focusedID = nil
      lanes.reset()
      finishDrag()
    }
    model = source
    context = environment
    context.presentationAnchor = self
    backdrop.configure(.canvas, in: context)
    context.pagePaletteActions(on: self) { [weak self] in self?.commands ?? [] }
    updateContent()
  }

  private var commands: [PagePaletteAction] {
    ProjectMenu.managementActions(
      for: state.project, actions: model.projectActions,
      start: state.isComposerShown ? nil : actions.toggleComposer,
      rename: { [weak self] in self?.rename() },
      confirmDelete: { [weak self] in self?.delete() })
  }

  func rename() {
    prompts.projectName = state.project.name
    prompts.projectPrompt = .rename(state.project)
  }

  func delete() { prompts.confirmingProjectDelete = state.project }

  private func updateContent() {
    header.show(self)
    let loaded = state.phase == .loaded
    if loaded {
      status.content = nil
      lanes.show(self)
    } else {
      lanes.reset()
      status.content = placeholder()
    }
    status.isHidden = loaded
    lanes.isHidden = !loaded
    more.isHidden = !loaded || !state.hasMore || actions.loadMore == nil
    more.isEnabled = context.isEnabled && !state.isLoadingMore
    let label = state.isLoadingMore ? "Loading…" : "Load More Sessions"
    #if os(macOS)
      more.title = label
      more.setAccessibilityLabel(label)
    #else
      more.configuration?.title = label
      more.accessibilityLabel = label
    #endif
    updatePanels(loaded: loaded)
    invalidateMeasurement()
  }

  private func updatePanels(loaded: Bool) {
    if loaded && !isPaged && state.isComposerShown {
      if overlay.content == nil {
        let box = NativeStack(insets: .init(Theme.Spacing.small), views: [model.composer()])
        box.backdrop = ThemeBackdrop(.glass(), in: context, radius: Theme.Radius.composer + 8)
        overlay.content = box
      }
    } else {
      overlay.content = nil
    }
    overlay.isHidden = overlay.content == nil
    let desired = loaded && !isPaged && actions.quickView != nil ? state.quickViewID : nil
    if panelID != desired {
      panelID = desired
      panel.content.content = desired.map(model.quickView)
    }
    panel.isHidden = desired == nil
    if let desired { panel.show(desired, board: self) }
  }

  private func placeholder() -> NativeView {
    guard case .failed(let error) = state.phase else {
      return LoadingCaptionView(title: "Loading sessions…").named("project-board-loading")
    }
    let items = NativeStack(
      spacing: Theme.Spacing.medium, insets: .init(Theme.Spacing.large),
      alignment: .center)
    items.append(contentIcon("exclamationmark.triangle", size: 36))
    items.append(contentLabel("Couldn’t Load Sessions", font: context.font(.headline)))
    items.append(
      contentLabel(
        "Couldn’t load this project’s sessions.\n\(error)",
        font: context.font(.body), color: .secondaryText))
    if let retry = actions.retry {
      items.append(
        ContentAction("Try Again", in: context, action: retry).named("project-board-retry"))
    }
    return NativeScrollPane(content: items, centersShortContent: true)
  }

  private func resizePanel(_ delta: CGFloat) {
    let change = context.isRightToLeft ? delta : -delta
    width = max(ProjectBoardQuickView.minimum, min(width + change, bounds.width - 120))
    UserDefaults.standard.set(width, forKey: ProjectBoardQuickView.widthKey)
    requestLayout()
  }

  override func arrange(in rect: CGRect) {
    backdrop.place(in: rect)
    let height = header.contentSizeThatFits(width: rect.width).height
    let (heading, body) = rect.divided(atDistance: height, from: .minYEdge)
    header.place(in: heading)
    status.place(in: body)
    guard !lanes.isHidden else { return }
    let side = min(width, max(0, body.width - 120))
    let (peek, board) = body.divided(
      atDistance: panel.isHidden ? 0 : side,
      from: context.isRightToLeft ? .minXEdge : .maxXEdge)
    if !panel.isHidden { panel.place(in: peek) }
    let size = more.contentSizeThatFits()
    let (footer, main) = board.divided(
      atDistance: more.isHidden ? 0 : size.height + Theme.Spacing.large,
      from: .maxYEdge)
    more.place(
      in: CGRect(
        x: footer.midX - min(footer.width, size.width) / 2, y: footer.minY,
        width: min(footer.width, size.width), height: size.height))
    lanes.place(in: main)
    guard overlay.content != nil else { return }
    let available = ContentInsets(
      horizontal: Theme.Spacing.large, vertical: Theme.Spacing.extraLarge
    )
    .inset(board, rtl: false)
    let panelWidth = min(available.width, NewSessionPage.composerWidth)
    let panelHeight = min(available.height, overlay.contentSizeThatFits(width: panelWidth).height)
    overlay.place(
      in: CGRect(
        x: available.midX - panelWidth / 2, y: available.maxY - panelHeight,
        width: panelWidth, height: panelHeight))
  }
}

extension ProjectBoardPane {
  func target(_ lane: ProjectBoardLane) -> ProjectBoardLaneDrop {
    ProjectBoardLaneDrop(
      lane: lane, state: state, actions: actions,
      dragging: dragging, targeted: targeted)
  }

  func drag(_ id: String?) {
    if dragging.value == id { return }
    dragging.value = id
    lanes.refreshHighlights()
  }

  func highlight(_ lane: ProjectBoardLane?) {
    if targeted.value == lane { return }
    targeted.value = lane
    lanes.refreshHighlights()
  }

  func finishDrag() {
    dragging.value = nil
    targeted.value = nil
    lanes.refreshHighlights()
  }

  func moveFocus(to id: String) {
    focusedID = id
    lanes.focus(id)
  }

  func perform(_ key: ShortcutKey) -> Bool {
    if key == .escape {
      if panelID != nil {
        actions.quickView?(nil)
        return true
      }
      if overlay.content != nil {
        actions.toggleComposer?()
        return true
      }
    }
    if let direction = ProjectBoardFocus.Direction(key),
      let id = ProjectBoardFocus.next(from: focusedID, direction, in: state.columns)
    {
      moveFocus(to: id)
      return true
    }
    guard let focusedID, state.card(focusedID) != nil else { return false }
    if key == .return {
      actions.open(focusedID)
      return true
    }
    if key == .space, !isPaged, let quickView = actions.quickView {
      quickView(state.quickViewID == focusedID ? nil : focusedID)
      return true
    }
    return false
  }

  #if os(macOS)
    override var acceptsFirstResponder: Bool { true }
    override func keyDown(with event: NSEvent) {
      if let character = event.charactersIgnoringModifiers?.first,
        perform(ShortcutKey(character))
      {
        return
      }
      super.keyDown(with: event)
    }
    override func cancelOperation(_ sender: Any?) {
      if !perform(.escape) { super.cancelOperation(sender) }
    }
  #else
    override var canBecomeFirstResponder: Bool { true }
    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
      if let code = presses.first?.key?.keyCode {
        let keys: [UIKeyboardHIDUsage: ShortcutKey] = [
          .keyboardUpArrow: .upArrow, .keyboardDownArrow: .downArrow,
          .keyboardLeftArrow: .leftArrow, .keyboardRightArrow: .rightArrow,
          .keyboardReturnOrEnter: .return, .keyboardSpacebar: .space, .keyboardEscape: .escape,
        ]
        if let key = keys[code], perform(key) { return }
      }
      super.pressesBegan(presses, with: event)
    }
  #endif
}
