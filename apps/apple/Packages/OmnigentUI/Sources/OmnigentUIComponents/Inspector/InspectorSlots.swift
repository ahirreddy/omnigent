import CoreGraphics
public import OmnigentCoreFFI
public import OmnigentPlatform
public import OmnigentWorkspaceUI

#if os(macOS)
  public import AppKit
#else
  public import UIKit
#endif
/// Fixed tabs in the workspace inspector panel.
nonisolated public enum InspectorTab: String, Hashable, Sendable, CaseIterable, Identifiable {
  case files, changes, pullRequests, tasks, agents, info, search
  /// Tab identifier.
  public var id: Self { self }
  static func shown(hasSearch: Bool, hasTasks: Bool = false, showsWorkspaceFiles: Bool = true)
    -> [Self]
  {
    allCases.filter {
      switch $0 {
      case .files, .changes, .pullRequests: showsWorkspaceFiles
      case .search: showsWorkspaceFiles && hasSearch
      case .tasks: hasTasks
      case .agents, .info: true
      }
    }
  }
  @MainActor static func shown(_ slots: WorkspaceSlots) -> [Self] {
    shown(
      hasSearch: slots.hasSearch, hasTasks: slots.tasks?.isShown() == true,
      showsWorkspaceFiles: slots.showsWorkspaceFiles)
  }
  private var tabSpec: (title: String, icon: String) {
    switch self {
    case .files: ("Files", "folder")
    case .changes: ("Changes", "plus.forwardslash.minus")
    case .pullRequests: ("Pull Requests", "arrow.triangle.pull")
    case .tasks: ("Tasks", "checklist")
    case .agents: ("Agents", "cpu")
    case .info: ("Info", "info.circle")
    case .search: ("Search", "magnifyingglass")
    }
  }
  /// Display title for the tab.
  public var title: String { tabSpec.title }
  /// Short title for compact tab pickers.
  public var shortTitle: String { self == .pullRequests ? "PRs" : title }
  /// SF Symbol name for the tab.
  public var systemImage: String { tabSpec.icon }
}
/// File or diff open as a tab in the right panel.
nonisolated public struct InspectorDocumentTab: Hashable, Sendable, Identifiable {
  /// Stable identifier.
  public var id: String
  /// File display title.
  public var title: String
  /// Full path for tooltip display.
  public var detail: String
  /// SF Symbol name.
  public var systemImage: String
  /// Creates a document tab.
  public init(id: String, title: String, detail: String, systemImage: String) {
    (self.id, self.title, self.detail, self.systemImage) = (id, title, detail, systemImage)
  }
}
/// Open document tabs and active viewer in the right panel.
public struct InspectorDocuments {
  /// Open tabs in display order.
  public var tabs: [InspectorDocumentTab]
  /// Selected document tab id, or `nil` for the fixed tab.
  public var selected: String?
  /// Selects a document tab.
  public var select: @MainActor (String) -> Void
  /// Closes a document tab.
  public var close: @MainActor (String) -> Void
  /// Closes open documents, optionally keeping one tab.
  public var closeGroup: (@MainActor (String?) -> Void)?
  /// Returns to the fixed panel tab while keeping open documents.
  public var showPanel: @MainActor () -> Void
  /// Viewer for the active document tab.
  public var content: NativeView
  /// Creates the open document tab model.
  public init(
    tabs: [InspectorDocumentTab], selected: String?, select: @escaping @MainActor (String) -> Void,
    close: @escaping @MainActor (String) -> Void, closeGroup: (@MainActor (String?) -> Void)? = nil,
    showPanel: @escaping @MainActor () -> Void, content: NativeView
  ) {
    (self.tabs, self.selected, self.select, self.close) = (tabs, selected, select, close)
    (self.closeGroup, self.showPanel, self.content) = (closeGroup, showPanel, content)
  }
}
/// Entry in the inspector's "Open new" menu.
public struct InspectorMenuItem: Identifiable {
  /// Stable identifier.
  public var id: String
  /// Menu item title.
  public var title: String
  /// SF Symbol name.
  public var systemImage: String
  /// Whether the item can be chosen.
  public var isEnabled: Bool
  /// Action executed on selection.
  public var action: @MainActor () -> Void
  /// Creates a menu item.
  public init(
    id: String, title: String, systemImage: String, isEnabled: Bool = true,
    action: @escaping @MainActor () -> Void
  ) {
    (self.id, self.title, self.systemImage) = (id, title, systemImage)
    (self.isEnabled, self.action) = (isEnabled, action)
  }
}
/// Section of "Open new" menu items under an optional heading.
public struct InspectorMenuSection: Identifiable {
  /// Stable identifier.
  public var id: String
  /// Optional section heading.
  public var title: String?
  /// Items in this section.
  public var items: [InspectorMenuItem]
  /// Creates a menu section.
  public init(id: String, title: String? = nil, items: [InspectorMenuItem]) {
    (self.id, self.title, self.items) = (id, title, items)
  }
}
/// Loading state for the Pull Requests inspector tab.
nonisolated public enum PullRequestsPanelState: Hashable, Sendable {
  case loading
  case loaded([PullRequestSummary], synced: Bool)
  case failed(String)
  case unsupported
}
/// App-supplied tab views, open documents, and actions for the right inspector panel.
public struct WorkspaceSlots {
  /// Whether this session's workspace files are browsable.
  public var showsWorkspaceFiles = true
  /// Files tab content.
  public var files: NativeView?
  /// Changes tab content.
  public var changes: NativeView?
  /// Search tab content; `nil` hides the tab.
  public var search: NativeView? {
    get {
      #if os(macOS)
        if let searchPanel { return searchPanel.view }
      #endif
      return customSearch
    }
    set {
      customSearch = newValue
      #if os(macOS)
        searchPanel = nil
      #endif
    }
  }
  private var customSearch: NativeView?
  var hasSearch: Bool {
    #if os(macOS)
      if searchPanel != nil { return true }
    #endif
    return customSearch != nil
  }
  #if os(macOS)
    private final class SearchSlot {
      let panel: ContentSearchPanel
      lazy var view = panel.makeView()
      init(_ panel: ContentSearchPanel) { self.panel = panel }
    }
    private var searchPanel: SearchSlot?
    var contentSearch: ContentSearchPanel? { searchPanel?.panel }
    /// Uses the supplied search panel in place of custom content search.
    public mutating func setContentSearch(_ panel: ContentSearchPanel) {
      customSearch = nil
      searchPanel = SearchSlot(panel)
    }
  #endif
  /// Open file and diff tabs.
  public var documents: InspectorDocuments?
  /// Document tabs belonging to a linked child session.
  public var linkedDocuments: InspectorDocuments?
  var visibleDocuments: InspectorDocuments? {
    linkedDocuments ?? (showsWorkspaceFiles ? documents : nil)
  }
  /// Pull Requests tab state; `nil` lists conversation pull requests.
  public var pullRequests: PullRequestsPanelState?
  /// Refreshes pull requests when the tab becomes visible.
  public var refreshPullRequests: (@MainActor () -> Void)?
  /// Custom Agents tab content; `nil` lists conversation sub-agents.
  public var agents: NativeView?
  /// Tasks tab content; `nil` hides the tab.
  public var tasks: TasksSlot?
  /// Lazily evaluated "Open new" menu sections.
  public var openNew: (@MainActor () -> [InspectorMenuSection])?
  /// Pull Requests detail state, choices, and actions.
  public var pullRequestPanel = PullRequestPanelExtras()
  /// Creates workspace slots.
  public init(
    files: NativeView? = nil, changes: NativeView? = nil, search: NativeView? = nil,
    documents: InspectorDocuments? = nil, pullRequests: PullRequestsPanelState? = nil,
    refreshPullRequests: (@MainActor () -> Void)? = nil, agents: NativeView? = nil,
    openNew: (@MainActor () -> [InspectorMenuSection])? = nil
  ) {
    (self.files, self.changes, self.documents) = (files, changes, documents)
    (self.pullRequests, self.refreshPullRequests) = (pullRequests, refreshPullRequests)
    (self.agents, self.openNew, self.search) = (agents, openNew, search)
  }
}
/// On-demand choices, detail state, and actions for the Pull Requests panel.
public struct PullRequestPanelExtras {
  /// Authenticated Markdown image reader for the active account.
  public var imageReader: PullRequestImageReader?
  /// Opens the active panel content in its own tab.
  public var openInTab: (@MainActor () -> Void)?
  /// Clears an uncertain write state after provider confirmation.
  public var acknowledgeWrite: (@MainActor () -> Void)?
  /// Explicit host availability reported by the session.
  public var hostAvailability: SessionHostAvailability = .unknown
  /// Observes host availability changes while this PR view is open.
  public var hostStatusChanged: (@MainActor (SessionHostAvailability) -> Void)?
  /// Whether stale cached detail is shown after a failed refresh.
  public var showsLastLoadedDetail = false
  /// Currently opened PR detail, or `nil` for the list.
  public var detail: PullRequestDetailContent?
  /// Host-backed branch picker, lookup, and sort controls.
  public var discovery: NativeView?
  /// Repository people and team search for Markdown autocomplete.
  public var markdownSearch: PullRequestMarkdownSearch?
  /// Searches the provider for a typed reviewer.
  public var searchReviewers: (@MainActor (String) async -> Void)?
  /// Host-backed lifecycle and stack controls.
  public var lifecycle: NativeView?
  /// Merge queue controls replacing direct merge.
  public var mergeQueue: NativeView?
  /// Optional auto-merge toggle beside the merge section.
  public var autoMerge: NativeView?
  /// Host-provided controls for a top-level comment URL.
  public var commentTools: (@MainActor (String) -> NativeView?)?
  /// Private pending review menu for the active host account.
  public var pendingReview: NativeView?
  /// Stacked diff builder for the Changes tab.
  public var changes: (@MainActor (_ reusable: NativeView?, NativeViewContext) -> NativeView)?
  /// Switches PR detail to the Changes tab when true.
  public var opensChanges = false
  /// Repository label choices.
  public var labelChoices: PullRequestChoices = .idle
  /// Whether more labels exist than were loaded.
  public var labelsTruncated = false
  /// Review candidate choices.
  public var reviewerChoices: PullRequestChoices = .idle
  /// Whether more review candidates exist than were loaded.
  public var reviewersTruncated = false
  /// Account choices when the upstream repository is unreachable.
  public var accountChoices: [PullRequestAccountChoice] = []
  /// Available checkout remotes with the selected remote checked.
  public var baseRemotes: [PullRequestChip] = []
  /// Saves the chosen checkout base remote.
  public var setBaseRemote: (@MainActor (String) -> Void)?
  /// Per-PR check and offline state keyed by URL.
  public var rows: [String: PullRequestRowExtras] = [:]
  /// Provider-specific pull request wording.
  public var provider = PullRequestProviderWording()
  /// Explanation shown when the list has not synced yet.
  public var notSyncedHint: String?
  /// Available merge methods with the default first.
  public var mergeMethods: PullRequestChoices = .idle
  /// Whether a write is currently in flight.
  public var isBusy = false
  /// Last write failure message.
  public var error: String?
  /// Panel action handlers.
  public var actions = PullRequestPanelActions()
  /// Creates default panel extras.
  public init() {}
}
nonisolated func platformValue<Value>(mac: Value, ios: Value) -> Value {
  #if os(macOS)
    mac
  #else
    ios
  #endif
}
class InspectorMeasuredRow: NativeLayoutView {
  #if os(macOS)
    private var rowHeightConstraint: NSLayoutConstraint?
  #endif
  func enableMeasuredHeight(_ initial: CGFloat = 1, minimum: Bool = false) {
    #if os(macOS)
      let constraint =
        minimum
        ? heightAnchor.constraint(greaterThanOrEqualToConstant: initial)
        : heightAnchor.constraint(equalToConstant: initial)
      constraint.isActive = true
      rowHeightConstraint = constraint
    #endif
  }
  func setMeasuredHeight(_ height: CGFloat) {
    #if os(macOS)
      if let rowHeightConstraint, rowHeightConstraint.constant != height {
        rowHeightConstraint.constant = height
      }
    #endif
  }
  func measure(width: CGFloat) {
    guard width > 0 else { return }
    setMeasuredHeight(preferredSize(in: .init(width: width)).height)
    requestLayout()
  }
}
#if os(macOS)
  extension NativeColor { static var disabledLabel: NativeColor { .disabledControlTextColor } }
  extension NativeView { func makeTransparentDrawing(redraw: Bool = false) {} }
  extension NativeButtonBase {
    func configurePlainPress(target: AnyObject, action: Selector, transparent: Bool = false) {
      (title, isBordered, self.target, self.action) = ("", false, target, action)
    }
    func setButtonTint(_ color: NativeColor?) { contentTintColor = color }
    func setButtonImage(_ image: NativeImage?) { self.image = image }
    func setLeadingAlignment() { alignment = .left }
  }
  extension NativeIconBase { func setIconTint(_ color: NativeColor?) { contentTintColor = color } }
  extension NativeControl { func setSmallControlSize() { controlSize = .small } }
  extension NativeLabel { func truncatesLastLine() { cell?.truncatesLastVisibleLine = true } }
#else
  extension NativeColor { static var disabledLabel: NativeColor { .tertiaryLabel } }
  extension NativeView {
    func makeTransparentDrawing(redraw: Bool = false) {
      (isOpaque, backgroundColor) = (false, .clear)
      if redraw { contentMode = .redraw }
    }
  }
  extension NativeButtonBase {
    func configurePlainPress(target: AnyObject, action: Selector, transparent: Bool = false) {
      if transparent { isOpaque = false }
      backgroundColor = .clear
      addTarget(target, action: action, for: .primaryActionTriggered)
    }
    func setButtonTint(_ color: NativeColor?) { tintColor = color }
    func setButtonImage(_ image: NativeImage?) { setImage(image, for: .normal) }
    func setLeadingAlignment() { contentHorizontalAlignment = .leading }
  }
  extension NativeIconBase { func setIconTint(_ color: NativeColor?) { tintColor = color } }
  extension NativeControl { func setSmallControlSize() {} }
  extension NativeLabel { func truncatesLastLine() {} }
#endif
#if os(macOS)
  typealias PlanChecklistScrollBase = InnerScrollView
#else
  typealias PlanChecklistScrollBase = UIScrollView
#endif
/// A collapsible checklist that keeps the current step above the composer.
public struct PlanAccordion {
  private let section: EventSection
  /// Reads plan steps from a transcript event section.
  public init(section: EventSection) { self.section = section }
  /// Builds a checklist with the current step visible.
  public func makeView(in context: NativeViewContext = .init()) -> NativeView {
    let view = PlanContent(frame: .zero)
    update(view, in: context)
    return view
  }
  /// Updates the checklist while preserving the expanded state.
  public func update(_ view: NativeView, in context: NativeViewContext) {
    (view as? PlanContent)?.show(SectionReading.todos(section), in: context)
  }
}
private final class PlanContent: NativeLayoutView {
  private let (stack, card, divider) = (NativeStack(), NativeStack(), contentDivider())
  private let steps = NativeSlot()
  private var todos: [SectionReading.Todo] = []
  private var (context, expanded) = (NativeViewContext(), false)
  private lazy var toggle = PressableContent(NativeSlot(), label: "Plan", in: context) {
    [weak self] in
    self?.expanded.toggle()
    self?.refresh()
  }
  override init(frame: CGRect) {
    super.init(frame: frame)
    identify("plan-accordion")
    toggle.button.identify("plan-accordion-toggle")
    card.setViews([toggle, divider, steps])
    stack.append(card)
    addSubview(stack)
  }
  func show(_ todos: [SectionReading.Todo], in context: NativeViewContext) {
    (self.todos, self.context) = (todos, context)
    let margin: CGFloat = context.layoutWidth == .compact ? 10 : 16
    stack.insets = .init(top: Theme.Spacing.small, leading: margin, trailing: margin)
    card.backdrop = ThemeBackdrop(.card(), in: context, radius: Theme.Radius.large)
    refresh()
  }
  private func refresh() {
    let done = todos.count { $0.state == .completed }
    let progress = "\(done) of \(todos.count) done"
    let text = NativeStack.column(
      spacing: 1,
      [
        contentLabel("Plan · \(progress)", font: context.font(.callout, weight: .semibold)),
        !expanded
          ? todos.first { $0.state == .inProgress }.map {
            contentLabel($0.text, font: context.font(.caption1), color: .secondaryText, lines: 1)
          } : nil,
      ])
    let line = NativeStack.iconRow(
      ProgressRing(fraction: todos.isEmpty ? 0 : Double(done) / Double(todos.count)).makeView(
        in: context), text,
      trailing: [contentIcon(expanded ? "chevron.down" : "chevron.up", size: 12)],
      spacing: Theme.Spacing.medium,
      insets: .init(horizontal: Theme.Spacing.medium, vertical: Theme.Spacing.small),
      alignment: .center)
    (toggle.content, toggle.button.isEnabled) = (line, context.isEnabled)
    toggle.button.configureAccessibility(
      label: "Plan, \(progress)", value: expanded ? "Expanded" : "Collapsed",
      help: expanded ? "Hides the plan steps" : "Shows the plan steps")
    toggle.button.setToolTip(expanded ? "Hide the plan" : "Show the plan")
    (divider.isHidden, steps.isHidden) = (!expanded, !expanded)
    if expanded {
      steps.mount(
        PlanChecklist(
          todos: todos, maxHeight: 240, horizontalInset: Theme.Spacing.medium,
          verticalInset: Theme.Spacing.medium), in: context)
    }
    invalidateMeasurement()
  }
  override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    let width = min(limit.width ?? Theme.transcriptWidth, Theme.transcriptWidth)
    return stack.preferredSize(in: .init(width: width))
  }
  override func arrange(in rect: CGRect) {
    let width = min(rect.width, Theme.transcriptWidth)
    let height = stack.preferredSize(in: .init(width: width)).height
    stack.place(x: rect.midX - width / 2, y: 0, width: width, height: height)
  }
}
struct ProgressRing {
  let fraction: Double
  var size: CGFloat = 18
  var warnsNearFull = false
  func makeView(in context: NativeViewContext = .init()) -> NativeView {
    let stroke: NativeColor =
      warnsNearFull && fraction > 0.85
      ? Theme.warning.resolve(in: context)
      : (fraction >= 1 ? Theme.running.resolve(in: context) : .secondaryText)
    let view = NativeLayoutView(frame: .zero)
    view.setInteractionEnabled(false)
    let circle = CGMutablePath()
    circle.addArc(
      center: CGPoint(x: size / 2, y: size / 2), radius: max(0, size / 2 - 1.25),
      startAngle: -.pi / 2, endAngle: .pi * 1.5, clockwise: false)
    func ring(_ end: CGFloat, _ color: CGColor, round: Bool) -> CAShapeLayer {
      let layer = CAShapeLayer()
      (layer.path, layer.lineWidth, layer.fillColor) = (circle, 2.5, nil)
      (layer.strokeColor, layer.strokeEnd) = (color, end)
      if round { layer.lineCap = .round }
      return layer
    }
    let trackColor = NativeColor.secondaryText.resolved(in: context).withAlphaComponent(0.25)
    view.addOverlayLayer(ring(1, trackColor.cgColor, round: false))
    view.addOverlayLayer(
      ring(min(1, max(0, fraction)), stroke.resolved(in: context).cgColor, round: true))
    return SizedContent(view, width: size, height: size)
  }
}
struct PlanChecklist: NativeControlConfiguration {
  typealias Control = PlanChecklistScroll
  typealias Coordinator = Void
  let todos: [SectionReading.Todo]
  let maxHeight: CGFloat
  let horizontalInset: CGFloat
  let verticalInset: CGFloat
  func makeControl(context: Context) -> PlanChecklistScroll { PlanChecklistScroll(frame: .zero) }
  func refresh(_ view: PlanChecklistScroll, context: Context) {
    view.update(self, style: PlanChecklistStyle(context.environment))
  }
  func measure(_ proposal: ControlSizeLimit, control view: PlanChecklistScroll, context: Context)
    -> CGSize?
  { view.size(at: proposal.width) }
}
private final class PlanChecklistDocument: NativeLayoutView {
  override func arrange(in rect: CGRect) {}
}
final class PlanChecklistScroll: PlanChecklistScrollBase {
  private let document = PlanChecklistDocument(frame: .zero)
  private var (checklist, style): (PlanChecklist?, PlanChecklistStyle?) = (nil, nil)
  private var appearances: [SectionReading.TodoState: PlanStepAppearance] = [:]
  private(set) var rows: [PlanChecklistStep] = []
  private var fittedSize: CGSize?
  private var measurement: (width: CGFloat, height: CGFloat)?
  override init(frame: CGRect) {
    super.init(frame: frame)
    setupScroller()
  }
  @available(*, unavailable) required init?(coder: NSCoder) {
    fatalError("init(coder:) is not supported")
  }
  #if os(macOS)
    private func setupScroller() {
      (drawsBackground, contentView.drawsBackground, documentView) = (false, false, document)
      (hasVerticalScroller, autohidesScrollers, horizontalScrollElasticity) = (true, true, .none)
    }
    override func layout() {
      super.layout()
      fit(to: contentView.bounds.size)
    }
    private func applyDocumentSize(_ size: CGSize, viewport: CGSize) {
      if document.frame.size != size { document.setFrameSize(size) }
    }
  #else
    private func setupScroller() {
      (contentInsetAdjustmentBehavior, showsHorizontalScrollIndicator) = (.never, false)
      addSubview(document)
    }
    override func layoutSubviews() {
      super.layoutSubviews()
      fit(to: bounds.size)
    }
    private func applyDocumentSize(_ size: CGSize, viewport: CGSize) {
      document.frame = CGRect(origin: .zero, size: size)
      (contentSize, isScrollEnabled) = (size, size.height > viewport.height)
      let limit = max(0, size.height - viewport.height)
      if contentOffset.y > limit { contentOffset.y = limit }
    }
  #endif
  func update(_ checklist: PlanChecklist, style: PlanChecklistStyle) {
    let (old, styleChanged) = (self.checklist, self.style != style)
    (self.checklist, self.style) = (checklist, style)
    guard
      old?.todos != checklist.todos || styleChanged
        || old?.horizontalInset != checklist.horizontalInset
        || old?.verticalInset != checklist.verticalInset || old?.maxHeight != checklist.maxHeight
    else { return }
    var available = Dictionary(grouping: zip(old?.todos ?? [], rows).reversed(), by: { $0.0.id })
    if styleChanged { appearances.removeAll(keepingCapacity: true) }
    rows = checklist.todos.map { todo in
      let match = available[todo.id]?.popLast()
      let row = match?.1 ?? PlanChecklistStep(frame: .zero)
      if styleChanged || match?.0 != todo {
        let appearance = appearances[todo.state] ?? PlanStepAppearance(todo.state, style: style)
        appearances[todo.state] = appearance
        row.configure(todo, appearance: appearance)
      }
      if match == nil { document.addSubview(row) }
      return row
    }
    for group in available.values { for (_, row) in group { row.removeFromSuperview() } }
    (measurement, fittedSize) = (nil, nil)
    document.setAccessibleElements(rows)
    requestLayout()
  }
  func size(at proposedWidth: CGFloat?) -> CGSize {
    let width =
      proposedWidth.flatMap { $0.isFinite ? max(0, $0) : nil } ?? rows.reduce(0) {
        max($0, $1.idealWidth)
      } + 2 * (checklist?.horizontalInset ?? 0)
    return CGSize(width: width, height: min(documentHeight(at: width), checklist?.maxHeight ?? 0))
  }
  private func documentHeight(at width: CGFloat) -> CGFloat {
    if let measurement, measurement.width == width { return measurement.height }
    guard let checklist else { return 0 }
    let rowWidth = max(0, width - 2 * checklist.horizontalInset)
    let gaps = CGFloat(max(0, rows.count - 1)) * Theme.Spacing.small
    let height = rows.reduce(2 * checklist.verticalInset + gaps) { $0 + $1.height(at: rowWidth) }
    measurement = (width, height)
    return height
  }
  private func fit(to viewport: CGSize) {
    guard let checklist, viewport.width > 0, fittedSize != viewport else { return }
    fittedSize = viewport
    let size = CGSize(width: viewport.width, height: documentHeight(at: viewport.width))
    let width = max(0, viewport.width - 2 * checklist.horizontalInset)
    var top = checklist.verticalInset
    for row in rows {
      let frame = CGRect(
        x: checklist.horizontalInset, y: top, width: width, height: row.height(at: width))
      row.place(in: frame)
      top = frame.maxY + Theme.Spacing.small
    }
    applyDocumentSize(size, viewport: viewport)
  }
}
extension SectionReading.TodoState {
  private var spec: (label: String, symbol: String) {
    switch self {
    case .completed: (String(localized: "Done"), "checkmark.circle.fill")
    case .inProgress: (String(localized: "In progress"), "circle.dotted.circle")
    case .pending: (String(localized: "Not started"), "circle")
    }
  }
  var accessibilityValue: String { spec.label }
  var symbolName: String { spec.symbol }
}
struct PlanChecklistStyle: Equatable {
  let font: PlatformFont
  let activeFont: PlatformFont
  let primary: PlatformColor
  let secondary: PlatformColor
  let tertiary: PlatformColor
  let completed: PlatformColor
  let rtl: Bool
  init(_ environment: NativeViewContext) {
    let (size, bold) = (environment.font(.callout).pointSize, environment.legibilityWeight == .bold)
    (font, activeFont) = (
      .systemFont(ofSize: size, weight: bold ? .semibold : .regular),
      .systemFont(ofSize: size, weight: bold ? .bold : .medium)
    )
    (primary, secondary, completed, rtl) = (
      NativeColor.primaryText.resolved(in: environment),
      NativeColor.secondaryText.resolved(in: environment), Theme.running.resolve(in: environment),
      environment.isRightToLeft
    )
    tertiary = MessageTextPlatform.labelColors(isDark: environment.colorScheme == .dark).tertiary
  }
}
struct PlanStepAppearance {
  let attributes: [NSAttributedString.Key: Any]
  let symbol: NativeImage?
  let symbolWidth: CGFloat
  let rtl: Bool
  let accessibilityValue: String
  init(_ state: SectionReading.TodoState, style: PlanChecklistStyle) {
    let (completed, paragraph) = (state == .completed, NSMutableParagraphStyle())
    paragraph.alignment = style.rtl ? .right : .left
    var attributes: [NSAttributedString.Key: Any] = [
      .font: state == .inProgress ? style.activeFont : style.font,
      .foregroundColor: completed ? style.secondary : style.primary, .paragraphStyle: paragraph,
    ]
    if completed { attributes[.strikethroughStyle] = NSUnderlineStyle.single.rawValue }
    (self.attributes, rtl, symbolWidth) = (attributes, style.rtl, ceil(style.font.pointSize))
    accessibilityValue = state.accessibilityValue
    let tint = completed ? style.completed : (state == .pending ? style.tertiary : style.primary)
    symbol = NativeImage.symbol(state.symbolName, pointSize: style.font.pointSize, tint: tint)
  }
}
final class PlanChecklistStep: NativeLayoutView {
  private var title = NSAttributedString(string: "")
  private var (stepAppearance, measuredWidth): (PlanStepAppearance?, CGFloat?) = (nil, nil)
  private var (measuredHeight, naturalSize): (CGFloat, CGSize?) = (0, nil)
  @objc var drawnText: String { title.string }
  func configure(_ todo: SectionReading.Todo, appearance: PlanStepAppearance) {
    stepAppearance = appearance
    title = NSAttributedString(string: todo.text, attributes: appearance.attributes)
    (measuredWidth, naturalSize) = (nil, nil)
    makeTransparentDrawing(redraw: true)
    configureAccessibility(
      label: todo.text, value: appearance.accessibilityValue, role: .staticText, isElement: true)
    setNeedsRedraw()
  }
  private var symbolWidth: CGFloat { stepAppearance?.symbolWidth ?? 0 }
  private var textStart: CGFloat { symbolWidth + Theme.Spacing.small }
  var idealWidth: CGFloat {
    if naturalSize == nil { naturalSize = title.size() }
    return textStart + ceil(naturalSize?.width ?? 0)
  }
  func height(at width: CGFloat) -> CGFloat {
    if measuredWidth != width {
      let rect = title.boundingRect(
        with: CGSize(width: max(1, width - textStart), height: .greatestFiniteMagnitude),
        options: [.usesLineFragmentOrigin, .usesFontLeading], context: nil)
      (measuredHeight, measuredWidth) = (max(symbolWidth + 1, ceil(rect.height)), width)
    }
    return measuredHeight
  }
  override func draw(_ rect: CGRect) {
    guard let appearance = stepAppearance else { return }
    let width = bounds.width
    appearance.symbol?.draw(
      in: CGRect(
        x: appearance.rtl ? width - symbolWidth : 0, y: 1, width: symbolWidth, height: symbolWidth))
    title.draw(
      with: CGRect(
        x: appearance.rtl ? 0 : textStart, y: 0, width: max(0, width - textStart),
        height: bounds.height), options: [.usesLineFragmentOrigin, .usesFontLeading], context: nil)
  }
}
