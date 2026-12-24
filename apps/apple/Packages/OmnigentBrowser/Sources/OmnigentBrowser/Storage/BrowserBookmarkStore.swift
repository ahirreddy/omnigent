public import Foundation
public import Observation

/// A bookmark, or a folder of them (`url` nil, `children` set).
nonisolated public struct BrowserBookmark: Codable, Hashable, Identifiable, Sendable {
  /// Identity.
  public let id: UUID
  /// Display title.
  public var title: String
  /// The page; nil for folders.
  public var url: URL?
  /// A folder's contents, in order; nil for bookmarks (the shape `OutlineGroup` expects).
  public var children: [Self]?  // swiftlint:disable:this discouraged_optional_collection

  /// A bookmark.
  public init(id: UUID = UUID(), title: String, url: URL) {
    self.id = id
    self.title = title
    self.url = url
    children = nil
  }

  /// A folder.
  public init(id: UUID = UUID(), folder title: String, children: [Self] = []) {
    self.id = id
    self.title = title
    url = nil
    self.children = children
  }

  /// Whether this is a folder.
  public var isFolder: Bool { children != nil }

  /// This item and everything under it, depth first.
  public var flattened: [Self] {
    [self] + (children ?? []).flatMap(\.flattened)
  }
}

/// One profile's bookmarks: a bookmarks bar and "Other Bookmarks", like Chrome. Persisted to
/// `bookmarks.json` unless in memory.
@Observable
public final class BrowserBookmarkStore {
  /// The file format version.
  public static let fileVersion = 1

  /// The bookmarks bar folder.
  public private(set) var bar: BrowserBookmark
  /// The "Other Bookmarks" folder.
  public private(set) var other: BrowserBookmark
  /// The most recent load or save failure.
  public private(set) var lastError: BrowserError?

  @ObservationIgnored private let file: BrowserPersistentFile<Snapshot>?

  struct Snapshot: Codable {
    var bar: BrowserBookmark
    var other: BrowserBookmark
  }

  /// Loads bookmarks from `fileURL`, or keeps them in memory when nil. A damaged file is moved
  /// aside and reported in `lastError`.
  public init(fileURL: URL?) {
    file = fileURL.map {
      BrowserPersistentFile(url: $0, version: Self.fileVersion, debounce: .zero)
    }
    let (loaded, error) = file?.loadMovingAsideIfDamaged() ?? (nil, nil)
    bar = loaded?.bar ?? BrowserBookmark(folder: "Bookmarks Bar")
    other = loaded?.other ?? BrowserBookmark(folder: "Other Bookmarks")
    lastError = error
  }

  /// Every bookmark (not folders), bar first.
  public var allBookmarks: [BrowserBookmark] {
    (bar.flattened + other.flattened).filter { !$0.isFolder }
  }

  /// Every folder, for "add to" pickers.
  public var allFolders: [BrowserBookmark] {
    (bar.flattened + other.flattened).filter(\.isFolder)
  }

  /// The first bookmark for `url`.
  public func bookmark(for url: URL) -> BrowserBookmark? {
    allBookmarks.first { $0.url == url }
  }

  /// Whether `url` is bookmarked.
  public func isBookmarked(_ url: URL) -> Bool {
    bookmark(for: url) != nil
  }

  /// Bookmarks whose title or URL contains every word of `text`.
  public func search(_ text: String, limit: Int = 5) -> [BrowserBookmark] {
    let words = text.lowercased().split(whereSeparator: \.isWhitespace).map(String.init)
    guard !words.isEmpty else { return [] }
    return Array(
      allBookmarks.filter { bookmark in
        let haystack = "\(bookmark.title) \(bookmark.url?.absoluteString ?? "")".lowercased()
        return words.allSatisfy(haystack.contains)
      }
      .prefix(limit))
  }

  /// Adds a bookmark to a folder (the bar by default).
  @discardableResult
  public func add(url: URL, title: String, to folderID: UUID? = nil) throws(BrowserError)
    -> BrowserBookmark
  {
    let bookmark = BrowserBookmark(title: title.isEmpty ? url.absoluteString : title, url: url)
    try insert(bookmark, into: folderID ?? bar.id)
    return bookmark
  }

  /// Adds a folder.
  @discardableResult
  public func addFolder(title: String, to folderID: UUID? = nil) throws(BrowserError)
    -> BrowserBookmark
  {
    let folder = BrowserBookmark(folder: title)
    try insert(folder, into: folderID ?? bar.id)
    return folder
  }

  /// Bookmarks `url` in the bar, or removes every bookmark of it. Returns whether it is now
  /// bookmarked.
  @discardableResult
  public func toggle(url: URL, title: String) throws(BrowserError) -> Bool {
    let existing = allBookmarks.filter { $0.url == url }
    if existing.isEmpty {
      try add(url: url, title: title)
      return true
    }
    for bookmark in existing {
      try remove(id: bookmark.id)
    }
    return false
  }

  /// Renames an item or changes a bookmark's URL.
  public func update(id: UUID, title: String, url: URL? = nil) throws(BrowserError) {
    try mutate { root in
      Self.modify(&root, id: id) { item in
        item.title = title
        if let url, !item.isFolder { item.url = url }
      }
    }
  }

  /// Removes an item (a folder with its contents).
  public func remove(id: UUID) throws(BrowserError) {
    guard id != bar.id, id != other.id else {
      throw .notAllowed("The bookmarks bar and Other Bookmarks cannot be removed.")
    }
    try mutate { root in Self.extract(&root, id: id) != nil }
  }

  /// Moves an item into a folder at `index` (the end when nil).
  public func move(id: UUID, to folderID: UUID, index: Int? = nil) throws(BrowserError) {
    guard id != folderID else { throw .notAllowed("A folder cannot contain itself.") }
    var bar = self.bar
    var other = self.other
    guard let item = Self.extract(&bar, id: id) ?? Self.extract(&other, id: id) else {
      throw .notAllowed("No bookmark has that ID.")
    }
    guard !item.flattened.contains(where: { $0.id == folderID }) else {
      throw .notAllowed("A folder cannot move into itself.")
    }
    let inserted =
      Self.modify(&bar, id: folderID) { Self.append(item, to: &$0, at: index) }
      || Self.modify(&other, id: folderID) { Self.append(item, to: &$0, at: index) }
    guard inserted else { throw .notAllowed("No folder has that ID.") }
    try commit(bar: bar, other: other)
  }

  /// Removes every bookmark.
  public func removeAll() throws(BrowserError) {
    try commit(
      bar: BrowserBookmark(id: bar.id, folder: bar.title),
      other: BrowserBookmark(id: other.id, folder: other.title))
  }

  /// Imports a Netscape bookmark file, as Chrome, Safari and Firefox export. The exporter's
  /// toolbar folder goes into the bar; everything else into an "Imported" folder in Other
  /// Bookmarks. Returns the number of bookmarks added.
  @discardableResult
  public func importHTML(_ data: Data) throws(BrowserError) -> Int {
    let parsed = try BrowserBookmarkHTML.parse(data)
    var bar = self.bar
    var other = self.other
    bar.children?.append(contentsOf: parsed.toolbar)
    if !parsed.other.isEmpty {
      other.children?.append(BrowserBookmark(folder: "Imported", children: parsed.other))
    }
    try commit(bar: bar, other: other)
    return (parsed.toolbar + parsed.other).flatMap(\.flattened).filter { !$0.isFolder }.count
  }

  // MARK: Tree editing

  private func insert(_ item: BrowserBookmark, into folderID: UUID) throws(BrowserError) {
    var bar = self.bar
    var other = self.other
    let inserted =
      Self.modify(&bar, id: folderID) { Self.append(item, to: &$0, at: nil) }
      || Self.modify(&other, id: folderID) { Self.append(item, to: &$0, at: nil) }
    guard inserted else { throw .notAllowed("No folder has that ID.") }
    try commit(bar: bar, other: other)
  }

  private func mutate(_ change: (inout BrowserBookmark) -> Bool) throws(BrowserError) {
    var bar = self.bar
    var other = self.other
    guard change(&bar) || change(&other) else { throw .notAllowed("No bookmark has that ID.") }
    try commit(bar: bar, other: other)
  }

  private func commit(bar: BrowserBookmark, other: BrowserBookmark) throws(BrowserError) {
    self.bar = bar
    self.other = other
    do {
      try file?.write(Snapshot(bar: bar, other: other))
      lastError = nil
    } catch {
      lastError = error
      throw error
    }
  }

  private static func append(
    _ item: BrowserBookmark, to folder: inout BrowserBookmark, at index: Int?
  ) {
    guard folder.isFolder else { return }
    let count = folder.children?.count ?? 0
    folder.children?.insert(item, at: min(max(0, index ?? count), count))
  }

  /// Applies `change` to the item with `id` under `root`; false when absent.
  @discardableResult
  private static func modify(
    _ root: inout BrowserBookmark, id: UUID, _ change: (inout BrowserBookmark) -> Void
  ) -> Bool {
    if root.id == id {
      change(&root)
      return true
    }
    guard var children = root.children else { return false }
    for index in children.indices where modify(&children[index], id: id, change) {
      root.children = children
      return true
    }
    return false
  }

  /// Removes and returns the item with `id` under `root`.
  private static func extract(_ root: inout BrowserBookmark, id: UUID) -> BrowserBookmark? {
    guard var children = root.children else { return nil }
    if let index = children.firstIndex(where: { $0.id == id }) {
      let item = children.remove(at: index)
      root.children = children
      return item
    }
    for index in children.indices {
      if let item = extract(&children[index], id: id) {
        root.children = children
        return item
      }
    }
    return nil
  }
}

/// Parses the Netscape bookmark file format (`<DL>`, `<DT><H3>`, `<DT><A HREF>`) that Chrome,
/// Safari and Firefox export.
nonisolated enum BrowserBookmarkHTML {
  struct Result {
    var toolbar: [BrowserBookmark]
    var other: [BrowserBookmark]
  }

  enum Token {
    case folder(String, isToolbar: Bool)
    case listStart
    case listEnd
    case link(String, URL)
  }

  /// Folders being built; index 0 is the root.
  private struct Builder {
    var stack: [(folder: BrowserBookmark, isToolbar: Bool)] = [
      (BrowserBookmark(folder: "root"), false)
    ]
    var pendingFolder: (title: String, isToolbar: Bool)?
    var toolbar: [BrowserBookmark] = []

    mutating func apply(_ token: Token) {
      switch token {
      case .folder(let title, let isToolbar):
        pendingFolder = (title, isToolbar)
      case .listStart:
        if let pending = pendingFolder {
          stack.append((BrowserBookmark(folder: pending.title), pending.isToolbar))
          pendingFolder = nil
        } else if stack.count > 1 || !(stack[0].folder.children ?? []).isEmpty {
          stack.append((BrowserBookmark(folder: "Folder"), false))
        }
      case .listEnd:
        closeFolder()
      case .link(let title, let url):
        stack[stack.count - 1].folder.children?.append(BrowserBookmark(title: title, url: url))
      }
    }

    mutating func closeFolder() {
      guard stack.count > 1 else { return }
      let (folder, isToolbar) = stack.removeLast()
      if isToolbar {
        toolbar.append(contentsOf: folder.children ?? [])
      } else {
        stack[stack.count - 1].folder.children?.append(folder)
      }
    }
  }

  static func parse(_ data: Data) throws(BrowserError) -> Result {
    // Any bytes read as Latin-1.
    let html =
      String(bytes: data, encoding: .utf8) ?? String(data.map { Character(Unicode.Scalar($0)) })
    guard html.range(of: "<DL", options: .caseInsensitive) != nil else {
      throw .storageFailed("The file is not a bookmarks export (no <DL> list).")
    }
    var builder = Builder()
    for token in try tokenize(html) {
      builder.apply(token)
    }
    while builder.stack.count > 1 {
      builder.closeFolder()
    }
    return Result(toolbar: builder.toolbar, other: builder.stack[0].folder.children ?? [])
  }

  static let tokenPattern = #"<H3([^>]*)>(.*?)</H3>|<DL[^>]*>|</DL>|<A\s([^>]*)>(.*?)</A>"#

  static func tokenize(_ html: String, pattern: String = tokenPattern) throws(BrowserError)
    -> [Token]
  {
    let regex: NSRegularExpression
    do {
      regex = try NSRegularExpression(
        pattern: pattern, options: [.caseInsensitive, .dotMatchesLineSeparators])
    } catch {
      throw .storageFailed("Bookmark parser: \(error.localizedDescription)")
    }
    let matches = regex.matches(in: html, range: NSRange(html.startIndex..., in: html))
    return matches.compactMap { token(for: $0, in: html) }
  }

  private static func token(for match: NSTextCheckingResult, in html: String) -> Token? {
    func group(_ index: Int) -> String? {
      Range(match.range(at: index), in: html).map { String(html[$0]) }
    }
    if let folderTitle = group(2) {
      let title = unescape(folderTitle)
      // Chrome and Firefox flag the toolbar folder; Safari exports it as "Favorites".
      let isToolbar =
        (group(1) ?? "").uppercased().contains("PERSONAL_TOOLBAR_FOLDER") || title == "Favorites"
        || title == "Favourites"
      return .folder(title, isToolbar: isToolbar)
    }
    if let attributes = group(3) {
      guard let href = attribute("HREF", in: attributes), let url = URL(string: href),
        url.scheme != nil
      else {
        return nil
      }
      let title = unescape(group(4) ?? "")
      return .link(title.isEmpty ? href : title, url)
    }
    return (group(0) ?? "").hasPrefix("</") ? .listEnd : .listStart
  }

  static func attribute(_ name: String, in attributes: String) -> String? {
    let pattern = "\(name)\\s*=\\s*\"([^\"]*)\""
    guard
      let range = attributes.range(of: pattern, options: [.regularExpression, .caseInsensitive])
    else {
      return nil
    }
    return quotedValue(in: attributes[range]).map(unescape)
  }

  /// The text between the first and last quotes of `match`, if it has both.
  static func quotedValue(in match: Substring) -> String? {
    guard let open = match.firstIndex(of: "\""), let close = match.lastIndex(of: "\""),
      open < close
    else {
      return nil
    }
    return String(match[match.index(after: open)..<close])
  }

  static func unescape(_ text: String) -> String {
    var result = text.trimmingCharacters(in: .whitespacesAndNewlines)
    for (entity, character) in [
      ("&lt;", "<"), ("&gt;", ">"), ("&quot;", "\""), ("&#39;", "'"), ("&#x27;", "'"),
      ("&nbsp;", " "), ("&amp;", "&"),
    ] {
      result = result.replacingOccurrences(of: entity, with: character)
    }
    return result
  }
}

/// One visit to a page.
nonisolated public struct BrowserHistoryVisit: Codable, Hashable, Identifiable, Sendable {
  /// Identity.
  public let id: UUID
  /// The page.
  public let url: URL
  /// Its title at the time, updated when the page reports one.
  public var title: String
  /// When.
  public let date: Date
  /// Whether the user typed or pasted the URL.
  public var typed: Bool

  /// Creates a visit.
  public init(id: UUID = UUID(), url: URL, title: String, date: Date, typed: Bool = false) {
    self.id = id
    self.url = url
    self.title = title
    self.date = date
    self.typed = typed
  }
}

/// A page's visits rolled up, for omnibox suggestions.
nonisolated public struct BrowserHistoryEntry: Hashable, Identifiable, Sendable {
  /// The page's URL; also the identity.
  public var id: URL { url }
  /// The page.
  public let url: URL
  /// The latest title.
  public var title: String
  /// Visits.
  public var visitCount: Int
  /// Typed visits.
  public var typedCount: Int
  /// The latest visit.
  public var lastVisit: Date

  /// Ranking by frequency and recency (higher is better).
  public func frecency(now: Date) -> Double {
    let days = max(0, now.timeIntervalSince(lastVisit) / 86_400)
    return Double(visitCount + typedCount * 2) / (1 + days / 7)
  }
}

/// One profile's browsing history, newest first. Persisted to `history.json` (debounced) unless
/// the store is in memory.
@Observable
public final class BrowserHistoryStore {
  /// Visits kept; older ones are dropped.
  public static let maximumVisits = 20_000
  /// The file format version.
  public static let fileVersion = 1

  /// Every visit, newest first.
  public private(set) var visits: [BrowserHistoryVisit] = []
  /// The most recent load or save failure.
  public private(set) var lastError: BrowserError?

  @ObservationIgnored private let file: BrowserPersistentFile<[BrowserHistoryVisit]>?
  @ObservationIgnored private var entriesByURL: [URL: BrowserHistoryEntry] = [:]

  /// Loads history from `fileURL`, or keeps it in memory when nil. A damaged file is moved aside
  /// and reported in `lastError`.
  public init(fileURL: URL?) {
    file = fileURL.map { BrowserPersistentFile(url: $0, version: Self.fileVersion) }
    if let file {
      let (loaded, error) = file.loadMovingAsideIfDamaged()
      visits = loaded ?? []
      lastError = error
      file.onError = { [weak self] error in self?.lastError = error }
    }
    rebuildEntries()
  }

  /// Whether `url` belongs in history.
  nonisolated public static func isRecordable(_ url: URL) -> Bool {
    guard let scheme = url.scheme?.lowercased() else { return false }
    return ["http", "https", "file"].contains(scheme)
  }

  /// Records a visit. Repeats of the newest visit within 30 seconds (reloads, redirects back)
  /// update it instead of adding one.
  public func recordVisit(url: URL, title: String, typed: Bool = false, at date: Date = Date()) {
    guard Self.isRecordable(url) else { return }
    if let newest = visits.first, newest.url == url, date.timeIntervalSince(newest.date) < 30 {
      if !title.isEmpty { visits[0].title = title }
      visits[0].typed = visits[0].typed || typed
    } else {
      visits.insert(BrowserHistoryVisit(url: url, title: title, date: date, typed: typed), at: 0)
      if visits.count > Self.maximumVisits { visits.removeLast(visits.count - Self.maximumVisits) }
      var entry =
        entriesByURL[url]
        ?? BrowserHistoryEntry(
          url: url, title: title, visitCount: 0, typedCount: 0, lastVisit: date)
      entry.visitCount += 1
      entry.typedCount += typed ? 1 : 0
      entry.lastVisit = date
      if !title.isEmpty { entry.title = title }
      entriesByURL[url] = entry
    }
    save()
  }

  /// Sets the title of the newest visit to `url`, once the page reports it.
  public func updateTitle(_ title: String, for url: URL) {
    guard !title.isEmpty, let index = visits.firstIndex(where: { $0.url == url }),
      visits[index].title != title
    else {
      return
    }
    visits[index].title = title
    entriesByURL[url]?.title = title
    save()
  }

  /// Pages whose URL or title contains every word of `text`, best first. Host prefix matches
  /// rank above other matches.
  public func search(_ text: String, limit: Int = 8, now: Date = Date()) -> [BrowserHistoryEntry] {
    let words = text.lowercased().split(whereSeparator: \.isWhitespace).map(String.init)
    guard !words.isEmpty else { return [] }
    let scored = entriesByURL.values.compactMap { entry -> (BrowserHistoryEntry, Double)? in
      let address = Self.displayAddress(entry.url).lowercased()
      let title = entry.title.lowercased()
      guard words.allSatisfy({ address.contains($0) || title.contains($0) }) else { return nil }
      let prefix =
        address.hasPrefix(words[0]) || address.hasPrefix("www.\(words[0])") ? 3.0 : 1.0
      return (entry, entry.frecency(now: now) * prefix)
    }
    return scored.sorted { $0.1 > $1.1 }.prefix(limit).map(\.0)
  }

  /// Visits whose URL or title contains `query` (all when empty), newest first.
  public func visits(matching query: String) -> [BrowserHistoryVisit] {
    let needle = query.trimmingCharacters(in: .whitespaces).lowercased()
    guard !needle.isEmpty else { return visits }
    return visits.filter {
      $0.url.absoluteString.lowercased().contains(needle) || $0.title.lowercased().contains(needle)
    }
  }

  static func visitsByDay(_ visits: [BrowserHistoryVisit], calendar: Calendar)
    -> [(day: Date, visits: [BrowserHistoryVisit])]
  {
    var groups: [Date: [BrowserHistoryVisit]] = [:]
    var interval: DateInterval?
    for visit in visits {
      let day: Date
      if let interval, visit.date >= interval.start, visit.date < interval.end {
        day = interval.start
      } else {
        interval = calendar.dateInterval(of: .day, for: visit.date)
        day = interval?.start ?? calendar.startOfDay(for: visit.date)
      }
      groups[day, default: []].append(visit)
    }
    return groups.sorted { $0.key > $1.key }.map { (day: $0.key, visits: $0.value) }
  }

  /// Removes visits.
  public func remove(visitIDs: Set<UUID>) {
    visits.removeAll { visitIDs.contains($0.id) }
    rebuildEntries()
    save()
  }

  /// Removes every visit since `date`, or all history when nil.
  public func removeAll(since date: Date?) {
    if let date {
      visits.removeAll { $0.date >= date }
    } else {
      visits.removeAll()
    }
    rebuildEntries()
    save()
  }

  /// Distinct `scheme://host[:port]` origins in history, for clearing site data per site.
  public var origins: [URL] {
    var seen: Set<String> = []
    var result: [URL] = []
    for url in entriesByURL.keys {
      guard let scheme = url.scheme, let host = url.host(percentEncoded: false) else { continue }
      let origin = "\(scheme)://\(host)\(url.port.map { ":\($0)" } ?? "")"
      if seen.insert(origin).inserted, let originURL = URL(string: origin) {
        result.append(originURL)
      }
    }
    return result
  }

  /// Writes pending changes now.
  public func flush() throws(BrowserError) {
    try file?.flush()
  }

  /// `host/path` without the scheme or a trailing slash.
  nonisolated public static func displayAddress(_ url: URL) -> String {
    var text = url.absoluteString
    for prefix in ["https://", "http://"] where text.hasPrefix(prefix) {
      text.removeFirst(prefix.count)
    }
    if text.hasSuffix("/") { text.removeLast() }
    return text
  }

  private func rebuildEntries() {
    entriesByURL = [:]
    for visit in visits.reversed() {
      var entry =
        entriesByURL[visit.url]
        ?? BrowserHistoryEntry(
          url: visit.url, title: visit.title, visitCount: 0, typedCount: 0, lastVisit: visit.date)
      entry.visitCount += 1
      entry.typedCount += visit.typed ? 1 : 0
      entry.lastVisit = visit.date
      if !visit.title.isEmpty { entry.title = visit.title }
      entriesByURL[visit.url] = entry
    }
  }

  private func save() {
    file?.schedule(visits)
  }
}
