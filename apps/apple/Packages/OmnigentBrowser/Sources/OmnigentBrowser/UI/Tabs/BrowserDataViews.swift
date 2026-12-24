internal import Foundation
internal import OmnigentPlatform
internal import UniformTypeIdentifiers

#if os(macOS)
  internal import AppKit
#else
  internal import UIKit
#endif

/// Clear browsing data for one profile, with a time range.
final class BrowserClearDataView: BrowserSheetPanel {
  private let environment: BrowserEnvironment
  private let profileID: UUID
  private let picker = NativeChoicePicker(label: "Time range", id: "browser.clearData.range")
  private let contentStack = NativeStack(.vertical, spacing: 6)
  private lazy var scroll = NativeScrollPane(content: contentStack)
  private var range = Range.allTime
  private var types: BrowserDataTypes = [.history, .cookies, .cache, .siteData]
  private var running = false

  enum Range: String, CaseIterable, Identifiable {
    case lastHour = "Last hour"
    case lastDay = "Last 24 hours"
    case lastWeek = "Last 7 days"
    case allTime = "All time"

    var id: String { rawValue }

    var since: Date? {
      switch self {
      case .lastHour: Date().addingTimeInterval(-3_600)
      case .lastDay: Date().addingTimeInterval(-86_400)
      case .lastWeek: Date().addingTimeInterval(-7 * 86_400)
      case .allTime: nil
      }
    }
  }

  init(environment: BrowserEnvironment, profileID: UUID) {
    self.environment = environment
    self.profileID = profileID
    super.init(title: "Clear Browsing Data", action: "Clear Data", cancelable: true)
    identify("browser.clearData")
    done.identify("browser.clearData.confirm")
    done.onPress = { [weak self] in self?.clear() }
    picker.items = Range.allCases.map { NativeMenuItem(title: $0.rawValue, identifier: $0.rawValue) }
    picker.selectedID = range.rawValue
    picker.onSelect = { [weak self] raw in if let choice = Range(rawValue: raw) { self?.range = choice } }
    let profileRow = NativeStack(.horizontal, alignment: .center)
    profileRow.append(BrowserProfileChip(profile: environment.profiles.profile(id: profileID)))
    profileRow.appendSpace()
    let rangeRow = NativeStack(.horizontal, spacing: 8, alignment: .center)
    rangeRow.append(NativeLabel.browser("Time range"), share: 1)
    rangeRow.append(picker)
    contentStack.append(profileRow)
    contentStack.append(rangeRow)
    for (title, type): (String, BrowserDataTypes) in [
      ("Browsing history", .history),
      ("Cookies", .cookies),
      ("Cached images and files", .cache),
      ("Site storage (local storage, databases, service workers)", .siteData),
      ("Site permissions and zoom levels", .siteSettings),
      ("Downloads list (files stay on disk)", .downloads),
    ] {
      contentStack.append(
        DataToggle(title, selected: types.contains(type)) { [weak self] selected in
          guard let self else { return }
          if selected { types.insert(type) } else { types.remove(type) }
          done.isEnabled = !types.isEmpty && !running
        })
    }
    addSubview(scroll)
  }

  private func clear() {
    guard !running, !types.isEmpty else { return }
    running = true
    done.isEnabled = false
    let selection = types
    let since = range.since
    Task {
      do throws(BrowserError) {
        try await environment.clearBrowsingData(
          profileID: profileID, types: selection, since: since)
        dismissSheet()
      } catch {
        showIssue(error.localizedDescription)
      }
      running = false
      done.isEnabled = !types.isEmpty
    }
  }

  override func arrange(in rect: CGRect) { scroll.place(in: placeSheet(in: rect)) }
}

final class DataToggle: NativeLayoutView {
  private let label = NativeLabel.browser("", lines: 0)
  private let toggle = NativeToggle()
  private let row = NativeStack(.horizontal, spacing: 8, alignment: .center)

  init(_ title: String, selected: Bool, change: @escaping (Bool) -> Void) {
    super.init(frame: .zero)
    row.append(label, share: 1)
    row.append(toggle)
    addSubview(row)
    configure(title, selected: selected, change: change)
  }

  func configure(
    _ title: String, selected: Bool, singleLine: Bool = false, change: @escaping (Bool) -> Void
  ) {
    label.value = title
    label.maximumNumberOfLines = singleLine ? 1 : 0
    if singleLine {
      label.lineBreakMode = .byTruncatingMiddle
      label.setToolTip(title)
    }
    toggle.isOn = selected
    toggle.configureAccessibility(label: title)
    toggle.onChange = change
    invalidateMeasurement()
  }

  override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    let measured = row.contentSizeThatFits(width: limit.width ?? 380)
    #if os(macOS)
      let minimum: CGFloat = 24
    #else
      let minimum: CGFloat = 44
    #endif
    return CGSize(width: measured.width, height: max(minimum, measured.height))
  }
}

/// Remembered permission decisions of one profile, with removal.
final class BrowserSiteSettingsView: BrowserSheetPanel {
  private let store: BrowserPermissionStore
  private let profile: BrowserProfile
  private let list = BrowserRowList(rowHeight: 56)

  init(store: BrowserPermissionStore, profile: BrowserProfile) {
    self.store = store
    self.profile = profile
    super.init(title: "Site Permissions")
    let empty = NativeLabel.browser("No Remembered Permissions", lines: 0)
    empty.align(.center)
    list.emptyView = NativeStack.centered([empty])
    addSubview(list)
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

  override func arrange(in rect: CGRect) { list.place(in: placeSheet(in: rect)) }
}

private final class PermissionRow: NativeLayoutView {
  let forget = NativeButton.plain("Forget", symbol: "xmark.circle")
  private let origin = NativeLabel.browser()
  private let permission = NativeLabel.browser(secondary: true)
  private let status = NativeLabel.browser()
  private let row = NativeStack(
    .horizontal, spacing: 8, insets: ContentInsets(horizontal: 8, vertical: 4), alignment: .center)

  init() {
    super.init(frame: .zero)
    row.append(NativeStack(.vertical, spacing: 2, views: [origin, permission]), share: 1)
    row.append(status)
    row.append(forget, fixed: 44)
    addSubview(row)
  }

  func show(key: String, allowed: Bool) {
    let parts = key.split(separator: "|")
    origin.value = parts.first.map(String.init) ?? key
    let bit = parts.last.map(String.init) ?? ""
    permission.value =
      BrowserPermissions.named.first { String($0.0.rawValue) == bit }?.1 ?? "Permission \(bit)"
    status.value = allowed ? "Allowed" : "Blocked"
    requestLayout()
  }
}

/// The bar and Other Bookmarks share one table. Only expanded branches get visible rows.
final class BrowserBookmarksManagerView: BrowserSheetPanel {
  private let store: BrowserBookmarkStore
  private let open: (URL, Bool) -> Void
  private let list = BrowserRowList(rowHeight: 46)
  private let observation = NativeObservation()
  private var expanded: Set<UUID> = []
  private var message: String?
  private var error: BrowserError?
  #if os(macOS)
    private let load = NativeButton.bordered(
      "Import from HTML…", symbol: "square.and.arrow.down", id: "browser.bookmarks.import")
  #endif

  init(store: BrowserBookmarkStore, open: @escaping (URL, Bool) -> Void) {
    self.store = store
    self.open = open
    super.init(title: "Bookmarks")
    identify("browser.bookmarks")
    addSubview(list)
    #if os(macOS)
      load.onPress = { [weak self] in self?.importHTML() }
      addSubview(load)
    #endif
    observation.observe { [weak self] in self?.refresh() }
  }

  private func refresh() {
    var rows: [(BrowserBookmark, Int)] = []
    func append(_ item: BrowserBookmark, level: Int) {
      rows.append((item, level))
      if level == 0 || expanded.contains(item.id) {
        for child in item.children ?? [] { append(child, level: level + 1) }
      }
    }
    append(store.bar, level: 0)
    append(store.other, level: 0)
    list.show(rows, make: BrowserBookmarkRow.init) { [weak self] row, entry in
      guard let self else { return }
      let (item, level) = entry
      row.apply(
        item, level: level, expanded: expanded.contains(item.id),
        actions: { level == 0 ? [] : self.actions(for: item) },
        activate: { [weak self] in self?.activate(item) })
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
    var actions: [NativeMenuItem] = []
    if let url = item.url {
      actions.append(NativeMenuItem(title: "Open") { [weak self] in self?.activate(item) })
      actions.append(NativeMenuItem(title: "Open in New Tab") { [open] in open(url, true) })
    }
    actions.append(NativeMenuItem(title: "Rename…") { [weak self] in self?.rename(item) })
    actions.append(
      NativeMenuItem(title: "Delete", isDestructive: true) { [weak self, store] in
        self?.run { () throws(BrowserError) in try store.remove(id: item.id) }
      })
    return actions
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
    } catch let failure {
      error = failure
    }
    updateMessage()
  }

  private func rename(_ item: BrowserBookmark) {
    let panel = BrowserBookmarkRename(title: item.title) { [weak self, store] title in
      self?.run { () throws(BrowserError) in try store.update(id: item.id, title: title) }
    }
    BrowserSheets.present(panel, from: self, width: 360, height: 186, initialFocus: panel.field)
  }

  #if os(macOS)
    private func importHTML() {
      guard let window else { return }
      let panel = NSOpenPanel()
      panel.allowedContentTypes = [.html]
      panel.message = "Choose a bookmarks file exported from Chrome, Safari or Firefox."
      panel.beginSheetModal(for: window) { [weak self] result in
        guard result == .OK, let url = panel.url else { return }
        self?.loadHTML(url)
      }
    }

    private func loadHTML(_ url: URL) {
      do {
        let count = try store.importHTML(Data(contentsOf: url))
        message = "Imported \(count) \(count == 1 ? "bookmark" : "bookmarks")."
        error = nil
      } catch let failure as BrowserError {
        error = failure
      } catch let failure {
        error = .storageFailed(
          "Could not read \(url.lastPathComponent): \(failure.localizedDescription)")
      }
      updateMessage()
    }
  #endif

  override func arrange(in rect: CGRect) {
    let frame = placeSheet(in: rect)
    #if os(macOS)
      let width = min(frame.width / 2, ceil(load.intrinsicContentSize.width) + 4)
      load.place(
        x: isLayoutRightToLeft ? frame.minX : frame.maxX - width,
        y: heading.frame.midY - 14, width: width, height: 28)
      heading.frame.size.width = max(1, frame.width - width - 8)
      if isLayoutRightToLeft { heading.frame.origin.x = load.frame.maxX + 8 }
    #endif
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
    field.submitted = done.onPress
    field.escaped = cancel.onPress
  }

  override func arrange(in rect: CGRect) {
    let frame = placeSheet(in: rect)
    field.place(x: frame.minX, y: frame.minY, width: frame.width, height: controlHeight)
  }
}

private final class BrowserBookmarkRow: NativeLayoutView {
  private let title = NativeLabel.browser()
  private let address = NativeLabel.browser(secondary: true, style: .caption1)
  private let image = NativeIcon()
  private let button = NativeButton.plain("")
  private let more = NativeMenuButton()
  private let labels = NativeStack(spacing: 1)
  private var level = 0

  init() {
    super.init(frame: .zero)
    more.show("More", symbol: "ellipsis.circle", iconOnly: true)
    labels.append(title)
    labels.append(address)
    #if os(iOS)
      labels.isUserInteractionEnabled = false
    #endif
    for child in [image, labels, button, more] as [NativeView] { addSubview(child) }
  }

  func apply(
    _ item: BrowserBookmark, level: Int, expanded: Bool,
    actions makeActions: @escaping @MainActor () -> [NativeMenuItem],
    activate: @escaping @MainActor () -> Void
  ) {
    self.level = level
    title.value = item.title
    title.font = .preferredFont(forTextStyle: level == 0 ? .headline : .body)
    address.isHidden = item.url == nil
    address.value = item.url.map(BrowserHistoryStore.displayAddress) ?? ""
    image.isHidden = level == 0
    button.isHidden = level == 0
    more.isHidden = level == 0
    button.onPress = activate
    let symbol = item.isFolder ? (expanded ? "folder.fill" : "folder") : "bookmark"
    let value = item.isFolder ? (expanded ? "Expanded" : "Collapsed") : address.value
    image.show(symbol: symbol, tintColor: .secondaryLabel)
    button.configureAccessibility(label: item.title, value: value)
    more.items = makeActions
    button.attachContextMenu(makeActions)
    attachContextMenu(makeActions)
    requestLayout()
  }

  override func arrange(in rect: CGRect) {
    let offset = min(rect.width / 3, CGFloat(max(0, level - 1)) * 18) + 8
    let rtl = isLayoutRightToLeft
    let inset = image.isHidden ? offset : offset + 26
    let end: CGFloat = more.isHidden ? 0 : 44
    let width = max(0, rect.width - inset - end)
    let height = labels.contentSizeThatFits(width: width).height
    image.place(x: rtl ? rect.width - offset - 18 : offset, y: rect.midY - 9, width: 18, height: 18)
    labels.place(
      x: rtl ? end : inset, y: floor(rect.midY - height / 2), width: width, height: height)
    button.place(x: rtl ? end : 0, y: 0, width: rect.width - end, height: rect.height)
    more.place(x: rtl ? 0 : rect.width - end, y: 0, width: end, height: rect.height)
  }
}

/// Web page addresses explicitly supplied by the user, without credentials or callback parameters.
nonisolated struct BrowserTabImport {
  var pages: [URL] = []

  mutating func add(_ urls: [String]) {
    var seen = Set(pages)
    for value in urls {
      let text = value.trimmingCharacters(in: .whitespacesAndNewlines)
      guard var components = URLComponents(string: text),
        ["http", "https"].contains(components.scheme?.lowercased()),
        components.user == nil, components.password == nil, components.host?.isEmpty == false
      else { continue }
      components.query = nil
      components.fragment = nil
      guard let url = components.url, seen.insert(url).inserted else { continue }
      pages.append(url)
    }
  }

  mutating func addBookmarks(_ data: Data) throws {
    let result = try BrowserBookmarkHTML.parse(data)
    func links(_ entries: [BrowserBookmark]) -> [String] {
      entries.flatMap { entry in
        if let url = entry.url { return [url.absoluteString] }
        return links(entry.children ?? [])
      }
    }
    add(links(result.toolbar + result.other))
  }

  @MainActor func open(
    _ selection: Set<URL>, in environment: BrowserEnvironment, beside opener: BrowserTabModel
  ) {
    for (index, url) in pages.filter(selection.contains).enumerated() {
      environment.openTab(
        url: url, profileID: opener.profileID, opener: opener,
        disposition: index == 0 ? .foregroundTab : .backgroundTab)
    }
  }
}

final class BrowserTabImportView: BrowserSheetPanel {
  private let explanation = NativeLabel.browser(
    "Paste page addresses on separate lines or choose a bookmarks HTML export. Query strings "
      + "and fragments are removed. Sign in to sites in this browser profile.",
    secondary: true, lines: 0, style: .callout)
  private let draft = BrowserTextEditor("Page addresses", identifier: "browser.import.addresses")
  private let reviewButton = NativeButton.bordered("Review Addresses", id: "browser.import.review")
  private let chooseFile = NativeButton.bordered("Choose HTML File…", id: "browser.import.file")
  private let selectAll = NativeButton.plain("Select All", id: "browser.import.selectAll")
  private let list = BrowserRowList(rowHeight: 44)
  private let bodyStack = NativeStack(.vertical, spacing: 8)
  private var review = BrowserTabImport()
  private var chosen: Set<URL> = []

  init(environment: BrowserEnvironment, opener: BrowserTabModel) {
    super.init(title: "Import Tabs", action: "Open Selected Tabs", cancelable: true)
    reviewButton.isEnabled = false
    let buttons = NativeStack(.horizontal, spacing: 8, alignment: .fill)
    buttons.append(reviewButton, share: 1)
    buttons.append(chooseFile, share: 1)
    bodyStack.append(explanation)
    bodyStack.append(draft, fixed: 76)
    bodyStack.append(buttons, fixed: controlHeight)
    bodyStack.append(list, share: 1)
    addSubview(bodyStack)
    addSubview(selectAll)
    draft.changed = { [weak self] text in
      self?.reviewButton.isEnabled = !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
    reviewButton.onPress = { [weak self] in self?.reviewDraft() }
    chooseFile.onPress = { [weak self] in self?.showPicker() }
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
    #if os(iOS)
      draft.editor.autocorrectionType = .no
      draft.editor.autocapitalizationType = .none
      for button in [reviewButton, chooseFile, done, selectAll] {
        button.configuration?.contentInsets = .init(top: 4, leading: 6, bottom: 4, trailing: 6)
        button.configuration?.titleLineBreakMode = .byWordWrapping
      }
    #endif
    refresh()
  }

  private func reviewDraft() {
    let count = review.pages.count
    review.add(draft.text.components(separatedBy: .newlines))
    showIssue(review.pages.count == count ? "No new web page addresses were found." : nil)
    draft.text = ""
    reviewButton.isEnabled = false
    #if os(iOS)
      draft.editor.resignFirstResponder()
    #endif
    refresh()
  }

  private func refresh() {
    updateButtons()
    list.show(review.pages) {
      DataToggle("", selected: false) { _ in }
    } update: { [weak self] row, page in
      guard let self else { return }
      row.configure(page.absoluteString, selected: chosen.contains(page), singleLine: true) {
        [weak self] selected in
        guard let self else { return }
        if selected { chosen.insert(page) } else { chosen.remove(page) }
        updateButtons()
      }
    }
  }

  private func updateButtons() {
    done.isEnabled = !chosen.isEmpty
    selectAll.isHidden = review.pages.isEmpty
    selectAll.setTitle(chosen.count == review.pages.count ? "Deselect All" : "Select All")
    requestLayout()
  }

  private func showPicker() {
    #if os(macOS)
      guard let window else { return }
      let panel = NSOpenPanel()
      panel.allowedContentTypes = [.html]
      panel.beginSheetModal(for: window) { [weak self] result in
        if result == .OK, let file = panel.url { self?.importBookmarks(file) }
      }
    #else
      let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.html])
      picker.delegate = self
      (containingController ?? window?.rootViewController)?.present(picker, animated: true)
    #endif
  }

  fileprivate func importBookmarks(_ file: URL) {
    do {
      let access = file.startAccessingSecurityScopedResource()
      defer { if access { file.stopAccessingSecurityScopedResource() } }
      try review.addBookmarks(Data(contentsOf: file))
      showIssue(review.pages.isEmpty ? "No web page addresses were found." : nil)
      refresh()
    } catch let issue as CocoaError where issue.code == .userCancelled {} catch let issue {
      showIssue(issue.localizedDescription)
    }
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

#if os(iOS)
  extension BrowserTabImportView: UIDocumentPickerDelegate {
    func documentPicker(
      _ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]
    ) {
      if let file = urls.first { importBookmarks(file) }
    }
  }
#endif
