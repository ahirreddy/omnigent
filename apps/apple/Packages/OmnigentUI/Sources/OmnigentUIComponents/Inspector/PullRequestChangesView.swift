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
  private var (input, ctx) = (nil as PullRequestChangesView?, NativeViewContext())
  private var (manualSidebar, inlineFilterOpen, showingDiff) = (nil as Bool?, false, false)
  private let width = NativeValue<CGFloat>.local(192)
  private let findFocused = NativeValue<Bool>.local(false)
  private let (notices, bar) = (NativeSlot(), PullRequestChangesToolbar())
  private let (inline, filter) = (NativeSlot(), NativeSlot())
  private let (commit, tree) = (NativeSlot(), NativeSlot())
  private let (document, failure) = (NativeSlot(), NativeSlot())
  private let divider = contentDivider(vertical: true)
  private var showsSidebar: Bool { manualSidebar ?? !isCompactHorizontalSizeClass }
  override init(frame: CGRect) {
    super.init(frame: frame)
    identify("pr-changes")
    inline.content = NativeStack(views: [filter, contentDivider()])
    let row = NativeStack(.horizontal, views: [tree, divider])
    row.append(document, share: 1)
    let top: [NativeView] = [notices, bar, inline, commit]
    addSubview(NativeStack.columnFilling(top, fill: row, trailing: [failure]))
    onHorizontalSizeClassChange { [weak self] in
      guard let self, manualSidebar == nil, let input else { return }
      inlineFilterOpen = !showsSidebar && !input.state.pathFilter.isEmpty
      refreshSidebar(input)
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
    let retry = input.actions.retryLocalComments.map { ContentAction("Retry", in: ctx, action: $0) }
    let errLabel = ctx.prLabel("Local comments could not be loaded.", color: .primaryText)
    failure.content =
      input.state.localCommentsFailed ? NativeStack.spread(errLabel, [retry], insets: .small) : nil
    requestLayout()
  }
  private func buildNotices(
    _ state: PullRequestChangesState, actions: PullRequestChangesActions, in ctx: NativeViewContext
  ) -> NativeView {
    let column = NativeStack()
    func addRow() -> NativeStack {
      let row = hRow(insets: .small)
      column.append(row)
      column.append(contentDivider())
      return row
    }
    if state.reviewNotice != nil || state.hasMoreThreads {
      let notice = addRow()
      if state.hasMoreThreads, let load = actions.loadMoreThreads {
        notice.append(ContentAction("Load more conversations", in: ctx, action: load))
      }
      if let text = state.reviewNotice { notice.append(ctx.prErr(text), share: 1) }
    }
    if let text = state.listingNotice { addRow().append(ctx.prLabel(text), share: 1) }
    if let text = state.coverageNote { addRow().append(ctx.prCap(text), share: 1) }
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
    let state = input.state
    bar.isHidden = !input.showsToolbar
    if input.showsToolbar {
      bar.show(
        input, sidebar: showsSidebar, inline: inlineFilterOpen, focus: findFocused,
        toggleSidebar: { [weak self] in
          guard let self, let cur = self.input else { return }
          manualSidebar = !showsSidebar
          inlineFilterOpen = !showsSidebar && !cur.state.pathFilter.isEmpty
          refreshSidebar(cur)
        },
        toggleInline: { [weak self] in
          guard let self, let cur = self.input else { return }
          inlineFilterOpen.toggle()
          if !inlineFilterOpen { cur.actions.setPathFilter?("") }
          refreshSidebar(cur)
        }, in: ctx)
    }
    inline.isHidden = showsSidebar || !inlineFilterOpen || !state.offersFilter || input.showsCommits
    if !inline.isHidden {
      showPathFilter(state.pathFilter, set: input.actions.setPathFilter, in: filter, ctx: ctx)
    }
    let hideTree = !showsSidebar || input.showsCommits
    (tree.isHidden, divider.isHidden) = (hideTree, hideTree)
    if !hideTree {
      tree.reuse(RequestFileTree.init).show(state, actions: input.actions, width: width, in: ctx)
    }
    invalidateMeasurement()
  }
  private func updateDocument(_ input: PullRequestChangesView) {
    switch input.state.body {
    case .commits(let state):
      showingDiff = false
      document.reuse(RequestCommitContent.init).show(state, actions: input.actions, in: ctx)
    case .message(let text, let loading, let action):
      showingDiff = false
      let btn = action.map { ContentAction($0.title, in: ctx, action: $0.run) }
      let items: [NativeView?] = [loading ? inspectorSpinner() : nil, ctx.prLabel(text), btn]
      document.content = inspectorCentered(vCol(items, insets: .large, alignment: .center))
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
  private let (progress, options) = (NativeSlot(), NativeSlot())
  private let (find, divider) = (RequestFindBar(), contentDivider())
  override init(frame: CGRect) {
    super.init(frame: frame)
    let flow = FlowLayout(spacing: Space.small, views: [mode, since, buttons, progress, options])
    content = NativeStack(views: [
      NativeStack(insets: .compactBar, views: [flow]), divider, find, contentDivider(),
    ])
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
      let sel = NativeValue({ state.showsCommitList ? 1 : 0 }, { show($0 == 1) })
      let seg = ContentSegments(
        "Show changes or commits", labels: ["Changes", "Commits"], selection: sel, in: ctx)
      seg.content?.identify("pr-changes-mode")
      mode.content = seg
    }
    since.isHidden = state.changesSince == nil
    if let val = state.changesSince {
      PullRequestChangesSincePicker(state: val, actions: actions).mount(in: since, context: ctx)
    }
    let bar = hRow()
    if state.showsFileControls {
      let (label, sym) =
        sidebar
        ? ("Hide file list", "controls.sidebar.leading")
        : ("Show file list", "controls.sidebar.squares.leading")
      bar.append(ctx.prIcon(label, sym, action: toggleSidebar))
    }
    if state.canNavigateThreads, let nav = actions.navigateThread {
      for (label, sym, next) in [
        ("Previous unresolved conversation", "chevron.up", false),
        ("Next unresolved conversation", "chevron.down", true),
      ] { bar.append(ctx.prIcon(label, sym) { nav(next) }) }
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
      state.progress.map { viewedProgress($0, setHide: actions.setHideViewed, in: ctx) })
    let trailing = hRow()
    if state.isLoadingThreads {
      trailing.append(ctx.prCap("Loading review threads"))
      trailing.append(inspectorSpinner(compact: true))
    }
    if state.showsFileControls, !input.showsCommits {
      if let setLayout = actions.setLayout {
        let split = state.layout == .split
        let (label, sym) =
          split
          ? ("Switch to unified view", "rectangle.split.1x2")
          : ("Switch to split view", "rectangle.split.2x1")
        trailing.append(
          ctx.prIcon(label, sym, id: "pr-diff-layout") { setLayout(split ? .unified : .split) })
      }
      if let toggleAll = actions.toggleAll {
        let (label, sym) =
          state.allCollapsed
          ? ("Expand all diffs", "rectangle.expand.vertical")
          : ("Collapse all diffs", "rectangle.compress.vertical")
        trailing.append(ctx.prIcon(label, sym, action: toggleAll))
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
  private func viewedProgress(
    _ progress: PullRequestViewedProgress, setHide: (@MainActor (Bool) -> Void)?,
    in ctx: NativeViewContext
  ) -> NativeView {
    let fraction = Double(progress.viewed) / Double(max(progress.total, 1))
    #if os(macOS)
      let meter = NSProgressIndicator()
      (meter.isIndeterminate, meter.style) = (false, .bar)
      (meter.maxValue, meter.doubleValue) = (1, fraction)
    #else
      let meter = UIProgressView(progressViewStyle: .default)
      meter.progress = Float(fraction)
    #endif
    meter.describeContent("Files viewed")
    let box = NativeStack(alignment: .center, views: [SizedContent(meter, width: 48)])
    let row = FlowLayout(spacing: Space.small, views: [ctx.prCap(progress.label), box])
    if let setHide {
      row.addSubview(
        ctx.prCheck("Hide viewed", isOn: progress.hideViewed) { setHide(!progress.hideViewed) })
    }
    return row.named("pr-viewed-progress")
  }
}
extension NativeViewContext {
  func prCheck(
    _ title: String, isOn: Bool, label: String? = nil, buttonStyle: Bool = false,
    toggle: @escaping @MainActor () -> Void
  ) -> ContentAction {
    let button = prAction(title, label: label ?? title, action: toggle)
    #if os(macOS)
      button.setButtonType(buttonStyle ? .pushOnPushOff : .switch)
      button.setSmallControlSize()
      (button.isBordered, button.state) = (buttonStyle, isOn ? .on : .off)
      button.contentTintColor = nil
      if buttonStyle {
        button.font = .monospaced(size: font(.caption1).pointSize, weight: .semibold)
      }
    #else
      button.isSelected = isOn
      button.configuration?.background.backgroundColor =
        isOn ? controlAccent.withAlphaComponent(0.17) : nil
      button.accessibilityValue = isOn ? "On" : "Off"
    #endif
    return button
  }
}
private final class RequestFindBar: NativeSlot {
  private let (field, status, controls) = (NativeSlot(), NativeSlot(), NativeSlot())
  override init(frame: CGRect) {
    super.init(frame: frame)
    let flow = FlowLayout(
      spacing: Space.small, views: [SizedContent(field, width: 160), status, controls])
    content = NativeStack(insets: .compactBar, views: [flow])
    identify("pr-find-bar")
  }
  func show(
    _ state: PullRequestFindState, actions: PullRequestChangesActions, focused: NativeValue<Bool>,
    in ctx: NativeViewContext
  ) {
    let query = NativeValue({ state.query }, { actions.setFindQuery?($0) })
    let search = SearchField(
      "Find in changes…", text: query, identifier: "pr-find-field", isFocused: focused,
      submit: {
        #if os(macOS)
          let shifted = NSApp.currentEvent?.modifierFlags.contains(.shift) ?? false
        #else
          let shifted = false
        #endif
        actions.stepFind?(!shifted)
      },
      escape: {
        focused.value = false
        actions.setFindOpen?(false)
        return true
      })
    field.mount(search, in: ctx)
    (field.content as? BoundControl<SearchField>)?.control.describeContent("Find in changes")
    let countFont = NativeFont.monospacedDigit(size: ctx.font(.caption1).pointSize)
    let countLbl = contentLabel(state.status, font: countFont, color: .secondaryText).named(
      "pr-find-status")
    let showBtn =
      state.hidden == nil
      ? nil : actions.showHidden.map { ContentAction("Show", in: ctx, action: $0) }
    status.content = hRow([countLbl, state.hidden.map { ctx.prCap($0) }, showBtn])
    let buttons = hRow()
    for (title, label, selected, toggle) in [
      ("Aa", "Match case", state.matchCase, actions.toggleMatchCase),
      (".*", "Regular expression", state.regex, actions.toggleRegex),
    ] {
      let ctrl = ctx.prCheck(title, isOn: selected, label: label, buttonStyle: true) { toggle?() }
      ctrl.isEnabled = ctx.isEnabled && toggle != nil
      ctrl.explain(label)
      buttons.append(ctrl)
    }
    let hasHits = ctx.isEnabled && state.total > 0
    for next in [false, true] {
      let label = next ? "Next match" : "Previous match"
      let sym = next ? "chevron.down" : "chevron.up"
      buttons.append(ctx.prIcon(label, sym, enabled: hasHits) { actions.stepFind?(next) })
    }
    buttons.append(ctx.prIcon("Close find", "xmark") { actions.setFindOpen?(false) })
    controls.content = buttons
  }
}
private final class RequestFileTree: NativeLayoutView {
  static let widths: ClosedRange<CGFloat> = 140...560
  private let (filter, list, resize) = (NativeSlot(), NativeSlot(), TreeResizeHandle())
  private let (collapsed, body) = (NativeValue<Set<String>>.local([]), NativeStack())
  private var width = NativeValue<CGFloat>.local(192)
  override init(frame: CGRect) {
    super.init(frame: frame)
    body.append(filter)
    body.append(list, share: 1)
    addSubviews([body, resize])
    identify("pr-file-tree")
    resize.change = { [weak self] delta in
      guard let self else { return }
      let adjusted = width.value + (isLayoutRightToLeft ? -delta : delta)
      width.value = min(max(adjusted, Self.widths.lowerBound), Self.widths.upperBound)
      invalidateMeasurement()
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
      let outline = PullRequestFileOutline(
        files: state.treeFiles, activePath: state.activePath, viewedPaths: state.viewedPaths,
        collapsed: collapsed, jump: actions.jumpToFile)
      list.mount(outline, in: ctx)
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
    #if os(macOS)
      setAccessibilityRole(.splitter)
    #else
      accessibilityTraits = .adjustable
      addGestureRecognizer(UIPanGestureRecognizer(target: self, action: #selector(drag)))
    #endif
  }
  @available(*, unavailable) required init?(coder: NSCoder) { nil }
  private func nudge(_ forward: Bool) {
    change?((isLayoutRightToLeft ? -16 : 16) * (forward ? 1 : -1))
  }
  #if os(macOS)
    private var previous: CGFloat?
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
  _ value: String, set: (@MainActor (String) -> Void)?, in slot: NativeSlot, ctx: NativeViewContext
) {
  let small = platformValue(mac: ctx.setting(\.controlSize, .small), ios: ctx)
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
  private static let specs: [ChangedFileKind: (symbol: String, color: NativeColor)] = [
    .added: ("doc.badge.plus", .systemGreen), .modified: ("doc.badge.ellipsis", .systemOrange),
    .deleted: ("doc.badge.minus", .systemRed),
    .renamed: ("arrow.right.doc.on.clipboard", .systemBlue),
  ]
  static func symbol(_ kind: ChangedFileKind) -> String { specs[kind]?.symbol ?? "doc" }
  static func color(_ kind: ChangedFileKind) -> NativeColor { specs[kind]?.color ?? .systemOrange }
}
struct PullRequestCommitHistory {
  static let openInTabTitle = "Open Commit in New Tab"
  let rows: [PullRequestCommitRow]
  let (open, openInTab): ((@MainActor (String) -> Void)?, (@MainActor (String) -> Void)?)
  func activate(_ sha: String, newTab: Bool) {
    if let open { (newTab ? openInTab ?? open : open)(sha) }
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
    addSubview(NativeStack.columnFilling([controls], fill: list))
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
      let query = NativeValue({ state.query }, { actions.setCommitQuery?($0) })
      let field = SearchField("Find commits…", text: query, escape: {
        guard !state.query.isEmpty else { return false }
        actions.setCommitQuery?("")
        return true
      })
      search.mount(field, in: ctx)
      (search.content as? BoundControl<SearchField>)?.control.describeContent("Find commits")
      let visible = PullRequestCommitRow.filter(state.commits, query: state.query)
      if state.commits.isEmpty {
        message("No commits", in: ctx)
      } else if visible.isEmpty {
        let among = state.hasMore ? " among the first \(state.limit)" : ""
        message("No commits match \"\(state.query.trimmedSpaces)\"\(among)", in: ctx)
      } else {
        let history = PullRequestCommitHistory(
          rows: visible, open: actions.openCommit, openInTab: actions.openCommitInTab)
        list.reuse(PullRequestCommitListView.init).update(history, environment: ctx)
      }
    }
    requestLayout()
  }
  private func heading(_ state: PullRequestCommitsState, in ctx: NativeViewContext) -> NativeView {
    let count = state.commits.count == 1 ? "1 commit" : "\(state.commits.count) commits"
    let row = hRow(
      [
        ctx.prLabel("History", style: .headline, color: .primaryText),
        ctx.prLabel(count, weight: .medium, color: .primaryText),
      ], insets: .small)
    row.appendSpace()
    if state.hasMore {
      row.append(ctx.prCap("History limited to \(state.limit) commits"), share: 1)
    }
    let err = state.error.map { prPadded(ctx.prErr($0, style: .caption1), divider: true) }
    return NativeStack(views: [row, contentDivider(), err].compactMap(\.self))
  }
  private func message(_ text: String, failure: Bool = false, in ctx: NativeViewContext) {
    list.content = prPadded(failure ? ctx.prErr(text) : ctx.prLabel(text), Space.medium)
  }
}
func prCommitBar(
  _ state: PullRequestCommitBarState, actions: PullRequestChangesActions, in ctx: NativeViewContext
) -> NativeView {
  let back = actions.backToCommits.map {
    ctx.prAction("Back", label: "Back to commits", action: $0)
  }
  let row = hRow([back], insets: .compactBar)
  let title = ctx.prLabel(state.title ?? "Commit", color: .primaryText, lines: 1)
  title.explain(state.title)
  row.append(title, share: 1)
  let shaFont = NativeFont.monospaced(size: ctx.font(.caption1).pointSize)
  row.append(contentLabel(String(state.sha.prefix(7)), font: shaFont, color: .secondaryText))
  for (label, sym, sha) in [
    ("Previous commit", "chevron.up", state.previous), ("Next commit", "chevron.down", state.next),
  ] {
    row.append(
      ctx.prIcon(label, sym, enabled: ctx.isEnabled && sha != nil) {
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
    let label = input.state.label
    let button = reuse { ContentAction(label, symbol: "chevron.down", in: ctx) {} }
    button.configureAccessibility(
      id: "pr-changes-since", label: "Changes since", value: label, help: "Changes since")
    button.setToolTip("Changes since")
    button.isEnabled = ctx.isEnabled
    button.setTrailingImageTitle(label)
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
  private var commits = [String: PullRequestCommitRow]()
  private var style: CommitHistoryRowView.Style?
  override init(frame: CGRect) {
    super.init(frame: frame)
    addSubview(list)
    prConfigureList(list, label: "Commit history", reuseID: "commit-row")
    list.canSelect = { [weak self] _ in self?.history?.open != nil }
    list.onActivate = { [weak self] sha, act in
      self?.history?.activate(sha, newTab: act.commandModifier)
    }
    list.typeSelectString = { [weak self] sha in self?.commits[sha]?.historyTitle }
    list.contextMenu = { [weak self] sha in
      self?.history?.openInTab.map { open in
        [NativeListAction(title: PullRequestCommitHistory.openInTabTitle) { open(sha) }]
      }
        ?? []
    }
    list.makeRow = { _ in CommitHistoryRowView() }
    list.configureRow = { [weak self] view, sha, _ in
      if let self, let history, let style, let commit = commits[sha],
        let cell = view as? CommitHistoryRowView
      {
        cell.show(commit, style: style, history: history, now: .now)
      }
    }
  }
  func update(_ next: PullRequestCommitHistory, environment env: NativeViewContext) {
    (history, commits) = (next, next.rows.keyed(by: \.sha))
    let nextStyle = CommitHistoryRowView.Style(env)
    if style?.rowHeight != nextStyle.rowHeight { list.rowHeight = .fixed(nextStyle.rowHeight) }
    style = nextStyle
    list.apply(rows: next.rows.map(\.sha))
  }
}
typealias MacCommitHistoryCell = CommitHistoryRowView
final class CommitHistoryRowView: PullRequestPressableRow {
  struct Style: Equatable {
    let (titleFont, detailFont): (PlatformFont, PlatformFont)
    let (surface, border, text, secondary):
      (PlatformColor, PlatformColor, PlatformColor, PlatformColor)
    let (rightToLeft, borderWidth): (Bool, CGFloat)
    init(_ env: NativeViewContext) {
      (titleFont, detailFont) = (env.font(.callout), env.font(.caption1))
      (surface, border) = (env.tint(.surface), env.tint(.border))
      (text, secondary) = (env.tint(.primary), env.tint(.secondary))
      rightToLeft = env.isRightToLeft
      borderWidth = env.colorSchemeContrast == .increased ? 1.5 : 0.5
    }
    var rowHeight: CGFloat {
      titleFont.lineHeight + detailFont.lineHeight + Space.tiny + 4 * Space.small
    }
  }
  private let (rail, dot) = (NativeView(), NativeView())
  private let (heading, details) = (NativeLabel(lines: 1), NativeLabel(lines: 1))
  private let card = vCol(Space.tiny, insets: .small)
  private var (style, commit, dateText): (Style?, PullRequestCommitRow?, String?) = (nil, nil, nil)
  private var open: (@MainActor (String) -> Void)?
  private var openInTab: (@MainActor (String) -> Void)?
  override init(frame: CGRect) {
    super.init(frame: frame)
    card.setViews([heading, details])
    addPassive([rail, dot, card], interactive: false)
    configureAccessibility(role: .button, isElement: true)
    attachContextMenu { [weak self] in
      guard let self, let openInTab, let sha = commit?.sha else { return [] }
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
    let para = prParagraph(rtl: style.rightToLeft)
    heading.attributedText = prText(
      commit.historyTitle, font: style.titleFont, color: style.text, paragraph: para)
    let shaFont = NativeFont.monospaced(size: style.detailFont.pointSize)
    let value = NSMutableAttributedString(
      attributedString: prText(
        commit.shortSha, font: shaFont, color: style.secondary, paragraph: para))
    for field in [commit.author, nextDate].compactMap(\.self) {
      value.append(
        prText("  " + field, font: style.detailFont, color: style.secondary, paragraph: para))
    }
    details.attributedText = value
    rail.setSurface(background: style.text.withAlphaComponent(0.13))
    dot.setSurface(background: style.secondary, cornerRadius: 3.5)
    card.setSurface(
      background: style.surface, border: style.border, borderWidth: style.borderWidth,
      cornerRadius: Theme.Radius.small)
    setOpacity(open == nil ? 0.5 : 1)
    configureAccessibility(
      id: "pr-commit-\(commit.shortSha)", label: commit.historyLabel(now: now), role: .button)
    setToolTip(commit.authoredDate?.formatted(date: .abbreviated, time: .shortened))
    setAccessibilityActive(open != nil)
    let title = PullRequestCommitHistory.openInTabTitle
    let actions: [(String, @MainActor @Sendable () -> Bool)] =
      openInTab == nil ? [] : [(title, { @MainActor [weak self] in self?.openTab() ?? false })]
    setCustomAccessibilityActions(actions)
    requestLayout()
  }
  override func arrange(in rect: CGRect) {
    let rtl = style?.rightToLeft ?? false
    let axis = rtl ? rect.maxX - Space.medium : rect.minX + Space.medium
    let innerH = max(0, rect.height - 2 * Space.small)
    rail.place(x: axis - 0.5, y: Space.small, width: 1, height: innerH)
    dot.place(x: axis - 3.5, y: rect.midY - 3.5, width: 7, height: 7)
    let cardW = max(0, rect.width - 2 * Space.medium - Space.small - 1)
    let cardX = rtl ? Space.medium : Space.medium + Space.small + 1
    card.place(x: cardX, y: Space.small, width: cardW, height: innerH)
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
    case base, loading
    case commit(PullRequestCommitRow, numberPrefix: String = "#")
    case note(String)
    case failure(String)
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
      switch self {
      case .base, .commit: true
      default: false
      }
    }
    func choose(_ select: (String?) -> Void) {
      switch self {
      case .base: select(nil)
      case .commit(let row, _): select(row.sha)
      default: break
      }
    }
    func isCurrent(_ selected: String?) -> Bool {
      switch self {
      case .base: selected == nil
      case .commit(let row, _): row.sha == selected
      default: false
      }
    }
  }
  let state: PullRequestChangesSinceState
  private let prefix: [Row]
  init(_ state: PullRequestChangesSinceState) {
    self.state = state
    prefix = [
      .base, state.limitNote.map(Row.note),
      state.error.map { .failure("\($0) Open this list again to retry.") },
      state.isLoading && state.commits.isEmpty ? .loading : nil,
    ].compactMap(\.self)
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
    let (font, caption): (PlatformFont, PlatformFont)
    let (text, secondary, failure, tint):
      (PlatformColor, PlatformColor, PlatformColor, PlatformColor)
    init(_ env: NativeViewContext) {
      (font, caption) = (env.font(.callout), env.font(.caption1))
      (text, secondary) = (env.tint(.primary), env.tint(.secondary))
      (failure, tint) = (env.tint(Theme.failure), env.tint(.controlTint))
    }
    var rowHeight: CGFloat {
      let height = font.lineHeight + Space.extraSmall * 2
      return platformValue(mac: height, ios: max(44, height))
    }
    func height(of row: Row, width: CGFloat) -> CGFloat {
      switch row {
      case .failure, .note:
        title(for: row).prHeight(for: width - Space.small * 2) + Space.extraSmall * 2
      default: rowHeight
      }
    }
    func title(for row: Row) -> NSAttributedString {
      switch row {
      case .commit(let commit, let prefix):
        let result = NSMutableAttributedString()
        if let headOf = commit.headOfLabel(numberPrefix: prefix) {
          let attrs: [NSAttributedString.Key: Any] = [
            .font: caption, .foregroundColor: PlatformColor.white, .backgroundColor: tint,
          ]
          result.append(NSAttributedString(string: " \(headOf) ", attributes: attrs))
          result.append(prText("  ", font: caption, color: secondary))
        }
        let shaFont = NativeFont.monospaced(size: caption.pointSize)
        result.append(prText(commit.shortSha + "  ", font: shaFont, color: secondary))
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
    (list.canSelect, list.typeSelectString) = ({ $0.isChoice }, { $0.label })
    list.onActivate = { [weak self] row, _ in if let select = self?.select { row.choose(select) } }
    list.rowHeight = .measured(estimated: 30) { [weak self] in
      self?.style?.height(of: $0, width: $1) ?? 30
    }
    list.makeRow = { _ in PullRequestSinceRowView() }
    list.configureRow = { [weak self] view, row, _ in
      guard let self, let style, let cell = view as? PullRequestSinceRowView else { return }
      cell.show(row, selected: options?.state.selected, style: style)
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
    options.flatMap { opts in style.map { opts.size(for: limit, style: $0) } } ?? .zero
  }
}
typealias MacPullRequestSinceCell = PullRequestSinceRowView
final class PullRequestSinceRowView: PullRequestPressableRow {
  private let title = NativeLabel(lines: 1)
  private let indicator = NativeIcon(symbol: "checkmark", pointSize: 12)
  private let (spinner, leading) = (NativeSpinner(size: .small, spinning: false), NativeSlot())
  private let rowStack = hRow(insets: .compactBar)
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
    (title.maximumNumberOfLines, title.attributedText) = (
      row.isChoice ? 1 : 0, style.title(for: row)
    )
    indicator.show(symbol: "checkmark", pointSize: 12, tintColor: style.text)
    (spinner.isSpinning, leading.isHidden) = (row == .loading, !row.isChoice && row != .loading)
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
