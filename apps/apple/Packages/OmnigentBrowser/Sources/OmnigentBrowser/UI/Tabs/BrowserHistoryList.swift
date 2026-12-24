internal import Foundation
public import OmnigentPlatform

#if os(macOS)
  public import AppKit
#else
  public import UIKit
#endif

enum HistoryVisitAction: CaseIterable {
  case open, newTab, remove

  func title(locale: Locale) -> String {
    switch self {
    case .open: String(localized: "Open", locale: locale)
    case .newTab: String(localized: "Open in New Tab", locale: locale)
    case .remove: String(localized: "Remove from History", locale: locale)
    }
  }
}

/// Search, visit selection and removal for one profile's history.
public final class BrowserHistoryController: NativeViewController {
  private let panel: BrowserHistoryPanel

  /// Opens a visit in this tab or a new one, and optionally offers data management.
  public init(
    store: BrowserHistoryStore, open: @escaping (URL, Bool) -> Void,
    clearData: (() -> Void)? = nil
  ) {
    panel = BrowserHistoryPanel(store: store, open: open, clearData: clearData)
    super.init(nibName: nil, bundle: nil)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  /// Keeps table selection and query through store changes.
  public override func loadView() { view = panel }
}

/// Cross-platform history sheet combining search, sectioned list, selection removal, and clear data.
final class BrowserHistoryPanel: NativeLayoutView {
  private let store: BrowserHistoryStore
  private let open: (URL, Bool) -> Void
  private let clearDataAction: (() -> Void)?
  private let observation = NativeObservation()
  private var localeChange: NotificationCenter.ObservationToken?
  private var timeZoneChange: (any NSObjectProtocol)?

  private let heading = NativeLabel.browser("", style: .title2)
  private let search = NativeSearchField(id: "browser.history.search")
  private let list: NativeListView<Date, UUID>
  private let emptyTitle = NativeLabel.browser("", style: .title2)
  private let remove = NativeButton.bordered("Remove Selected", id: "browser.history.remove")
  private let clear = NativeButton.bordered("Clear Browsing Data…", id: "browser.history.clear")
  private let done = NativeButton.bordered("Done", role: .primary, id: "browser.history.done")
  private let error = NativeLabel.browser("", lines: 2, style: .caption1)
  private let root = NativeStack(.vertical)

  private var query = ""
  private var visitByID: [UUID: BrowserHistoryVisit] = [:]
  private var hasLoaded = false
  private var lastVisits: [BrowserHistoryVisit] = []
  private var calendar = Calendar.current
  private var locale = Locale.current
  private var timeFormat = Date.FormatStyle(date: .omitted, time: .shortened)
  private var dayFormat = Date.FormatStyle(date: .complete, time: .omitted)

  init(
    store: BrowserHistoryStore, open: @escaping (URL, Bool) -> Void,
    clearData: (() -> Void)? = nil
  ) {
    self.store = store
    self.open = open
    self.clearDataAction = clearData
    #if os(macOS)
      list = NativeListView(style: .inset, rowHeight: .fixed(38))
    #else
      list = NativeListView(style: .insetGrouped, rowHeight: .automatic(estimated: 66))
    #endif
    super.init(frame: .zero)
    configureAccessibility(id: "browser.history", role: .group, isElement: true)
    #if os(iOS)
      backgroundColor = .systemGroupedBackground
    #endif
    heading.font = NativeFont.preferredFont(forTextStyle: .title2).boldVariant()
    heading.isHeading = true
    error.textColor = .systemRed
    clear.isHidden = clearData == nil
    remove.isEnabled = false
    configureList()
    configureActions()

    let header = NativeStack(
      .horizontal, spacing: 12, insets: ContentInsets(horizontal: 14, vertical: 10),
      alignment: .center)
    header.append(heading)
    header.appendSpace()
    header.append(search, fixed: 220)
    let footer = NativeStack(
      .horizontal, spacing: 8, insets: ContentInsets(horizontal: 12, vertical: 10),
      alignment: .center)
    footer.append(remove)
    footer.append(clear)
    footer.append(error, share: 1)
    footer.append(done)
    root.append(header)
    root.append(list, share: 1)
    root.append(NativeRule(.horizontal))
    root.append(footer)
    addSubview(root)

    updateLocale()
    localeChange = NotificationCenter.default.addObserver(
      of: Locale.self, for: .currentLocaleDidChange
    ) { [weak self] _ in self?.updateLocale() }
    timeZoneChange = NotificationCenter.default.addObserver(
      forName: .NSSystemTimeZoneDidChange, object: nil, queue: .main
    ) { [weak self] _ in MainActor.assumeIsolated { self?.updateLocale() } }
    observation.observe { [weak self] in self?.refresh() }
  }

  isolated deinit {
    if let timeZoneChange { NotificationCenter.default.removeObserver(timeZoneChange) }
  }

  private func configureList() {
    list.selectionMode = .multiple
    list.activationPolicy = .doubleClick
    list.tableView.identify("browser.history.list")
    list.emptyView = NativeStack.centered([
      NativeIcon(symbol: "clock.arrow.circlepath", pointSize: 36), emptyTitle,
    ])
    #if os(iOS)
      list.showsSeparators = true
    #endif
    list.makeRow = { _ in HistoryVisitRowView() }
    list.configureRow = { [weak self] view, id, _ in
      guard let self, let visit = visitByID[id], let row = view as? HistoryVisitRowView else {
        return
      }
      let summary = row.configure(visit, timeFormat: timeFormat)
      #if os(iOS)
        row.configureAccessibility(label: summary, isElement: true)
        row.accessibilityCustomActions = HistoryVisitAction.allCases.map { action in
          UIAccessibilityCustomAction(name: action.title(locale: self.locale)) { [weak self] _ in
            self?.perform(action, id: id) ?? false
          }
        }
      #else
        _ = summary
      #endif
    }
    list.onSelectionChanged = { [weak self] _ in self?.syncSelectionState() }
    list.onActivate = { [weak self] id, _ in _ = self?.perform(.open, id: id) }
    list.contextMenu = { [weak self] id in self?.contextMenuActions(for: id) ?? [] }
    list.trailingSwipeActions = { [weak self] id in
      guard let self, visitByID[id] != nil else { return [] }
      return [
        NativeListAction(
          title: HistoryVisitAction.remove.title(locale: locale), symbol: "trash",
          isDestructive: true
        ) { [weak self] in _ = self?.perform(.remove, id: id) }
      ]
    }
  }

  private func configureActions() {
    search.onChange = { [weak self] text in
      guard let self, query != text else { return }
      query = text
      refresh()
    }
    search.onSubmit = { [weak self] in
      #if os(iOS)
        self?.search.searchField.resignFirstResponder()
      #endif
    }
    search.onEscape = { [weak self] in
      guard let self else { return }
      if !query.isEmpty {
        query = ""
        search.value = ""
        refresh()
      } else {
        BrowserSheets.dismiss(from: self)
      }
    }
    remove.onPress = { [weak self] in
      guard let self else { return }
      let selected = selectedVisitIDs
      guard !selected.isEmpty else { return }
      store.remove(visitIDs: selected)
      list.setSelection([])
      syncSelectionState()
    }
    clear.onPress = { [weak self] in
      guard let self, let action = clearDataAction else { return }
      BrowserSheets.dismiss(from: self, completion: action)
    }
    done.onPress = { [weak self] in if let self { BrowserSheets.dismiss(from: self) } }
  }

  private var selectedVisitIDs: Set<UUID> { list.selection.filter { visitByID[$0] != nil } }
  private func syncSelectionState() { remove.isEnabled = !selectedVisitIDs.isEmpty }

  private func contextMenuActions(for id: UUID) -> [NativeListAction] {
    guard visitByID[id] != nil else { return [] }
    return HistoryVisitAction.allCases.map { action in
      NativeListAction(title: action.title(locale: locale), isDestructive: action == .remove) {
        [weak self] in _ = self?.perform(action, id: id)
      }
    }
  }

  private func perform(_ action: HistoryVisitAction, id: UUID) -> Bool {
    guard let visit = visitByID[id] else { return false }
    switch action {
    case .open, .newTab:
      open(visit.url, action == .newTab)
      if action == .open { BrowserSheets.dismiss(from: self) }
    case .remove:
      store.remove(visitIDs: [id])
    }
    return true
  }

  private func updateLocale() {
    calendar = .current
    locale = .current
    dayFormat = Date.FormatStyle(
      date: .complete, time: .omitted, locale: locale, calendar: calendar,
      timeZone: calendar.timeZone)
    timeFormat = Date.FormatStyle(
      date: .omitted, time: .shortened, locale: locale, calendar: calendar,
      timeZone: calendar.timeZone)
    let title = String(localized: "History", locale: locale)
    heading.value = title
    configureAccessibility(label: title)
    let prompt = String(localized: "Search history", locale: locale)
    search.placeholder = prompt
    search.searchField.configureAccessibility(label: prompt)
    remove.setTitle(String(localized: "Remove Selected", locale: locale))
    clear.setTitle(String(localized: "Clear Browsing Data…", locale: locale))
    done.setTitle(String(localized: "Done", locale: locale))
    hasLoaded = false
    refresh()
  }

  private func refresh() {
    let visits = store.visits(matching: query)
    if !hasLoaded || visits != lastVisits {
      hasLoaded = true
      lastVisits = visits
      visitByID = Dictionary(visits.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
      let sections = BrowserHistoryStore.visitsByDay(visits, calendar: calendar).map { group in
        NativeListSection(
          id: group.day, header: .title(group.day.formatted(dayFormat)),
          rows: group.visits.map(\.id))
      }
      list.apply(sections: sections)
      let retained = selectedVisitIDs
      if retained != list.selection { list.setSelection(retained) }
    }
    emptyTitle.value =
      query.isEmpty
      ? String(localized: "No History", locale: locale)
      : String(localized: "No Matches", locale: locale)
    let message = store.lastError?.localizedDescription ?? ""
    error.isHidden = message.isEmpty
    error.value = message
    syncSelectionState()
    requestLayout()
  }

  override func arrange(in rect: CGRect) {
    #if os(macOS)
      root.place(in: rect)
    #else
      var area = rect.inset(by: safeAreaInsets)
      let keyboard = keyboardLayoutGuide.layoutFrame
      if keyboard.height > 0 {
        area.size.height = max(0, min(area.height, keyboard.minY - area.minY))
      }
      root.place(in: area)
    #endif
  }
}

private final class HistoryVisitRowView: NativeLayoutView {
  private let clock = NativeLabel.browser("", secondary: true, style: .caption1)
  private let page = NativeLabel.browser()
  private let address = NativeLabel.browser("", secondary: true, style: .caption1)
  private var isAccessibilitySize = false

  init() {
    super.init(frame: .zero)
    for label in [clock, page, address] {
      label.configureAccessibility(isElement: false)
      addSubview(label)
    }
    applyFonts()
    #if os(iOS)
      registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) {
        (view: HistoryVisitRowView, _) in
        view.applyFonts()
        view.invalidateMeasurement()
      }
    #endif
  }

  private func applyFonts() {
    #if os(macOS)
      clock.font = .monospacedDigit(size: NativeFont.preferredFont(forTextStyle: .caption1).pointSize)
    #else
      let traits = traitCollection
      page.font = .preferredFont(forTextStyle: .body, compatibleWith: traits)
      address.font = .preferredFont(forTextStyle: .caption1, compatibleWith: traits)
      clock.font = .monospacedDigit(size: address.font.pointSize)
      isAccessibilitySize = traits.preferredContentSizeCategory.isAccessibilityCategory
      page.maximumNumberOfLines = isAccessibilitySize ? 0 : 1
      address.maximumNumberOfLines = isAccessibilitySize ? 0 : 1
    #endif
  }

  @discardableResult
  func configure(_ visit: BrowserHistoryVisit, timeFormat: Date.FormatStyle) -> String {
    let time = visit.date.formatted(timeFormat)
    let url = BrowserHistoryStore.displayAddress(visit.url)
    clock.value = time
    page.value = visit.title.isEmpty ? url : visit.title
    address.value = url
    requestLayout()
    return [time, visit.title.isEmpty || visit.title == url ? nil : visit.title, url]
      .compactMap { $0 }.joined(separator: ", ")
  }

  override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    let totalWidth = limit.width ?? (bounds.width > 0 ? bounds.width : 320)
    #if os(macOS)
      return CGSize(width: totalWidth, height: 38)
    #else
      let contentWidth = max(1, totalWidth - 32)
      if isAccessibilitySize {
        let h =
          clock.height(for: contentWidth) + 8 + page.height(for: contentWidth) + 1
          + address.height(for: contentWidth)
        return CGSize(width: totalWidth, height: ceil(29 + h))
      }
      let clockSize = clock.contentSizeThatFits(width: contentWidth)
      let clockWidth = min(contentWidth, max(64, clockSize.width))
      let textWidth = max(1, contentWidth - clockWidth - min(max(0, contentWidth - clockWidth), 8))
      return CGSize(
        width: totalWidth,
        height: ceil(29 + max(clockSize.height, page.height(for: textWidth) + 1 + address.height(for: textWidth))))
    #endif
  }

  override func arrange(in rect: CGRect) {
    #if os(iOS)
      let area = rect.insetBy(dx: 16, dy: 14.5)
      guard area.width > 0, area.height > 0 else { return }
      if isAccessibilitySize {
        let ch = clock.height(for: area.width)
        let ph = page.height(for: area.width)
        clock.place(x: area.minX, y: area.minY, width: area.width, height: ch)
        page.place(x: area.minX, y: area.minY + ch + 8, width: area.width, height: ph)
        address.place(
          x: area.minX, y: area.minY + ch + 8 + ph + 1, width: area.width,
          height: address.height(for: area.width))
        return
      }
      let clockSize = clock.contentSizeThatFits(width: area.width)
      let clockWidth = min(area.width, max(64, clockSize.width))
    #else
      let area = rect
      let clockSize = clock.intrinsicContentSize
      let clockWidth = min(area.width, 64)
    #endif
    let gap = min(max(0, area.width - clockWidth), 8)
    let remaining = max(0, area.width - clockWidth - gap)
    let pageHeight = page.height(for: remaining)
    let addressHeight = address.height(for: remaining)
    let top = floor(area.midY - (pageHeight + addressHeight + 1) / 2)
    let rtl = isLayoutRightToLeft
    let textX = rtl ? area.minX : area.minX + clockWidth + gap
    page.place(x: textX, y: top, width: remaining, height: pageHeight)
    address.place(x: textX, y: top + pageHeight + 1, width: remaining, height: addressHeight)
    clock.place(
      x: rtl ? area.minX + remaining + gap : area.minX,
      y: floor(area.midY - clockSize.height / 2), width: clockWidth, height: clockSize.height)
  }
}
