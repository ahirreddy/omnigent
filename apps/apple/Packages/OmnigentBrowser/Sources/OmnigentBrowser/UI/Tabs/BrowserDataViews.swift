internal import Foundation
internal import OmnigentPlatform
#if os(macOS)
  internal import AppKit
#else
  internal import UIKit
#endif
final class BrowserClearDataView: BrowserSheetPanel {
  private let environment: BrowserEnvironment, profileID: UUID, picker = NativeChoicePicker(label: "Time range", id: "browser.clearData.range")
  private var range = Range.allTime, types: BrowserDataTypes = [.history, .cookies, .cache, .siteData], running = false
  enum Range: String, CaseIterable, Identifiable {
    case lastHour = "Last hour", lastDay = "Last 24 hours", lastWeek = "Last 7 days", allTime = "All time"
    var id: String { rawValue }
    var since: Date? { [Self.lastHour: -3_600.0, .lastDay: -86_400, .lastWeek: -7 * 86_400][self].map { Date().addingTimeInterval($0) } }
  }
  init(environment: BrowserEnvironment, profileID: UUID) {
    (self.environment, self.profileID) = (environment, profileID)
    super.init(title: "Clear Browsing Data", action: "Clear Data", cancelable: true)
    identify("browser.clearData")
    done.identify("browser.clearData.confirm")
    done.onPress = { [weak self] in self?.clear() }
    (picker.items, picker.selectedID, picker.onSelect) = (Range.allCases.map { NativeMenuItem(title: $0.rawValue, identifier: $0.rawValue) }, range.rawValue, { [weak self] in if let choice = Range(rawValue: $0) { self?.range = choice } })
    let profileRow = NativeStack(.horizontal).with(BrowserProfileChip(profile: environment.profiles.profile(id: profileID))).withSpace()
    let rangeRow = NativeStack(.horizontal, spacing: 8).with(NativeLabel.browser("Time range"), share: 1).with(picker)
    let toggles = [("Browsing history", BrowserDataTypes.history), ("Cookies", .cookies), ("Cached images and files", .cache), ("Site storage (local storage, databases, service workers)", .siteData), ("Site permissions and zoom levels", .siteSettings), ("Downloads list (files stay on disk)", .downloads)].map { title, type in
      DataToggle(title, selected: types.contains(type)) { [weak self] selected in
        guard let self else { return }
        if selected { types.insert(type) } else { types.remove(type) }
        done.isEnabled = !types.isEmpty && !running
      }
    }
    setBody(NativeScrollPane(content: NativeStack(.vertical, spacing: 6, views: [profileRow, rangeRow] + toggles)))
  }
  private func clear() {
    guard !running, !types.isEmpty else { return }
    (running, done.isEnabled) = (true, false)
    let (selection, since) = (types, range.since)
    Task {
      do throws(BrowserError) {
        try await environment.clearBrowsingData(profileID: profileID, types: selection, since: since)
        dismissSheet()
      } catch { showIssue(error.localizedDescription) }
      (running, done.isEnabled) = (false, !types.isEmpty)
    }
  }
}
final class DataToggle: NativeLayoutView {
  private let label = NativeLabel.browser("", lines: 0), toggle = NativeToggle(), row = NativeStack(.horizontal, spacing: 8)
  init(_ title: String, selected: Bool, change: @escaping (Bool) -> Void) {
    super.init(frame: .zero)
    addSubview(row.with(label, share: 1).with(toggle))
    configure(title, selected: selected, change: change)
  }
  func configure(_ title: String, selected: Bool, singleLine: Bool = false, change: @escaping (Bool) -> Void) {
    (label.value, label.maximumNumberOfLines, toggle.isOn, toggle.onChange) = (title, singleLine ? 1 : 0, selected, change)
    if singleLine {
      label.lineBreakMode = .byTruncatingMiddle
      label.setToolTip(title)
    }
    toggle.configureAccessibility(label: title)
    invalidateMeasurement()
  }
  override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    let measured = row.contentSizeThatFits(width: limit.width ?? 380)
    return CGSize(width: measured.width, height: max(browserValue(mac: 24, touch: 44), measured.height))
  }
}
final class BrowserSiteSettingsView: BrowserSheetPanel {
  private let store: BrowserPermissionStore, profile: BrowserProfile, list = BrowserRowList(rowHeight: 56)
  init(store: BrowserPermissionStore, profile: BrowserProfile) {
    (self.store, self.profile) = (store, profile)
    super.init(title: "Site Permissions")
    list.setEmpty("No Remembered Permissions")
    setBody(list)
    refresh()
  }
  private func refresh() {
    let decisions = store.decisions(for: profile)
    list.show(decisions.keys.sorted(), make: PermissionRow.init) { [weak self] row, key in
      row.show(key: key, allowed: decisions[key] == .allow)
      row.forget.onPress = { [weak self] in
        guard let self else { return }
        store.forget(key: key, profile: profile)
        refresh()
      }
    }
  }
}
private final class PermissionRow: NativeLayoutView {
  let forget = NativeButton.plain("Forget", symbol: "xmark.circle")
  private let origin = NativeLabel.browser(), permission = NativeLabel.browser(secondary: true), status = NativeLabel.browser(), row = NativeStack(.horizontal, spacing: 8, insets: ContentInsets(horizontal: 8, vertical: 4))
  init() {
    super.init(frame: .zero)
    addSubview(row.with(NativeStack(.vertical, spacing: 2, views: [origin, permission]), share: 1).with(status).with(forget, fixed: 44))
  }
  func show(key: String, allowed: Bool) {
    let parts = key.split(separator: "|")
    let bit = parts.last.map(String.init) ?? ""
    (origin.value, permission.value, status.value) = (parts.first.map(String.init) ?? key, BrowserPermissions.named.first { String($0.0.rawValue) == bit }?.1 ?? "Permission \(bit)", allowed ? "Allowed" : "Blocked")
    requestLayout()
  }
}
final class BrowserBookmarksManagerView: BrowserSheetPanel {
  private let store: BrowserBookmarkStore, open: (URL, Bool) -> Void, list = BrowserRowList(rowHeight: 46), loadButton: NativeButton? = browserValue(mac: .bordered("Import from HTML…", symbol: "square.and.arrow.down", id: "browser.bookmarks.import"), touch: nil), observation = NativeObservation()
  private var expanded: Set<UUID> = [], message: String?, error: BrowserError?
  init(store: BrowserBookmarkStore, open: @escaping (URL, Bool) -> Void) {
    (self.store, self.open) = (store, open)
    super.init(title: "Bookmarks")
    identify("browser.bookmarks")
    addSubview(list)
    if let loadButton {
      loadButton.onPress = { [weak self] in self?.pickHTMLFile(message: "Choose a bookmarks file exported from Chrome, Safari or Firefox.") { [weak self] in self?.loadHTML($0) } }
      addSubview(loadButton)
    }
    observation.observe { [weak self] in self?.refresh() }
  }
  private func refresh() {
    var rows: [(BrowserBookmark, Int)] = []
    func append(_ item: BrowserBookmark, level: Int) {
      rows.append((item, level))
      if level == 0 || expanded.contains(item.id) { (item.children ?? []).forEach { append($0, level: level + 1) } }
    }
    append(store.bar, level: 0)
    append(store.other, level: 0)
    list.show(rows, make: BrowserBookmarkRow.init) { [weak self] row, entry in
      if let self { row.apply(entry.0, level: entry.1, expanded: expanded.contains(entry.0.id), actions: { entry.1 == 0 ? [] : self.actions(for: entry.0) }, activate: { [weak self] in self?.activate(entry.0) }) }
    }
    updateMessage()
  }
  private func activate(_ item: BrowserBookmark) {
    if item.isFolder {
      if !expanded.insert(item.id).inserted { expanded.remove(item.id) }
      refresh()
    } else if let url = item.url {
      open(url, false)
      dismissSheet()
    }
  }
  private func actions(for item: BrowserBookmark) -> [NativeMenuItem] {
    (item.url.map { url in [NativeMenuItem(title: "Open") { [weak self] in self?.activate(item) }, NativeMenuItem(title: "Open in New Tab") { [open] in open(url, true) }] } ?? []) + [
      NativeMenuItem(title: "Rename…") { [weak self] in self?.rename(item) },
      NativeMenuItem(title: "Delete", isDestructive: true) { [weak self, store] in self?.run { () throws(BrowserError) in try store.remove(id: item.id) } }]
  }
  private func updateMessage() {
    let problem = error ?? store.lastError
    showIssue(problem?.localizedDescription ?? message)
    issue.textColor = problem == nil ? .secondaryLabel : .systemRed
  }
  private func run(_ change: () throws(BrowserError) -> Void) {
    do {
      try change()
      error = nil
    } catch let failure { error = failure }
    updateMessage()
  }
  private func rename(_ item: BrowserBookmark) {
    let panel = BrowserBookmarkRename(title: item.title) { [weak self, store] title in self?.run { () throws(BrowserError) in try store.update(id: item.id, title: title) } }
    BrowserSheets.present(panel, from: self, width: 360, height: 186, initialFocus: panel.field)
  }
  private func loadHTML(_ url: URL) {
    do {
      let count = try store.importHTML(Data(contentsOf: url))
      (message, error) = ("Imported \(count) \(count == 1 ? "bookmark" : "bookmarks").", nil)
    } catch let failure as BrowserError { error = failure }
    catch { self.error = .storageFailed("Could not read \(url.lastPathComponent): \(error.localizedDescription)") }
    updateMessage()
  }
  override func arrange(in rect: CGRect) {
    let frame = placeSheet(in: rect)
    if let loadButton {
      let width = min(frame.width / 2, ceil(loadButton.intrinsicContentSize.width) + 4)
      loadButton.place(x: isLayoutRightToLeft ? frame.minX : frame.maxX - width, y: heading.frame.midY - 14, width: width, height: 28)
      heading.frame.size.width = max(1, frame.width - width - 8)
      if isLayoutRightToLeft { heading.frame.origin.x = loadButton.frame.maxX + 8 }
    }
    list.place(in: frame)
  }
}
private final class BrowserBookmarkRename: BrowserSheetPanel {
  let field = NativeTextField("Title", id: "browser.bookmarks.title", verbatim: false)
  init(title: String, save: @escaping (String) -> Void) {
    super.init(title: "Rename", action: "Save", cancelable: true)
    field.value = title
    addSubview(field)
    done.onPress = { [weak self] in
      guard let self else { return }
      save(field.value)
      dismissSheet()
    }
    (field.submitted, field.escaped) = (done.onPress, cancel.onPress)
  }
  override func arrange(in rect: CGRect) {
    let frame = placeSheet(in: rect)
    field.place(x: frame.minX, y: frame.minY, width: frame.width, height: controlHeight)
  }
}
private final class BrowserBookmarkRow: NativeLayoutView {
  private let title = NativeLabel.browser(), address = NativeLabel.browser(secondary: true, style: .caption1), image = NativeIcon(), button = NativeButton.plain(""), more = NativeMenuButton(), labels: NativeStack
  private var level = 0
  init() {
    labels = NativeStack(spacing: 1, views: [title, address])
    super.init(frame: .zero)
    more.show("More", symbol: "ellipsis.circle", iconOnly: true)
    labels.setInteractionEnabled(false)
    addSubviews([image, labels, button, more])
  }
  func apply(_ item: BrowserBookmark, level: Int, expanded: Bool, actions makeActions: @escaping @MainActor () -> [NativeMenuItem], activate: @escaping @MainActor () -> Void) {
    (self.level, title.value, title.font, address.isHidden, address.value, button.onPress, more.items) = (level, item.title, .preferredFont(forTextStyle: level == 0 ? .headline : .body), item.url == nil, item.url.map(BrowserHistoryStore.displayAddress) ?? "", activate, makeActions)
    ([image, button, more] as [NativeView]).forEach { $0.isHidden = level == 0 }
    image.show(symbol: item.isFolder ? (expanded ? "folder.fill" : "folder") : "bookmark", tintColor: .secondaryLabel)
    button.configureAccessibility(label: item.title, value: item.isFolder ? (expanded ? "Expanded" : "Collapsed") : address.value)
    button.attachContextMenu(makeActions)
    attachContextMenu(makeActions)
    requestLayout()
  }
  override func arrange(in rect: CGRect) {
    let (rtl, offset) = (isLayoutRightToLeft, min(rect.width / 3, CGFloat(max(0, level - 1)) * 18) + 8)
    let (inset, end): (CGFloat, CGFloat) = (image.isHidden ? offset : offset + 26, more.isHidden ? 0 : 44)
    let width = max(0, rect.width - inset - end)
    let height = labels.contentSizeThatFits(width: width).height
    image.place(x: rtl ? rect.width - offset - 18 : offset, y: rect.midY - 9, width: 18, height: 18)
    labels.place(x: rtl ? end : inset, y: floor(rect.midY - height / 2), width: width, height: height)
    button.place(x: rtl ? end : 0, y: 0, width: rect.width - end, height: rect.height)
    more.place(x: rtl ? 0 : rect.width - end, y: 0, width: end, height: rect.height)
  }
}
nonisolated struct BrowserTabImport {
  var pages: [URL] = []
  mutating func add(_ urls: [String]) {
    var seen = Set(pages)
    for value in urls {
      guard var components = URLComponents(string: value.trimmed), ["http", "https"].contains(components.scheme?.lowercased()), components.user == nil, components.password == nil, components.host?.isEmpty == false else { continue }
      (components.query, components.fragment) = (nil, nil)
      if let url = components.url, seen.insert(url).inserted { pages.append(url) }
    }
  }
  mutating func addBookmarks(_ data: Data) throws {
    let result = try BrowserBookmarkHTML.parse(data)
    func links(_ entries: [BrowserBookmark]) -> [String] { entries.flatMap { $0.url.map { [$0.absoluteString] } ?? links($0.children ?? []) } }
    add(links(result.toolbar + result.other))
  }
  @MainActor func open(_ selection: Set<URL>, in environment: BrowserEnvironment, beside opener: BrowserTabModel) {
    for (index, url) in pages.filter(selection.contains).enumerated() {
      environment.openTab(url: url, profileID: opener.profileID, opener: opener, disposition: index == 0 ? .foregroundTab : .backgroundTab)
    }
  }
}
final class BrowserTabImportView: BrowserSheetPanel {
  private let draft = BrowserTextEditor("Page addresses", identifier: "browser.import.addresses"), reviewButton = NativeButton.bordered("Review Addresses", id: "browser.import.review"), chooseFile = NativeButton.bordered("Choose HTML File…", id: "browser.import.file"), selectAll = NativeButton.plain("Select All", id: "browser.import.selectAll"), list = BrowserRowList(rowHeight: 44), bodyStack = NativeStack(.vertical, spacing: 8)
  private var review = BrowserTabImport(), chosen: Set<URL> = []
  init(environment: BrowserEnvironment, opener: BrowserTabModel) {
    super.init(title: "Import Tabs", action: "Open Selected Tabs", cancelable: true)
    reviewButton.isEnabled = false
    let buttons = NativeStack(.horizontal, spacing: 8, alignment: .fill).with([reviewButton, chooseFile], share: 1)
    bodyStack.with(NativeLabel.browser("Paste page addresses on separate lines or choose a bookmarks HTML export. Query strings and fragments are removed. Sign in to sites in this browser profile.", secondary: true, lines: 0, style: .callout)).with(draft, fixed: 76).with(buttons, fixed: controlHeight).with(list, share: 1)
    addSubviews([bodyStack, selectAll])
    draft.changed = { [weak self] in self?.reviewButton.isEnabled = !$0.trimmed.isEmpty }
    reviewButton.onPress = { [weak self] in self?.reviewDraft() }
    chooseFile.onPress = { [weak self] in self?.pickHTMLFile { [weak self] in self?.importBookmarks($0) } }
    selectAll.onPress = { [weak self] in
      guard let self else { return }
      chosen = chosen.count == review.pages.count ? [] : Set(review.pages)
      refresh()
    }
    done.onPress = { [weak self] in
      guard let self else { return }
      review.open(chosen, in: environment, beside: opener)
      dismissSheet()
    }
    draft.configureAddressInput()
    [reviewButton, chooseFile, done, selectAll].forEach { $0.styleCompactTouchButton() }
    refresh()
  }
  private func reviewDraft() {
    let count = review.pages.count
    review.add(draft.text.components(separatedBy: .newlines))
    showIssue(review.pages.count == count ? "No new web page addresses were found." : nil)
    (draft.text, reviewButton.isEnabled) = ("", false)
    draft.dismissKeyboard()
    refresh()
  }
  private func refresh() {
    updateButtons()
    list.show(review.pages, make: { DataToggle("", selected: false) { _ in } }, update: { [weak self] row, page in
      guard let self else { return }
      row.configure(page.absoluteString, selected: chosen.contains(page), singleLine: true) { [weak self] selected in
        guard let self else { return }
        if selected { chosen.insert(page) } else { chosen.remove(page) }
        updateButtons()
      }
    })
  }
  private func updateButtons() {
    (done.isEnabled, selectAll.isHidden) = (!chosen.isEmpty, review.pages.isEmpty)
    selectAll.setTitle(chosen.count == review.pages.count ? "Deselect All" : "Select All")
    requestLayout()
  }
  private func importBookmarks(_ file: URL) {
    do {
      let access = file.startAccessingSecurityScopedResource()
      defer { if access { file.stopAccessingSecurityScopedResource() } }
      try review.addBookmarks(Data(contentsOf: file))
      showIssue(review.pages.isEmpty ? "No web page addresses were found." : nil)
      refresh()
    } catch let issue as CocoaError where issue.code == .userCancelled {} catch { showIssue(error.localizedDescription) }
  }
  override func arrange(in rect: CGRect) {
    let compact = rect.width < 414
    var frame = placeSheet(in: rect, leading: compact ? nil : selectAll)
    if compact && !selectAll.isHidden {
      frame.size.height = max(0, frame.height - controlHeight)
      selectAll.place(x: frame.minX, y: frame.maxY, width: frame.width, height: controlHeight)
    }
    bodyStack.place(in: frame)
  }
}
