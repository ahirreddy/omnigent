import OmnigentCoreFFI
public import OmnigentPlatform
import OmnigentWorkspaceUI

#if os(macOS)
  public import AppKit
#else
  public import UIKit
#endif

/// Every file's diff in one scroll beside a resizable tree, or the commit history.
public struct PullRequestChangesView {
  let state: PullRequestChangesState
  let actions: PullRequestChangesActions

  /// Creates the pull request changes tab.
  public init(state: PullRequestChangesState, actions: PullRequestChangesActions) {
    (self.state, self.actions) = (state, actions)
  }

  var showsCommits: Bool { if case .commits = state.body { true } else { false } }
  var showsToolbar: Bool {
    state.showsFileControls || state.offersCommits || state.isLoadingThreads
      || state.canNavigateThreads
  }

  /// Builds the native changes tab view.
  public func makeView(in context: NativeViewContext = .init()) -> NativeView {
    let view = RequestChangesContent()
    update(view, in: context)
    return view
  }

  /// Refreshes the mounted tree, diff, search fields and commit selection.
  public func update(_ view: NativeView, in context: NativeViewContext) {
    (view as? RequestChangesContent)?.show(self, in: context)
  }
}

private final class RequestChangesContent: NativeLayoutView {
  private enum SidebarChoice {
    case automatic
    case shown
    case hidden
  }
  private var input: PullRequestChangesView?
  private var context = NativeViewContext()
  private var sidebarChoice = SidebarChoice.automatic
  private let width = NativeValue<CGFloat>.local(192)
  private var inlineFilterOpen = false
  private let findFocused = NativeValue<Bool>.local(false)
  private let notices = NativeSlot()
  private let bar = PullRequestChangesToolbar()
  private let inline = NativeSlot()
  private let filter = NativeSlot()
  private let commit = NativeSlot()
  private let tree = NativeSlot()
  private let divider = contentDivider(vertical: true)
  private let document = NativeSlot()
  private var showingDiff = false
  private let failure = NativeSlot()

  override init(frame: CGRect) {
    super.init(frame: frame)
    identify("pr-changes")
    inline.content = NativeStack(views: [filter, contentDivider()])
    let row = NativeStack(.horizontal, views: [tree, divider])
    row.append(document, share: 1)
    let column = NativeStack(views: [notices, bar, inline, commit])
    column.append(row, share: 1)
    column.append(failure)
    addSubview(column)
    onHorizontalSizeClassChange { [weak self] in
      guard let self, self.sidebarChoice == .automatic, let input = self.input else { return }
      self.inlineFilterOpen = !self.showsSidebar && !input.state.pathFilter.isEmpty
      self.refreshSidebar(input)
    }
  }

  private var showsSidebar: Bool {
    switch sidebarChoice {
    case .automatic: !isCompactHorizontalSizeClass
    case .shown: true
    case .hidden: false
    }
  }

  func show(_ input: PullRequestChangesView, in context: NativeViewContext) {
    (self.input, self.context) = (input, context)
    notices.content = buildNotices(input.state, actions: input.actions, in: context)
    commit.content = input.state.commitBar.map {
      NativeStack(views: [prCommitBar($0, actions: input.actions, in: context), contentDivider()])
    }
    refreshSidebar(input)
    updateDocument(input)
    if input.state.localCommentsFailed {
      let row = prRow(insets: .init(Theme.Spacing.small))
      row.append(
        prLabel("Local comments could not be loaded.", color: .primaryText, in: context), share: 1)
      if let retry = input.actions.retryLocalComments {
        row.append(ContentAction("Retry", in: context, action: retry))
      }
      failure.content = row
    } else {
      failure.content = nil
    }
    requestLayout()
  }

  private func buildNotices(
    _ state: PullRequestChangesState, actions: PullRequestChangesActions,
    in context: NativeViewContext
  ) -> NativeView {
    let column = NativeStack()
    func addRow() -> NativeStack {
      let row = prRow(insets: .init(Theme.Spacing.small))
      column.append(row)
      column.append(contentDivider())
      return row
    }
    if state.reviewNotice != nil || state.hasMoreThreads {
      let notice = addRow()
      if state.hasMoreThreads, let load = actions.loadMoreThreads {
        notice.append(ContentAction("Load more conversations", in: context, action: load))
      }
      if let text = state.reviewNotice {
        notice.append(
          prLabel(text, color: Theme.failure.resolve(in: context), in: context), share: 1)
      }
    }
    if let text = state.listingNotice { addRow().append(prLabel(text, in: context), share: 1) }
    if let text = state.coverageNote {
      addRow().append(prLabel(text, style: .caption1, in: context), share: 1)
    }
    if state.showsResetNotice {
      let reset = addRow().named("pr-viewed-reset")
      reset.append(
        prLabel(
          "New commits since you last viewed — changed files lost their viewed marks.", in: context),
        share: 1)
      if let dismiss = actions.dismissResetNotice {
        reset.append(ContentAction("Dismiss", in: context, action: dismiss))
      }
    }
    return column
  }

  private func refreshSidebar(_ input: PullRequestChangesView) {
    bar.isHidden = !input.showsToolbar
    if input.showsToolbar {
      bar.show(
        input, sidebar: showsSidebar, inline: inlineFilterOpen, focus: findFocused,
        toggleSidebar: { [weak self] in
          guard let self, let input = self.input else { return }
          self.sidebarChoice = self.showsSidebar ? .hidden : .shown
          self.inlineFilterOpen = !self.showsSidebar && !input.state.pathFilter.isEmpty
          self.refreshSidebar(input)
        },
        toggleInline: { [weak self] in
          guard let self, let input = self.input else { return }
          self.inlineFilterOpen.toggle()
          if !self.inlineFilterOpen { input.actions.setPathFilter?("") }
          self.refreshSidebar(input)
        }, in: context)
    }
    inline.isHidden =
      showsSidebar || !inlineFilterOpen || !input.state.offersFilter || input.showsCommits
    if !inline.isHidden {
      showPathFilter(
        input.state.pathFilter, set: input.actions.setPathFilter, in: filter, context: context)
    }
    let hideTree = !showsSidebar || input.showsCommits
    (tree.isHidden, divider.isHidden) = (hideTree, hideTree)
    if !hideTree {
      tree.reuse { RequestFileTree() }.show(
        input.state, actions: input.actions, width: width, in: context)
    }
    invalidateMeasurement()
  }

  private func updateDocument(_ input: PullRequestChangesView) {
    switch input.state.body {
    case .commits(let state):
      showingDiff = false
      document.reuse { RequestCommitContent() }.show(state, actions: input.actions, in: context)
    case .message(let text, let loading, let action):
      showingDiff = false
      let body = NativeStack(
        spacing: Theme.Spacing.small, insets: .init(Theme.Spacing.large), alignment: .center)
      if loading { body.append(inspectorSpinner()) }
      body.append(prLabel(text, in: context))
      if let action { body.append(ContentAction(action.title, in: context, action: action.run)) }
      document.content = inspectorCentered(body)
    case .diff(let diff):
      let list = StackedDiffList(content: diff, actions: input.actions.diff)
      document.mountOrUpdate(
        keeping: showingDiff, make: { list.makeView(in: context) },
        update: { list.update($0, in: context) })
      showingDiff = true
    }
  }

  private var canFind: Bool {
    input?.state.find != nil && input?.actions.setFindOpen != nil && !context.isTabContentHidden
      && context.isEnabled
  }

  @objc private func openFind() {
    guard let input, canFind else { return }
    findFocused.value = true
    input.actions.setFindOpen?(true)
    if input.state.find?.isOpen == true { refreshSidebar(input) }
  }

  #if os(macOS)
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
      if canFind, !isHiddenOrHasHiddenAncestor,
        event.modifierFlags.intersection([.command, .option, .control, .shift]) == .command,
        event.charactersIgnoringModifiers?.lowercased() == "f"
      {
        openFind()
        return true
      }
      return super.performKeyEquivalent(with: event)
    }
  #else
    override var keyCommands: [UIKeyCommand] {
      guard canFind else { return [] }
      let command = UIKeyCommand(input: "f", modifierFlags: .command, action: #selector(openFind))
      command.discoverabilityTitle = "Find in Changes"
      return [command]
    }
  #endif
}

private final class PullRequestChangesToolbar: NativeSlot {
  private let mode = NativeSlot()
  private let since = NativeSlot()
  private let buttons = NativeSlot()
  private let progress = NativeSlot()
  private let options = NativeSlot()
  private let find = RequestFindBar()
  private let divider = contentDivider()

  override init(frame: CGRect) {
    super.init(frame: frame)
    let controls = NativeStack(
      insets: .init(horizontal: Theme.Spacing.small, vertical: Theme.Spacing.extraSmall),
      views: [
        FlowLayout(spacing: Theme.Spacing.small, views: [mode, since, buttons, progress, options])
      ])
    content = NativeStack(views: [controls, divider, find, contentDivider()])
    identify("pr-changes-toolbar")
  }

  func show(
    _ input: PullRequestChangesView, sidebar: Bool, inline: Bool, focus: NativeValue<Bool>,
    toggleSidebar: @escaping @MainActor () -> Void, toggleInline: @escaping @MainActor () -> Void,
    in context: NativeViewContext
  ) {
    let (state, actions) = (input.state, input.actions)
    mode.isHidden = !state.offersCommits || actions.showCommits == nil
    if !mode.isHidden, let show = actions.showCommits {
      let segments = ContentSegments(
        "Show changes or commits", labels: ["Changes", "Commits"],
        selection: NativeValue(get: { state.showsCommitList ? 1 : 0 }, set: { show($0 == 1) }),
        in: context)
      segments.content?.identify("pr-changes-mode")
      mode.content = segments
    }
    since.isHidden = state.changesSince == nil
    if let value = state.changesSince {
      PullRequestChangesSincePicker(state: value, actions: actions)
        .mount(in: since, context: context)
    }
    let bar = prRow()
    if state.showsFileControls {
      bar.append(
        prIconAction(
          sidebar ? "Hide file list" : "Show file list",
          symbol: sidebar ? "controls.sidebar.leading" : "controls.sidebar.squares.leading",
          in: context, action: toggleSidebar))
    }
    if state.canNavigateThreads, let navigate = actions.navigateThread {
      for (label, symbol, next) in [
        ("Previous unresolved conversation", "chevron.up", false),
        ("Next unresolved conversation", "chevron.down", true),
      ] { bar.append(prIconAction(label, symbol: symbol, in: context) { navigate(next) }) }
    }
    if state.showsFileControls, !sidebar, state.offersFilter, !input.showsCommits {
      bar.append(
        prIconAction(
          inline ? "Hide file filter" : "Show file filter",
          symbol: "line.3.horizontal.decrease", in: context, action: toggleInline))
    }
    if let findState = state.find, !findState.isOpen, let setOpen = actions.setFindOpen {
      bar.append(
        prIconAction("Find in changes", symbol: "magnifyingglass", id: "pr-find-open", in: context)
        {
          focus.value = true
          setOpen(true)
        })
    }
    (buttons.content, buttons.isHidden) = (bar, bar.subviews.isEmpty)
    progress.isHidden = state.progress == nil
    progress.content = state.progress.map {
      viewedProgressView($0, setHide: actions.setHideViewed, in: context)
    }
    let trailing = prRow()
    if state.isLoadingThreads {
      trailing.append(prLabel("Loading review threads", style: .caption1, in: context))
      trailing.append(inspectorSpinner(compact: true))
    }
    if state.showsFileControls, !input.showsCommits {
      if let setLayout = actions.setLayout {
        let split = state.layout == .split
        trailing.append(
          prIconAction(
            split ? "Switch to unified view" : "Switch to split view",
            symbol: split ? "rectangle.split.1x2" : "rectangle.split.2x1", id: "pr-diff-layout",
            in: context
          ) { setLayout(split ? .unified : .split) })
      }
      if let toggleAll = actions.toggleAll {
        trailing.append(
          prIconAction(
            state.allCollapsed ? "Expand all diffs" : "Collapse all diffs",
            symbol: state.allCollapsed
              ? "rectangle.expand.vertical" : "rectangle.compress.vertical",
            in: context, action: toggleAll))
      }
    }
    (options.content, options.isHidden) = (trailing, trailing.subviews.isEmpty)
    let findOpen = state.find?.isOpen == true
    (find.isHidden, divider.isHidden) = (!findOpen, !findOpen)
    if let findState = state.find, findOpen {
      find.show(findState, actions: actions, focused: focus, in: context)
    } else {
      focus.value = false
    }
    invalidateMeasurement()
  }
}

private func viewedProgressView(
  _ progress: PullRequestViewedProgress, setHide: (@MainActor (Bool) -> Void)?,
  in context: NativeViewContext
) -> NativeView {
  let bar = makeProgressBar(fraction: Double(progress.viewed) / Double(max(progress.total, 1)))
  bar.describeContent("Files viewed")
  let row = FlowLayout(
    spacing: Theme.Spacing.small,
    views: [
      prLabel(progress.label, style: .caption1, in: context),
      NativeStack(alignment: .center, views: [SizedContent(bar, width: 48)]),
    ])
  if let setHide {
    row.addSubview(
      prCheckbox("Hide viewed", isOn: progress.hideViewed, in: context) {
        setHide(!progress.hideViewed)
      })
  }
  return row.named("pr-viewed-progress")
}

func prCheckbox(
  _ title: String, isOn: Bool, label: String? = nil, buttonStyle: Bool = false,
  in context: NativeViewContext, toggle: @escaping @MainActor () -> Void
) -> ContentAction {
  let button = prAction(title, label: label ?? title, in: context, action: toggle)
  applyCheckbox(button, isOn: isOn, buttonStyle: buttonStyle, in: context)
  return button
}

private final class RequestFindBar: NativeSlot {
  private let field = NativeSlot()
  private let status = NativeSlot()
  private let controls = NativeSlot()

  override init(frame: CGRect) {
    super.init(frame: frame)
    content = NativeStack(
      insets: .init(horizontal: Theme.Spacing.small, vertical: Theme.Spacing.extraSmall),
      views: [
        FlowLayout(
          spacing: Theme.Spacing.small, views: [SizedContent(field, width: 160), status, controls])
      ])
    identify("pr-find-bar")
  }

  func show(
    _ state: PullRequestFindState, actions: PullRequestChangesActions,
    focused: NativeValue<Bool>, in context: NativeViewContext
  ) {
    field.mount(
      SearchField(
        "Find in changes…",
        text: NativeValue(get: { state.query }, set: { actions.setFindQuery?($0) }),
        identifier: "pr-find-field", isFocused: focused,
        submit: { actions.stepFind?(!isShiftHeld) },
        escape: {
          focused.value = false
          actions.setFindOpen?(false)
          return true
        }),
      in: context)
    (field.content as? BoundControl<SearchField>)?.control.describeContent("Find in changes")
    let messages = prRow([
      contentLabel(
        state.status, font: .monospacedDigit(size: context.font(.caption1).pointSize),
        color: .secondaryText
      ).named("pr-find-status")
    ])
    if let hidden = state.hidden {
      messages.append(prLabel(hidden, style: .caption1, in: context))
      if let show = actions.showHidden {
        messages.append(ContentAction("Show", in: context, action: show))
      }
    }
    status.content = messages
    let buttons = prRow()
    for (title, label, selected, toggle) in [
      ("Aa", "Match case", state.matchCase, actions.toggleMatchCase),
      (".*", "Regular expression", state.regex, actions.toggleRegex),
    ] {
      let control = prCheckbox(title, isOn: selected, label: label, buttonStyle: true, in: context)
      { toggle?() }
      control.isEnabled = context.isEnabled && toggle != nil
      control.explain(label)
      buttons.append(control)
    }
    for next in [false, true] {
      buttons.append(
        prIconAction(
          next ? "Next match" : "Previous match",
          symbol: next ? "chevron.down" : "chevron.up",
          enabled: context.isEnabled && state.total > 0, in: context
        ) { actions.stepFind?(next) })
    }
    buttons.append(
      prIconAction("Close find", symbol: "xmark", in: context) { actions.setFindOpen?(false) })
    controls.content = buttons
  }
}

private final class RequestFileTree: NativeLayoutView {
  static let widths: ClosedRange<CGFloat> = 140...560
  private let filter = NativeSlot()
  private let list = NativeSlot()
  private let resize = TreeResizeHandle()
  private let collapsed = NativeValue<Set<String>>.local([])
  private var width = NativeValue<CGFloat>.local(192)
  private let body = NativeStack()

  override init(frame: CGRect) {
    super.init(frame: frame)
    body.append(filter)
    body.append(list, share: 1)
    addSubview(body)
    addSubview(resize)
    identify("pr-file-tree")
    resize.change = { [weak self] delta in
      guard let self else { return }
      let adjusted = self.width.value + (self.isLayoutRightToLeft ? -delta : delta)
      self.width.value = min(max(adjusted, Self.widths.lowerBound), Self.widths.upperBound)
      self.invalidateMeasurement()
    }
  }

  func show(
    _ state: PullRequestChangesState, actions: PullRequestChangesActions,
    width: NativeValue<CGFloat>, in context: NativeViewContext
  ) {
    (self.width, filter.isHidden) = (width, !state.offersFilter)
    if state.offersFilter {
      showPathFilter(state.pathFilter, set: actions.setPathFilter, in: filter, context: context)
    }
    if state.treeLoading {
      list.content = inspectorCentered(inspectorSpinner())
    } else if let message = state.treeMessage {
      list.content = NativeScrollPane(content: prPadded(prLabel(message, in: context)))
    } else {
      list.mount(
        PullRequestFileOutline(
          files: state.treeFiles, activePath: state.activePath,
          viewedPaths: state.viewedPaths, collapsed: collapsed, jump: actions.jumpToFile),
        in: context)
    }
    invalidateMeasurement()
  }

  override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    CGSize(width: width.value, height: limit.height ?? 0)
  }

  override func arrange(in rect: CGRect) {
    body.place(in: rect)
    resize.place(
      in: rect.divided(atDistance: 6, from: isLayoutRightToLeft ? .minXEdge : .maxXEdge).slice)
  }
}

private final class TreeResizeHandle: NativeView {
  var change: (@MainActor (CGFloat) -> Void)?

  override init(frame: CGRect) {
    super.init(frame: frame)
    configureAccessibility(label: "Resize file list", isElement: true)
    configureResizeControl()
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  #if os(macOS)
    private var previous: CGFloat?
    private func configureResizeControl() { setAccessibilityRole(.splitter) }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .resizeLeftRight) }
    override func mouseDown(with event: NSEvent) { previous = event.locationInWindow.x }
    override func mouseUp(with event: NSEvent) { previous = nil }
    override func mouseDragged(with event: NSEvent) {
      guard let previous else { return }
      self.previous = event.locationInWindow.x
      change?(event.locationInWindow.x - previous)
    }
    override func accessibilityPerformIncrement() -> Bool {
      change?(isLayoutRightToLeft ? -16 : 16)
      return true
    }
    override func accessibilityPerformDecrement() -> Bool {
      change?(isLayoutRightToLeft ? 16 : -16)
      return true
    }
  #else
    private func configureResizeControl() {
      accessibilityTraits = .adjustable
      addGestureRecognizer(UIPanGestureRecognizer(target: self, action: #selector(drag)))
    }
    @objc private func drag(_ gesture: UIPanGestureRecognizer) {
      guard gesture.state == .changed else { return }
      change?(gesture.translation(in: window).x)
      gesture.setTranslation(.zero, in: window)
    }
    override func accessibilityIncrement() { change?(isLayoutRightToLeft ? -16 : 16) }
    override func accessibilityDecrement() { change?(isLayoutRightToLeft ? 16 : -16) }
  #endif
}

private func showPathFilter(
  _ value: String, set: (@MainActor (String) -> Void)?, in slot: NativeSlot,
  context: NativeViewContext
) {
  let small = smallControlContext(context)
  let field = SearchField(
    "Filter files…", text: NativeValue(get: { value }, set: { set?($0) }),
    identifier: "pr-path-filter",
    escape: {
      guard !value.isEmpty else { return false }
      set?("")
      return true
    })
  let controls: BoundControl<SearchField>
  if let current = slot.content?.subviews.first as? BoundControl<SearchField> {
    controls = current
    current.apply(field, in: small)
  } else {
    controls = field.makeView(in: small)
    slot.content = prPadded(controls)
  }
  controls.control.describeContent("Filter changed files")
}

enum PullRequestFileGlyph {
  static func symbol(_ kind: ChangedFileKind) -> String {
    switch kind {
    case .added: "doc.badge.plus"
    case .modified: "doc.badge.ellipsis"
    case .deleted: "doc.badge.minus"
    case .renamed: "arrow.right.doc.on.clipboard"
    }
  }
  static func color(_ kind: ChangedFileKind) -> NativeColor {
    switch kind {
    case .added: .systemGreen
    case .modified: .systemOrange
    case .deleted: .systemRed
    case .renamed: .systemBlue
    }
  }
}

#if os(macOS)
  private func makeProgressBar(fraction: Double) -> NativeView {
    let bar = NSProgressIndicator()
    (bar.isIndeterminate, bar.style, bar.maxValue, bar.doubleValue) = (false, .bar, 1, fraction)
    return bar
  }
  private func applyCheckbox(
    _ button: ContentAction, isOn: Bool, buttonStyle: Bool, in context: NativeViewContext
  ) {
    button.setButtonType(buttonStyle ? .pushOnPushOff : .switch)
    button.setSmallControlSize()
    (button.isBordered, button.state, button.contentTintColor) = (
      buttonStyle, isOn ? .on : .off, nil
    )
    if buttonStyle {
      button.font = .monospaced(size: context.font(.caption1).pointSize, weight: .semibold)
    }
  }
  private var isShiftHeld: Bool { NSApp.currentEvent?.modifierFlags.contains(.shift) ?? false }
  private func smallControlContext(_ context: NativeViewContext) -> NativeViewContext {
    var small = context
    small.controlSize = .small
    return small
  }
#else
  private func makeProgressBar(fraction: Double) -> NativeView {
    let bar = UIProgressView(progressViewStyle: .default)
    bar.progress = Float(fraction)
    return bar
  }
  private func applyCheckbox(
    _ button: ContentAction, isOn: Bool, buttonStyle: Bool, in context: NativeViewContext
  ) {
    button.isSelected = isOn
    button.configuration?.background.backgroundColor =
      isOn ? context.controlAccent.withAlphaComponent(0.17) : nil
    button.accessibilityValue = isOn ? "On" : "Off"
  }
  private var isShiftHeld: Bool { false }
  private func smallControlContext(_ context: NativeViewContext) -> NativeViewContext { context }
#endif
