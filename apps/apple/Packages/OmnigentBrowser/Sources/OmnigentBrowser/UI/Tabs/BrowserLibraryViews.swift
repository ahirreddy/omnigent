import OmnigentPlatform

#if os(macOS)
  import AppKit
  import UniformTypeIdentifiers
#else
  import UIKit
#endif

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
