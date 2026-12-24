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
  private let profile: BrowserProfileChip
  private let rangeLabel = BrowserLabel.browserLabel("Time range")
  private var range = Range.allTime
  private var types: BrowserDataTypes = [.history, .cookies, .cache, .siteData]
  private var running = false
  private var rows: [DataToggle] = []
  #if os(macOS)
    private let picker = NSPopUpButton(frame: .zero, pullsDown: false)
  #else
    private let picker = UIButton(configuration: .bordered())
    private let scroll = UIScrollView()
  #endif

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
    profile = BrowserProfileChip(profile: environment.profiles.profile(id: profileID))
    super.init(title: "Clear Browsing Data", action: "Clear Data", cancelable: true)
    identify("browser.clearData")
    picker.browserID("browser.clearData.range")
    done.browserID("browser.clearData.confirm")
    done.pressed = { [weak self] in self?.clear() }
    #if os(macOS)
      picker.addItems(withTitles: Range.allCases.map(\.rawValue))
      picker.selectItem(withTitle: range.rawValue)
      picker.setAccessibilityLabel("Time range")
      picker.target = self
      picker.action = #selector(chooseRange)
    #else
      addSubview(scroll)
      picker.accessibilityLabel = "Time range"
      picker.showsMenuAsPrimaryAction = true
      updatePicker()
    #endif
    content.addSubview(profile)
    content.addSubview(rangeLabel)
    content.addSubview(picker)
    add("Browsing history", .history)
    add("Cookies", .cookies)
    add("Cached images and files", .cache)
    add("Site storage (local storage, databases, service workers)", .siteData)
    add("Site permissions and zoom levels", .siteSettings)
    add("Downloads list (files stay on disk)", .downloads)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  private var content: BrowserPlatformView {
    #if os(macOS)
      self
    #else
      scroll
    #endif
  }

  private func add(_ title: String, _ type: BrowserDataTypes) {
    let row = DataToggle(title, selected: types.contains(type)) { [weak self] selected in
      guard let self else { return }
      if selected { types.insert(type) } else { types.remove(type) }
      done.isEnabled = !types.isEmpty && !running
    }
    rows.append(row)
    content.addSubview(row)
  }

  #if os(macOS)
    @objc private func chooseRange() {
      if let title = picker.titleOfSelectedItem, let choice = Range(rawValue: title) {
        range = choice
      }
    }
  #else
    private func updatePicker() {
      picker.configuration?.title = range.rawValue
      picker.menu = UIMenu(
        children: Range.allCases.map { choice in
          UIAction(title: choice.rawValue, state: choice == range ? .on : .off) { [weak self] _ in
            self?.range = choice
            self?.updatePicker()
          }
        })
    }
  #endif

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

  override func arrange(in rect: CGRect) {
    let body = placeSheet(in: rect)
    #if os(macOS)
      let area = body
    #else
      scroll.frame = body
      let area = CGRect(origin: .zero, size: body.size)
    #endif
    let chip = min(area.width, profile.intrinsicContentSize.width)
    profile.frame = CGRect(
      x: isLayoutRightToLeft ? area.maxX - chip : area.minX,
      y: area.minY, width: chip, height: 22)
    let menuWidth = min(170, area.width * 0.6)
    let top = profile.frame.maxY + 8
    rangeLabel.frame = CGRect(
      x: isLayoutRightToLeft ? area.minX + menuWidth + 8 : area.minX,
      y: top + (controlHeight - rangeLabel.intrinsicContentSize.height) / 2,
      width: max(1, area.width - menuWidth - 8), height: rangeLabel.intrinsicContentSize.height)
    picker.frame = CGRect(
      x: isLayoutRightToLeft ? area.minX : area.maxX - menuWidth,
      y: top, width: menuWidth, height: controlHeight)
    var offset = picker.frame.maxY + 6
    for row in rows {
      let height = row.contentSizeThatFits(width: area.width).height
      row.frame = CGRect(x: area.minX, y: offset, width: area.width, height: height)
      offset += height + 4
    }
    #if os(iOS)
      let size = CGSize(width: area.width, height: offset)
      if scroll.contentSize != size { scroll.contentSize = size }
    #endif
  }
}

final class DataToggle: NativeLayoutView {
  private var change: (Bool) -> Void
  #if os(macOS)
    private let toggle = NSButton(checkboxWithTitle: "", target: nil, action: nil)
  #else
    private let label = BrowserLabel.browserLabel("", lines: 0)
    private let toggle = UISwitch()
  #endif

  init(_ title: String, selected: Bool, change: @escaping (Bool) -> Void) {
    self.change = change
    super.init(frame: .zero)
    addSubview(toggle)
    #if os(macOS)
      toggle.target = self
      toggle.action = #selector(update)
    #else
      addSubview(label)
      toggle.addTarget(self, action: #selector(update), for: .valueChanged)
    #endif
    configure(title, selected: selected, change: change)
  }

  func configure(
    _ title: String, selected: Bool, singleLine: Bool = false, change: @escaping (Bool) -> Void
  ) {
    self.change = change
    #if os(macOS)
      toggle.title = title
      toggle.state = selected ? .on : .off
      toggle.cell?.wraps = !singleLine
      if singleLine {
        toggle.cell?.lineBreakMode = .byTruncatingMiddle
        toggle.toolTip = title
      }
    #else
      label.text = title
      label.numberOfLines = singleLine ? 1 : 0
      if singleLine { label.lineBreakMode = .byTruncatingMiddle }
      toggle.isOn = selected
      toggle.accessibilityLabel = title
    #endif
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  @objc private func update() {
    #if os(macOS)
      change(toggle.state == .on)
    #else
      change(toggle.isOn)
    #endif
  }

  override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    let width = limit.width ?? 380
    #if os(macOS)
      let maxSize = CGRect(x: 0, y: 0, width: width, height: .greatestFiniteMagnitude)
      let height = max(24, ceil(toggle.cell?.cellSize(forBounds: maxSize).height ?? 0))
    #else
      let height = max(44, label.contentSizeThatFits(width: max(1, width - 60)).height)
    #endif
    return CGSize(width: width, height: height)
  }

  override func arrange(in rect: CGRect) {
    #if os(macOS)
      let width = min(rect.width, ceil(toggle.intrinsicContentSize.width))
      toggle.place(
        in: CGRect(
          x: isLayoutRightToLeft ? rect.width - width : 0, y: 0, width: width, height: rect.height))
    #else
      let size = toggle.intrinsicContentSize
      toggle.frame = CGRect(
        x: isLayoutRightToLeft ? 0 : rect.width - size.width, y: rect.midY - size.height / 2,
        width: size.width, height: size.height)
      label.frame = CGRect(
        x: isLayoutRightToLeft ? size.width + 8 : 0, y: 0,
        width: max(1, rect.width - size.width - 8), height: rect.height)
    #endif
  }
}

/// Remembered permission decisions of one profile, with removal.
final class BrowserSiteSettingsView: BrowserSheetPanel {
  private let store: BrowserPermissionStore
  private let profile: BrowserProfile
  private let list = BrowserRowList(rowHeight: 56)
  private let empty = BrowserLabel.browserLabel("No Remembered Permissions", lines: 0)

  init(store: BrowserPermissionStore, profile: BrowserProfile) {
    self.store = store
    self.profile = profile
    super.init(title: "Site Permissions")
    addSubview(list)
    addSubview(empty)
    #if os(macOS)
      empty.alignment = .center
    #else
      empty.textAlignment = .center
    #endif
    refresh()
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  private func refresh() {
    let decisions = store.decisions(for: profile)
    empty.isHidden = !decisions.isEmpty
    list.isHidden = decisions.isEmpty
    list.show(decisions.keys.sorted()) {
      PermissionRow()
    } update: { [weak self] row, key in
      row.show(key: key, allowed: decisions[key] == .allow)
      row.forget.pressed = { [weak self] in
        guard let self else { return }
        store.forget(key: key, profile: profile)
        refresh()
      }
    }
  }

  override func arrange(in rect: CGRect) {
    let body = placeSheet(in: rect)
    list.place(in: body)
    let height = empty.contentSizeThatFits(width: body.width).height
    empty.frame = CGRect(x: body.minX, y: body.midY - height / 2, width: body.width, height: height)
  }
}

private final class PermissionRow: NativeLayoutView {
  let forget = BrowserButton("Forget", icon: "xmark.circle", style: .plain)
  private let origin = BrowserLabel.browserLabel("")
  private let permission = BrowserLabel.browserLabel("", secondary: true)
  private let status = BrowserLabel.browserLabel("")

  init() {
    super.init(frame: .zero)
    for child in [origin, permission, status, forget] as [BrowserPlatformView] { addSubview(child) }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  func show(key: String, allowed: Bool) {
    let parts = key.split(separator: "|")
    origin.browserText = parts.first.map(String.init) ?? key
    let bit = parts.last.map(String.init) ?? ""
    permission.browserText =
      BrowserPermissions.named.first { String($0.0.rawValue) == bit }?.1 ?? "Permission \(bit)"
    status.browserText = allowed ? "Allowed" : "Blocked"
    requestLayout()
  }

  override func arrange(in rect: CGRect) {
    let rtl = isLayoutRightToLeft
    forget.frame = CGRect(x: rtl ? 0 : rect.width - 44, y: rect.midY - 22, width: 44, height: 44)
    let side = min(86, ceil(status.intrinsicContentSize.width))
    status.frame = CGRect(
      x: rtl ? 46 : rect.width - 46 - side, y: rect.midY - 11, width: side, height: 22)
    let left = rtl ? 56 + side : 8
    let width = max(0, rect.width - side - 64)
    origin.frame = CGRect(x: left, y: 5, width: width, height: 22)
    permission.frame = CGRect(x: left, y: 28, width: width, height: 22)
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
    private let load = BrowserButton("Import from HTML…", identifier: "browser.bookmarks.import")
  #endif

  init(store: BrowserBookmarkStore, open: @escaping (URL, Bool) -> Void) {
    self.store = store
    self.open = open
    super.init(title: "Bookmarks")
    identify("browser.bookmarks")
    addSubview(list)
    #if os(macOS)
      load.image = NSImage(systemSymbolName: "square.and.arrow.down", accessibilityDescription: nil)
      load.imagePosition = .imageLeading
      load.pressed = { [weak self] in self?.importHTML() }
      addSubview(load)
    #endif
    observation.observe { [weak self] in self?.refresh() }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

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
    list.show(rows) {
      BrowserBookmarkRow()
    } update: { [weak self] row, entry in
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

  private func actions(for item: BrowserBookmark) -> [BrowserMenuElement] {
    var actions: [BrowserMenuElement] = []
    if let url = item.url {
      actions.append(BrowserMenus.action("Open") { [weak self] in self?.activate(item) })
      actions.append(BrowserMenus.action("Open in New Tab") { [open] in open(url, true) })
    }
    actions.append(BrowserMenus.action("Rename…") { [weak self] in self?.rename(item) })
    actions.append(
      BrowserMenus.action("Delete", destructive: true) { [weak self, store] in
        self?.run { () throws(BrowserError) in try store.remove(id: item.id) }
      })
    return actions
  }

  private func updateMessage() {
    let problem = error ?? store.lastError
    showIssue(problem?.localizedDescription ?? message)
    #if os(macOS)
      issue.textColor = problem == nil ? .secondaryLabelColor : .systemRed
    #else
      issue.textColor = problem == nil ? .secondaryLabel : .systemRed
    #endif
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
      load.frame = CGRect(
        x: isLayoutRightToLeft ? frame.minX : frame.maxX - width,
        y: heading.frame.midY - 14, width: width, height: 28)
      heading.frame.size.width = max(1, frame.width - width - 8)
      if isLayoutRightToLeft { heading.frame.origin.x = load.frame.maxX + 8 }
    #endif
    list.place(in: frame)
  }
}

private final class BrowserBookmarkRename: BrowserSheetPanel {
  let field = BrowserTextField("Title", identifier: "browser.bookmarks.title")
  init(title: String, save: @escaping (String) -> Void) {
    super.init(title: "Rename", action: "Save", cancelable: true)
    field.value = title
    addSubview(field)
    done.pressed = { [weak self] in
      guard let self else { return }
      save(field.value)
      dismissSheet()
    }
    field.submit = done.pressed
    field.cancel = cancel.pressed
  }
  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  override func arrange(in rect: CGRect) {
    let frame = placeSheet(in: rect)
    field.frame = CGRect(x: frame.minX, y: frame.minY, width: frame.width, height: controlHeight)
  }
}

private final class BrowserBookmarkRow: NativeLayoutView {
  private let title = BrowserLabel.browserLabel("")
  private let address = BrowserLabel.browserLabel("", secondary: true)
  private let image = BrowserImageView()
  private let button = BrowserButton("", style: .plain)
  private let more = BrowserPopupButton("More", symbol: "ellipsis.circle")
  private let labels = NativeStack(spacing: 1)
  private var level = 0

  init() {
    super.init(frame: .zero)
    address.font = .preferredFont(forTextStyle: .caption1)
    labels.append(title)
    labels.append(address)
    #if os(macOS)
      image.contentTintColor = .secondaryLabelColor
    #else
      image.contentMode = .scaleAspectFit
      image.tintColor = .secondaryLabel
      labels.isUserInteractionEnabled = false
    #endif
    for child in [image, labels, button, more] as [BrowserPlatformView] { addSubview(child) }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  func apply(
    _ item: BrowserBookmark, level: Int, expanded: Bool,
    actions makeActions: () -> [BrowserMenuElement],
    activate: @escaping () -> Void
  ) {
    let actions = makeActions()
    self.level = level
    title.browserText = item.title
    title.font = .preferredFont(forTextStyle: level == 0 ? .headline : .body)
    address.isHidden = item.url == nil
    address.browserText = item.url.map(BrowserHistoryStore.displayAddress) ?? ""
    image.isHidden = level == 0
    button.isHidden = level == 0
    more.isHidden = level == 0
    button.pressed = activate
    let symbol = item.isFolder ? (expanded ? "folder.fill" : "folder") : "bookmark"
    let value = item.isFolder ? (expanded ? "Expanded" : "Collapsed") : address.browserText
    #if os(macOS)
      image.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
      button.setAccessibilityLabel(item.title)
      button.setAccessibilityValue(value)
      let menu = NSMenu()
      for action in actions { menu.addItem(action) }
      button.menu = actions.isEmpty ? nil : menu
      self.menu = button.menu
      more.setGroups([makeActions()])
    #else
      image.image = UIImage(systemName: symbol)
      button.accessibilityLabel = item.title
      button.accessibilityValue = value
      button.menu = actions.isEmpty ? nil : UIMenu(children: actions)
      more.setGroups([actions])
    #endif
    requestLayout()
  }

  override func arrange(in rect: CGRect) {
    let offset = min(rect.width / 3, CGFloat(max(0, level - 1)) * 18) + 8
    let rtl = isLayoutRightToLeft
    let inset = image.isHidden ? offset : offset + 26
    let end: CGFloat = more.isHidden ? 0 : 44
    let width = max(0, rect.width - inset - end)
    let height = labels.contentSizeThatFits(width: width).height
    image.frame = CGRect(
      x: rtl ? rect.width - offset - 18 : offset, y: rect.midY - 9, width: 18, height: 18)
    labels.frame = CGRect(
      x: rtl ? end : inset, y: floor(rect.midY - height / 2), width: width, height: height)
    button.frame = CGRect(x: rtl ? end : 0, y: 0, width: rect.width - end, height: rect.height)
    more.frame = CGRect(x: rtl ? 0 : rect.width - end, y: 0, width: end, height: rect.height)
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
  private let explanation = BrowserLabel.browserLabel(
    "Paste page addresses on separate lines or choose a bookmarks HTML export. Query strings "
      + "and fragments are removed. Sign in to sites in this browser profile.", secondary: true,
    lines: 0)
  private let draft = BrowserTextEditor("Page addresses", identifier: "browser.import.addresses")
  private let reviewButton = BrowserButton("Review Addresses", identifier: "browser.import.review")
  private let chooseFile = BrowserButton("Choose HTML File…", identifier: "browser.import.file")
  private let selectAll = BrowserButton(
    "Select All", identifier: "browser.import.selectAll", style: .plain)
  private let list = BrowserRowList(rowHeight: 44)
  private var review = BrowserTabImport()
  private var chosen: Set<URL> = []

  init(environment: BrowserEnvironment, opener: BrowserTabModel) {
    super.init(title: "Import Tabs", action: "Open Selected Tabs", cancelable: true)
    explanation.font = .preferredFont(forTextStyle: .callout)
    reviewButton.isEnabled = false
    for child in [explanation, draft, reviewButton, chooseFile, selectAll, list]
      as [BrowserPlatformView]
    {
      addSubview(child)
    }
    draft.changed = { [weak self] text in
      self?.reviewButton.isEnabled = !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
    reviewButton.pressed = { [weak self] in self?.reviewDraft() }
    chooseFile.pressed = { [weak self] in self?.showPicker() }
    selectAll.pressed = { [weak self] in
      guard let self else { return }
      chosen = chosen.count == review.pages.count ? [] : Set(review.pages)
      refresh()
    }
    done.pressed = { [weak self] in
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

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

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
      row.configure(
        page.absoluteString, selected: chosen.contains(page), singleLine: true
      ) { [weak self] selected in
        guard let self else { return }
        if selected { chosen.insert(page) } else { chosen.remove(page) }
        updateButtons()
      }
    }
  }

  private func updateButtons() {
    done.isEnabled = !chosen.isEmpty
    selectAll.isHidden = review.pages.isEmpty
    selectAll.setLabel(chosen.count == review.pages.count ? "Deselect All" : "Select All")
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
      BrowserSheets.presenter(of: self)?.present(picker, animated: true)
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
      selectAll.frame = CGRect(
        x: frame.minX, y: frame.maxY, width: frame.width, height: controlHeight)
    }
    let info = explanation.contentSizeThatFits(width: frame.width)
    explanation.frame = CGRect(
      x: frame.minX, y: frame.minY, width: frame.width, height: info.height)
    let height = min(90, max(50, floor((frame.height - info.height - controlHeight - 26) / 2)))
    draft.frame = CGRect(
      x: frame.minX, y: explanation.frame.maxY + 8, width: frame.width, height: height)
    let width = (frame.width - 8) / 2
    reviewButton.frame = CGRect(
      x: isLayoutRightToLeft ? frame.midX + 4 : frame.minX,
      y: draft.frame.maxY + 6, width: width, height: controlHeight)
    chooseFile.frame = CGRect(
      x: isLayoutRightToLeft ? frame.minX : frame.midX + 4,
      y: draft.frame.maxY + 6, width: width, height: controlHeight)
    let start = reviewButton.frame.maxY + 8
    list.frame = CGRect(
      x: frame.minX, y: start, width: frame.width, height: max(0, frame.maxY - start))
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
