import Foundation

/// Display strings shared by the live and remembered inventory rows.
struct RemoteHostSummary: Equatable {
  let title: String
  let hostname: String?
  private let live: Bool
  private let report: RemoteHostInventory.Status?
  private let error: String?

  init(title: String, live: Bool, hostname: String?, reading: RemoteHostReading) {
    self.title = title
    self.live = live
    self.hostname = hostname
    self.report = reading.report
    self.error = reading.failure
  }

  var status: String? {
    guard live else { return nil }
    return error == nil ? report?.state.capitalized ?? "Checking…" : "Status unavailable"
  }

  var hardware: String? {
    let parts = [report?.type, report?.region].compactMap(\.self).joined(separator: " · ")
    return parts.isEmpty ? nil : parts
  }

  var shutdown: String? { report?.shutdown.map { "Scheduled shutdown: \(Self.localTime($0))" } }
  var launched: String? { report?.launched.map { "Started \(Self.localTime($0))" } }
  var failure: String? {
    error.map { error in report.map { "Last known: \($0.state). \(error)" } ?? error }
  }

  private static let plainDate = ISO8601DateFormatter()
  private static let fractionalDate: ISO8601DateFormatter = {
    let formatter = ISO8601DateFormatter()
    formatter.formatOptions.insert(.withFractionalSeconds)
    return formatter
  }()

  private static func localTime(_ raw: String) -> String {
    let parsed = plainDate.date(from: raw) ?? fractionalDate.date(from: raw)
    return parsed?.formatted(date: .abbreviated, time: .shortened) ?? raw
  }
}
