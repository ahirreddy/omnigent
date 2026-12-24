#if DEBUG
  import Foundation
  import MetricKit
  import OSLog

  final class MetricKitLog: NSObject, MXMetricManagerSubscriber {
    private static let logger = Logger(subsystem: FrameMonitor.subsystem, category: "metrickit")

    func didReceive(_ payloads: [MXMetricPayload]) {
      for payload in payloads { Self.log("metrics", payload.jsonRepresentation()) }
    }

    func didReceive(_ payloads: [MXDiagnosticPayload]) {
      for payload in payloads { Self.log("diagnostics", payload.jsonRepresentation()) }
    }

    private static func log(_ kind: String, _ json: Data) {
      guard let line = logLine(kind, json) else {
        logger.error("\(kind, privacy: .public): a payload that is not UTF-8 JSON")
        return
      }
      logger.notice("\(line, privacy: .public)")
    }

    static func logLine(_ kind: String, _ json: Data) -> String? {
      String(bytes: json, encoding: .utf8).map { "\(kind) \($0)" }
    }
  }
#endif
