import CoreGraphics
import Foundation
public import OmnigentPlatform

#if os(macOS)
  public import AppKit
#else
  public import UIKit
#endif

/// The `/rewind` picker's state (the web's `RewindPicker`).
nonisolated public struct RewindPickerState: Hashable, Sendable {
  /// One prompt to continue from just before.
  public struct Prompt: Hashable, Sendable, Identifiable {
    /// The prompt's item id.
    public var id: String
    /// Its text; empty for a prompt of attachments only.
    public var text: String

    /// Creates a prompt.
    /// - Parameters:
    ///   - id: Item id.
    ///   - text: Text.
    public init(id: String, text: String) {
      self.id = id
      self.text = text
    }
  }

  /// Reading the newest prompts.
  public enum Phase: Hashable, Sendable {
    /// Being read.
    case loading
    /// Listed.
    case loaded
    /// They could not be read.
    case failed(String)
  }

  /// Older prompts.
  public enum Older: Hashable, Sendable {
    /// None remain.
    case none
    /// More can be read.
    case available
    /// Being read.
    case loading
    /// The last read failed; it can be tried again.
    case failed(String)
  }

  /// The newest batch.
  public var phase: Phase
  /// The prompts read so far, newest first.
  public var prompts: [Prompt]
  /// Older prompts.
  public var older: Older

  /// Creates a state.
  /// - Parameters:
  ///   - phase: The newest batch.
  ///   - prompts: Newest first.
  ///   - older: Older prompts.
  public init(phase: Phase, prompts: [Prompt] = [], older: Older = .none) {
    self.phase = phase
    self.prompts = prompts
    self.older = older
  }

  /// The prompts whose text contains every word of `query`, in any case; all for a blank one.
  public static func matching(_ prompts: [Prompt], query: String) -> [Prompt] {
    let words = query.split(whereSeparator: \.isWhitespace)
    guard !words.isEmpty else { return prompts }
    return prompts.filter { prompt in
      words.allSatisfy { prompt.text.localizedCaseInsensitiveContains($0) }
    }
  }
}

/// The picker's actions.
public struct RewindPickerActions {
  /// Continues from just before the prompt with this id.
  public var choose: @MainActor (String) -> Void
  /// Reads the next older prompts.
  public var loadOlder: @MainActor () -> Void
  /// Closes the picker.
  public var dismiss: @MainActor () -> Void

  /// Creates actions.
  /// - Parameters:
  ///   - choose: Rewind to a prompt.
  ///   - loadOlder: Read older prompts.
  ///   - dismiss: Close.
  public init(
    choose: @escaping @MainActor (String) -> Void, loadOlder: @escaping @MainActor () -> Void,
    dismiss: @escaping @MainActor () -> Void
  ) {
    self.choose = choose
    self.loadOlder = loadOlder
    self.dismiss = dismiss
  }
}

/// The session's prompts, newest first and searchable. Choosing one continues the conversation
/// in a new chat from just before it, with the prompt ready to edit.
public struct RewindPickerSheet {
  fileprivate let state: RewindPickerState
  fileprivate let actions: RewindPickerActions
  /// Pairs the available prompts with selection, pagination and dismissal actions.
  public init(state: RewindPickerState, actions: RewindPickerActions) {
    self.state = state
    self.actions = actions
  }

  /// The sheet.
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

  /// A prompt's row: its text, or "(attachment)" for one with only files.
  static func label(_ prompt: RewindPickerState.Prompt) -> String {
    let text = prompt.text.trimmingCharacters(in: .whitespacesAndNewlines)
    return text.isEmpty ? "(attachment)" : text
  }

  /// A prompt of files alone, with no text.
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

private final class RewindPickerContent: NativeSlot {
  private let list = NativeSlot(frame: .zero)
  #if os(macOS)
    private let query = NativeValue.local("")
    private let focus = NativeValue.local(true)
    private let changes = NativeObservation()
    private let search = NativeSlot(frame: .zero)
    private let cancel = NativeSlot(frame: .zero)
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
    #else
      content = list
    #endif
    apply(input, in: context)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  func apply(_ input: RewindPickerSheet, in context: NativeViewContext) {
    let state = input.state
    let actions = input.actions
    #if os(macOS)
      let field = SearchField(
        "Rewind to a prompt…", text: query, identifier: "rewind-search",
        isFocused: focus,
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
    #else
      list.mount(
        RewindList(state: state, olderTitle: input.olderTitle, actions: actions), in: context)
    #endif
  }
}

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

    final class Controller: UIViewController {
      private let core = RewindListCore()
      private var source: RewindList?
      private var query = ""
      private var locale = Locale.current
      private var enabled = true

      override func viewDidLoad() {
        super.viewDidLoad()
        installNavigation()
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
        if previous == nil || styleChanged { updateNavigation(locale: locale, enabled: enabled) }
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

      func search(_ text: String) {
        guard text != query else { return }
        query = text
        guard let source, source.state.phase == .loaded else { return }
        core.updateQuery(text)
      }

      func submitSearch() {
        if enabled, let first = core.firstMatchID { source?.actions.choose(first) }
      }

      func cancel() {
        if enabled { source?.actions.dismiss() }
      }
    }
  #endif
}

#if os(iOS)
  typealias MobileRewindList = RewindList
#endif

final class RewindListCore {
  let list: NativeListView<RewindSectionID, RewindRowID>
  private var source: RewindList?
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
    list.activationPolicy = .singleClick
    list.highlightStyle = .system
    list.canSelect = { [weak self] id in self?.canChoose(id) ?? false }
    list.onActivate = { [weak self] id, activation in
      guard let self else { return }
      if activation.trigger == .keyboard && activation.commandModifier { return }
      _ = self.choose(id)
    }
    list.tableView.identify("rewind-prompts")
    #if os(macOS)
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
    #else
      list.selectionMode = .none
      list.showsSeparators = true
      list.makeUIKitCell = { _, key in RewindTouchCell(style: .default, reuseIdentifier: key) }
      list.configureUIKitCell = { [weak self] cell, id, _ in
        guard let self, let row = cell as? RewindTouchCell else { return }
        self.configureTouchCell(row, for: id)
      }
    #endif
  }

  #if os(iOS)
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
  #endif

  func update(
    _ next: RewindList, query: String, environment: NativeViewContext, phaseChanged: Bool = false
  ) {
    let previous = source
    #if os(macOS)
      let nextHeight = max(25, ceil(NSFont.preferredFont(forTextStyle: .body).pointSize + 12))
      let heightChanged = currentRowHeight != nextHeight
      if heightChanged {
        currentRowHeight = nextHeight
        list.rowHeight = .fixed(nextHeight)
      }
    #else
      let heightChanged = false
    #endif
    let nextMirrored = environment.isRightToLeft
    let styleChanged =
      heightChanged || locale != environment.locale || enabled != environment.isEnabled
      || mirrored != nextMirrored
    locale = environment.locale
    enabled = environment.isEnabled
    mirrored = nextMirrored
    #if os(iOS)
      let direction: UISemanticContentAttribute =
        nextMirrored ? .forceRightToLeft : .forceLeftToRight
      if list.tableView.semanticContentAttribute != direction {
        list.tableView.semanticContentAttribute = direction
      }
    #endif
    list.isEnabled = enabled
    applyUpdate(
      next, previous: previous, query: query, styleChanged: styleChanged,
      phaseChanged: phaseChanged)
  }

  private func applyUpdate(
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

    let header: NativeListHeader? =
      if matches.isEmpty {
        nil
      } else {
        #if os(macOS)
          .custom(reuseID: "rewind-header", height: currentRowHeight + 3)
        #else
          .title(String(localized: "Continue from just before", locale: locale))
        #endif
      }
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

  private func canChoose(_ id: RewindRowID) -> Bool {
    guard enabled, let source else { return false }
    switch id {
    case .prompt(let promptID): return promptsByID[promptID] != nil
    case .older: return source.olderTitle != nil && source.state.older != .loading
    case .empty: return false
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
  #else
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
  #endif
}

#if os(macOS)
  private final class RewindRowView: NativeView {
    private let title = NSTextField(labelWithString: "")
    private let icon = NSImageView()
    private var mirrored: Bool { userInterfaceLayoutDirection == .rightToLeft }
    var activate: (() -> Bool)?

    override init(frame: NSRect) {
      super.init(frame: frame)
      title.lineBreakMode = .byTruncatingTail
      addSubview(title)
      addSubview(icon)
      setAccessibilityElement(true)
      setAccessibilityChildren([])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    func show(_ text: String, symbol: String?, id: String?, color: NSColor, enabled: Bool) {
      title.stringValue = text
      title.textColor = color
      title.font =
        id == nil ? .preferredFont(forTextStyle: .subheadline) : .preferredFont(forTextStyle: .body)
      title.alignment = mirrored ? .right : .left
      icon.image = symbol.flatMap { NSImage(systemSymbolName: $0, accessibilityDescription: nil) }
      icon.contentTintColor = id == "rewind-load-older" ? color : .secondaryLabelColor
      setAccessibilityRole(id == nil ? .staticText : .button)
      setAccessibilityLabel(text)
      setAccessibilityIdentifier(id)
      setAccessibilityEnabled(enabled || id == nil)
      needsLayout = true
    }

    override func accessibilityPerformPress() -> Bool { activate?() ?? false }

    override func layout() {
      super.layout()
      let inset = Theme.Spacing.small
      let symbolWidth: CGFloat = 16
      let leading = inset + (icon.image == nil ? 0 : symbolWidth + Theme.Spacing.small)
      let width = max(0, bounds.width - leading - inset)
      let height = ceil(title.intrinsicContentSize.height)
      title.frame = NSRect(
        x: mirrored ? inset : leading, y: floor((bounds.height - height) / 2), width: width,
        height: height)
      icon.frame = NSRect(
        x: mirrored ? bounds.width - inset - symbolWidth : inset,
        y: floor((bounds.height - symbolWidth) / 2), width: symbolWidth, height: symbolWidth)
    }
  }
#else
  private final class RewindTouchCell: UITableViewCell {
    var activate: (() -> Bool)?
    override func accessibilityActivate() -> Bool { activate?() ?? false }
  }
#endif

#if os(iOS)
  extension MobileRewindList.Controller: UISearchResultsUpdating, UISearchBarDelegate {
    func installNavigation() {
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
    }

    func updateNavigation(locale: Locale, enabled: Bool) {
      navigationItem.title = String(localized: "Rewind conversation", locale: locale)
      navigationItem.searchController?.searchBar.placeholder = String(
        localized: "Rewind to a prompt\u{2026}", locale: locale)
      navigationItem.searchController?.searchBar.searchTextField.isEnabled = enabled
      navigationItem.leftBarButtonItem?.isEnabled = enabled
    }

    func updateSearchResults(for searchController: UISearchController) {
      search(searchController.searchBar.text ?? "")
    }

    func searchBarSearchButtonClicked(_ searchBar: UISearchBar) {
      submitSearch()
    }
  }

  final class MobileRewindNotice: UIView {
    private let progress = UIActivityIndicatorView(style: .medium)
    private let warning = UIImageView(image: UIImage(systemName: "exclamationmark.triangle.fill"))
    private let label = UILabel()

    override init(frame: CGRect) {
      super.init(frame: frame)
      isAccessibilityElement = true
      accessibilityTraits = .staticText
      label.font = .preferredFont(forTextStyle: .callout)
      label.adjustsFontForContentSizeCategory = true
      label.numberOfLines = 0
      warning.preferredSymbolConfiguration = .init(textStyle: .callout)
      warning.adjustsImageSizeForAccessibilityContentSizeCategory = true
      warning.setContentCompressionResistancePriority(.required, for: .horizontal)
      let row = UIStackView(arrangedSubviews: [progress, warning, label])
      row.spacing = Theme.Spacing.small
      row.alignment = .center
      row.translatesAutoresizingMaskIntoConstraints = false
      addSubview(row)
      NSLayoutConstraint.activate([
        row.centerXAnchor.constraint(equalTo: centerXAnchor),
        row.centerYAnchor.constraint(equalTo: centerYAnchor),
        row.leadingAnchor.constraint(greaterThanOrEqualTo: layoutMarginsGuide.leadingAnchor),
      ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    func show(_ notice: RewindPickerNotice, environment: NativeViewContext) {
      let color: UIColor =
        notice.failure ? Theme.failure.resolve(in: environment) : .secondaryLabel
      if label.textColor != color {
        label.textColor = color
        warning.tintColor = color
      }
      if label.text != notice.text {
        label.text = notice.text
        accessibilityLabel = notice.text
      }
      warning.isHidden = !notice.failure
      if notice.failure && progress.isAnimating { progress.stopAnimating() }
      if !notice.failure && !progress.isAnimating { progress.startAnimating() }
    }
  }
#endif
