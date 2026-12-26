import CoreGraphics
import Foundation
public import OmnigentPlatform

#if os(macOS)
  public import AppKit
#else
  public import UIKit
#endif
/// State for the `/rewind` prompt picker.
nonisolated public struct RewindPickerState: Hashable, Sendable {
  /// One prompt to continue from just before.
  public struct Prompt: Hashable, Sendable, Identifiable {
    /// The prompt's item identifier.
    public var id: String
    /// Its text; empty for a prompt of attachments only.
    public var text: String
    /// Creates a prompt entry.
    public init(id: String, text: String) { (self.id, self.text) = (id, text) }
  }
  /// Loading state for the newest batch of prompts.
  public enum Phase: Hashable, Sendable {
    /// Loading prompts.
    case loading
    /// Prompts are ready.
    case loaded
    /// Loading failed with an error message.
    case failed(String)
  }
  /// Pagination state for older prompts.
  public enum Older: Hashable, Sendable {
    /// No older prompts remain.
    case none
    /// More prompts can be loaded.
    case available
    /// Loading older prompts.
    case loading
    /// The last pagination request failed.
    case failed(String)
  }
  /// Loading phase for the newest batch.
  public var phase: Phase
  /// Prompts read so far, newest first.
  public var prompts: [Prompt]
  /// Older prompt pagination state.
  public var older: Older
  /// Creates rewind picker state.
  public init(phase: Phase, prompts: [Prompt] = [], older: Older = .none) {
    (self.phase, self.prompts, self.older) = (phase, prompts, older)
  }
  /// Returns prompts containing every whitespace-separated word of `query`, or all when blank.
  public static func matching(_ prompts: [Prompt], query: String) -> [Prompt] {
    let words = query.split(whereSeparator: \.isWhitespace)
    guard !words.isEmpty else { return prompts }
    return prompts.filter { item in
      words.allSatisfy { item.text.localizedCaseInsensitiveContains($0) }
    }
  }
}
/// Actions invoked by ``RewindPickerSheet``.
public struct RewindPickerActions {
  /// Continues from just before the prompt with this id.
  public var choose: @MainActor (String) -> Void
  /// Reads the next older batch of prompts.
  public var loadOlder: @MainActor () -> Void
  /// Closes the picker.
  public var dismiss: @MainActor () -> Void
  /// Creates rewind picker actions.
  public init(
    choose: @escaping @MainActor (String) -> Void, loadOlder: @escaping @MainActor () -> Void,
    dismiss: @escaping @MainActor () -> Void
  ) { (self.choose, self.loadOlder, self.dismiss) = (choose, loadOlder, dismiss) }
}
/// Searchable list of session prompts allowing rewind to just before any prompt.
public struct RewindPickerSheet {
  fileprivate let state: RewindPickerState
  fileprivate let actions: RewindPickerActions
  /// Pairs the available prompts with selection, pagination and dismissal actions.
  public init(state: RewindPickerState, actions: RewindPickerActions) {
    (self.state, self.actions) = (state, actions)
  }
  /// Hosts a native searchable list on either platform.
  public func makeView(in context: NativeViewContext = .init()) -> NativeView {
    RewindPickerContent(self, in: context)
  }
  /// Keeps the search and selection while another page loads.
  public func update(_ view: NativeView, in context: NativeViewContext) {
    (view as? RewindPickerContent)?.apply(self, in: context)
  }
  fileprivate var olderTitle: String? {
    switch state.older {
    case .none: nil
    case .available: "Load older prompts"
    case .loading: "Loading older prompts\u{2026}"
    case .failed(let message): "\(message) \u{2014} try again"
    }
  }
  fileprivate var notice: (text: String, failure: Bool)? {
    switch state.phase {
    case .loading: ("Loading prompts\u{2026}", false)
    case .failed(let message): (message, true)
    case .loaded: nil
    }
  }
  static func label(_ prompt: RewindPickerState.Prompt) -> String {
    let text = prompt.text.trimmed
    return text.isEmpty ? "(attachment)" : text
  }
  static func isAttachmentOnly(_ prompt: RewindPickerState.Prompt) -> Bool {
    prompt.text.trimmed.isEmpty
  }
}
nonisolated enum RewindSectionID: Hashable, Sendable { case prompts, older }
nonisolated enum RewindRowID: Hashable, Sendable {
  case prompt(String)
  case empty, older
}
private final class RewindListCore {
  let list = NativeListView<RewindSectionID, RewindRowID>(style: .plain, scrolls: true)
  private var (source, matches): (RewindPickerSheet?, [RewindPickerState.Prompt]) = (nil, [])
  private var (promptsByID, lastQuery): ([String: RewindPickerState.Prompt], String?) = ([:], nil)
  private var (locale, mirrored) = (Locale.current, false)
  private var (enabled, currentRowHeight) = (true, CGFloat(0))
  var firstMatchID: String? { matches.first?.id }
  init() {
    (list.activationPolicy, list.highlightStyle) = (.singleClick, .system)
    list.canSelect = { [weak self] in self?.canChoose($0) ?? false }
    list.onActivate = { [weak self] id, act in
      if !(act.trigger == .keyboard && act.commandModifier) { _ = self?.choose(id) }
    }
    list.tableView.identify("rewind-prompts")
    #if os(macOS)
      (list.selectionMode, list.showsSeparators) = (.single(allowsEmpty: true), false)
      (list.activatesOnReturn, list.activatesOnSpace) = (true, true)
      (list.makeRow, list.makeHeader) = ({ _ in RewindRowView() }, { _ in RewindRowView() })
      list.configureRow = { [weak self] view, id, _ in
        if let self, let cell = view as? RewindRowView { configureMacCell(cell, for: id) }
      }
      list.configureHeader = { [weak self] view, _ in
        guard let self, let cell = view as? RewindRowView else { return }
        cell.userInterfaceLayoutDirection = mirrored ? .rightToLeft : .leftToRight
        cell.activate = nil
        let title = locale.loc("Continue from just before")
        cell.show(title, symbol: nil, id: nil, color: .secondaryLabelColor, enabled: false)
      }
    #else
      (list.selectionMode, list.showsSeparators) = (.none, true)
      list.makeUIKitCell = { _, key in RewindTouchCell(style: .default, reuseIdentifier: key) }
      list.configureUIKitCell = { [weak self] cell, id, _ in
        if let self, let row = cell as? RewindTouchCell { configureTouchCell(row, for: id) }
      }
    #endif
  }
  func update(
    _ next: RewindPickerSheet, query: String, env: NativeViewContext? = nil,
    phaseChanged: Bool = false
  ) {
    let previous = source
    var styleChanged = false
    if let env {
      #if os(macOS)
        let nextH = max(25, ceil(env.font(.body).pointSize + 12))
        if currentRowHeight != nextH {
          (currentRowHeight, list.rowHeight, styleChanged) = (nextH, .fixed(nextH), true)
        }
      #else
        let dir: UISemanticContentAttribute =
          env.isRightToLeft ? .forceRightToLeft : .forceLeftToRight
        if list.tableView.semanticContentAttribute != dir {
          list.tableView.semanticContentAttribute = dir
        }
      #endif
      styleChanged =
        styleChanged || locale != env.locale || enabled != env.isEnabled
        || mirrored != env.isRightToLeft
      (locale, enabled, mirrored) = (env.locale, env.isEnabled, env.isRightToLeft)
      list.isEnabled = env.isEnabled
    }
    source = next
    let edited = previous != nil && !phaseChanged && lastQuery != query
    lastQuery = query
    let rowsChanged =
      previous == nil || phaseChanged || edited || previous?.state.prompts != next.state.prompts
    let olderChanged =
      previous?.state.older != next.state.older || previous?.olderTitle != next.olderTitle
    guard rowsChanged || olderChanged || styleChanged else { return }
    let oldMatches = matches
    if rowsChanged {
      matches = RewindPickerState.matching(next.state.prompts, query: query)
      promptsByID = matches.keyed(by: \.id, keepFirst: true)
    }
    if previous != nil, !phaseChanged, !styleChanged, !olderChanged, matches == oldMatches {
      return
    }
    #if os(macOS)
      let header: NativeListHeader = .custom(reuseID: "rewind-header", height: currentRowHeight + 3)
    #else
      let header: NativeListHeader = .title(locale.loc("Continue from just before"))
    #endif
    let promptRows: [RewindRowID] = matches.isEmpty ? [.empty] : matches.map { .prompt($0.id) }
    var sections = [
      NativeListSection<RewindSectionID, RewindRowID>(
        id: .prompts, header: matches.isEmpty ? nil : header, rows: promptRows)
    ]
    if next.olderTitle != nil { sections.append(NativeListSection(id: .older, rows: [.older])) }
    list.pruneSelection(Set(sections.flatMap(\.rows)))
    list.apply(sections: sections)
    if edited && matches != oldMatches {
      if matches.isEmpty { list.reveal(.empty, position: .top) } else { list.scrollToTop() }
    }
  }
  private func canChoose(_ id: RewindRowID) -> Bool {
    guard enabled, let source else { return false }
    switch id {
    case .prompt(let promptID): return promptsByID[promptID] != nil
    case .older: return source.olderTitle != nil && source.state.older != .loading
    case .empty: return false
    }
  }
  private enum Tone { case primary, accent, secondary }
  private typealias RowDisplay = (
    text: String, symbol: String?, id: String?, tone: Tone, enabled: Bool
  )
  private func rowDisplay(for id: RewindRowID) -> RowDisplay? {
    switch id {
    case .prompt(let promptID):
      guard let prompt = promptsByID[promptID] else { return nil }
      let icon = RewindPickerSheet.isAttachmentOnly(prompt) ? "paperclip" : "text.bubble"
      return (
        RewindPickerSheet.label(prompt), icon, "rewind-prompt-\(prompt.id)", .primary, enabled
      )
    case .older:
      return source?.olderTitle.map {
        ($0, "clock.arrow.circlepath", "rewind-load-older", .accent, canChoose(id))
      }
    case .empty:
      return (locale.loc("No prompts to rewind to"), nil, nil, .secondary, false)
    }
  }
  @discardableResult private func choose(_ id: RewindRowID) -> Bool {
    guard canChoose(id), let source else { return false }
    switch id {
    case .prompt(let promptID): source.actions.choose(promptID)
    case .older: source.actions.loadOlder()
    case .empty: return false
    }
    return true
  }
  #if os(macOS)
    private func configureMacCell(_ cell: RewindRowView, for id: RewindRowID) {
      cell.userInterfaceLayoutDirection = mirrored ? .rightToLeft : .leftToRight
      cell.activate = { [weak self] in self?.choose(id) ?? false }
      guard let row = rowDisplay(for: id) else { return }
      let color: NSColor =
        switch row.tone {
        case .primary: row.enabled ? .labelColor : .disabledControlTextColor
        case .accent: row.enabled ? .controlAccentColor : .disabledControlTextColor
        case .secondary: .secondaryLabelColor
        }
      cell.show(row.text, symbol: row.symbol, id: row.id, color: color, enabled: row.enabled)
    }
  #else
    func updateTouchRowHeight(traits: UITraitCollection) {
      let line = UIFont.preferredFont(forTextStyle: .body, compatibleWith: traits).lineHeight
      let nextH = max(52, ceil(line) + 2 * Gap.medium)
      guard currentRowHeight != nextH else { return }
      (currentRowHeight, list.rowHeight) = (nextH, .fixed(nextH))
    }
    func clearForNotice(_ next: RewindPickerSheet) {
      (source, matches, promptsByID) = (next, [], [:])
      list.apply(sections: [])
    }
    func updateQuery(_ query: String) { if let source { update(source, query: query) } }
    private func configureTouchCell(_ cell: RewindTouchCell, for id: RewindRowID) {
      guard let row = rowDisplay(for: id) else { return }
      var cfg = cell.defaultContentConfiguration()
      cfg.textProperties.numberOfLines = 1
      (cfg.textProperties.lineBreakMode, cfg.text) = (.byTruncatingTail, row.text)
      cfg.image = row.symbol.flatMap(UIImage.init(systemName:))
      let color: UIColor =
        switch row.tone {
        case .primary: row.enabled ? .label : .tertiaryLabel
        case .accent: row.enabled ? .tintColor : .tertiaryLabel
        case .secondary: .secondaryLabel
        }
      (cfg.textProperties.color, cfg.imageProperties.tintColor) = (
        color, row.tone == .accent ? color : .secondaryLabel
      )
      cell.contentConfiguration = cfg
      (cell.accessibilityIdentifier, cell.accessibilityLabel) = (row.id, row.text)
      let traits: UIAccessibilityTraits = row.enabled ? .button : [.button, .notEnabled]
      cell.accessibilityTraits = row.symbol == nil ? .staticText : traits
      cell.selectionStyle = row.enabled ? .default : .none
      cell.activate = { [weak self] in self?.choose(id) ?? false }
    }
  #endif
}
private final class RewindPickerContent: NativeSlot {
  #if os(macOS)
    private let (list, query) = (NativeSlot(), NativeValue.local(""))
    private let (focus, changes) = (NativeValue.local(true), NativeObservation())
    private let (search, cancel, core) = (NativeSlot(), NativeSlot(), RewindListCore())
  #endif
  init(_ input: RewindPickerSheet, in ctx: NativeViewContext) {
    super.init(frame: .zero)
    let help =
      "Choose a prompt. The conversation continues in a new chat from just before it, with the prompt ready to edit."
    composerMeta(id: "rewind-picker", label: "Rewind conversation", help: help)
    #if os(macOS)
      let stack = vCol(Gap.medium, insets: .init(Gap.large), [search])
      stack.append(list, share: 1)
      let row = hRow(0)
      row.appendSpace()
      row.append(cancel)
      stack.append(row)
      content = stack
    #endif
    apply(input, in: ctx)
  }
  func apply(_ input: RewindPickerSheet, in ctx: NativeViewContext) {
    #if os(macOS)
      let (state, actions, query) = (input.state, input.actions, self.query)
      let field = SearchField(
        "Rewind to a prompt…", text: query, identifier: "rewind-search", isFocused: focus,
        submit: {
          if state.phase == .loaded,
            let first = RewindPickerState.matching(state.prompts, query: query.value).first
          {
            actions.choose(first.id)
          }
        },
        escape: {
          actions.dismiss()
          return true
        })
      search.mount(field, in: ctx)
      cancel.content = ctx.cancelButton(action: actions.dismiss)
      changes.cancel()
      if let notice = input.notice {
        list.content =
          notice.failure
          ? ctx.note(notice.text, "exclamationmark.triangle.fill", color: ctx.tint(Theme.failure))
          : LoadingCaptionView(title: notice.text)
      } else {
        if list.content !== core.list { list.content = core.list }
        changes.bind(
          { query.value }, update: { [weak self] in self?.core.update(input, query: $0, env: ctx) })
      }
    #else
      mount(RewindTouchNavigation(sheet: input), in: ctx)
    #endif
  }
}
#if os(macOS)
  private final class RewindRowView: NativeLayoutView {
    private let (title, icon) = (NativeLabel("", lines: 1), NativeIcon())
    var activate: (() -> Bool)?
    override init(frame: NSRect) {
      super.init(frame: frame)
      addSubviews([title, icon])
      setAccessibilityElement(true)
      setAccessibilityChildren([])
    }
    func show(_ text: String, symbol: String?, id: String?, color: NSColor, enabled: Bool) {
      (title.value, title.textColor) = (text, color)
      title.font = .preferredFont(forTextStyle: id == nil ? .subheadline : .body)
      title.alignRTL(isLayoutRightToLeft)
      icon.show(symbol: symbol, tintColor: id == "rewind-load-older" ? color : .secondaryLabelColor)
      configureAccessibility(id: id, label: text, role: id == nil ? .staticText : .button)
      setAccessibilityEnabled(enabled || id == nil)
      requestLayout()
    }
    override func accessibilityPerformPress() -> Bool { activate?() ?? false }
    override func arrange(in rect: CGRect) {
      let (inset, iconW, rtl) = (Gap.small, CGFloat(16), isLayoutRightToLeft)
      let lead = inset + (icon.image == nil ? 0 : iconW + Gap.small)
      let height = ceil(title.intrinsicContentSize.height)
      title.place(in: rect.horizontalSlot(lead, max(0, rect.width - lead - inset), height, rtl: rtl))
      icon.place(in: rect.horizontalSlot(inset, iconW, iconW, rtl: rtl))
    }
  }
#else
  private struct RewindTouchNavigation: NativeControlConfiguration {
    let sheet: RewindPickerSheet
    typealias Control = UINavigationController
    typealias Coordinator = Void
    func makeControl(context: Context) -> UINavigationController {
      UINavigationController(rootViewController: RewindTouchController())
    }
    func refresh(_ nav: UINavigationController, context: Context) {
      (nav.viewControllers.first as? RewindTouchController)?.show(
        sheet, environment: context.environment)
    }
  }
  private final class RewindTouchController: UIViewController, UISearchResultsUpdating,
    UISearchBarDelegate
  {
    private let core = RewindListCore()
    private var (source, query): (RewindPickerSheet?, String) = (nil, "")
    private var (locale, enabled): (Locale, Bool) = (.current, true)
    override func viewDidLoad() {
      super.viewDidLoad()
      definesPresentationContext = true
      let search = UISearchController(searchResultsController: nil)
      (search.obscuresBackgroundDuringPresentation, search.searchResultsUpdater) = (false, self)
      search.searchBar.delegate = self
      navigationItem.searchController = search
      navigationItem.preferredSearchBarPlacement = .stacked
      navigationItem.hidesSearchBarWhenScrolling = false
      navigationItem.largeTitleDisplayMode = .never
      let cancel = UIAction { [weak self] _ in if let self, enabled { source?.actions.dismiss() } }
      navigationItem.leftBarButtonItem = UIBarButtonItem(systemItem: .cancel, primaryAction: cancel)
      core.list.frame = view.bounds
      core.list.autoresizingMask = [.flexibleWidth, .flexibleHeight]
      view.addSubview(core.list)
      setContentScrollView(core.list.tableView, for: [.top, .bottom])
      updateRowHeight()
      registerForTraitChanges(
        [UITraitPreferredContentSizeCategory.self], action: #selector(updateRowHeight))
    }
    @objc private func updateRowHeight() { core.updateTouchRowHeight(traits: traitCollection) }
    func show(_ next: RewindPickerSheet, environment env: NativeViewContext) {
      loadViewIfNeeded()
      let (previous, styleChanged) = (source, locale != env.locale || enabled != env.isEnabled)
      (locale, enabled, source) = (env.locale, env.isEnabled, next)
      if previous == nil || styleChanged {
        navigationItem.title = locale.loc("Rewind conversation")
        let bar = navigationItem.searchController?.searchBar
        bar?.placeholder = locale.loc("Rewind to a prompt\u{2026}")
        bar?.searchTextField.isEnabled = enabled
        navigationItem.leftBarButtonItem?.isEnabled = enabled
      }
      let (phaseChanged, table) = (previous?.state.phase != next.state.phase, core.list.tableView)
      if let notice = next.notice {
        if phaseChanged { core.clearForNotice(next) }
        let noticeView = table.backgroundView as? MobileRewindNotice ?? MobileRewindNotice()
        noticeView.show(text: notice.text, failure: notice.failure, environment: env)
        if table.backgroundView !== noticeView {
          (table.backgroundView, table.accessibilityElements) = (noticeView, [noticeView])
        }
        return
      }
      if phaseChanged { (table.backgroundView, table.accessibilityElements) = (nil, nil) }
      core.update(next, query: query, env: env, phaseChanged: phaseChanged)
    }
    func updateSearchResults(for searchController: UISearchController) {
      let text = searchController.searchBar.text ?? ""
      guard text != query else { return }
      query = text
      if source?.state.phase == .loaded { core.updateQuery(text) }
    }
    func searchBarSearchButtonClicked(_ searchBar: UISearchBar) {
      if enabled, let first = core.firstMatchID { source?.actions.choose(first) }
    }
  }
  private final class RewindTouchCell: UITableViewCell {
    var activate: (() -> Bool)?
    override func accessibilityActivate() -> Bool { activate?() ?? false }
  }
  private final class MobileRewindNotice: NativeLayoutView {
    private let progress = NativeSpinner(size: .small, spinning: false)
    private let warning = NativeIcon(symbol: "exclamationmark.triangle.fill")
    private let label = NativeLabel("", font: .preferredFont(forTextStyle: .callout), lines: 0)
    private let row: NativeStack
    override init(frame: CGRect) {
      row = hRow([progress, warning, label])
      super.init(frame: frame)
      configureAccessibility(role: .staticText, isElement: true)
      addSubview(row)
    }
    func show(text: String, failure: Bool, environment env: NativeViewContext) {
      let color: UIColor = failure ? env.tint(Theme.failure) : .secondaryLabel
      (label.textColor, label.value) = (color, text)
      configureAccessibility(label: text)
      warning.show(symbol: "exclamationmark.triangle.fill", tintColor: color)
      (warning.isHidden, progress.isHidden, progress.isSpinning) = (!failure, failure, !failure)
      requestLayout()
    }
    override func arrange(in rect: CGRect) {
      let size = row.contentSizeThatFits(width: max(0, rect.width - 2 * Gap.large))
      row.place(
        x: floor((rect.width - size.width) / 2), y: floor((rect.height - size.height) / 2),
        width: size.width, height: size.height)
    }
  }
#endif
