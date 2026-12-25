public import Foundation

/// A view-state wrapper forwarding dynamic member lookups to an underlying core record.
nonisolated public protocol CoreRecordWrapping {
  /// The wrapped core record type.
  associatedtype CoreRecord
  /// Key path to the wrapped core record.
  static var coreKeyPath: WritableKeyPath<Self, CoreRecord> { get }
}
nonisolated extension CoreRecordWrapping {
  /// Forwards mutable core record properties.
  public subscript<Value>(dynamicMember keyPath: WritableKeyPath<CoreRecord, Value>) -> Value {
    get { self[keyPath: Self.coreKeyPath][keyPath: keyPath] }
    set { self[keyPath: Self.coreKeyPath][keyPath: keyPath] = newValue }
  }
  /// Forwards read-only core record properties.
  public subscript<Value>(dynamicMember keyPath: KeyPath<CoreRecord, Value>) -> Value {
    self[keyPath: Self.coreKeyPath][keyPath: keyPath]
  }
}
/// A paginated list section's rows, loading state, error, and paging flags.
nonisolated public struct PagedListViewState<Row: Hashable & Sendable>: Hashable, Sendable {
  /// The rows matching the current filter or search.
  public var rows: [Row] = []
  /// Whether the list has any items regardless of filter.
  public var hasAny = false
  /// The first page is loading.
  public var isLoading = false
  /// Why the list could not be read.
  public var loadError: String?
  /// More pages remain.
  public var hasMore = false
  /// A further page is loading.
  public var isLoadingMore = false
  /// Creates an empty paginated list.
  public init() {}
}
nonisolated extension Int64 { var unixDate: Date { Date(timeIntervalSince1970: Double(self)) } }
nonisolated extension Date { var unixSeconds: Int64 { Int64(timeIntervalSince1970) } }
nonisolated extension String {
  var nilIfEmpty: String? { isEmpty ? nil : self }
  var trimmedNonEmpty: String? { trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty }
  var sentenceCased: String { prefix(1).uppercased() + dropFirst() }
}
/// A provider comment or timeline record carrying ISO-8601 `createdAt` and page `url` strings.
nonisolated public protocol ProviderLinkDated {
  /// Raw ISO-8601 creation timestamp.
  var createdAt: String? { get }
  /// Raw provider page URL string.
  var url: String? { get }
}
nonisolated extension ProviderLinkDated {
  /// Parsed creation date.
  public var date: Date? { parseISO8601Date(createdAt) }
  /// Parsed provider page URL.
  public var pageURL: URL? { url.flatMap(URL.init(string:)) }
}
nonisolated extension Sequence {
  func keyed<Key: Hashable>(by key: (Element) -> Key) -> [Key: Element] {
    Dictionary(map { (key($0), $0) }, uniquingKeysWith: { first, _ in first })
  }
  func partitioned(by predicate: (Element) -> Bool) -> [Element] {
    filter(predicate) + filter { !predicate($0) }
  }
}
nonisolated extension Sequence where Element == String? {
  func joinedNonNil(_ separator: String = " \u{00B7} ") -> String {
    compactMap(\.self).joined(separator: separator)
  }
}
nonisolated func parseISO8601Date(_ raw: String?) -> Date? {
  guard let raw else { return nil }
  return (try? Date(raw, strategy: .iso8601))
    ?? (try? Date(raw, strategy: Date.ISO8601FormatStyle(includingFractionalSeconds: true)))
}
