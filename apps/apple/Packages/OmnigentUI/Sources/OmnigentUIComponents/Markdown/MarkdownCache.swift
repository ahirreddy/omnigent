import Foundation
import OmnigentCoreFFI
import OmnigentPlatform
import Synchronization

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif
nonisolated final class LockedCache<Key: Hashable & Sendable, Value: Sendable>: Sendable {
  private let entries: Mutex<BoundedCache<Key, Value>>
  init(limit: Int) { entries = Mutex(.init(limit: limit)) }
  var limit: Int { entries.withLock { $0.capacity } }
  func cached(_ key: Key) -> Value? { entries.withLock { $0.cached(key) } }
  func contains(_ key: Key) -> Bool { cached(key) != nil }
  func store(_ value: Value, for key: Key) { entries.withLock { $0.store(value, for: key) } }
  func value(for key: Key, build: () -> Value) -> Value {
    if let hit = cached(key) { return hit }
    let built = build()
    store(built, for: key)
    return built
  }
}
nonisolated final class MarkdownCache: Sendable {
  static let shared = MarkdownCache(limit: 1024)
  private let cache: LockedCache<String, [MDBlock]>
  init(limit: Int) { cache = .init(limit: limit) }
  var limit: Int { cache.limit }
  func contains(_ text: String) -> Bool { cache.contains(text) }
  func blocks(for text: String) -> [MDBlock] {
    cache.value(for: text) { PerformanceSignposts.measure(PerformanceSignposts.transcript, "markdown parse") { MarkdownParser.parse(text) } }
  }
}
nonisolated final class CodeSpanCache: Sendable {
  static let shared = CodeSpanCache(limit: 512)
  private let cache: LockedCache<KeyPair<String, String?>, [CodeSpan]>
  init(limit: Int) { cache = .init(limit: limit) }
  func contains(_ code: String, language: String?) -> Bool { cache.contains(.init(first: code, second: CodeHighlighting.fenceName(language))) }
  func spans(_ code: String, language: String?) -> [CodeSpan] {
    cache.value(for: .init(first: code, second: CodeHighlighting.fenceName(language))) {
      PerformanceSignposts.measure(PerformanceSignposts.transcript, "code tokenize") { CodeHighlighting.spans(code, language: language) }
    }
  }
}
@MainActor final class MarkdownWarmup {
  static let firstScreen = 12
  private var handed: Set<KeyPair<String, Int>> = []
  private var (lastFirstID, lastCount, task) = (nil as String?, 0, nil as Task<Void, Never>?)
  private(set) var handedCount = 0
  @discardableResult func warm(_ rows: [Row]) -> Task<Void, Never>? {
    let same = rows.first?.id == lastFirstID && rows.count == lastCount
    (lastFirstID, lastCount) = (rows.first?.id, rows.count)
    let (room, span) = (MarkdownCache.shared.limit / 2, (same ? rows.suffix(4) : rows[...]).span)
    var texts: [String] = []
    for idx in span.indices.reversed() {
      let row = span[idx]
      guard row.role == .assistant, !row.isStreaming, !row.text.isEmpty,
        handed.insert(.init(first: row.id, second: row.text.utf8.count)).inserted
      else { continue }
      texts.append(row.text)
      if texts.count == room { break }
    }
    guard !texts.isEmpty else { return nil }
    handedCount += texts.count
    let (prev, first, rest) = (task, Array(texts.prefix(Self.firstScreen)), Array(texts.dropFirst(Self.firstScreen)))
    let head = Task.detached(priority: .userInitiated) {
      await prev?.value
      for text in first { Self.prepare(text) }
    }
    task = rest.isEmpty ? head : Task.detached(priority: .utility) {
      await head.value
      for text in rest { Self.prepare(text) }
    }
    return head
  }
  func settle() async { await task?.value }
  nonisolated static func prepare(_ text: String) {
    tokenize(MarkdownCache.shared.blocks(for: text))
    #if os(macOS)
      if MessageTextPrewarm.isEnabled { MessageTextPrewarm.shared.offer(text) }
    #else
      MessageTextRunPrewarm.answers.offer(text)
    #endif
  }
  nonisolated private static func tokenize(_ blocks: [MDBlock]) {
    for block in blocks {
      switch block {
      case .code(let lang, let code) where CodeHighlighting.supports(lang): _ = CodeSpanCache.shared.spans(code, language: lang)
      case .quote(let inner): tokenize(inner)
      case .list(_, _, let items): for item in items { tokenize(item.blocks) }
      default: break
      }
    }
  }
}
nonisolated enum MarkdownAutolink {
  static func addresses(in text: String) -> [(range: Range<String.Index>, url: URL)] {
    guard text.contains("http") else { return [] }
    var (found, rest) = ([] as [(range: Range<String.Index>, url: URL)], text[...])
    while let hit = rest.firstMatch(of: /https?:\/\/[^\s<>]+/) {
      let written = trimmed(hit.output)
      if let url = MarkdownParser.safeURL(String(written)) { found.append((written.startIndex..<written.endIndex, url)) }
      rest = rest[written.endIndex...]
    }
    return found
  }
  static func linking(_ text: String) -> AStr {
    var (res, rest) = (AStr(), text.startIndex)
    for addr in addresses(in: text) {
      res.append(AStr(String(text[rest..<addr.range.lowerBound])))
      let title = String(text[addr.range])
      var linked = link(AStr(title), to: addr.url)
      if MarkdownVideoSource.isVideoName(addr.url.path()) { linked[MarkdownVideoLink.self] = .init(.remote(addr.url), title: title) }
      res.append(linked)
      rest = addr.range.upperBound
    }
    res.append(AStr(String(text[rest...])))
    return res
  }
  static func link(_ text: AStr, to url: URL) -> AStr {
    var text = text
    (text[WorkspacePathAttribute.self], text[WorkspacePathIsExplicitAttribute.self], text.link, text.underlineStyle) = (nil, nil, url, .single)
    return text
  }
  static func trimmed(_ address: Substring) -> Substring {
    var addr = address
    while let last = addr.last {
      let unbalanced = (last == ")" && addr.count { $0 == "(" } < addr.count { $0 == ")" }) || (last == "]" && addr.count { $0 == "[" } < addr.count { $0 == "]" })
      guard ".,;:!?'\"*_".contains(last) || unbalanced else { break }
      addr = addr.dropLast()
    }
    return addr
  }
}
extension MarkdownBlock {
  @MainActor func highlighting(_ query: String) -> Self {
    guard !query.isEmpty else { return self }
    let tint = NativeColor.systemYellow.withAlphaComponent(0.38)
    return mapInlineText(includingTables: false) { text in
      let plain = String(text.characters)
      var (marked, cursor) = (text, plain.startIndex)
      while let hit = plain.range(of: query, options: .caseInsensitive, range: cursor..<plain.endIndex) {
        if let low = AttributedString.Index(hit.lowerBound, within: marked),
          let high = AttributedString.Index(hit.upperBound, within: marked)
        {
          marked[low..<high].backgroundColor = tint
        }
        cursor = hit.upperBound
      }
      return marked
    }
  }
}
nonisolated extension TypeRamp {
  func spacing(above block: MDBlock, after previous: MDBlock?) -> CGFloat {
    guard let previous else { return 0 }
    if case .paragraph(let text) = previous, text.isQuestionReplyQuote { return Self.questionQuoteBelow }
    if case .heading(let level, _) = block { return heading(level) * 1.6 }
    if case .heading(let level, _) = previous { return heading(level) * 0.6 }
    return usesCompactLeading ? body * 0.8 : Self.paragraphSpacing
  }
}
