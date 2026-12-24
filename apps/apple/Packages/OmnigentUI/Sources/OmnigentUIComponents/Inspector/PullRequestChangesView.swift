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

  /// Creates the tab.
  public init(state: PullRequestChangesState, actions: PullRequestChangesActions) {
    self.state = state
    self.actions = actions
  }

  var showsCommits: Bool {
    if case .commits = state.body { return true }
    return false
  }

  var showsToolbar: Bool {
    state.showsFileControls || state.offersCommits || state.isLoadingThreads
      || state.canNavigateThreads
  }

  /// Builds the native tab.
  public func makeView(in context: NativeViewContext = .init()) -> NativeView {
    let view = RequestChangesContent(frame: .zero)
    update(view, in: context)
    return view
  }

  /// Refreshes the mounted tree, diff, search fields and commit selection.
  public func update(_ view: NativeView, in context: NativeViewContext) {
    (view as? RequestChangesContent)?.show(self, in: context)
  }
}

private final class RequestChangesContent: NativeLayoutView {
  private enum SidebarChoice { case automatic, shown, hidden }

  private var input: PullRequestChangesView?
  private var context = NativeViewContext()
  private var sidebarChoice = SidebarChoice.automatic
  private let width = NativeValue<CGFloat>.local(192)
  private var inlineFilterOpen = false
  private let findFocused = NativeValue<Bool>.local(false)
  private let notices = NativeSlot()
  private let bar = PullRequestChangesToolbar(frame: .zero)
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
    #if os(iOS)
      registerForTraitChanges([UITraitHorizontalSizeClass.self]) { (view: Self, _) in
        guard view.sidebarChoice == .automatic, let input = view.input else { return }
        view.inlineFilterOpen = !view.showsSidebar && !input.state.pathFilter.isEmpty
        view.refreshSidebar(input)
      }
    #endif
  }

  private var showsSidebar: Bool {
    switch sidebarChoice {
    case .automatic:
      #if os(iOS)
        traitCollection.horizontalSizeClass != .compact
      #else
        true
      #endif
    case .shown: true
    case .hidden: false
    }
  }

  func show(_ input: PullRequestChangesView, in context: NativeViewContext) {
    self.input = input
    self.context = context
    notices.content = input.notices(in: context)
    if let state = input.state.commitBar {
      let heading = PullRequestCommitBar(state: state, actions: input.actions).makeView(in: context)
      commit.content = NativeStack(views: [heading, contentDivider()])
    } else {
      commit.content = nil
    }
    refreshSidebar(input)
    updateDocument(input)
    failure.content = input.localCommentFailure(in: context)
    requestLayout()
  }

  private func toggleSidebar() {
    guard let input else { return }
    sidebarChoice = showsSidebar ? .hidden : .shown
    inlineFilterOpen = !showsSidebar && !input.state.pathFilter.isEmpty
    refreshSidebar(input)
  }

  private func toggleInlineFilter() {
    guard let input else { return }
    inlineFilterOpen.toggle()
    if !inlineFilterOpen { input.actions.setPathFilter?("") }
    refreshSidebar(input)
  }

  private func refreshSidebar(_ input: PullRequestChangesView) {
    bar.isHidden = !input.showsToolbar
    if input.showsToolbar {
      let controls = PullRequestChangesToolbar.Controls(
        sidebar: showsSidebar, inline: inlineFilterOpen,
        toggleSidebar: { [weak self] in self?.toggleSidebar() },
        toggleInline: { [weak self] in self?.toggleInlineFilter() }, focus: findFocused)
      bar.show(input, controls: controls, in: context)
    }
    inline.isHidden =
      showsSidebar || !inlineFilterOpen || !input.state.offersFilter || input.showsCommits
    if !inline.isHidden {
      PullRequestPathFilterField(value: input.state.pathFilter, set: input.actions.setPathFilter)
        .show(in: filter, context: context)
    }
    tree.isHidden = !showsSidebar || input.showsCommits
    divider.isHidden = tree.isHidden
    if !tree.isHidden {
      let sidebar = PullRequestChangesSidebar(
        state: input.state, actions: input.actions, width: width)
      if let current = tree.content {
        sidebar.update(current, in: context)
      } else {
        tree.content = sidebar.makeView(in: context)
      }
    }
    invalidateMeasurement()
  }

  private func updateDocument(_ input: PullRequestChangesView) {
    switch input.state.body {
    case .commits(let state):
      showingDiff = false
      let commits = PullRequestCommitsList(state: state, actions: input.actions)
      if let current = document.content as? RequestCommitContent {
        commits.update(current, in: context)
      } else {
        document.content = commits.makeView(in: context)
      }
    case .message(let text, let loading, let action):
      showingDiff = false
      let body = NativeStack(
        spacing: Theme.Spacing.small, insets: .init(Theme.Spacing.large),
        alignment: .center)
      if loading { body.append(inspectorSpinner()) }
      body.append(contentLabel(text, font: context.font(.callout), color: .secondaryText))
      if let action { body.append(ContentAction(action.title, in: context, action: action.run)) }
      document.content = inspectorCentered(body)
    case .diff(let diff):
      let list = StackedDiffList(content: diff, actions: input.actions.diff)
      if showingDiff, let current = document.content {
        list.update(current, in: context)
      } else {
        document.content = list.makeView(in: context)
      }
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

extension PullRequestChangesView {
  fileprivate func notices(in context: NativeViewContext) -> NativeView {
    let column = NativeStack()
    func row() -> NativeStack {
      let row = NativeStack(
        .horizontal, spacing: Theme.Spacing.small, insets: .init(Theme.Spacing.small),
        alignment: .center)
      column.append(row)
      column.append(contentDivider())
      return row
    }
    if state.reviewNotice != nil || state.hasMoreThreads {
      let notice = row()
      if state.hasMoreThreads, let load = actions.loadMoreThreads {
        notice.append(ContentAction("Load more conversations", in: context, action: load))
      }
      if let text = state.reviewNotice {
        notice.append(
          contentLabel(
            text, font: context.font(.callout), color: Theme.failure.resolve(in: context)),
          share: 1)
      }
    }
    if let text = state.listingNotice {
      row().append(
        contentLabel(text, font: context.font(.callout), color: .secondaryText), share: 1)
    }
    if let text = state.coverageNote {
      row().append(
        contentLabel(text, font: context.font(.caption1), color: .secondaryText), share: 1)
    }
    if state.showsResetNotice {
      let reset = row().named("pr-viewed-reset")
      reset.append(
        contentLabel(
          "New commits since you last viewed — changed files lost their viewed marks.",
          font: context.font(.callout), color: .secondaryText), share: 1)
      if let dismiss = actions.dismissResetNotice {
        reset.append(ContentAction("Dismiss", in: context, action: dismiss))
      }
    }
    return column
  }

  fileprivate func localCommentFailure(in context: NativeViewContext) -> NativeView? {
    guard state.localCommentsFailed else { return nil }
    let row = NativeStack(
      .horizontal, spacing: Theme.Spacing.small, insets: .init(Theme.Spacing.small),
      alignment: .center)
    row.append(
      contentLabel("Local comments could not be loaded.", font: context.font(.callout)), share: 1)
    if let retry = actions.retryLocalComments {
      row.append(ContentAction("Retry", in: context, action: retry))
    }
    return row
  }
}

// MARK: - PullRequestChangesToolbar

/// The commit picker and query stay mounted while the file and match counts change.
final class PullRequestChangesToolbar: NativeSlot {
  struct Controls {
    let sidebar: Bool
    let inline: Bool
    let toggleSidebar: @MainActor () -> Void
    let toggleInline: @MainActor () -> Void
    let focus: NativeValue<Bool>
  }

  private let mode = NativeSlot()
  private let since = NativeSlot()
  private let buttons = NativeSlot()
  private let progress = NativeSlot()
  private let options = NativeSlot()
  private let find = RequestFindBar(frame: .zero)
  private let divider = contentDivider()

  override init(frame: CGRect) {
    super.init(frame: frame)
    let row = FlowLayout(
      spacing: Theme.Spacing.small, views: [mode, since, buttons, progress, options])
    let controls = NativeStack(
      insets: .init(
        horizontal: Theme.Spacing.small,
        vertical: Theme.Spacing.extraSmall), views: [row])
    content = NativeStack(views: [controls, divider, find, contentDivider()])
    identify("pr-changes-toolbar")
  }

  func show(
    _ input: PullRequestChangesView, controls: Controls, in context: NativeViewContext
  ) {
    let state = input.state
    let actions = input.actions
    mode.isHidden = !state.offersCommits || actions.showCommits == nil
    if !mode.isHidden, let show = actions.showCommits {
      let selection = NativeValue(get: { state.showsCommitList ? 1 : 0 }, set: { show($0 == 1) })
      let segments = ContentSegments(
        "Show changes or commits", labels: ["Changes", "Commits"],
        selection: selection, in: context)
      segments.content?.identify("pr-changes-mode")
      mode.content = segments
    }
    since.isHidden = state.changesSince == nil
    if let value = state.changesSince {
      let picker = PullRequestChangesSincePicker(state: value, actions: actions)
      if let view = since.content {
        picker.update(view, in: context)
      } else {
        since.content = picker.makeView(in: context)
      }
    }
    buttons.content = leading(input, controls: controls, in: context)
    buttons.isHidden = buttons.content?.subviews.isEmpty == true
    progress.isHidden = state.progress == nil
    progress.content = state.progress.map {
      PullRequestViewedProgressView(progress: $0, setHide: actions.setHideViewed).makeView(
        in: context)
    }
    options.content = trailing(input, in: context)
    options.isHidden = options.content?.subviews.isEmpty == true
    find.isHidden = state.find?.isOpen != true
    divider.isHidden = find.isHidden
    if let state = state.find, state.isOpen {
      find.show(state, actions: actions, focused: controls.focus, in: context)
    } else {
      controls.focus.value = false
    }
    invalidateMeasurement()
  }

  private func leading(
    _ input: PullRequestChangesView, controls: Controls, in context: NativeViewContext
  ) -> NativeView {
    let state = input.state
    let actions = input.actions
    let bar = NativeStack(.horizontal, spacing: Theme.Spacing.small, alignment: .center)
    if state.showsFileControls {
      bar.append(
        ContentAction(
          controls.sidebar ? "Hide file list" : "Show file list",
          symbol: controls.sidebar
            ? "controls.sidebar.leading" : "controls.sidebar.squares.leading",
          iconOnly: true, in: context, action: controls.toggleSidebar))
    }
    if state.canNavigateThreads, let navigate = actions.navigateThread {
      bar.append(
        ContentAction(
          "Previous unresolved conversation", symbol: "chevron.up",
          iconOnly: true, in: context
        ) { navigate(false) })
      bar.append(
        ContentAction(
          "Next unresolved conversation", symbol: "chevron.down",
          iconOnly: true, in: context
        ) { navigate(true) })
    }
    if state.showsFileControls, !controls.sidebar, state.offersFilter, !input.showsCommits {
      bar.append(
        ContentAction(
          controls.inline ? "Hide file filter" : "Show file filter",
          symbol: "line.3.horizontal.decrease", iconOnly: true, in: context,
          action: controls.toggleInline))
    }
    if let find = state.find, !find.isOpen, let setOpen = actions.setFindOpen {
      bar.append(
        ContentAction(
          "Find in changes", symbol: "magnifyingglass", iconOnly: true,
          in: context
        ) {
          controls.focus.value = true
          setOpen(true)
        }.named("pr-find-open"))
    }
    return bar
  }

  private func trailing(_ input: PullRequestChangesView, in context: NativeViewContext)
    -> NativeView
  {
    let state = input.state
    let actions = input.actions
    let row = NativeStack(.horizontal, spacing: Theme.Spacing.small, alignment: .center)
    if state.isLoadingThreads {
      row.append(
        contentLabel("Loading review threads", font: context.font(.caption1), color: .secondaryText)
      )
      row.append(inspectorSpinner(compact: true))
    }
    if state.showsFileControls, !input.showsCommits {
      if let setLayout = actions.setLayout {
        let split = state.layout == .split
        row.append(
          ContentAction(
            split ? "Switch to unified view" : "Switch to split view",
            symbol: split ? "rectangle.split.1x2" : "rectangle.split.2x1", iconOnly: true,
            in: context
          ) { setLayout(split ? .unified : .split) }.named("pr-diff-layout"))
      }
      if let toggleAll = actions.toggleAll {
        row.append(
          ContentAction(
            state.allCollapsed ? "Expand all diffs" : "Collapse all diffs",
            symbol: state.allCollapsed
              ? "rectangle.expand.vertical" : "rectangle.compress.vertical",
            iconOnly: true, in: context, action: toggleAll))
      }
    }
    return row
  }
}

struct PullRequestViewedProgressView {
  let progress: PullRequestViewedProgress
  let setHide: (@MainActor (Bool) -> Void)?

  func makeView(in context: NativeViewContext) -> NativeView {
    let row = FlowLayout(spacing: Theme.Spacing.small)
    row.addSubview(
      contentLabel(progress.label, font: context.font(.caption1), color: .secondaryText))
    let fraction = Double(progress.viewed) / Double(max(progress.total, 1))
    #if os(macOS)
      let bar = NSProgressIndicator()
      bar.isIndeterminate = false
      bar.style = .bar
      bar.maxValue = 1
      bar.doubleValue = fraction
    #else
      let bar = UIProgressView(progressViewStyle: .default)
      bar.progress = Float(fraction)
    #endif
    bar.describeContent("Files viewed")
    let track = NativeStack(alignment: .center, views: [SizedContent(bar, width: 48)])
    row.addSubview(track)
    if let setHide {
      row.addSubview(
        PullRequestCheckbox(title: "Hide viewed", isOn: progress.hideViewed) {
          setHide(!progress.hideViewed)
        }.makeView(in: context))
    }
    return row.named("pr-viewed-progress")
  }
}

/// A checkbox on the Mac or a highlighted button on touch devices.
struct PullRequestCheckbox {
  let title: String
  let isOn: Bool
  var accessibilityLabel: String?
  let toggle: @MainActor () -> Void

  func makeView(buttonStyle: Bool = false, in context: NativeViewContext) -> ContentAction {
    let button = ContentAction(title, in: context, action: toggle)
    button.describeContent(accessibilityLabel ?? title)
    #if os(macOS)
      button.setButtonType(buttonStyle ? .pushOnPushOff : .switch)
      button.isBordered = buttonStyle
      button.controlSize = .small
      button.state = isOn ? .on : .off
      button.contentTintColor = nil
      if buttonStyle {
        button.font = .monospacedSystemFont(
          ofSize: context.font(.caption1).pointSize, weight: .semibold)
      }
    #else
      button.isSelected = isOn
      button.configuration?.background.backgroundColor =
        isOn ? context.controlAccent.withAlphaComponent(0.17) : nil
      button.accessibilityValue = isOn ? "On" : "Off"
    #endif
    return button
  }
}

private final class RequestFindBar: NativeSlot {
  private let field = NativeSlot()
  private let status = NativeSlot()
  private let controls = NativeSlot()

  override init(frame: CGRect) {
    super.init(frame: frame)
    let row = FlowLayout(
      spacing: Theme.Spacing.small, views: [SizedContent(field, width: 160), status, controls])
    content = NativeStack(
      insets: .init(
        horizontal: Theme.Spacing.small,
        vertical: Theme.Spacing.extraSmall), views: [row])
    identify("pr-find-bar")
  }

  func show(
    _ state: PullRequestFindState, actions: PullRequestChangesActions,
    focused: NativeValue<Bool>, in context: NativeViewContext
  ) {
    let search = SearchField(
      "Find in changes…",
      text: NativeValue(get: { state.query }, set: { actions.setFindQuery?($0) }),
      identifier: "pr-find-field", isFocused: focused,
      submit: { actions.stepFind?(!Self.shiftHeld) },
      escape: {
        focused.value = false
        actions.setFindOpen?(false)
        return true
      })
    field.mount(search, in: context)
    (field.content as? BoundControl<SearchField>)?.control.describeContent("Find in changes")
    let font = NativeFont.monospacedDigitSystemFont(
      ofSize: context.font(.caption1).pointSize, weight: .regular)
    let label = contentLabel(state.status, font: font, color: .secondaryText).named(
      "pr-find-status")
    let messages = NativeStack(
      .horizontal, spacing: Theme.Spacing.small, alignment: .center, views: [label])
    if let hidden = state.hidden {
      messages.append(contentLabel(hidden, font: context.font(.caption1), color: .secondaryText))
      if let show = actions.showHidden {
        messages.append(ContentAction("Show", in: context, action: show))
      }
    }
    status.content = messages
    showButtons(state, actions: actions, in: context)
  }

  private func showButtons(
    _ state: PullRequestFindState, actions: PullRequestChangesActions,
    in context: NativeViewContext
  ) {
    let buttons = NativeStack(.horizontal, spacing: Theme.Spacing.small, alignment: .center)
    func option(
      _ title: String, _ label: String, _ selected: Bool, _ toggle: (@MainActor () -> Void)?
    ) {
      let control = PullRequestCheckbox(title: title, isOn: selected, accessibilityLabel: label) {
        toggle?()
      }.makeView(buttonStyle: true, in: context)
      control.isEnabled = context.isEnabled && toggle != nil
      control.explain(label)
      buttons.append(control)
    }
    option("Aa", "Match case", state.matchCase, actions.toggleMatchCase)
    option(".*", "Regular expression", state.regex, actions.toggleRegex)
    for next in [false, true] {
      let step = ContentAction(
        next ? "Next match" : "Previous match",
        symbol: next ? "chevron.down" : "chevron.up", iconOnly: true, in: context
      ) { actions.stepFind?(next) }
      step.isEnabled = context.isEnabled && state.total > 0
      buttons.append(step)
    }
    buttons.append(
      ContentAction(
        "Close find", symbol: "xmark", iconOnly: true,
        in: context
      ) { actions.setFindOpen?(false) })
    controls.content = buttons
  }

  private static var shiftHeld: Bool {
    #if os(macOS)
      NSApp.currentEvent?.modifierFlags.contains(.shift) ?? false
    #else
      false
    #endif
  }
}

// MARK: - PullRequestChangesSidebar

/// The file tree keeps its selection, disclosure state and scroll offset while diffs update.
struct PullRequestChangesSidebar {
  let state: PullRequestChangesState
  let actions: PullRequestChangesActions
  let width: NativeValue<CGFloat>
  static let widths: ClosedRange<CGFloat> = 140...560

  func makeView(in context: NativeViewContext) -> NativeView {
    let view = RequestFileTree(frame: .zero)
    update(view, in: context)
    return view
  }

  func update(_ view: NativeView, in context: NativeViewContext) {
    (view as? RequestFileTree)?.show(self, in: context)
  }
}

final class RequestFileTree: NativeLayoutView {
  private let filter = NativeSlot()
  private let list = NativeSlot()
  private let resize = TreeResizeHandle(frame: .zero)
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
      let range = PullRequestChangesSidebar.widths
      let adjusted = self.width.value + (self.isLayoutRightToLeft ? -delta : delta)
      self.width.value = min(max(adjusted, range.lowerBound), range.upperBound)
      self.invalidateMeasurement()
    }
  }

  func show(_ input: PullRequestChangesSidebar, in context: NativeViewContext) {
    let state = input.state
    width = input.width
    filter.isHidden = !state.offersFilter
    if state.offersFilter {
      PullRequestPathFilterField(value: state.pathFilter, set: input.actions.setPathFilter)
        .show(in: filter, context: context)
    }
    if state.treeLoading {
      list.content = inspectorCentered(inspectorSpinner())
    } else if let message = state.treeMessage {
      let label = contentLabel(message, font: context.font(.callout), color: .secondaryText)
      list.content = NativeScrollPane(
        content: NativeStack(insets: .init(Theme.Spacing.small), views: [label]))
    } else {
      list.mount(
        PullRequestFileOutline(
          files: state.treeFiles, activePath: state.activePath,
          viewedPaths: state.viewedPaths, collapsed: collapsed, jump: input.actions.jumpToFile),
        in: context)
    }
    invalidateMeasurement()
  }

  override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    CGSize(width: width.value, height: limit.height ?? 0)
  }

  override func arrange(in rect: CGRect) {
    body.place(in: rect)
    let handle = rect.divided(atDistance: 6, from: isLayoutRightToLeft ? .minXEdge : .maxXEdge)
    resize.place(in: handle.slice)
  }
}

private final class TreeResizeHandle: NativeView {
  var change: (@MainActor (CGFloat) -> Void)?
  #if os(macOS)
    private var previous: CGFloat?
  #endif

  override init(frame: CGRect) {
    super.init(frame: frame)
    describeContent("Resize file list")
    #if os(macOS)
      setAccessibilityElement(true)
      setAccessibilityRole(.splitter)
    #else
      isAccessibilityElement = true
      accessibilityTraits = .adjustable
      addGestureRecognizer(UIPanGestureRecognizer(target: self, action: #selector(drag)))
    #endif
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  #if os(macOS)
    override func resetCursorRects() {
      addCursorRect(bounds, cursor: .resizeLeftRight)
    }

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
    @objc private func drag(_ gesture: UIPanGestureRecognizer) {
      guard gesture.state == .changed else { return }
      change?(gesture.translation(in: window).x)
      gesture.setTranslation(.zero, in: window)
    }
    override func accessibilityIncrement() { change?(isLayoutRightToLeft ? -16 : 16) }
    override func accessibilityDecrement() { change?(isLayoutRightToLeft ? 16 : -16) }
  #endif
}

/// Path filters share the same native search control in the tree and the inline toolbar.
struct PullRequestPathFilterField {
  let value: String
  let set: (@MainActor (String) -> Void)?

  func show(in slot: NativeSlot, context: NativeViewContext) {
    var small = context
    #if os(macOS)
      small.controlSize = .small
    #endif
    let field = SearchField(
      "Filter files…",
      text: NativeValue(get: { value }, set: { set?($0) }), identifier: "pr-path-filter",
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
      slot.content = NativeStack(insets: .init(Theme.Spacing.small), views: [controls])
    }
    controls.control.describeContent("Filter changed files")
  }
}

/// The file glyph carrying how a file changed, as the web's `STATUS_META`.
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
