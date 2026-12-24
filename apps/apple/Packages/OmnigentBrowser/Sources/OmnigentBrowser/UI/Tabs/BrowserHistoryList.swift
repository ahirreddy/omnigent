internal import Foundation
internal import OmnigentPlatform

#if os(macOS)
  public import AppKit
  internal import Observation
#else
  public import UIKit
#endif

#if os(macOS)
  struct MacBrowserHistoryList {
    let visits: [BrowserHistoryVisit]
    @NativeValue var selection: Set<UUID>
    let open: (URL, Bool) -> Void
    let remove: (UUID) -> Void
  }
#else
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

/// Cross-platform sectioned history list backed by ``NativeListView``.
final class BrowserHistoryList: NativeLayoutView {
  private let list: NativeListView<Date, UUID>
  private var visits: [BrowserHistoryVisit] = []
  private var visitByID: [UUID: BrowserHistoryVisit] = [:]
  private var hasLoaded = false
  private var calendar = Calendar.current
  private var locale = Locale.current
  private var timeZone = TimeZone.current
  private var timeFormat = Date.FormatStyle(date: .omitted, time: .shortened)
  private var dayFormat = Date.FormatStyle(date: .complete, time: .omitted)

  var selectionChanged: ((Set<UUID>) -> Void)?
  var performAction: ((HistoryVisitAction, UUID) -> Bool)?

  #if os(macOS)
    var tableView: NSTableView { list.tableView }
  #else
    var tableView: UITableView { list.tableView }
  #endif

  var hasSelection: Bool { !selectedVisitIDs.isEmpty }
  var selectedVisitIDs: Set<UUID> { list.selection.filter { visitByID[$0] != nil } }

  init() {
    #if os(macOS)
      list = NativeListView(style: .inset, rowHeight: .fixed(38))
    #else
      list = NativeListView(style: .insetGrouped, rowHeight: .automatic(estimated: 66))
    #endif
    super.init(frame: .zero)

    list.selectionMode = .multiple
    list.activationPolicy = .doubleClick
    list.tableView.browserID("browser.history.list")
    list.onSelectionChanged = { [weak self] _ in
      guard let self else { return }
      self.selectionChanged?(self.selectedVisitIDs)
    }
    list.onActivate = { [weak self] id, _ in
      _ = self?.performAction?(.open, id)
    }
    list.contextMenu = { [weak self] id in
      self?.contextMenuActions(for: id) ?? []
    }
    list.trailingSwipeActions = { [weak self] id in
      guard let self, self.visitByID[id] != nil else { return [] }
      return [
        NativeListAction(
          title: HistoryVisitAction.remove.title(locale: self.locale),
          symbol: "trash",
          isDestructive: true
        ) { [weak self] in
          _ = self?.performAction?(.remove, id)
        }
      ]
    }

    #if os(macOS)
      list.makeHeader = { _ in
        let label = NSTextField(labelWithString: "")
        label.font = .preferredFont(forTextStyle: .headline)
        return label
      }
      list.configureHeader = { [weak self] view, day in
        guard let self, let label = view as? NSTextField else { return }
        label.stringValue = day.formatted(self.dayFormat)
      }
      list.makeRow = { _ in HistoryVisitRowView() }
      list.configureRow = { [weak self] view, id, _ in
        guard let self, let visit = self.visitByID[id], let row = view as? HistoryVisitRowView
        else { return }
        _ = row.configure(visit, timeFormat: self.timeFormat)
      }
    #else
      list.showsSeparators = true
      list.makeUIKitCell = { [weak self] tableView, reuseID in
        let row = HistoryVisitRowView()
        row.updateFonts(for: tableView.traitCollection)
        let cell = NativeListHostCell(content: row, reuseIdentifier: reuseID)
        cell.backgroundColor = .secondarySystemGroupedBackground
        cell.isAccessibilityElement = true
        row.onFontCategoryChanged = { [weak self, weak cell] in
          cell?.invalidateIntrinsicContentSize()
          self?.list.invalidateRowHeights()
        }
        return cell
      }
      list.configureUIKitCell = { [weak self] cell, id, _ in
        guard let self, let visit = self.visitByID[id],
          let host = cell as? NativeListHostCell,
          let row = host.content as? HistoryVisitRowView
        else { return }
        row.updateFonts(for: self.list.tableView.traitCollection)
        cell.accessibilityLabel = row.configure(visit, timeFormat: self.timeFormat)
        cell.accessibilityCustomActions = HistoryVisitAction.allCases.map { action in
          UIAccessibilityCustomAction(name: action.title(locale: self.locale)) { [weak self] _ in
            self?.performAction?(action, id) ?? false
          }
        }
      }
    #endif

    addSubview(list)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  #if os(iOS)
    override var intrinsicContentSize: CGSize {
      CGSize(width: UIView.noIntrinsicMetric, height: UIView.noIntrinsicMetric)
    }
  #endif

  func contextMenuActions(for id: UUID) -> [NativeListAction] {
    guard visitByID[id] != nil else { return [] }
    return HistoryVisitAction.allCases.map { action in
      NativeListAction(
        title: action.title(locale: locale),
        isDestructive: action == .remove
      ) { [weak self] in
        _ = self?.performAction?(action, id)
      }
    }
  }

  func update(
    _ next: [BrowserHistoryVisit], calendar nextCalendar: Calendar, locale nextLocale: Locale,
    pruneHiddenSelection: Bool = true
  ) {
    let nextTimeZone = nextCalendar.timeZone
    guard !hasLoaded || visits != next || calendar != nextCalendar || locale != nextLocale
      || timeZone != nextTimeZone
    else { return }
    hasLoaded = true
    visits = next
    calendar = nextCalendar
    locale = nextLocale
    timeZone = nextTimeZone
    dayFormat = Date.FormatStyle(
      date: .complete, time: .omitted, locale: nextLocale, calendar: nextCalendar,
      timeZone: nextTimeZone)
    timeFormat = Date.FormatStyle(
      date: .omitted, time: .shortened, locale: nextLocale, calendar: nextCalendar,
      timeZone: nextTimeZone)
    visitByID = Dictionary(next.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })

    let days = BrowserHistoryStore.visitsByDay(next, calendar: nextCalendar)
    let sections = days.map { group in
      #if os(macOS)
        let header: NativeListHeader = .custom(reuseID: "day", height: 28)
      #else
        let header: NativeListHeader = .title(group.day.formatted(dayFormat))
      #endif
      return NativeListSection(id: group.day, header: header, rows: group.visits.map(\.id))
    }
    list.apply(sections: sections)

    if pruneHiddenSelection {
      let retained = selectedVisitIDs
      if retained != list.selection {
        list.setSelection(retained)
        selectionChanged?(retained)
      }
    }
  }

  func clearSelection() {
    let hadSelection = !list.selection.isEmpty
    list.setSelection([])
    if hadSelection { selectionChanged?([]) }
  }

  #if os(macOS)
    func update(_ next: MacBrowserHistoryList, environment: NativeViewContext) {
      selectionChanged = { picked in
        if picked != next.selection { next.selection = picked }
      }
      performAction = { [weak self] action, id in
        guard let visit = self?.visitByID[id] else { return false }
        switch action {
        case .open: next.open(visit.url, false)
        case .newTab: next.open(visit.url, true)
        case .remove: next.remove(visit.id)
        }
        return true
      }
      var groupingCalendar = Calendar.current
      groupingCalendar.timeZone = TimeZone.current
      update(
        next.visits, calendar: groupingCalendar, locale: environment.locale,
        pruneHiddenSelection: false)
      list.setSelection(next.selection)
    }
  #endif
}

private final class HistoryVisitRowView: NativeLayoutView {
  private let clock = BrowserLabel.browserLabel("", secondary: true)
  private let page = BrowserLabel.browserLabel("")
  private let address = BrowserLabel.browserLabel("", secondary: true)
  #if os(iOS)
    var onFontCategoryChanged: (() -> Void)?
    private var appliedCategory: UIContentSizeCategory?
    private var isAccessibilitySize = false
  #endif

  init() {
    super.init(frame: .zero)
    #if os(macOS)
      let caption = NSFont.preferredFont(forTextStyle: .caption1)
      clock.font = .monospacedDigitSystemFont(ofSize: caption.pointSize, weight: .regular)
      page.font = .preferredFont(forTextStyle: .body)
      address.font = caption
    #else
      for label in [clock, page, address] { label.isAccessibilityElement = false }
      updateFonts(for: traitCollection)
      registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) {
        (view: HistoryVisitRowView, _) in
        view.updateFonts(for: view.traitCollection)
        view.invalidateMeasurement()
        view.requestLayout()
        view.onFontCategoryChanged?()
      }
    #endif
    for label in [clock, page, address] { addSubview(label) }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  #if os(iOS)
    func updateFonts(for traits: UITraitCollection) {
      let category = traits.preferredContentSizeCategory
      guard appliedCategory != category else { return }
      appliedCategory = category
      page.font = .preferredFont(forTextStyle: .body, compatibleWith: traits)
      address.font = .preferredFont(forTextStyle: .caption1, compatibleWith: traits)
      clock.font = .monospacedDigitSystemFont(ofSize: address.font.pointSize, weight: .regular)
      isAccessibilitySize = category.isAccessibilityCategory
      page.numberOfLines = isAccessibilitySize ? 0 : 1
      address.numberOfLines = isAccessibilitySize ? 0 : 1
    }

    override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
      if traitCollection.preferredContentSizeCategory != .unspecified {
        updateFonts(for: traitCollection)
      }
      let totalWidth = limit.width ?? (bounds.width > 0 ? bounds.width : 320)
      let contentWidth = max(1, totalWidth - 32)
      let verticalPadding: CGFloat = 29
      if isAccessibilitySize {
        let clockHeight = clock.contentSizeThatFits(width: contentWidth).height
        let pageHeight = page.contentSizeThatFits(width: contentWidth).height
        let addressHeight = address.contentSizeThatFits(width: contentWidth).height
        return CGSize(
          width: totalWidth,
          height: ceil(verticalPadding + clockHeight + 8 + pageHeight + 1 + addressHeight))
      }
      let clockSize = clock.contentSizeThatFits(width: contentWidth)
      let clockWidth = min(contentWidth, max(64, clockSize.width))
      let gap = min(max(0, contentWidth - clockWidth), 8)
      let textWidth = max(1, contentWidth - clockWidth - gap)
      let pageHeight = page.contentSizeThatFits(width: textWidth).height
      let addressHeight = address.contentSizeThatFits(width: textWidth).height
      return CGSize(
        width: totalWidth,
        height: ceil(verticalPadding + max(clockSize.height, pageHeight + 1 + addressHeight)))
    }
  #endif

  @discardableResult
  func configure(_ visit: BrowserHistoryVisit, timeFormat: Date.FormatStyle) -> String {
    let time = visit.date.formatted(timeFormat)
    let url = BrowserHistoryStore.displayAddress(visit.url)
    clock.browserText = time
    page.browserText = visit.title.isEmpty ? url : visit.title
    address.browserText = url
    requestLayout()
    return [time, visit.title.isEmpty || visit.title == url ? nil : visit.title, url]
      .compactMap { $0 }.joined(separator: ", ")
  }

  override func arrange(in rect: CGRect) {
    #if os(iOS)
      if traitCollection.preferredContentSizeCategory != .unspecified {
        updateFonts(for: traitCollection)
      }
      let area = rect.insetBy(dx: 16, dy: 14.5)
      guard area.width > 0, area.height > 0 else { return }
      if isAccessibilitySize {
        let clockHeight = clock.contentSizeThatFits(width: area.width).height
        let pageHeight = page.contentSizeThatFits(width: area.width).height
        let addressHeight = address.contentSizeThatFits(width: area.width).height
        clock.place(x: area.minX, y: area.minY, width: area.width, height: clockHeight)
        let pageY = area.minY + clockHeight + 8
        page.place(x: area.minX, y: pageY, width: area.width, height: pageHeight)
        address.place(
          x: area.minX, y: pageY + pageHeight + 1, width: area.width, height: addressHeight)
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
    #if os(iOS)
      let pageHeight = page.contentSizeThatFits(width: remaining).height
      let addressHeight = address.contentSizeThatFits(width: remaining).height
    #else
      let pageHeight = page.intrinsicContentSize.height
      let addressHeight = address.intrinsicContentSize.height
    #endif
    let top = floor(area.midY - (pageHeight + addressHeight + 1) / 2)
    let rtl = isLayoutRightToLeft
    let addressX = rtl ? area.minX : area.minX + clockWidth + gap
    page.place(x: addressX, y: top, width: remaining, height: pageHeight)
    address.place(x: addressX, y: top + pageHeight + 1, width: remaining, height: addressHeight)
    let clockX = rtl ? area.minX + remaining + gap : area.minX
    clock.place(
      x: clockX, y: floor(area.midY - clockSize.height / 2),
      width: clockWidth, height: clockSize.height)
  }
}

#if os(macOS)
  @Observable private final class HistorySearch {
    var query = ""
    var selection: Set<UUID> = []
  }

  /// Search, visit selection and removal for one profile's history.
  public final class BrowserHistoryController: NSViewController {
    private var localeChange: NotificationCenter.ObservationToken?
    private let store: BrowserHistoryStore
    private let open: (URL, Bool) -> Void
    private let clearData: (() -> Void)?
    private let search = HistorySearch()
    private let changes = NativeObservation()
    private let panel = HistoryPanel()

    /// Opens a visit in this tab or a new one, and optionally offers data management.
    public init(
      store: BrowserHistoryStore, open: @escaping (URL, Bool) -> Void,
      clearData: (() -> Void)? = nil
    ) {
      self.store = store
      self.open = open
      self.clearData = clearData
      super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    /// Keeps table selection and query through store changes.
    public override func loadView() {
      view = panel
      localeChange = NotificationCenter.default.addObserver(
        of: Locale.self, for: .currentLocaleDidChange
      ) { [weak self] _ in
        self?.refresh()
      }
      NotificationCenter.default.addObserver(
        self, selector: #selector(refresh),
        name: .NSSystemTimeZoneDidChange, object: nil)
      refresh()
    }

    @objc private func refresh() {
      changes.observe { [weak self] in self?.apply() }
    }

    private func apply() {
      let selection = NativeValue(
        get: { [search] in search.selection }, set: { [search] in search.selection = $0 })
      let query = NativeValue(
        get: { [search] in search.query }, set: { [search] in search.query = $0 })
      let list = MacBrowserHistoryList(
        visits: store.visits(matching: search.query), selection: selection,
        open: { [weak panel, open] url, newTab in
          open(url, newTab)
          if !newTab, let panel { BrowserSheets.dismiss(from: panel) }
        }, remove: { [store] in store.remove(visitIDs: [$0]) })
      let clear = clearData.map { action in
        { [weak panel] in if let panel { BrowserSheets.dismiss(from: panel, completion: action) } }
      }
      let sheet = MacBrowserHistorySheet(
        list: list, query: query, error: store.lastError?.localizedDescription,
        removeSelected: { [store, search] ids in
          store.remove(visitIDs: ids)
          search.selection = []
        }, clearData: clear,
        done: { [weak panel] in if let panel { BrowserSheets.dismiss(from: panel) } })
      panel.update(sheet, environment: NativeViewContext())
    }
  }

  struct MacBrowserHistorySheet {
    let list: MacBrowserHistoryList
    @NativeValue var query: String
    let error: String?
    let removeSelected: (Set<UUID>) -> Void
    let clearData: (() -> Void)?
    let done: () -> Void
  }

  final class HistoryPanel: NSView, NSSearchFieldDelegate {
    private let title = NSTextField(labelWithString: "")
    private let search = NSSearchField()
    private let history = BrowserHistoryList()
    private var emptyTitle: NSTextField?
    private var emptyStack: NSStackView?
    private let error = NSTextField(wrappingLabelWithString: "")
    private let remove = NSButton()
    private let clear = NSButton()
    private let done = NSButton()
    private let divider = NSBox()
    private var model: MacBrowserHistorySheet?
    private var locale: Locale?

    override init(frame: NSRect) {
      super.init(frame: frame)
      setAccessibilityRole(.group)
      setAccessibilityElement(true)
      setAccessibilityIdentifier("browser.history")
      title.font = .systemFont(
        ofSize: NSFont.preferredFont(forTextStyle: .title2).pointSize, weight: .bold)
      search.delegate = self
      search.target = self
      search.action = #selector(queryChanged)
      search.setAccessibilityIdentifier("browser.history.search")

      remove.target = self
      remove.action = #selector(removeVisits)
      remove.setAccessibilityIdentifier("browser.history.remove")
      clear.target = self
      clear.action = #selector(clearData)
      clear.setAccessibilityIdentifier("browser.history.clear")
      done.target = self
      done.action = #selector(finish)
      done.keyEquivalent = "\r"
      done.setAccessibilityIdentifier("browser.history.done")
      for button in [remove, clear, done] { button.bezelStyle = .push }
      error.font = .preferredFont(forTextStyle: .caption1)
      error.textColor = .systemRed
      error.maximumNumberOfLines = 2
      error.lineBreakMode = .byTruncatingTail
      divider.boxType = .separator
      for view in [title, search, history, divider, remove, clear, error, done] as [NSView] {
        addSubview(view)
      }
    }

    override var isFlipped: Bool { true }

    override func layout() {
      super.layout()
      let width = bounds.width
      let rtl = userInterfaceLayoutDirection == .rightToLeft
      func place(_ view: NSView, leading: CGFloat, centerY: CGFloat, size: NSSize) {
        let originX = rtl ? width - leading - size.width : leading
        let frame = NSRect(
          x: originX, y: floor(centerY - size.height / 2), width: size.width, height: size.height)
        if view.frame != frame { view.frame = frame }
      }
      let heading = title.intrinsicContentSize
      var field = search.intrinsicContentSize
      field.width = max(0, min(240, width - heading.width - 36))
      let headerHeight = max(heading.height, field.height) + 28
      place(title, leading: 14, centerY: headerHeight / 2, size: heading)
      place(search, leading: width - field.width - 14, centerY: headerHeight / 2, size: field)

      let trailing = done.intrinsicContentSize
      let footerHeight =
        max(
          trailing.height,
          error.isHidden ? 0 : ceil(error.font?.boundingRectForFont.height ?? 14) * 2) + 24
      let footerY = bounds.height - footerHeight / 2
      let doneX = width - trailing.width - 12
      place(done, leading: doneX, centerY: footerY, size: trailing)
      var nextLeading: CGFloat = 12
      for button in [remove, clear] where !button.isHidden {
        let size = button.intrinsicContentSize
        place(button, leading: nextLeading, centerY: footerY, size: size)
        nextLeading += size.width + 8
      }
      if !error.isHidden {
        place(
          error, leading: nextLeading, centerY: footerY,
          size: NSSize(width: max(0, doneX - nextLeading - 8), height: footerHeight - 24))
      }
      let lineY = max(headerHeight, bounds.height - footerHeight - 1)
      divider.frame = NSRect(x: 0, y: lineY, width: width, height: 1)
      let viewport = NSRect(x: 0, y: headerHeight, width: width, height: lineY - headerHeight)
      if history.frame != viewport { history.frame = viewport }
      if let emptyStack, !emptyStack.isHidden {
        let size = emptyStack.fittingSize
        place(emptyStack, leading: (width - size.width) / 2, centerY: viewport.midY, size: size)
      }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    private func showEmptyTitle(_ message: String) {
      if let emptyTitle {
        emptyTitle.stringValue = message
        return
      }
      let label = NSTextField(labelWithString: message)
      label.font = .preferredFont(forTextStyle: .title2)
      let icon = NSImageView()
      icon.image = NSImage(
        systemSymbolName: "clock.arrow.circlepath", accessibilityDescription: nil)
      icon.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 36, weight: .regular)
      icon.contentTintColor = .secondaryLabelColor
      icon.setAccessibilityElement(false)
      let empty = NSStackView(views: [icon, label])
      empty.orientation = .vertical
      empty.alignment = .centerX
      addSubview(empty)
      emptyTitle = label
      emptyStack = empty
    }

    func update(_ next: MacBrowserHistorySheet, environment: NativeViewContext) {
      model = next
      if locale != environment.locale {
        locale = environment.locale
        title.stringValue = String(localized: "History", locale: environment.locale)
        setAccessibilityLabel(title.stringValue)
        let prompt = String(localized: "Search history", locale: environment.locale)
        search.placeholderString = prompt
        search.setAccessibilityLabel(prompt)
        remove.title = String(localized: "Remove Selected", locale: environment.locale)
        clear.title = String(localized: "Clear Browsing Data…", locale: environment.locale)
        done.title = String(localized: "Done", locale: environment.locale)
      }
      if search.stringValue != next.query,
        (search.currentEditor() as? NSTextView)?.hasMarkedText() != true
      {
        search.stringValue = next.query
      }
      search.isEnabled = environment.isEnabled
      history.update(next.list, environment: environment)
      history.isHidden = next.list.visits.isEmpty
      emptyStack?.isHidden = !history.isHidden
      if history.isHidden {
        let message =
          next.query.isEmpty
          ? String(localized: "No History", locale: environment.locale)
          : String(localized: "No Matches", locale: environment.locale)
        if emptyTitle?.stringValue != message { showEmptyTitle(message) }
      }
      remove.isEnabled = environment.isEnabled && history.hasSelection
      clear.isEnabled = environment.isEnabled
      clear.isHidden = next.clearData == nil
      done.isEnabled = environment.isEnabled
      let message = next.error ?? ""
      error.isHidden = message.isEmpty
      if error.stringValue != message { error.stringValue = message }
      needsLayout = true
    }

    func controlTextDidChange(_ notification: Notification) { queryChanged() }

    @objc private func queryChanged() {
      guard let model, model.query != search.stringValue else { return }
      model.query = search.stringValue
    }

    @objc private func removeVisits() {
      let selected = history.selectedVisitIDs
      if !selected.isEmpty { model?.removeSelected(selected) }
    }

    @objc private func clearData() { model?.clearData?() }
    @objc private func finish() { model?.done() }
  }
#endif

#if os(iOS)
  struct MobileBrowserHistorySheet {
    let store: BrowserHistoryStore
    let open: (URL, Bool) -> Void
    let clearData: (() -> Void)?
    let dismiss: (() -> Void)?
  }

  /// Mobile history, including multi-selection and keyboard search.
  public final class BrowserHistoryController: UIViewController, UITextFieldDelegate {
    private var localeChange: NotificationCenter.ObservationToken?
    private let sheet: MobileBrowserHistorySheet
    private let search = UISearchTextField()
    private let table = BrowserHistoryList()
    private let remove = UIButton(type: .system)
    private let clear = UIButton(type: .system)
    private let done = UIButton(type: .system)
    private let heading = UILabel()
    private let error = UILabel()
    private let footer = UIStackView()
    private let content = UIStackView()
    private var keyboardBound: NSLayoutConstraint?
    private var calendar = Calendar.current
    private var locale = Locale.current

    /// Opens a visit in this tab or a new one, and optionally offers data management.
    public convenience init(
      store: BrowserHistoryStore, open: @escaping (URL, Bool) -> Void,
      clearData: (() -> Void)? = nil
    ) {
      self.init(
        sheet: MobileBrowserHistorySheet(
          store: store, open: open, clearData: clearData, dismiss: nil))
    }

    init(sheet: MobileBrowserHistorySheet) {
      self.sheet = sheet
      super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    public override func viewDidLoad() {
      super.viewDidLoad()
      updateLabels()
      localeChange = NotificationCenter.default.addObserver(
        of: Locale.self, for: .currentLocaleDidChange
      ) { [weak self] _ in
        self?.updateLabels()
      }
      NotificationCenter.default.addObserver(
        self, selector: #selector(updateLabels),
        name: .NSSystemTimeZoneDidChange, object: nil)
      view.backgroundColor = .systemGroupedBackground
      view.accessibilityIdentifier = "browser.history"
      heading.font = .preferredFont(forTextStyle: .title2)
      heading.adjustsFontForContentSizeCategory = true
      heading.accessibilityTraits.insert(.header)
      search.accessibilityIdentifier = "browser.history.search"
      search.delegate = self
      search.clearButtonMode = .whileEditing
      search.autocorrectionType = .no
      search.addTarget(self, action: #selector(changeQuery), for: .editingChanged)
      configure(done) { [weak self] in self?.finishPresentation() }
      configure(clear) { [weak self] in self?.clearData() }
      clear.accessibilityIdentifier = "browser.history.clear"
      configure(remove) { [weak self] in self?.removeSelected() }
      remove.isEnabled = false
      table.selectionChanged = { [weak self] selected in self?.remove.isEnabled = !selected.isEmpty
      }
      table.performAction = { [weak self] action, id in self?.perform(action, id: id) ?? false }
      error.numberOfLines = 0
      error.font = .preferredFont(forTextStyle: .caption1)
      error.adjustsFontForContentSizeCategory = true
      error.textColor = .systemRed
      addKeyCommand(UIKeyCommand(input: "\r", modifierFlags: [], action: #selector(finish)))
      installLayout()
    }

    private func installLayout() {
      footer.addArrangedSubview(remove)
      footer.addArrangedSubview(clear)
      footer.spacing = 8
      let title = UIStackView(arrangedSubviews: [heading, done])
      title.alignment = .center
      title.spacing = 8
      done.setContentHuggingPriority(.required, for: .horizontal)
      let header = UIStackView(arrangedSubviews: [title, search])
      header.axis = .vertical
      header.spacing = 4
      let bottom = UIStackView(arrangedSubviews: [error, footer])
      bottom.axis = .vertical
      for stack in [header, bottom] {
        stack.isLayoutMarginsRelativeArrangement = true
        stack.directionalLayoutMargins = .init(top: 4, leading: 16, bottom: 4, trailing: 16)
      }
      for item in [header, table, bottom] { content.addArrangedSubview(item) }
      content.axis = .vertical
      content.translatesAutoresizingMaskIntoConstraints = false
      view.addSubview(content)
      let safe = view.safeAreaLayoutGuide
      let bottomAnchor = content.bottomAnchor.constraint(equalTo: safe.bottomAnchor)
      bottomAnchor.priority = .defaultHigh
      NSLayoutConstraint.activate([
        content.topAnchor.constraint(equalTo: safe.topAnchor),
        bottomAnchor,
        content.leadingAnchor.constraint(equalTo: safe.leadingAnchor),
        content.trailingAnchor.constraint(equalTo: safe.trailingAnchor),
        search.heightAnchor.constraint(greaterThanOrEqualToConstant: 44),
      ])

    }

    private func configure(_ button: UIButton, action: @escaping () -> Void) {
      button.titleLabel?.font = .preferredFont(forTextStyle: .body)
      button.titleLabel?.adjustsFontForContentSizeCategory = true
      button.titleLabel?.numberOfLines = 0
      button.addAction(UIAction { _ in action() }, for: .primaryActionTriggered)
      button.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
    }

    public override func viewWillLayoutSubviews() {
      super.viewWillLayoutSubviews()
      let width = view.safeAreaLayoutGuide.layoutFrame.width - 32
      let fitting =
        [remove, clear].filter { !$0.isHidden }.reduce(CGFloat.zero) {
          $0 + $1.intrinsicContentSize.width
        } + footer.spacing
      footer.axis = fitting > width ? .vertical : .horizontal
      footer.distribution = footer.axis == .vertical ? .fill : .equalSpacing
    }

    private func finishPresentation() {
      if let dismiss = sheet.dismiss { dismiss() } else { dismiss(animated: true) }
    }

    private func clearData() {
      if presentingViewController != nil {
        dismiss(animated: true, completion: sheet.clearData)
      } else {
        sheet.clearData?()
      }
    }

    @objc private func updateLabels() {
      calendar = .current
      locale = .current
      clear.isHidden = sheet.clearData == nil
      heading.text = String(localized: "History", locale: locale)
      search.placeholder = String(localized: "Search history", locale: locale)
      done.setTitle(String(localized: "Done", locale: locale), for: .normal)
      remove.setTitle(String(localized: "Remove Selected", locale: locale), for: .normal)
      clear.setTitle(String(localized: "Clear Browsing Data…", locale: locale), for: .normal)
      view.setNeedsLayout()
      setNeedsUpdateProperties()
    }

    public override func updateProperties() {
      super.updateProperties()
      let store = sheet.store
      let query = search.text ?? ""
      let visits = store.visits(matching: query)
      table.update(visits, calendar: calendar, locale: locale)
      if visits.isEmpty {
        var empty = UIContentUnavailableConfiguration.empty()
        empty.image = UIImage(systemName: "clock.arrow.circlepath")
        empty.text =
          query.isEmpty
          ? String(localized: "No History", locale: locale)
          : String(localized: "No Matches", locale: locale)
        if let placeholder = table.tableView.backgroundView as? UIContentUnavailableView {
          placeholder.configuration = empty
        } else {
          table.tableView.backgroundView = UIContentUnavailableView(configuration: empty)
        }
      } else {
        table.tableView.backgroundView = nil
      }
      error.text = store.lastError?.localizedDescription
      error.isHidden = error.text == nil
    }

    @objc private func changeQuery() { setNeedsUpdateProperties() }

    /// Keeps the history list above the keyboard when search begins.
    public func textFieldDidBeginEditing(_ textField: UITextField) {
      // Attaching a keyboard guide loads the keyboard services on first use.
      if keyboardBound == nil {
        keyboardBound = content.bottomAnchor.constraint(
          lessThanOrEqualTo: view.keyboardLayoutGuide.topAnchor)
        keyboardBound?.isActive = true
      }
    }

    /// Dismisses the keyboard while leaving the current search in place.
    public func textFieldShouldReturn(_ textField: UITextField) -> Bool {
      textField.resignFirstResponder()
      return true
    }

    @objc private func finish() {
      if search.isFirstResponder { search.resignFirstResponder() } else { finishPresentation() }
    }

    private func removeSelected() {
      sheet.store.remove(visitIDs: table.selectedVisitIDs)
      table.clearSelection()
    }

    private func perform(_ action: HistoryVisitAction, id: UUID) -> Bool {
      guard let visit = sheet.store.visits.first(where: { $0.id == id }) else { return false }
      switch action {
      case .open, .newTab:
        sheet.open(visit.url, action == .newTab)
        if action == .open { finishPresentation() }
      case .remove:
        sheet.store.remove(visitIDs: [id])
      }
      return true
    }
  }
#endif
