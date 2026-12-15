import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

final class AnswerSessionField: NativeSlot {
  @NativeValue private var text: String
  @NativeValue private var tags: [AnswerSessionTag]
  private let directory: AnswerSessionDirectory
  private let editor: ContentField
  private let results = AnswerSuggestions(frame: .zero)
  private var dismissed: String?
  private var query: NSRange?
  private var needle: String?
  private var search: Task<Void, Never>?

  init(
    text: NativeValue<String>, tags: NativeValue<[AnswerSessionTag]>,
    directory: AnswerSessionDirectory,
    in context: NativeViewContext
  ) {
    _text = text
    _tags = tags
    self.directory = directory
    editor = ContentField("Other answer", text: text, lines: 1...6, in: context).navigatingWithTab()
    super.init(frame: .zero)
    content = NativeStack(spacing: Theme.Spacing.tiny, views: [editor, results])
    results.isHidden = true
    editor.onSelection = { [weak self] selection in self?.refresh(selection) }
    editor.keyPressed = { [weak self] key in self?.handle(key) == true }
    results.pick = { [weak self] row in self?.pick(row) }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  deinit { search?.cancel() }

  static func mention(in text: String, at caret: String.Index, titles: [String]) -> Range<
    String.Index
  >? {
    guard let sign = text[..<caret].lastIndex(of: "@"),
      sign == text.startIndex || text[text.index(before: sign)].isWhitespace
    else { return nil }
    let query = text[text.index(after: sign)..<caret]
    guard !query.contains("/"), !query.contains(where: { $0.isWhitespace && $0 != " " }) else {
      return nil
    }
    if query.contains(" ") {
      guard query.first != " ", !query.contains("  "), query.utf16.count <= 80,
        titles.contains(where: { $0.localizedCaseInsensitiveContains(String(query)) })
      else { return nil }
    }
    return sign..<caret
  }

  private func handle(_ key: ContentField.Key) -> Bool {
    guard query != nil else { return false }
    if key == .cancel {
      dismissed = text
      refresh(nil)
      return true
    }
    guard !results.rows.isEmpty else { return false }
    switch key {
    case .moveUp: results.move(-1)
    case .moveDown: results.move(1)
    case .accept: pick(results.rows[results.index])
    case .cancel: break
    }
    return true
  }

  private func refresh(_ selection: NSRange?) {
    guard let selection, selection.length == 0, dismissed != text,
      let caret = Range(selection, in: text)?.lowerBound,
      let range = Self.mention(in: text, at: caret, titles: results.rows.map(\.title))
    else {
      search?.cancel()
      query = nil
      needle = nil
      results.show([])
      return
    }
    query = NSRange(range, in: text)
    let next = String(text[range].dropFirst())
    guard next != needle else { return }
    needle = next
    search?.cancel()
    let local = directory.loaded()
    results.show(rows(local, matching: next), reset: true)
    guard !next.isEmpty else { return }
    search = Task { [weak self, directory] in
      do { try await Task.sleep(for: .milliseconds(300)) } catch { return }
      let remote = await directory.search(next)
      guard !Task.isCancelled, let self, self.needle == next else { return }
      results.show(rows(local + remote, matching: next))
    }
  }

  private func rows(_ sessions: [AnswerSession], matching needle: String) -> [AnswerSession] {
    var seen = Set<String>()
    return sessions.filter {
      $0.hasValidID && (needle.isEmpty || $0.title.localizedCaseInsensitiveContains(needle))
        && seen.insert($0.id).inserted
    }
  }

  private func pick(_ session: AnswerSession) {
    guard let query, let range = Range(query, in: text),
      String(text[range]) == "@" + (needle ?? "")
    else { return }
    let tag = AnswerSessionTag(session: session, existing: tags)
    let insertion = "@" + tag.label + " "
    let updated = text.replacingCharacters(in: range, with: insertion)
    text = updated
    if !tags.contains(tag) { tags.append(tag) }
    dismissed = updated
    refresh(nil)
    editor.focus(selection: NSRange(location: query.location + insertion.utf16.count, length: 0))
  }
}

#if os(macOS)
  private final class SuggestionTable: NSTableView {
    override var acceptsFirstResponder: Bool { false }
  }
#endif

/// Reuses visible rows even when an empty query matches the entire sidebar.
private final class AnswerSuggestions: NativeLayoutView {
  private(set) var rows: [AnswerSession] = []
  private(set) var index = 0
  var pick: ((AnswerSession) -> Void)?
  #if os(macOS)
    private let table = SuggestionTable()
    private let scroll = NSScrollView()
  #else
    private let table = UITableView()
  #endif

  override init(frame: CGRect) {
    super.init(frame: frame)
    table.delegate = self
    table.dataSource = self
    table.describeContent("Sessions")
    #if os(macOS)
      table.style = .plain
      table.headerView = nil
      table.backgroundColor = .clear
      table.rowHeight = 26
      table.intercellSpacing = .zero
      let column = NSTableColumn(identifier: .init("session"))
      column.minWidth = 0
      table.addTableColumn(column)
      table.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
      table.target = self
      table.action = #selector(chosen)
      scroll.drawsBackground = false
      scroll.hasVerticalScroller = true
      scroll.autohidesScrollers = true
      scroll.documentView = table
      addSubview(scroll)
    #else
      table.separatorStyle = .none
      table.rowHeight = 44
      table.backgroundColor = .clear
      table.register(UITableViewCell.self, forCellReuseIdentifier: "session")
      addSubview(table)
    #endif
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  func show(_ next: [AnswerSession], reset: Bool = false) {
    guard reset || rows != next else { return }
    rows = next
    isHidden = next.isEmpty
    table.reloadData()
    if reset { index = 0 }
    move(0)
    invalidateMeasurement()
  }

  func move(_ delta: Int) {
    guard !rows.isEmpty else { return }
    index = min(max(0, index + delta), rows.count - 1)
    #if os(macOS)
      table.selectRowIndexes(IndexSet(integer: index), byExtendingSelection: false)
      table.scrollRowToVisible(index)
    #else
      let path = IndexPath(row: index, section: 0)
      table.selectRow(at: path, animated: false, scrollPosition: .none)
      table.scrollToRow(at: path, at: .none, animated: false)
    #endif
  }

  override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    CGSize(width: limit.width ?? 240, height: min(160, CGFloat(rows.count) * table.rowHeight))
  }
}

#if os(macOS)
  extension AnswerSuggestions: NSTableViewDataSource, NSTableViewDelegate {
    @objc fileprivate func chosen() {
      if rows.indices.contains(table.clickedRow) { pick?(rows[table.clickedRow]) }
    }

    func numberOfRows(in tableView: NSTableView) -> Int { rows.count }

    func tableView(_ tableView: NSTableView, viewFor column: NSTableColumn?, row: Int) -> NSView? {
      let id = NSUserInterfaceItemIdentifier("session")
      let label =
        table.makeView(withIdentifier: id, owner: nil) as? NSTextField
        ?? NSTextField(labelWithString: "")
      label.identifier = id
      label.lineBreakMode = .byTruncatingTail
      label.stringValue = rows[row].title
      return label
    }
  }
#else
  extension AnswerSuggestions: UITableViewDataSource, UITableViewDelegate {
    func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
      rows.count
    }

    func tableView(_ tableView: UITableView, cellForRowAt path: IndexPath) -> UITableViewCell {
      let cell = table.dequeueReusableCell(withIdentifier: "session", for: path)
      var config = cell.defaultContentConfiguration()
      config.text = rows[path.row].title
      config.textProperties.numberOfLines = 1
      config.image = UIImage(systemName: "bubble.left")
      cell.contentConfiguration = config
      return cell
    }

    func tableView(_ tableView: UITableView, didSelectRowAt path: IndexPath) {
      if rows.indices.contains(path.row) { pick?(rows[path.row]) }
    }
  }
#endif
