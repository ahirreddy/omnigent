import Foundation
import OSLog

/// URLSession's completed task duration includes setup, retries and the response body.
enum SlowHTTPRead {
  enum Route: String {
    case sessionList = "session-list"
    case sidebar
    case sessionMetadata = "session-metadata"
    case sessionHistory = "session-history"
    case other
  }

  enum Outcome: String {
    case response
    case httpError = "http-error"
    case failed
    case cancelled
  }

  static func record(_ task: URLSessionTask, metrics: URLSessionTaskMetrics) {
    let duration = metrics.taskInterval.duration
    guard duration >= 0.25, let request = task.originalRequest, request.httpMethod == "GET",
      let url = request.url, url.scheme == "http" || url.scheme == "https"
    else { return }

    let route = route(for: url)
    let outcome = outcome(
      status: (task.response as? HTTPURLResponse)?.statusCode, error: task.error)
    let transaction = metrics.transactionMetrics.last
    let headers = milliseconds(
      from: transaction?.requestEndDate, to: transaction?.responseStartDate)
    let response = milliseconds(
      from: transaction?.responseStartDate, to: transaction?.responseEndDate)
    servicesLogger.notice(
      """
      Slow HTTP read route=\(route.rawValue, privacy: .public) outcome=\(outcome.rawValue, privacy: .public) \
      total_ms=\(Int(duration * 1_000)) last_header_wait_ms=\(headers) last_response_ms=\(response)
      """
    )
  }

  /// Foundation may omit a phase for a cached, interrupted or otherwise unmeasured transaction.
  static func milliseconds(from start: Date?, to end: Date?) -> Int {
    guard let start, let end, end >= start else { return -1 }
    return Int(end.timeIntervalSince(start) * 1_000)
  }

  static func route(for url: URL) -> Route {
    // Match from the end so hosted mounts and direct connections use the same labels.
    var segments = url.path(percentEncoded: true).split(
      separator: "/", omittingEmptySubsequences: false
    )
    .reversed().makeIterator()
    switch (segments.next(), segments.next(), segments.next()) {
    case ("sidebar", "v1", _), ("projects", "sessions", "v1"), ("order", "projects", "v1"):
      return .sidebar
    case ("sessions", "v1", _):
      let keys = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
      if keys.contains(where: { $0.name == "project" || $0.name == "pinned" }) { return .sidebar }
      return keys.contains(where: { $0.name == "search_query" }) ? .other : .sessionList
    case ("items", let id?, "sessions") where !id.isEmpty && segments.next() == "v1":
      return .sessionHistory
    case (let id?, "sessions", "v1") where !id.isEmpty:
      let keys = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
      return keys.contains(where: { $0.name == "include_items" }) ? .sessionMetadata : .other
    default:
      return .other
    }
  }

  static func outcome(status: Int?, error: (any Error)?) -> Outcome {
    if let error {
      return (error as? URLError)?.code == .cancelled ? .cancelled : .failed
    }
    guard let status else { return .failed }
    return status >= 400 ? .httpError : .response
  }
}
