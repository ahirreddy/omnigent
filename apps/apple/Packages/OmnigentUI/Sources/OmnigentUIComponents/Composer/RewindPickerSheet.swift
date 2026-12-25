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
    return prompts.filter { prompt in
      words.allSatisfy { prompt.text.localizedCaseInsensitiveContains($0) }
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
  ) {
    self.choose = choose
    self.loadOlder = loadOlder
    self.dismiss = dismiss
  }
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
    let text = prompt.text.trimmingCharacters(in: .whitespacesAndNewlines)
    return text.isEmpty ? "(attachment)" : text
  }

  static func isAttachmentOnly(_ prompt: RewindPickerState.Prompt) -> Bool {
    prompt.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
  }
}

nonisolated enum RewindSectionID: Hashable, Sendable { case prompts, older }

nonisolated enum RewindRowID: Hashable, Sendable {
  case prompt(String)
  case empty
  case older
}

private final class RewindListCore {
  let list: NativeListView<RewindSectionID, RewindRowID>
  private var source: RewindPickerSheet?
  private var matches: [RewindPickerState.Prompt] = []
  private var promptsByID: [String: RewindPickerState.Prompt] = [:]
  private var lastQuery: String?
  private var locale = Locale.current
  private var mirrored = false
  private var enabled = true
  private var currentRowHeight: CGFloat = 0

  var firstMatchID: String? { matches.first?.id }

  init() {
    let list = NativeListView<RewindSectionID, RewindRowID>(style: .plain, scrolls: true)
    self.list = list
    (list.activationPolicy, list.highlightStyle) = (.singleClick, .system)
    list.canSelect = { [weak self] id in self?.canChoose(id) ?? false }
    list.onActivate = { [weak self] id, activation in
      guard let self else { return }
      if activation.trigger == .keyboard && activation.commandModifier { return }
      _ = self.choose(id)
    }
    list.tableView.identify("rewind-prompts")
    #if os(macOS)
      (list.selectionMode, list.activatesOnReturn, list.activatesOnSpace, list.showsSeparators) = (
        .single(allowsEmpty: true), true, true, false
      )
      list.makeRow = { _ in RewindRowView(frame: .zero) }
      list.configureRow = { [weak self] view, id, _ in
        if let self, let cell = view as? RewindRowView { configureMacCell(cell, for: id) }
      }
      list.makeHeader = { _ in RewindRowView(frame: .zero) }
      list.configureHeader = { [weak self] view, _ in
        guard let self, let cell = view as? RewindRowView else { return }
        cell.userInterfaceLayoutDirection = mirrored ? .rightToLeft : .leftToRight
        cell.activate = nil
        cell.show(
          String(localized: "Continue from just before", locale: locale), symbol: nil, id: nil,
          color: .secondaryLabelColor, enabled: false)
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
    _ next: RewindPickerSheet, query: String, environment: NativeViewContext,
    phaseChanged: Bool = false
  ) {
    let previous = source
    #if os(macOS)
      let nextHeight = max(25, ceil(environment.font(.body).pointSize + 12))
      let heightChanged = currentRowHeight != nextHeight
      if heightChanged {
        currentRowHeight = nextHeight
        list.rowHeight = .fixed(nextHeight)
      }
    #else
      let direction: UISemanticContentAttribute =
        environment.isRightToLeft ? .forceRightToLeft : .forceLeftToRight
      if list.tableView.semanticContentAttribute != direction {
        list.tableView.semanticContentAttribute = direction
      }
      let heightChanged = false
    #endif
    let styleChanged =
      heightChanged || locale != environment.locale || enabled != environment.isEnabled
      || mirrored != environment.isRightToLeft
    (locale, enabled, mirrored, list.isEnabled) = (
      environment.locale, environment.isEnabled, environment.isRightToLeft, environment.isEnabled
    )
    applyUpdate(
      next, previous: previous, query: query, styleChanged: styleChanged, phaseChanged: phaseChanged
    )
  }

  private func applyUpdate(
    _ next: RewindPickerSheet, previous: RewindPickerSheet?, query: String, styleChanged: Bool,
    phaseChanged: Bool
  ) {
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
      promptsByID = Dictionary(
        matches.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    }
    if previous != nil, !phaseChanged, !styleChanged, !olderChanged, matches == oldMatches { return }
    #if os(macOS)
      let header: NativeListHeader = .custom(reuseID: "rewind-header", height: currentRowHeight + 3)
    #else
      let header: NativeListHeader = .title(
        String(localized: "Continue from just before", locale: locale))
    #endif
    var sections = [
      NativeListSection<RewindSectionID, RewindRowID>(
        id: .prompts, header: matches.isEmpty ? nil : header,
        rows: matches.isEmpty ? [.empty] : matches.map { .prompt($0.id) })
    ]
    if next.olderTitle != nil { sections.append(NativeListSection(id: .older, rows: [.older])) }
    let kept = list.selection.intersection(Set(sections.flatMap(\.rows)))
    if kept != list.selection { list.setSelection(kept) }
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

  private struct RowDisplay {
    enum Tone { case primary, accent, secondary }
    let text: String
    let symbol: String?
    let id: String?
    let tone: Tone
    let enabled: Bool
  }

  private func rowDisplay(for id: RewindRowID) -> RowDisplay? {
    switch id {
    case .prompt(let promptID):
      guard let prompt = promptsByID[promptID] else { return nil }
      return RowDisplay(
        text: RewindPickerSheet.label(prompt),
        symbol: RewindPickerSheet.isAttachmentOnly(prompt) ? "paperclip" : "text.bubble",
        id: "rewind-prompt-\(prompt.id)", tone: .primary, enabled: enabled)
    case .older:
      guard let title = source?.olderTitle else { return nil }
      return RowDisplay(
        text: title, symbol: "clock.arrow.circlepath", id: "rewind-load-older", tone: .accent,
        enabled: canChoose(id))
    case .empty:
      return RowDisplay(
        text: String(localized: "No prompts to rewind to", locale: locale), symbol: nil, id: nil,
        tone: .secondary, enabled: false)
    }
  }

  @discardableResult
  private func choose(_ id: RewindRowID) -> Bool {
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
      guard let display = rowDisplay(for: id) else { return }
      let color: NSColor =
        switch display.tone {
        case .primary: display.enabled ? .labelColor : .disabledControlTextColor
        case .accent: display.enabled ? .controlAccentColor : .disabledControlTextColor
        case .secondary: .secondaryLabelColor
        }
      cell.show(
        display.text, symbol: display.symbol, id: display.id, color: color, enabled: display.enabled
      )
    }
  #else
    func updateTouchRowHeight(traits: UITraitCollection) {
      let line = UIFont.preferredFont(forTextStyle: .body, compatibleWith: traits).lineHeight
      let nextHeight = max(52, ceil(line) + 2 * Theme.Spacing.medium)
      guard currentRowHeight != nextHeight else { return }
      currentRowHeight = nextHeight
      list.rowHeight = .fixed(nextHeight)
    }

    func clearForNotice(_ next: RewindPickerSheet) {
      (source, matches, promptsByID) = (next, [], [:])
      list.apply(sections: [])
    }

    func updateQuery(_ query: String) {
      guard let source else { return }
      applyUpdate(source, previous: source, query: query, styleChanged: false, phaseChanged: false)
    }

    private func configureTouchCell(_ cell: RewindTouchCell, for id: RewindRowID) {
      guard let display = rowDisplay(for: id) else { return }
      var content = cell.defaultContentConfiguration()
      (content.textProperties.numberOfLines, content.textProperties.lineBreakMode, content.text) = (
        1, .byTruncatingTail, display.text
      )
      content.image = display.symbol.flatMap(UIImage.init(systemName:))
      let color: UIColor =
        switch display.tone {
        case .primary: display.enabled ? .label : .tertiaryLabel
        case .accent: display.enabled ? .tintColor : .tertiaryLabel
        case .secondary: .secondaryLabel
        }
      (content.textProperties.color, content.imageProperties.tintColor) = (
        color, display.tone == .accent ? color : .secondaryLabel
      )
      (cell.contentConfiguration, cell.accessibilityIdentifier, cell.accessibilityLabel) = (
        content, display.id, display.text
      )
      cell.accessibilityTraits =
        display.symbol == nil ? .staticText : (display.enabled ? .button : [.button, .notEnabled])
      cell.selectionStyle = display.enabled ? .default : .none
      cell.activate = { [weak self] in self?.choose(id) ?? false }
    }
  #endif
}

private final class RewindPickerContent: NativeSlot {
  #if os(macOS)
    private let list = NativeSlot(frame: .zero)
    private let query = NativeValue.local("")
    private let focus = NativeValue.local(true)
    private let changes = NativeObservation()
    private let search = NativeSlot(frame: .zero)
    private let cancel = NativeSlot(frame: .zero)
    private let core = RewindListCore()
  #endif

  init(_ input: RewindPickerSheet, in context: NativeViewContext) {
    super.init(frame: .zero)
    identify("rewind-picker")
    describeContent("Rewind conversation")
    explain(
      "Choose a prompt. The conversation continues in a new chat from just before it, with the prompt ready to edit."
    )
    #if os(macOS)
      let stack = NativeStack(spacing: Theme.Spacing.medium, insets: .init(Theme.Spacing.large))
      stack.append(search)
      stack.append(list, share: 1)
      let row = NativeStack(.horizontal)
      row.appendSpace()
      row.append(cancel)
      stack.append(row)
      content = stack
    #endif
    apply(input, in: context)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  func apply(_ input: RewindPickerSheet, in context: NativeViewContext) {
    #if os(macOS)
      let (state, actions, query) = (input.state, input.actions, self.query)
      search.mount(
        SearchField(
          "Rewind to a prompt…", text: query, identifier: "rewind-search", isFocused: focus,
          submit: {
            guard state.phase == .loaded,
              let first = RewindPickerState.matching(state.prompts, query: query.value).first
            else { return }
            actions.choose(first.id)
          },
          escape: {
            actions.dismiss()
            return true
          }), in: context)
      let button = ContentAction("Cancel", in: context, action: actions.dismiss)
      button.keyEquivalent = "\u{1b}"
      cancel.content = button
      changes.cancel()
      if let notice = input.notice {
        list.content =
          notice.failure
          ? contentCaption(
            notice.text, symbol: "exclamationmark.triangle.fill", in: context,
            color: Theme.failure.resolve(in: context)) : LoadingCaptionView(title: notice.text)
      } else {
        if list.content !== core.list { list.content = core.list }
        changes.bind(
          { query.value },
          update: { [weak self] text in
            self?.core.update(input, query: text, environment: context)
          })
      }
    #else
      mount(RewindTouchNavigation(sheet: input), in: context)
    #endif
  }
}

#if os(macOS)
  private final class RewindRowView: NativeLayoutView {
    private let title = NativeLabel("", lines: 1)
    private let icon = NativeIcon()
    var activate: (() -> Bool)?

    override init(frame: NSRect) {
      super.init(frame: frame)
      addSubview(title)
      addSubview(icon)
      setAccessibilityElement(true)
      setAccessibilityChildren([])
    }

    func show(_ text: String, symbol: String?, id: String?, color: NSColor, enabled: Bool) {
      (title.value, title.textColor) = (text, color)
      title.font =
        id == nil ? .preferredFont(forTextStyle: .subheadline) : .preferredFont(forTextStyle: .body)
      title.align(isLayoutRightToLeft ? .right : .left)
      icon.show(symbol: symbol, tintColor: id == "rewind-load-older" ? color : .secondaryLabelColor)
      configureAccessibility(id: id, label: text, role: id == nil ? .staticText : .button)
      setAccessibilityEnabled(enabled || id == nil)
      requestLayout()
    }

    override func accessibilityPerformPress() -> Bool { activate?() ?? false }

    override func arrange(in rect: CGRect) {
      let (inset, symbolWidth, rtl) = (Theme.Spacing.small, CGFloat(16), isLayoutRightToLeft)
      let leading = inset + (icon.image == nil ? 0 : symbolWidth + Theme.Spacing.small)
      let height = ceil(title.intrinsicContentSize.height)
      title.place(
        in: rect.horizontalSlot(
          leading, width: max(0, rect.width - leading - inset), height: height, rtl: rtl))
      icon.place(in: rect.horizontalSlot(inset, width: symbolWidth, height: symbolWidth, rtl: rtl))
    }
  }
#else
  private struct RewindTouchNavigation: NativeControlConfiguration {
    let sheet: RewindPickerSheet
    typealias Coordinator = Void
    typealias Control = UINavigationController
    func makeControl(context: Context) -> UINavigationController {
      UINavigationController(rootViewController: RewindTouchController())
    }
    func refresh(_ navigation: UINavigationController, context: Context) {
      (navigation.viewControllers.first as? RewindTouchController)?.show(
        sheet, environment: context.environment)
    }
  }

  private final class RewindTouchController: UIViewController, UISearchResultsUpdating,
    UISearchBarDelegate
  {
    private let core = RewindListCore()
    private var source: RewindPickerSheet?
    private var query = ""
    private var locale = Locale.current
    private var enabled = true

    override func viewDidLoad() {
      super.viewDidLoad()
      definesPresentationContext = true
      let search = UISearchController(searchResultsController: nil)
      (search.obscuresBackgroundDuringPresentation, search.searchResultsUpdater) = (false, self)
      search.searchBar.delegate = self
      (navigationItem.searchController, navigationItem.preferredSearchBarPlacement) = (
        search, .stacked
      )
      (navigationItem.hidesSearchBarWhenScrolling, navigationItem.largeTitleDisplayMode) = (
        false, .never
      )
      navigationItem.leftBarButtonItem = UIBarButtonItem(
        systemItem: .cancel, primaryAction: UIAction { [weak self] _ in self?.cancel() })
      (core.list.frame, core.list.autoresizingMask) = (
        view.bounds, [.flexibleWidth, .flexibleHeight]
      )
      view.addSubview(core.list)
      setContentScrollView(core.list.tableView, for: [.top, .bottom])
      updateRowHeight()
      registerForTraitChanges(
        [UITraitPreferredContentSizeCategory.self], action: #selector(updateRowHeight))
    }

    @objc private func updateRowHeight() { core.updateTouchRowHeight(traits: traitCollection) }

    func show(_ next: RewindPickerSheet, environment: NativeViewContext) {
      loadViewIfNeeded()
      let previous = source
      let styleChanged = locale != environment.locale || enabled != environment.isEnabled
      (locale, enabled, source) = (environment.locale, environment.isEnabled, next)
      if previous == nil || styleChanged {
        navigationItem.title = String(localized: "Rewind conversation", locale: locale)
        navigationItem.searchController?.searchBar.placeholder = String(
          localized: "Rewind to a prompt\u{2026}", locale: locale)
        navigationItem.searchController?.searchBar.searchTextField.isEnabled = enabled
        navigationItem.leftBarButtonItem?.isEnabled = enabled
      }
      let phaseChanged = previous?.state.phase != next.state.phase
      let tableView = core.list.tableView
      if let notice = next.notice {
        if phaseChanged { core.clearForNotice(next) }
        let background = tableView.backgroundView as? MobileRewindNotice ?? MobileRewindNotice()
        background.show(text: notice.text, failure: notice.failure, environment: environment)
        if tableView.backgroundView !== background {
          (tableView.backgroundView, tableView.accessibilityElements) = (background, [background])
        }
        return
      }
      if phaseChanged { (tableView.backgroundView, tableView.accessibilityElements) = (nil, nil) }
      core.update(next, query: query, environment: environment, phaseChanged: phaseChanged)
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

    private func cancel() { if enabled { source?.actions.dismiss() } }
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
      row = NativeStack(
        .horizontal, spacing: Theme.Spacing.small, alignment: .center,
        views: [progress, warning, label])
      super.init(frame: frame)
      configureAccessibility(role: .staticText, isElement: true)
      addSubview(row)
    }

    func show(text: String, failure: Bool, environment: NativeViewContext) {
      let color: UIColor = failure ? Theme.failure.resolve(in: environment) : .secondaryLabel
      (label.textColor, label.value) = (color, text)
      configureAccessibility(label: text)
      warning.show(symbol: "exclamationmark.triangle.fill", tintColor: color)
      (warning.isHidden, progress.isHidden, progress.isSpinning) = (!failure, failure, !failure)
      requestLayout()
    }

    override func arrange(in rect: CGRect) {
      let size = row.contentSizeThatFits(width: max(0, rect.width - 2 * Theme.Spacing.large))
      row.place(
        x: floor((rect.width - size.width) / 2), y: floor((rect.height - size.height) / 2),
        width: size.width, height: size.height)
    }
  }
#endif
