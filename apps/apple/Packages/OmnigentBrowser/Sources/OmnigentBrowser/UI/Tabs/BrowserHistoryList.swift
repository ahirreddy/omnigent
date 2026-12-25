internal import Foundation
public import OmnigentPlatform

#if os(macOS)
  public import AppKit
#else
  public import UIKit
#endif

enum HistoryVisitAction: CaseIterable {
  case open
  case newTab
  case remove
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
  public override func loadView() { view = panel }
}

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
    store: BrowserHistoryStore, open: @escaping (URL, Bool) -> Void, clearData: (() -> Void)? = nil
  ) {
    (self.store, self.open, self.clearDataAction) = (store, open, clearData)
    list = NativeListView(
      style: browserValue(mac: .inset, touch: .insetGrouped),
      rowHeight: browserValue(mac: .fixed(38), touch: .automatic(estimated: 66)))
    super.init(frame: .zero)
    configureAccessibility(id: "browser.history", role: .group, isElement: true)
    applyTouchBackground(.grouped)
    heading.font = NativeFont.preferredFont(forTextStyle: .title2).boldVariant()
    heading.isHeading = true
    error.textColor = .systemRed
    clear.isHidden = clearData == nil
    remove.isEnabled = false
    configureList()
    configureActions()
    let header = NativeStack(
      .horizontal, spacing: 12, insets: ContentInsets(horizontal: 14, vertical: 10))
    header.append(heading)
    header.appendSpace()
    header.append(search, fixed: 220)
    let footer = NativeStack(
      .horizontal, spacing: 8, insets: ContentInsets(horizontal: 12, vertical: 10))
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
    list.showsSeparators = browserValue(mac: false, touch: true)
    list.makeRow = { _ in HistoryVisitRowView() }
    list.configureRow = { [weak self] view, id, _ in
      guard let self, let visit = visitByID[id], let row = view as? HistoryVisitRowView else {
        return
      }
      row.configureAccessibility(
        label: row.configure(visit, timeFormat: timeFormat),
        isElement: browserValue(mac: false, touch: true))
      row.setMobileCustomActions(
        HistoryVisitAction.allCases.map { action in
          (
            action.title(locale: self.locale),
            { @MainActor [weak self] in self?.perform(action, id: id) ?? false }
          )
        })
    }
    list.onSelectionChanged = { [weak self] _ in self?.syncSelectionState() }
    list.onActivate = { [weak self] id, _ in _ = self?.perform(.open, id: id) }
    list.contextMenu = { [weak self] id in
      guard let self, visitByID[id] != nil else { return [] }
      return HistoryVisitAction.allCases.map { action in
        NativeListAction(title: action.title(locale: locale), isDestructive: action == .remove) {
          [weak self] in _ = self?.perform(action, id: id)
        }
      }
    }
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
    search.onSubmit = { [weak self] in self?.search.dismissKeyboard() }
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
      guard let self, !selectedVisitIDs.isEmpty else { return }
      store.remove(visitIDs: selectedVisitIDs)
      list.setSelection([])
      syncSelectionState()
    }
    clear.onPress = { [weak self] in
      if let self, let action = clearDataAction {
        BrowserSheets.dismiss(from: self, completion: action)
      }
    }
    done.onPress = { [weak self] in if let self { BrowserSheets.dismiss(from: self) } }
  }
  private var selectedVisitIDs: Set<UUID> { list.selection.filter { visitByID[$0] != nil } }
  private func syncSelectionState() { remove.isEnabled = !selectedVisitIDs.isEmpty }
  private func perform(_ action: HistoryVisitAction, id: UUID) -> Bool {
    guard let visit = visitByID[id] else { return false }
    switch action {
    case .open, .newTab:
      open(visit.url, action == .newTab)
      if action == .open { BrowserSheets.dismiss(from: self) }
    case .remove: store.remove(visitIDs: [id])
    }
    return true
  }
  private func updateLocale() {
    (calendar, locale) = (.current, .current)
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
      (hasLoaded, lastVisits) = (true, visits)
      visitByID = Dictionary(visits.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
      list.apply(
        sections: BrowserHistoryStore.visitsByDay(visits, calendar: calendar).map {
          NativeListSection(
            id: $0.day, header: .title($0.day.formatted(dayFormat)), rows: $0.visits.map(\.id))
        })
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
  override func arrange(in rect: CGRect) { root.place(in: keyboardAdjustedBounds(in: rect)) }
}

private final class HistoryVisitRowView: NativeLayoutView {
  private let clock = NativeLabel.browser("", secondary: true, style: .caption1)
  private let page = NativeLabel.browser()
  private let address = NativeLabel.browser("", secondary: true, style: .caption1)
  private var isAccessibilitySize = false
  init() {
    super.init(frame: .zero)
    for label in [clock, page, address] { label.configureAccessibility(isElement: false) }
    addSubviews([clock, page, address])
    applyFonts()
    onAppearanceChange { [weak self] in
      self?.applyFonts()
      self?.invalidateMeasurement()
    }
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
      .compactMap(\.self).joined(separator: ", ")
  }
  private func applyFonts() {
    let caption = preferredFont(for: .caption1)
    if browserValue(mac: false, touch: true) {
      page.font = preferredFont(for: .body)
      address.font = caption
    }
    clock.font = .monospacedDigit(size: caption.pointSize)
    isAccessibilitySize = isAccessibilityTextSize
    page.maximumNumberOfLines = isAccessibilitySize ? 0 : 1
    address.maximumNumberOfLines = isAccessibilitySize ? 0 : 1
  }
  override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    let totalWidth = limit.width ?? (bounds.width > 0 ? bounds.width : 320)
    if browserValue(mac: true, touch: false) { return CGSize(width: totalWidth, height: 38) }
    let contentWidth = max(1, totalWidth - 32)
    if isAccessibilitySize {
      return CGSize(
        width: totalWidth,
        height: ceil(
          38 + clock.height(for: contentWidth) + page.height(for: contentWidth)
            + address.height(for: contentWidth)))
    }
    let clockSize = clock.contentSizeThatFits(width: contentWidth)
    let clockWidth = min(contentWidth, max(64, clockSize.width))
    let textWidth = max(1, contentWidth - clockWidth - min(max(0, contentWidth - clockWidth), 8))
    return CGSize(
      width: totalWidth,
      height: ceil(
        29 + max(clockSize.height, page.height(for: textWidth) + 1 + address.height(for: textWidth))
      ))
  }
  override func arrange(in rect: CGRect) {
    if browserValue(mac: true, touch: false) {
      arrangeHorizontal(
        in: rect, clockSize: clock.intrinsicContentSize, clockWidth: min(rect.width, 64))
      return
    }
    let area = rect.insetBy(dx: 16, dy: 14.5)
    guard area.width > 0, area.height > 0 else { return }
    if isAccessibilitySize {
      let clockHeight = clock.height(for: area.width)
      let pageHeight = page.height(for: area.width)
      clock.place(x: area.minX, y: area.minY, width: area.width, height: clockHeight)
      page.place(
        x: area.minX, y: area.minY + clockHeight + 8, width: area.width, height: pageHeight)
      address.place(
        x: area.minX, y: area.minY + clockHeight + 9 + pageHeight, width: area.width,
        height: address.height(for: area.width))
      return
    }
    let clockSize = clock.contentSizeThatFits(width: area.width)
    arrangeHorizontal(
      in: area, clockSize: clockSize, clockWidth: min(area.width, max(64, clockSize.width)))
  }
  private func arrangeHorizontal(in area: CGRect, clockSize: CGSize, clockWidth: CGFloat) {
    let gap = min(max(0, area.width - clockWidth), 8)
    let remaining = max(0, area.width - clockWidth - gap)
    let (pageHeight, addressHeight) = (page.height(for: remaining), address.height(for: remaining))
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
