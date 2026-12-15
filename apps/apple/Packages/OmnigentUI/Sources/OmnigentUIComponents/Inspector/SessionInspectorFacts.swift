import Foundation
import OmnigentPlatform

/// The ordered facts in the inspector's Session group, including facts arriving after connection.
struct SessionInspectorFact: Identifiable, Equatable {
  enum Face: Equatable {
    case text
    case status(StatusPresentation)
    case harness(String?)
    case dot(ThemeColor)
    case failure
    case sessionID
  }

  let id: String
  let title: String
  let value: String
  var face = Face.text

  static func rows(_ state: ConversationViewState) -> [Self] {
    let header = state.header
    let status = StatusPresentation.turn(header, pending: state.pendingDecisions.count)
    var rows = [
      Self(
        id: "status", title: String(localized: "Status"), value: status.label, face: .status(status)
      )
    ]
    if let settings = header.settings {
      rows += [
        Self(
          id: "harness", title: String(localized: "Harness"),
          value: HarnessAppearance(harness: settings.harness).label,
          face: .harness(settings.harness)),
        Self(id: "model", title: String(localized: "Model"), value: settings.modelLabel),
        Self(
          id: "reasoning", title: String(localized: "Reasoning"),
          value: state.effortTitle ?? reported(settings.reasoningEffort)),
      ]
      if let routing = settings.routingMode {
        rows.append(
          Self(id: "routing", title: String(localized: "Routing"), value: routing.capitalized))
      }
      rows.append(
        Self(
          id: "host", title: String(localized: "Host"), value: connectivity(settings.hostOnline),
          face: .dot(dotColor(settings.hostOnline))))
      rows.append(
        Self(
          id: "runner", title: String(localized: "Runner"),
          value: settings.runnerBound == false ? "Not bound" : connectivity(settings.runnerOnline),
          face: .dot(dotColor(settings.runnerOnline))))
    }
    for id in ["permission", "approval", "collaboration"] {
      if let section = state.section(id) {
        rows.append(
          Self(
            id: id, title: section.title,
            value: id == "collaboration"
              ? section.summary : state.approvalModeTitle ?? section.summary))
      }
    }
    if let failure = header.failureMessage {
      rows.append(
        Self(
          id: "failure", title: String(localized: "Last failure"), value: failure, face: .failure))
    }
    rows.append(
      Self(id: "id", title: String(localized: "Session ID"), value: header.id, face: .sessionID))
    return rows
  }

  private static func reported(_ value: ReportedValue) -> String {
    switch value {
    case .notReported: "Not reported"
    case .harnessDefault: "Harness default"
    case .value(let value): value.capitalized
    }
  }

  // The core can omit the reported connectivity.
  // swiftlint:disable:next discouraged_optional_boolean
  private static func connectivity(_ online: Bool?) -> String {
    switch online {
    case true?: "Online"
    case false?: "Offline"
    case nil: "Unknown"
    }
  }

  // swiftlint:disable:next discouraged_optional_boolean
  private static func dotColor(_ online: Bool?) -> ThemeColor {
    switch online {
    case true?: Theme.running
    case false?: Theme.failure
    case nil: Theme.secondary
    }
  }
}
