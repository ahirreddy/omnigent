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
    public init(id: String, text: String) {
      self.id = id
      self.text = text
    }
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
    self.phase = phase
    self.prompts = prompts
    self.older = older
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
    self.state = state
    self.actions = actions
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

  static func label(_ prompt: RewindPickerState.Prompt) -> String {
    let text = prompt.text.trimmingCharacters(in: .whitespacesAndNewlines)
    return text.isEmpty ? "(attachment)" : text
  }

  static func isAttachmentOnly(_ prompt: RewindPickerState.Prompt) -> Bool {
    prompt.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
  }
}

struct RewindPickerNotice {
  let text: String
  let failure: Bool

  init?(phase: RewindPickerState.Phase) {
    switch phase {
    case .loading:
      text = "Loading prompts\u{2026}"
      failure = false
    case .failed(let message):
      text = message
      failure = true
    case .loaded: return nil
    }
  }
}

#if os(macOS)
  private final class RewindPickerContent: NativeSlot {
    private let list = NativeSlot(frame: .zero)
    private let query = NativeValue.local("")
    private let focus = NativeValue.local(true)
    private let changes = NativeObservation()
    private let search = NativeSlot(frame: .zero)
    private let cancel = NativeSlot(frame: .zero)

    init(_ input: RewindPickerSheet, in context: NativeViewContext) {
      super.init(frame: .zero)
      identify("rewind-picker")
      describeContent("Rewind conversation")
      explain(
        "Choose a prompt. The conversation continues in a new chat from just before it, with the prompt ready to edit."
      )
      let stack = NativeStack(spacing: Theme.Spacing.medium, insets: .init(Theme.Spacing.large))
      stack.append(search)
      stack.append(list, share: 1)
      let row = NativeStack(.horizontal)
      row.appendSpace()
      row.append(cancel)
      stack.append(row)
      content = stack
      apply(input, in: context)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    func apply(_ input: RewindPickerSheet, in context: NativeViewContext) {
      let state = input.state
      let actions = input.actions
      let field = SearchField(
        "Rewind to a prompt…", text: query, identifier: "rewind-search", isFocused: focus,
        submit: { [query] in
          guard state.phase == .loaded,
            let first = RewindPickerState.matching(state.prompts, query: query.value).first
          else { return }
          actions.choose(first.id)
        },
        escape: {
          actions.dismiss()
          return true
        })
      search.mount(field, in: context)
      let button = ContentAction("Cancel", in: context, action: actions.dismiss)
      button.keyEquivalent = "\u{1b}"
      cancel.content = button
      changes.cancel()
      if let notice = RewindPickerNotice(phase: state.phase) {
        list.content =
          notice.failure
          ? contentCaption(
            notice.text, symbol: "exclamationmark.triangle.fill", in: context,
            color: Theme.failure.resolve(in: context)) : LoadingCaptionView(title: notice.text)
      } else {
        changes.bind(
          { [query] in query.value },
          update: { [weak self] _ in
            guard let self else { return }
            self.list.mount(
              RewindList(
                state: state, query: self.query.value, olderTitle: input.olderTitle,
                actions: actions), in: context)
          })
      }
    }
  }
#else
  private final class RewindPickerContent: NativeSlot {
    private let list = NativeSlot(frame: .zero)

    init(_ input: RewindPickerSheet, in context: NativeViewContext) {
      super.init(frame: .zero)
      identify("rewind-picker")
      describeContent("Rewind conversation")
      explain(
        "Choose a prompt. The conversation continues in a new chat from just before it, with the prompt ready to edit."
      )
      content = list
      apply(input, in: context)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    func apply(_ input: RewindPickerSheet, in context: NativeViewContext) {
      list.mount(
        RewindList(state: input.state, olderTitle: input.olderTitle, actions: input.actions),
        in: context)
    }
  }
#endif

nonisolated enum RewindSectionID: Hashable, Sendable {
  case prompts
  case older
}

nonisolated enum RewindRowID: Hashable, Sendable {
  case prompt(String)
  case empty
  case older
}

struct RewindList: NativeControlConfiguration {
  let state: RewindPickerState
  var query: String?
  let olderTitle: String?
  let actions: RewindPickerActions

  #if os(macOS)
    typealias Coordinator = RewindListCore
    typealias Control = NativeListView<RewindSectionID, RewindRowID>

    func makeCoordinator() -> RewindListCore { RewindListCore() }
    func makeControl(context: Context) -> NativeListView<RewindSectionID, RewindRowID> {
      context.coordinator.list
    }

    func refresh(_ view: NativeListView<RewindSectionID, RewindRowID>, context: Context) {
      context.coordinator.update(self, query: query ?? "", environment: context.environment)
    }
  #else
    typealias Coordinator = Void
    typealias Control = UINavigationController

    func makeControl(context: Context) -> UINavigationController {
      UINavigationController(rootViewController: Controller())
    }

    func refresh(_ navigation: UINavigationController, context: Context) {
      guard let controller = navigation.viewControllers.first as? Controller else { return }
      controller.show(self, environment: context.environment)
    }

    final class Controller: UIViewController, UISearchResultsUpdating, UISearchBarDelegate {
      private let core = RewindListCore()
      private var source: RewindList?
      private var query = ""
      private var locale = Locale.current
      private var enabled = true

      override func viewDidLoad() {
        super.viewDidLoad()
        definesPresentationContext = true
        let search = UISearchController(searchResultsController: nil)
        search.obscuresBackgroundDuringPresentation = false
        search.searchResultsUpdater = self
        search.searchBar.delegate = self
        navigationItem.searchController = search
        navigationItem.preferredSearchBarPlacement = .stacked
        navigationItem.hidesSearchBarWhenScrolling = false
        navigationItem.largeTitleDisplayMode = .never
        navigationItem.leftBarButtonItem = UIBarButtonItem(
          systemItem: .cancel, primaryAction: UIAction { [weak self] _ in self?.cancel() })
        core.list.frame = view.bounds
        core.list.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(core.list)
        setContentScrollView(core.list.tableView, for: [.top, .bottom])
        updateRowHeight()
        registerForTraitChanges(
          [UITraitPreferredContentSizeCategory.self], action: #selector(updateRowHeight))
      }

      @objc private func updateRowHeight() {
        core.updateTouchRowHeight(traits: traitCollection)
      }

      func show(_ next: RewindList, environment: NativeViewContext) {
        loadViewIfNeeded()
        let previous = source
        let styleChanged = locale != environment.locale || enabled != environment.isEnabled
        locale = environment.locale
        enabled = environment.isEnabled
        source = next
        if previous == nil || styleChanged {
          navigationItem.title = String(localized: "Rewind conversation", locale: locale)
          navigationItem.searchController?.searchBar.placeholder = String(
            localized: "Rewind to a prompt\u{2026}", locale: locale)
          navigationItem.searchController?.searchBar.searchTextField.isEnabled = enabled
          navigationItem.leftBarButtonItem?.isEnabled = enabled
        }
        let phaseChanged = previous?.state.phase != next.state.phase
        let tableView = core.list.tableView
        if let notice = RewindPickerNotice(phase: next.state.phase) {
          if phaseChanged { core.clearForNotice(next) }
          let background = tableView.backgroundView as? MobileRewindNotice ?? MobileRewindNotice()
          background.show(notice, environment: environment)
          if tableView.backgroundView !== background {
            tableView.backgroundView = background
            tableView.accessibilityElements = [background]
          }
          return
        }
        if phaseChanged {
          tableView.backgroundView = nil
          tableView.accessibilityElements = nil
        }
        core.update(next, query: query, environment: environment, phaseChanged: phaseChanged)
      }

      func updateSearchResults(for searchController: UISearchController) {
        let text = searchController.searchBar.text ?? ""
        guard text != query else { return }
        query = text
        guard let source, source.state.phase == .loaded else { return }
        core.updateQuery(text)
      }

      func searchBarSearchButtonClicked(_ searchBar: UISearchBar) {
        if enabled, let first = core.firstMatchID { source?.actions.choose(first) }
      }

      private func cancel() {
        if enabled { source?.actions.dismiss() }
      }
    }
  #endif
}

final class RewindListCore {
  let list: NativeListView<RewindSectionID, RewindRowID>
  fileprivate var source: RewindList?
  fileprivate var matches: [RewindPickerState.Prompt] = []
  fileprivate var promptsByID: [String: RewindPickerState.Prompt] = [:]
  private var lastQuery: String?
  fileprivate var locale = Locale.current
  fileprivate var mirrored = false
  fileprivate var enabled = true
  fileprivate var currentRowHeight: CGFloat = 0

  var firstMatchID: String? { matches.first?.id }

  init() {
    let list = NativeListView<RewindSectionID, RewindRowID>(style: .plain, scrolls: true)
    self.list = list
    list.activationPolicy = .singleClick
    list.highlightStyle = .system
    list.canSelect = { [weak self] id in self?.canChoose(id) ?? false }
    list.onActivate = { [weak self] id, activation in
      guard let self else { return }
      if activation.trigger == .keyboard && activation.commandModifier { return }
      _ = self.choose(id)
    }
    list.tableView.identify("rewind-prompts")
    configurePlatformList()
  }

  func update(
    _ next: RewindList, query: String, environment: NativeViewContext, phaseChanged: Bool = false
  ) {
    let previous = source
    let heightChanged = updatePlatformStyle(environment)
    let styleChanged =
      heightChanged || locale != environment.locale || enabled != environment.isEnabled
      || mirrored != environment.isRightToLeft
    locale = environment.locale
    enabled = environment.isEnabled
    mirrored = environment.isRightToLeft
    list.isEnabled = enabled
    applyUpdate(
      next, previous: previous, query: query, styleChanged: styleChanged,
      phaseChanged: phaseChanged)
  }

  fileprivate func applyUpdate(
    _ next: RewindList, previous: RewindList?, query: String, styleChanged: Bool,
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
    if previous != nil, !phaseChanged, !styleChanged, !olderChanged, matches == oldMatches {
      return
    }

    let header: NativeListHeader? = matches.isEmpty ? nil : promptsHeader()
    var sections = [
      NativeListSection<RewindSectionID, RewindRowID>(
        id: .prompts, header: header,
        rows: matches.isEmpty ? [.empty] : matches.map { .prompt($0.id) })
    ]
    if next.olderTitle != nil {
      sections.append(NativeListSection(id: .older, rows: [.older]))
    }

    let validIDs = Set(sections.flatMap(\.rows))
    let kept = list.selection.intersection(validIDs)
    if kept != list.selection { list.setSelection(kept) }

    list.apply(sections: sections)
    if edited && matches != oldMatches {
      if matches.isEmpty {
        list.reveal(.empty, position: .top)
      } else {
        list.scrollToTop()
      }
    }
  }

  fileprivate func canChoose(_ id: RewindRowID) -> Bool {
    guard enabled, let source else { return false }
    switch id {
    case .prompt(let promptID): return promptsByID[promptID] != nil
    case .older: return source.olderTitle != nil && source.state.older != .loading
    case .empty: return false
    }
  }

  @discardableResult
  fileprivate func choose(_ id: RewindRowID) -> Bool {
    guard canChoose(id), let source else { return false }
    switch id {
    case .prompt(let promptID): source.actions.choose(promptID)
    case .older: source.actions.loadOlder()
    case .empty: return false
    }
    return true
  }
}

#if os(macOS)
  extension RewindListCore {
    fileprivate func configurePlatformList() {
      list.selectionMode = .single(allowsEmpty: true)
      list.activatesOnReturn = true
      list.activatesOnSpace = true
      list.showsSeparators = false
      list.makeRow = { _ in RewindRowView(frame: .zero) }
      list.configureRow = { [weak self] view, id, _ in
        guard let self, let cell = view as? RewindRowView else { return }
        self.configureMacCell(cell, for: id)
      }
      list.makeHeader = { _ in RewindRowView(frame: .zero) }
      list.configureHeader = { [weak self] view, _ in
        guard let self, let cell = view as? RewindRowView else { return }
        self.configureMacHeader(cell)
      }
    }

    fileprivate func updatePlatformStyle(_ environment: NativeViewContext) -> Bool {
      let nextHeight = max(25, ceil(environment.font(.body).pointSize + 12))
      guard currentRowHeight != nextHeight else { return false }
      currentRowHeight = nextHeight
      list.rowHeight = .fixed(nextHeight)
      return true
    }

    fileprivate func promptsHeader() -> NativeListHeader {
      .custom(reuseID: "rewind-header", height: currentRowHeight + 3)
    }

    private func configureMacHeader(_ cell: RewindRowView) {
      cell.userInterfaceLayoutDirection = mirrored ? .rightToLeft : .leftToRight
      cell.activate = nil
      cell.show(
        String(localized: "Continue from just before", locale: locale), symbol: nil, id: nil,
        color: .secondaryLabelColor, enabled: false)
    }

    private func configureMacCell(_ cell: RewindRowView, for id: RewindRowID) {
      cell.userInterfaceLayoutDirection = mirrored ? .rightToLeft : .leftToRight
      cell.activate = { [weak self] in self?.choose(id) ?? false }
      switch id {
      case .prompt(let promptID):
        guard let prompt = promptsByID[promptID] else { return }
        cell.show(
          RewindPickerSheet.label(prompt),
          symbol: RewindPickerSheet.isAttachmentOnly(prompt) ? "paperclip" : "text.bubble",
          id: "rewind-prompt-\(prompt.id)",
          color: enabled ? .labelColor : .disabledControlTextColor, enabled: enabled)
      case .older:
        guard let source, let title = source.olderTitle else { return }
        let available = enabled && source.state.older != .loading
        cell.show(
          title, symbol: "clock.arrow.circlepath", id: "rewind-load-older",
          color: available ? .controlAccentColor : .disabledControlTextColor, enabled: available)
      case .empty:
        cell.show(
          String(localized: "No prompts to rewind to", locale: locale), symbol: nil, id: nil,
          color: .secondaryLabelColor, enabled: false)
      }
    }
  }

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
      title.value = text
      title.textColor = color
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
      let inset = Theme.Spacing.small
      let symbolWidth: CGFloat = 16
      let leading = inset + (icon.image == nil ? 0 : symbolWidth + Theme.Spacing.small)
      let width = max(0, rect.width - leading - inset)
      let height = ceil(title.intrinsicContentSize.height)
      let mirrored = isLayoutRightToLeft
      title.place(
        x: mirrored ? inset : leading, y: floor((rect.height - height) / 2), width: width,
        height: height)
      icon.place(
        x: mirrored ? rect.width - inset - symbolWidth : inset,
        y: floor((rect.height - symbolWidth) / 2), width: symbolWidth, height: symbolWidth)
    }
  }
#else
  typealias MobileRewindList = RewindList

  extension RewindListCore {
    fileprivate func configurePlatformList() {
      list.selectionMode = .none
      list.showsSeparators = true
      list.makeUIKitCell = { _, key in RewindTouchCell(style: .default, reuseIdentifier: key) }
      list.configureUIKitCell = { [weak self] cell, id, _ in
        guard let self, let row = cell as? RewindTouchCell else { return }
        self.configureTouchCell(row, for: id)
      }
    }

    fileprivate func updatePlatformStyle(_ environment: NativeViewContext) -> Bool {
      let direction: UISemanticContentAttribute =
        environment.isRightToLeft ? .forceRightToLeft : .forceLeftToRight
      if list.tableView.semanticContentAttribute != direction {
        list.tableView.semanticContentAttribute = direction
      }
      return false
    }

    fileprivate func promptsHeader() -> NativeListHeader {
      .title(String(localized: "Continue from just before", locale: locale))
    }

    func updateTouchRowHeight(traits: UITraitCollection) {
      let line = UIFont.preferredFont(forTextStyle: .body, compatibleWith: traits).lineHeight
      let nextHeight = max(52, ceil(line) + 2 * Theme.Spacing.medium)
      guard currentRowHeight != nextHeight else { return }
      currentRowHeight = nextHeight
      list.rowHeight = .fixed(nextHeight)
    }

    func clearForNotice(_ next: RewindList) {
      source = next
      matches.removeAll()
      promptsByID.removeAll()
      list.apply(sections: [])
    }

    func updateQuery(_ query: String) {
      guard let source else { return }
      applyUpdate(source, previous: source, query: query, styleChanged: false, phaseChanged: false)
    }

    private func configureTouchCell(_ cell: RewindTouchCell, for id: RewindRowID) {
      var content = cell.defaultContentConfiguration()
      content.textProperties.numberOfLines = 1
      content.textProperties.lineBreakMode = .byTruncatingTail
      let selectable = canChoose(id)
      switch id {
      case .prompt(let promptID):
        guard let prompt = promptsByID[promptID] else { return }
        content.text = RewindPickerSheet.label(prompt)
        let symbol = RewindPickerSheet.isAttachmentOnly(prompt) ? "paperclip" : "text.bubble"
        content.image = UIImage(systemName: symbol)
        content.imageProperties.tintColor = .secondaryLabel
        content.textProperties.color = enabled ? .label : .tertiaryLabel
        cell.accessibilityIdentifier = "rewind-prompt-\(prompt.id)"
      case .older:
        content.text = source?.olderTitle
        content.image = UIImage(systemName: "clock.arrow.circlepath")
        content.textProperties.color = selectable ? .tintColor : .tertiaryLabel
        content.imageProperties.tintColor = content.textProperties.color
        cell.accessibilityIdentifier = "rewind-load-older"
      case .empty:
        content.text = String(localized: "No prompts to rewind to", locale: locale)
        content.textProperties.color = .secondaryLabel
        cell.accessibilityIdentifier = nil
      }
      cell.contentConfiguration = content
      cell.accessibilityLabel = content.text
      cell.accessibilityTraits =
        content.image == nil ? .staticText : (selectable ? .button : [.button, .notEnabled])
      cell.selectionStyle = selectable ? .default : .none
      cell.activate = { [weak self] in self?.choose(id) ?? false }
    }
  }

  private final class RewindTouchCell: UITableViewCell {
    var activate: (() -> Bool)?
    override func accessibilityActivate() -> Bool { activate?() ?? false }
  }

  final class MobileRewindNotice: NativeLayoutView {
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

    func show(_ notice: RewindPickerNotice, environment: NativeViewContext) {
      let color: UIColor =
        notice.failure ? Theme.failure.resolve(in: environment) : .secondaryLabel
      label.textColor = color
      label.value = notice.text
      configureAccessibility(label: notice.text)
      warning.show(symbol: "exclamationmark.triangle.fill", tintColor: color)
      warning.isHidden = !notice.failure
      progress.isHidden = notice.failure
      progress.isSpinning = !notice.failure
      requestLayout()
    }

    override func arrange(in rect: CGRect) {
      let available = max(0, rect.width - 2 * Theme.Spacing.large)
      let size = row.contentSizeThatFits(width: available)
      row.place(
        x: floor((rect.width - size.width) / 2), y: floor((rect.height - size.height) / 2),
        width: size.width, height: size.height)
    }
  }
#endif
