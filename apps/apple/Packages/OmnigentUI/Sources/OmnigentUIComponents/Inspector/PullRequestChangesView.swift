import Foundation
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
  private var input: PullRequestChangesView?
  private var ctx = NativeViewContext()
  private var manualSidebar: Bool?
  private let width = NativeValue<CGFloat>.local(192)
  private var inlineFilterOpen = false
  private let (findFocused, notices) = (NativeValue<Bool>.local(false), NativeSlot())
  private let (bar, inline, filter) = (PullRequestChangesToolbar(), NativeSlot(), NativeSlot())
  private let (commit, tree) = (NativeSlot(), NativeSlot())
  private let divider = contentDivider(vertical: true)
  private let document = NativeSlot()
  private var showingDiff = false
  private let failure = NativeSlot()
  private var showsSidebar: Bool { manualSidebar ?? !isCompactHorizontalSizeClass }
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
      guard let self, self.manualSidebar == nil, let input = self.input else { return }
      self.inlineFilterOpen = !self.showsSidebar && !input.state.pathFilter.isEmpty
      self.refreshSidebar(input)
    }
  }
  func show(_ input: PullRequestChangesView, in ctx: NativeViewContext) {
    (self.input, self.ctx) = (input, ctx)
    notices.content = buildNotices(input.state, actions: input.actions, in: ctx)
    commit.content = input.state.commitBar.map {
      NativeStack(views: [prCommitBar($0, actions: input.actions, in: ctx), contentDivider()])
    }
    refreshSidebar(input)
    updateDocument(input)
    if input.state.localCommentsFailed {
      let row = prRow(insets: .init(Theme.Spacing.small))
      row.append(ctx.prLabel("Local comments could not be loaded.", color: .primaryText), share: 1)
      if let retry = input.actions.retryLocalComments {
        row.append(ContentAction("Retry", in: ctx, action: retry))
      }
      failure.content = row
    } else {
      failure.content = nil
    }
    requestLayout()
  }
  private func buildNotices(
    _ state: PullRequestChangesState, actions: PullRequestChangesActions, in ctx: NativeViewContext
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
        notice.append(ContentAction("Load more conversations", in: ctx, action: load))
      }
      if let text = state.reviewNotice {
        notice.append(ctx.prLabel(text, color: Theme.failure.resolve(in: ctx)), share: 1)
      }
    }
    if let text = state.listingNotice { addRow().append(ctx.prLabel(text), share: 1) }
    if let text = state.coverageNote {
      addRow().append(ctx.prLabel(text, style: .caption1), share: 1)
    }
    if state.showsResetNotice {
      let reset = addRow().named("pr-viewed-reset")
      reset.append(
        ctx.prLabel("New commits since you last viewed — changed files lost their viewed marks."),
        share: 1)
      if let dismiss = actions.dismissResetNotice {
        reset.append(ContentAction("Dismiss", in: ctx, action: dismiss))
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
          self.manualSidebar = !self.showsSidebar
          self.inlineFilterOpen = !self.showsSidebar && !input.state.pathFilter.isEmpty
          self.refreshSidebar(input)
        },
        toggleInline: { [weak self] in
          guard let self, let input = self.input else { return }
          self.inlineFilterOpen.toggle()
          if !self.inlineFilterOpen { input.actions.setPathFilter?("") }
          self.refreshSidebar(input)
        }, in: ctx)
    }
    inline.isHidden =
      showsSidebar || !inlineFilterOpen || !input.state.offersFilter || input.showsCommits
    if !inline.isHidden {
      showPathFilter(input.state.pathFilter, set: input.actions.setPathFilter, in: filter, ctx: ctx)
    }
    let hideTree = !showsSidebar || input.showsCommits
    (tree.isHidden, divider.isHidden) = (hideTree, hideTree)
    if !hideTree {
      tree.reuse { RequestFileTree() }.show(
        input.state, actions: input.actions, width: width, in: ctx)
    }
    invalidateMeasurement()
  }
  private func updateDocument(_ input: PullRequestChangesView) {
    switch input.state.body {
    case .commits(let state):
      showingDiff = false
      document.reuse { RequestCommitContent() }.show(state, actions: input.actions, in: ctx)
    case .message(let text, let loading, let action):
      showingDiff = false
      let body = prCol(insets: .init(Theme.Spacing.large), alignment: .center)
      if loading { body.append(inspectorSpinner()) }
      body.append(ctx.prLabel(text))
      if let action { body.append(ContentAction(action.title, in: ctx, action: action.run)) }
      document.content = inspectorCentered(body)
    case .diff(let diff):
      let list = StackedDiffList(content: diff, actions: input.actions.diff)
      document.mountOrUpdate(
        keeping: showingDiff, make: { list.makeView(in: ctx) }, update: { list.update($0, in: ctx) }
      )
      showingDiff = true
    }
  }
  private var canFind: Bool {
    input?.state.find != nil && input?.actions.setFindOpen != nil && !ctx.isTabContentHidden
      && ctx.isEnabled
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
  private let (mode, since, buttons) = (NativeSlot(), NativeSlot(), NativeSlot())
  private let (progress, options, find) = (NativeSlot(), NativeSlot(), RequestFindBar())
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
    in ctx: NativeViewContext
  ) {
    let (state, actions) = (input.state, input.actions)
    mode.isHidden = !state.offersCommits || actions.showCommits == nil
    if !mode.isHidden, let show = actions.showCommits {
      let segments = ContentSegments(
        "Show changes or commits", labels: ["Changes", "Commits"],
        selection: NativeValue({ state.showsCommitList ? 1 : 0 }, { show($0 == 1) }), in: ctx)
      segments.content?.identify("pr-changes-mode")
      mode.content = segments
    }
    since.isHidden = state.changesSince == nil
    if let value = state.changesSince {
      PullRequestChangesSincePicker(state: value, actions: actions).mount(in: since, context: ctx)
    }
    let bar = prRow()
    if state.showsFileControls {
      bar.append(
        ctx.prIcon(
          sidebar ? "Hide file list" : "Show file list",
          sidebar ? "controls.sidebar.leading" : "controls.sidebar.squares.leading",
          action: toggleSidebar))
    }
    if state.canNavigateThreads, let navigate = actions.navigateThread {
      for (label, symbol, next) in [
        ("Previous unresolved conversation", "chevron.up", false),
        ("Next unresolved conversation", "chevron.down", true),
      ] { bar.append(ctx.prIcon(label, symbol) { navigate(next) }) }
    }
    if state.showsFileControls, !sidebar, state.offersFilter, !input.showsCommits {
      bar.append(
        ctx.prIcon(
          inline ? "Hide file filter" : "Show file filter", "line.3.horizontal.decrease",
          action: toggleInline))
    }
    if let findState = state.find, !findState.isOpen, let setOpen = actions.setFindOpen {
      bar.append(
        ctx.prIcon("Find in changes", "magnifyingglass", id: "pr-find-open") {
          focus.value = true
          setOpen(true)
        })
    }
    (buttons.content, buttons.isHidden) = (bar, bar.subviews.isEmpty)
    progress.display(
      state.progress.map { viewedProgressView($0, setHide: actions.setHideViewed, in: ctx) })
    let trailing = prRow()
    if state.isLoadingThreads {
      trailing.append(ctx.prLabel("Loading review threads", style: .caption1))
      trailing.append(inspectorSpinner(compact: true))
    }
    if state.showsFileControls, !input.showsCommits {
      if let setLayout = actions.setLayout {
        let split = state.layout == .split
        trailing.append(
          ctx.prIcon(
            split ? "Switch to unified view" : "Switch to split view",
            split ? "rectangle.split.1x2" : "rectangle.split.2x1", id: "pr-diff-layout"
          ) { setLayout(split ? .unified : .split) })
      }
      if let toggleAll = actions.toggleAll {
        trailing.append(
          ctx.prIcon(
            state.allCollapsed ? "Expand all diffs" : "Collapse all diffs",
            state.allCollapsed ? "rectangle.expand.vertical" : "rectangle.compress.vertical",
            action: toggleAll))
      }
    }
    (options.content, options.isHidden) = (trailing, trailing.subviews.isEmpty)
    let findOpen = state.find?.isOpen == true
    (find.isHidden, divider.isHidden) = (!findOpen, !findOpen)
    if let findState = state.find, findOpen {
      find.show(findState, actions: actions, focused: focus, in: ctx)
    } else {
      focus.value = false
    }
    invalidateMeasurement()
  }
}
private func viewedProgressView(
  _ progress: PullRequestViewedProgress, setHide: (@MainActor (Bool) -> Void)?,
  in ctx: NativeViewContext
) -> NativeView {
  let bar = makeProgressBar(fraction: Double(progress.viewed) / Double(max(progress.total, 1)))
  bar.describeContent("Files viewed")
  let row = FlowLayout(
    spacing: Theme.Spacing.small,
    views: [
      ctx.prLabel(progress.label, style: .caption1),
      NativeStack(alignment: .center, views: [SizedContent(bar, width: 48)]),
    ])
  if let setHide {
    row.addSubview(
      ctx.prCheck("Hide viewed", isOn: progress.hideViewed) { setHide(!progress.hideViewed) })
  }
  return row.named("pr-viewed-progress")
}
extension NativeViewContext {
  func prCheck(
    _ title: String, isOn: Bool, label: String? = nil, buttonStyle: Bool = false,
    toggle: @escaping @MainActor () -> Void
  ) -> ContentAction {
    let button = prAction(title, label: label ?? title, action: toggle)
    applyCheckbox(button, isOn: isOn, buttonStyle: buttonStyle, in: self)
    return button
  }
}
private final class RequestFindBar: NativeSlot {
  private let (field, status, controls) = (NativeSlot(), NativeSlot(), NativeSlot())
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
    focused: NativeValue<Bool>, in ctx: NativeViewContext
  ) {
    field.mount(
      SearchField(
        "Find in changes…",
        text: NativeValue({ state.query }, { actions.setFindQuery?($0) }),
        identifier: "pr-find-field", isFocused: focused,
        submit: { actions.stepFind?(!isShiftHeld) },
        escape: {
          focused.value = false
          actions.setFindOpen?(false)
          return true
        }), in: ctx)
    (field.content as? BoundControl<SearchField>)?.control.describeContent("Find in changes")
    let messages = prRow([
      contentLabel(
        state.status, font: .monospacedDigit(size: ctx.font(.caption1).pointSize),
        color: .secondaryText
      ).named("pr-find-status")
    ])
    if let hidden = state.hidden {
      messages.append(ctx.prLabel(hidden, style: .caption1))
      if let show = actions.showHidden {
        messages.append(ContentAction("Show", in: ctx, action: show))
      }
    }
    status.content = messages
    let buttons = prRow()
    for (title, label, selected, toggle) in [
      ("Aa", "Match case", state.matchCase, actions.toggleMatchCase),
      (".*", "Regular expression", state.regex, actions.toggleRegex),
    ] {
      let control = ctx.prCheck(title, isOn: selected, label: label, buttonStyle: true) {
        toggle?()
      }
      control.isEnabled = ctx.isEnabled && toggle != nil
      control.explain(label)
      buttons.append(control)
    }
    for next in [false, true] {
      buttons.append(
        ctx.prIcon(
          next ? "Next match" : "Previous match", next ? "chevron.down" : "chevron.up",
          enabled: ctx.isEnabled && state.total > 0
        ) { actions.stepFind?(next) })
    }
    buttons.append(ctx.prIcon("Close find", "xmark") { actions.setFindOpen?(false) })
    controls.content = buttons
  }
}
private final class RequestFileTree: NativeLayoutView {
  static let widths: ClosedRange<CGFloat> = 140...560
  private let (filter, list, resize) = (NativeSlot(), NativeSlot(), TreeResizeHandle())
  private let collapsed = NativeValue<Set<String>>.local([])
  private var width = NativeValue<CGFloat>.local(192)
  private let body = NativeStack()
  override init(frame: CGRect) {
    super.init(frame: frame)
    body.append(filter)
    body.append(list, share: 1)
    addSubviews([body, resize])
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
    width: NativeValue<CGFloat>, in ctx: NativeViewContext
  ) {
    (self.width, filter.isHidden) = (width, !state.offersFilter)
    if state.offersFilter {
      showPathFilter(state.pathFilter, set: actions.setPathFilter, in: filter, ctx: ctx)
    }
    if state.treeLoading {
      list.content = inspectorCentered(inspectorSpinner())
    } else if let message = state.treeMessage {
      list.content = NativeScrollPane(content: prPadded(ctx.prLabel(message)))
    } else {
      list.mount(
        PullRequestFileOutline(
          files: state.treeFiles, activePath: state.activePath, viewedPaths: state.viewedPaths,
          collapsed: collapsed, jump: actions.jumpToFile), in: ctx)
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
  private func nudge(_ forward: Bool) {
    change?((isLayoutRightToLeft ? -16 : 16) * (forward ? 1 : -1))
  }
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
      nudge(true)
      return true
    }
    override func accessibilityPerformDecrement() -> Bool {
      nudge(false)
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
    override func accessibilityIncrement() { nudge(true) }
    override func accessibilityDecrement() { nudge(false) }
  #endif
}
private func showPathFilter(
  _ value: String, set: (@MainActor (String) -> Void)?, in slot: NativeSlot,
  ctx: NativeViewContext
) {
  let small = smallControlContext(ctx)
  let field = SearchField(
    "Filter files…", text: NativeValue({ value }, { set?($0) }), identifier: "pr-path-filter",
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
    _ button: ContentAction, isOn: Bool, buttonStyle: Bool, in ctx: NativeViewContext
  ) {
    button.setButtonType(buttonStyle ? .pushOnPushOff : .switch)
    button.setSmallControlSize()
    (button.isBordered, button.state, button.contentTintColor) = (
      buttonStyle, isOn ? .on : .off, nil
    )
    if buttonStyle {
      button.font = .monospaced(size: ctx.font(.caption1).pointSize, weight: .semibold)
    }
  }
  private var isShiftHeld: Bool { NSApp.currentEvent?.modifierFlags.contains(.shift) ?? false }
  private func smallControlContext(_ ctx: NativeViewContext) -> NativeViewContext {
    var small = ctx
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
    _ button: ContentAction, isOn: Bool, buttonStyle: Bool, in ctx: NativeViewContext
  ) {
    button.isSelected = isOn
    button.configuration?.background.backgroundColor =
      isOn ? ctx.controlAccent.withAlphaComponent(0.17) : nil
    button.accessibilityValue = isOn ? "On" : "Off"
  }
  private var isShiftHeld: Bool { false }
  private func smallControlContext(_ ctx: NativeViewContext) -> NativeViewContext { ctx }
#endif
struct PullRequestCommitHistory {
  static let openInTabTitle = "Open Commit in New Tab"
  let rows: [PullRequestCommitRow]
  let open: (@MainActor (String) -> Void)?
  let openInTab: (@MainActor (String) -> Void)?
  func activate(_ sha: String, newTab: Bool) {
    guard let open else { return }
    (newTab ? openInTab ?? open : open)(sha)
  }
}
extension PullRequestCommitRow {
  nonisolated var historyTitle: String { title.isEmpty ? sha : title }
  func historyLabel(now: Date) -> String {
    [historyTitle, shortSha, author, authoredDate.map { Theme.relativeDate($0, now: now) }]
      .compactMap(\.self).joined(separator: ", ")
  }
}
final class RequestCommitContent: NativeLayoutView {
  private let (header, search, list) = (NativeSlot(), NativeSlot(), NativeSlot())
  private let controls = NativeStack()
  override init(frame: CGRect) {
    super.init(frame: frame)
    controls.setViews([header, prPadded(search, divider: true)])
    let stack = NativeStack(views: [controls])
    stack.append(list, share: 1)
    addSubview(stack)
    identify("pr-commits")
  }
  func show(
    _ state: PullRequestCommitsState, actions: PullRequestChangesActions, in ctx: NativeViewContext
  ) {
    controls.isHidden =
      state.isUnavailable || (state.commits.isEmpty && (state.error != nil || state.isLoading))
    if state.isUnavailable {
      message("Commits are unavailable.", in: ctx)
    } else if let error = state.error, state.commits.isEmpty {
      message(error, failure: true, in: ctx)
    } else if state.isLoading, state.commits.isEmpty {
      list.content = inspectorCentered(inspectorSpinner(), ctx.prLabel("Loading commits…"))
    } else {
      header.content = heading(state, in: ctx)
      search.mount(
        SearchField(
          "Find commits…", text: NativeValue({ state.query }, { actions.setCommitQuery?($0) }),
          escape: {
            guard !state.query.isEmpty else { return false }
            actions.setCommitQuery?("")
            return true
          }), in: ctx)
      (search.content as? BoundControl<SearchField>)?.control.describeContent("Find commits")
      let visible = PullRequestCommitRow.filter(state.commits, query: state.query)
      if state.commits.isEmpty {
        message("No commits", in: ctx)
      } else if visible.isEmpty {
        let among = state.hasMore ? " among the first \(state.limit)" : ""
        message("No commits match \"\(state.query.trimmedSpaces)\"\(among)", in: ctx)
      } else {
        list.reuse { PullRequestCommitListView() }.update(
          PullRequestCommitHistory(
            rows: visible, open: actions.openCommit, openInTab: actions.openCommitInTab),
          environment: ctx)
      }
    }
    requestLayout()
  }
  private func heading(_ state: PullRequestCommitsState, in ctx: NativeViewContext) -> NativeView {
    let count = state.commits.count == 1 ? "1 commit" : "\(state.commits.count) commits"
    let row = prRow(
      insets: .init(Theme.Spacing.small),
      [
        ctx.prLabel("History", style: .headline, color: .primaryText),
        ctx.prLabel(count, weight: .medium, color: .primaryText),
      ])
    row.appendSpace()
    if state.hasMore {
      row.append(
        ctx.prLabel("History limited to \(state.limit) commits", style: .caption1), share: 1)
    }
    let column = NativeStack(views: [row, contentDivider()])
    if let error = state.error {
      column.append(
        prPadded(
          ctx.prLabel(error, style: .caption1, color: Theme.failure.resolve(in: ctx)), divider: true
        ))
    }
    return column
  }
  private func message(_ text: String, failure: Bool = false, in ctx: NativeViewContext) {
    list.content = prPadded(
      ctx.prLabel(text, color: failure ? Theme.failure.resolve(in: ctx) : .secondaryText),
      Theme.Spacing.medium)
  }
}
func prCommitBar(
  _ state: PullRequestCommitBarState, actions: PullRequestChangesActions, in ctx: NativeViewContext
) -> NativeView {
  let row = prRow(
    insets: .init(horizontal: Theme.Spacing.small, vertical: Theme.Spacing.extraSmall))
  if let back = actions.backToCommits {
    row.append(ctx.prAction("Back", label: "Back to commits", action: back))
  }
  let title = ctx.prLabel(state.title ?? "Commit", color: .primaryText, lines: 1)
  title.explain(state.title)
  row.append(title, share: 1)
  row.append(
    contentLabel(
      String(state.sha.prefix(7)), font: .monospaced(size: ctx.font(.caption1).pointSize),
      color: .secondaryText))
  for (label, symbol, sha) in [
    ("Previous commit", "chevron.up", state.previous),
    ("Next commit", "chevron.down", state.next),
  ] {
    row.append(
      ctx.prIcon(label, symbol, enabled: ctx.isEnabled && sha != nil) {
        if let sha { actions.openCommit?(sha) }
      })
  }
  return row.named("pr-commit-bar")
}
struct PullRequestChangesSincePicker: PRMountable {
  let state: PullRequestChangesSinceState
  let actions: PullRequestChangesActions
  func makeHost(in ctx: NativeViewContext) -> RequestSincePicker { RequestSincePicker() }
}
final class RequestSincePicker: NativeSlot, PRViewHost {
  private let (popover, list) = (PullRequestPopover(), PullRequestSinceListView())
  func show(_ input: PullRequestChangesSincePicker, in ctx: NativeViewContext) {
    let button = reuse { ContentAction(input.state.label, symbol: "chevron.down", in: ctx) {} }
    button.configureAccessibility(
      id: "pr-changes-since", label: "Changes since", value: input.state.label,
      help: "Changes since")
    button.setToolTip("Changes since")
    button.isEnabled = ctx.isEnabled
    button.setTrailingImageTitle(input.state.label)
    button.invoke = { [weak self, weak button] in
      guard let self, let button else { return }
      if popover.isShown {
        popover.close()
      } else {
        refresh(input, in: ctx)
        popover.present(
          list, size: list.contentSizeThatFits(), from: button, compact: true, in: ctx)
        input.actions.openSince?()
      }
    }
    if popover.isShown { refresh(input, in: ctx) }
  }
  private func refresh(_ input: PullRequestChangesSincePicker, in ctx: NativeViewContext) {
    list.update(input.state, environment: ctx) { [weak self] sha in
      input.actions.setSince?(sha)
      self?.popover.close()
    }
    popover.resize(list.contentSizeThatFits())
  }
}
final class PullRequestCommitListView: NativeLayoutView {
  let list = NativeListView<Int, String>(style: .plain, rowHeight: .fixed(52))
  private var history: PullRequestCommitHistory?
  private var commits: [String: PullRequestCommitRow] = [:]
  private var style: CommitHistoryRowView.Style?
  override init(frame: CGRect) {
    super.init(frame: frame)
    addSubview(list)
    prConfigureList(list, label: "Commit history", reuseID: "commit-row")
    list.canSelect = { [weak self] _ in self?.history?.open != nil }
    list.onActivate = { [weak self] sha, activation in
      self?.history?.activate(sha, newTab: activation.commandModifier)
    }
    list.typeSelectString = { [weak self] sha in self?.commits[sha]?.historyTitle }
    list.contextMenu = { [weak self] sha in
      guard let openInTab = self?.history?.openInTab else { return [] }
      return [NativeListAction(title: PullRequestCommitHistory.openInTabTitle) { openInTab(sha) }]
    }
    list.makeRow = { _ in CommitHistoryRowView() }
    list.configureRow = { [weak self] view, sha, _ in
      guard let self, let history = self.history, let style = self.style,
        let commit = self.commits[sha], let cell = view as? CommitHistoryRowView
      else { return }
      cell.show(commit, style: style, history: history, now: .now)
    }
  }
  func update(_ next: PullRequestCommitHistory, environment env: NativeViewContext) {
    history = next
    commits = Dictionary(next.rows.map { ($0.sha, $0) }, uniquingKeysWith: { first, _ in first })
    let nextStyle = CommitHistoryRowView.Style(env)
    if style?.rowHeight != nextStyle.rowHeight { list.rowHeight = .fixed(nextStyle.rowHeight) }
    style = nextStyle
    list.apply(rows: next.rows.map(\.sha))
  }
}
typealias MacCommitHistoryCell = CommitHistoryRowView
final class CommitHistoryRowView: PullRequestPressableRow {
  struct Style: Equatable {
    let titleFont: PlatformFont
    let detailFont: PlatformFont
    let surface: PlatformColor
    let border: PlatformColor
    let text: PlatformColor
    let secondary: PlatformColor
    let rightToLeft: Bool
    let borderWidth: CGFloat
    init(_ env: NativeViewContext) {
      (titleFont, detailFont) = (env.font(.callout), env.font(.caption1))
      surface = ThemeColor.surface.resolve(in: env)
      border = ThemeColor.border.resolve(in: env)
      text = ThemeColor.primary.resolve(in: env)
      secondary = ThemeColor.secondary.resolve(in: env)
      rightToLeft = env.isRightToLeft
      borderWidth = env.colorSchemeContrast == .increased ? 1.5 : 0.5
    }
    var rowHeight: CGFloat {
      titleFont.lineHeight + detailFont.lineHeight + Theme.Spacing.tiny + 4 * Theme.Spacing.small
    }
  }
  private var (style, commit): (Style?, PullRequestCommitRow?) = (nil, nil)
  private var dateText: String?
  private var heading = NSAttributedString(string: "")
  private var details = NSAttributedString(string: "")
  private var open: (@MainActor (String) -> Void)?
  private var openInTab: (@MainActor (String) -> Void)?
  override init(frame: CGRect) {
    super.init(frame: frame)
    makeTransparentDrawing(redraw: true)
    configureAccessibility(role: .button, isElement: true)
    attachContextMenu { [weak self] in
      guard let self, let openInTab = self.openInTab, let sha = self.commit?.sha else { return [] }
      return [NativeMenuItem(title: PullRequestCommitHistory.openInTabTitle) { openInTab(sha) }]
    }
  }
  func show(
    _ commit: PullRequestCommitRow, style: Style, history: PullRequestCommitHistory, now: Date
  ) {
    let (hadOpen, hadTab) = (open != nil, openInTab != nil)
    (open, openInTab) = (history.open, history.openInTab)
    let nextDate = commit.authoredDate.map { Theme.relativeDate($0, now: now) }
    guard
      self.commit != commit || self.style != style || dateText != nextDate
        || hadOpen != (open != nil) || hadTab != (openInTab != nil)
    else { return }
    (self.commit, self.style, dateText) = (commit, style, nextDate)
    let p = prParagraph(rtl: style.rightToLeft)
    heading = prText(commit.historyTitle, font: style.titleFont, color: style.text, paragraph: p)
    let value = NSMutableAttributedString(
      attributedString: prText(
        commit.shortSha, font: .monospaced(size: style.detailFont.pointSize),
        color: style.secondary, paragraph: p))
    for field in [commit.author, nextDate].compactMap(\.self) {
      value.append(
        prText("  " + field, font: style.detailFont, color: style.secondary, paragraph: p))
    }
    details = value
    configureAccessibility(
      id: "pr-commit-\(commit.shortSha)", label: commit.historyLabel(now: now), role: .button)
    setToolTip(commit.authoredDate?.formatted(date: .abbreviated, time: .shortened))
    setAccessibilityActive(open != nil)
    let actions: [(name: String, perform: @MainActor @Sendable () -> Bool)] =
      openInTab == nil
      ? []
      : [
        (
          PullRequestCommitHistory.openInTabTitle,
          { @MainActor [weak self] in self?.openTab() ?? false }
        )
      ]
    setCustomAccessibilityActions(actions)
    setNeedsRedraw()
  }
  override func draw(_ rect: CGRect) {
    guard let style, let cg = currentGraphicsContext else { return }
    let (edge, inset) = (Theme.Spacing.medium, Theme.Spacing.small)
    let axis = style.rightToLeft ? bounds.maxX - edge : bounds.minX + edge
    cg.saveGState()
    defer { cg.restoreGState() }
    if open == nil { cg.setAlpha(0.5) }
    cg.setFillColor(style.text.withAlphaComponent(0.13).cgColor)
    cg.fill(CGRect(x: axis - 0.5, y: inset, width: 1, height: max(0, bounds.height - 2 * inset)))
    cg.setFillColor(style.secondary.cgColor)
    cg.fillEllipse(in: CGRect(x: axis - 3.5, y: bounds.midY - 3.5, width: 7, height: 7))
    var card = bounds.insetBy(dx: edge, dy: inset)
    card.size.width = max(0, card.width - inset - 1)
    if !style.rightToLeft { card.origin.x += inset + 1 }
    guard card.width > 2 * inset else { return }
    let path = CGMutablePath()
    path.addRoundedRect(in: card, cornerWidth: Theme.Radius.small, cornerHeight: Theme.Radius.small)
    cg.addPath(path)
    cg.setFillColor(style.surface.cgColor)
    cg.setStrokeColor(style.border.cgColor)
    cg.setLineWidth(style.borderWidth)
    cg.drawPath(using: .fillStroke)
    let text = card.insetBy(dx: inset, dy: 0)
    let (titleH, detailH) = (style.titleFont.lineHeight, style.detailFont.lineHeight)
    let titleTop = text.midY - (titleH + Theme.Spacing.tiny + detailH) / 2
    heading.draw(in: CGRect(x: text.minX, y: titleTop, width: text.width, height: titleH))
    details.draw(
      in: CGRect(
        x: text.minX, y: titleTop + titleH + Theme.Spacing.tiny, width: text.width, height: detailH)
    )
  }
  private func openTab() -> Bool {
    guard let openInTab, let sha = commit?.sha else { return false }
    openInTab(sha)
    return true
  }
  override func performAccessibilityPress() -> Bool {
    guard let open, let sha = commit?.sha else { return false }
    open(sha)
    return true
  }
}
struct PullRequestSinceOptions {
  nonisolated enum Row: Hashable {
    case base
    case commit(PullRequestCommitRow, numberPrefix: String = "#")
    case note(String)
    case failure(String)
    case loading
    var label: String {
      switch self {
      case .base: "PR base (all changes)"
      case .commit(let commit, let prefix):
        [commit.headOfLabel(numberPrefix: prefix), commit.shortSha, commit.historyTitle]
          .compactMap(\.self).joined(separator: ", ")
      case .note(let text), .failure(let text): text
      case .loading: "Loading commits\u{2026}"
      }
    }
    var isChoice: Bool {
      if case .base = self { return true }
      if case .commit = self { return true }
      return false
    }
    func choose(_ select: (String?) -> Void) {
      if case .base = self { select(nil) } else if case .commit(let c, _) = self { select(c.sha) }
    }
    func isCurrent(_ selected: String?) -> Bool {
      if case .base = self { return selected == nil }
      if case .commit(let c, _) = self { return c.sha == selected }
      return false
    }
  }
  let state: PullRequestChangesSinceState
  private let prefix: [Row]
  init(_ state: PullRequestChangesSinceState) {
    self.state = state
    var items: [Row] = [.base]
    if let note = state.limitNote { items.append(.note(note)) }
    if let error = state.error { items.append(.failure("\(error) Open this list again to retry.")) }
    if state.isLoading && state.commits.isEmpty { items.append(.loading) }
    prefix = items
  }
  var count: Int { prefix.count + state.commits.count }
  subscript(index: Int) -> Row {
    index < prefix.count
      ? prefix[index]
      : .commit(state.commits[index - prefix.count], numberPrefix: state.numberPrefix)
  }
  var allRows: [Row] {
    prefix + state.commits.map { .commit($0, numberPrefix: state.numberPrefix) }
  }
  func size(for proposal: ControlSizeLimit, style: Style) -> CGSize {
    let width = max(280, min(420, proposal.width ?? 360))
    let notes = prefix.reduce(CGFloat.zero) { $0 + style.height(of: $1, width: width) }
    return CGSize(
      width: width, height: min(320, notes + CGFloat(state.commits.count) * style.rowHeight))
  }
  struct Style: Equatable {
    let font: PlatformFont
    let caption: PlatformFont
    let text: PlatformColor
    let secondary: PlatformColor
    let failure: PlatformColor
    let tint: PlatformColor
    init(_ env: NativeViewContext) {
      (font, caption) = (env.font(.callout), env.font(.caption1))
      text = ThemeColor.primary.resolve(in: env)
      secondary = ThemeColor.secondary.resolve(in: env)
      failure = Theme.failure.resolve(in: env)
      tint = ThemeColor.controlTint.resolve(in: env)
    }
    var rowHeight: CGFloat {
      let height = font.lineHeight + Theme.Spacing.extraSmall * 2
      return platformValue(mac: height, ios: max(44, height))
    }
    func height(of row: Row, width: CGFloat) -> CGFloat {
      switch row {
      case .failure, .note:
        title(for: row).prHeight(for: width - Theme.Spacing.small * 2) + Theme.Spacing.extraSmall
          * 2
      default: rowHeight
      }
    }
    func title(for row: Row) -> NSAttributedString {
      switch row {
      case .commit(let commit, let prefix):
        let result = NSMutableAttributedString(string: "")
        if let headOf = commit.headOfLabel(numberPrefix: prefix) {
          result.append(
            NSAttributedString(
              string: " \(headOf) ",
              attributes: [
                .font: caption, .foregroundColor: PlatformColor.white, .backgroundColor: tint,
              ]))
          result.append(prText("  ", font: caption, color: secondary))
        }
        result.append(
          prText(
            commit.shortSha + "  ", font: .monospaced(size: caption.pointSize), color: secondary))
        result.append(prText(commit.historyTitle, font: font, color: text))
        return result
      case .base: return prText(row.label, font: font, color: text)
      case .failure: return prText(row.label, font: caption, color: failure)
      case .loading, .note: return prText(row.label, font: caption, color: secondary)
      }
    }
  }
}
final class PullRequestSinceListView: NativeLayoutView {
  let list = NativeListView<Int, PullRequestSinceOptions.Row>(
    style: .plain, rowHeight: .automatic(estimated: 30))
  private var options: PullRequestSinceOptions?
  private var style: PullRequestSinceOptions.Style?
  private var select: ((String?) -> Void)?
  override init(frame: CGRect) {
    super.init(frame: frame)
    addSubview(list)
    prConfigureList(list, label: "Changes since", reuseID: "since-option")
    list.canSelect = { $0.isChoice }
    list.typeSelectString = { $0.label }
    list.onActivate = { [weak self] row, _ in if let select = self?.select { row.choose(select) } }
    list.rowHeight = .measured(estimated: 30) { [weak self] row, width in
      self?.style?.height(of: row, width: width) ?? 30
    }
    list.makeRow = { _ in PullRequestSinceRowView() }
    list.configureRow = { [weak self] view, row, _ in
      guard let self, let style = self.style, let cell = view as? PullRequestSinceRowView else {
        return
      }
      cell.show(row, selected: self.options?.state.selected, style: style)
      cell.choose = { [weak self] in if let select = self?.select { row.choose(select) } }
    }
  }
  func update(
    _ state: PullRequestChangesSinceState, environment env: NativeViewContext,
    select: @escaping (String?) -> Void
  ) {
    self.select = select
    let nextStyle = PullRequestSinceOptions.Style(env)
    guard options?.state != state || style != nextStyle else { return }
    let next = PullRequestSinceOptions(state)
    (options, style) = (next, nextStyle)
    list.apply(rows: next.allRows, forceReload: true)
    invalidateMeasurement()
  }
  override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    guard let options, let style else { return .zero }
    return options.size(for: limit, style: style)
  }
}
typealias MacPullRequestSinceCell = PullRequestSinceRowView
final class PullRequestSinceRowView: PullRequestPressableRow {
  private let title = NativeLabel(lines: 1)
  private let indicator = NativeIcon(symbol: "checkmark", pointSize: 12)
  private let spinner = NativeSpinner(size: .small, spinning: false)
  private let leading = NativeSlot()
  private let rowStack = prRow(
    insets: .init(horizontal: Theme.Spacing.small, vertical: Theme.Spacing.extraSmall))
  private var row: PullRequestSinceOptions.Row = .base
  var choose: (() -> Void)?
  override init(frame: CGRect) {
    super.init(frame: frame)
    for child: NativeView in [title, indicator, spinner] {
      child.configureAccessibility(isElement: false)
    }
    rowStack.append(leading, fixed: 14)
    rowStack.append(title, share: 1)
    addSubview(rowStack)
    configureAccessibility(isElement: true)
  }
  func show(
    _ row: PullRequestSinceOptions.Row, selected: String?, style: PullRequestSinceOptions.Style
  ) {
    self.row = row
    let current = row.isCurrent(selected)
    title.maximumNumberOfLines = row.isChoice ? 1 : 0
    title.attributedText = style.title(for: row)
    indicator.show(symbol: "checkmark", pointSize: 12, tintColor: style.text)
    spinner.isSpinning = row == .loading
    leading.isHidden = !row.isChoice && row != .loading
    leading.content = row == .loading ? spinner : (current ? indicator : nil)
    configureAccessibility(
      label: row.label, role: row.isChoice ? .button : .staticText, selected: current)
    rowStack.invalidateMeasurement()
  }
  override func performAccessibilityPress() -> Bool {
    guard row.isChoice, let choose else { return false }
    choose()
    return true
  }
}
