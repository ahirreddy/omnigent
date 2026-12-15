import Foundation
import OmnigentPlatform

extension PullRequestList {
  func activation(for request: PullRequestSummary) -> @MainActor () -> Void {
    let address = request.url
    if let select = actions.select { return { select(address) } }
    let url = URL(string: address)
    return { [open] in if let url { open?(url) } }
  }

  struct Command {
    let title: String
    let symbol: String
    var destructive = false
    let run: @MainActor () -> Void
  }

  func commands(for request: PullRequestSummary) -> [Command] {
    let open = open
    var commands: [Command] = []
    if let url = URL(string: request.url) {
      commands.append(Command(title: "Open in \(providerName)", symbol: "safari") { open?(url) })
      commands.append(
        Command(title: "Copy PR Link", symbol: "link") { Pasteboard.copy(request.url) })
    }
    if let unlink = actions.unlink {
      commands.append(
        Command(title: "Unlink PR", symbol: "minus.circle", destructive: true) {
          unlink(request.url)
        })
    }
    return commands
  }
}

struct LinkedPullRequestBadge: Equatable {
  let text: String
  var symbol: String?
  var color = ThemeColor.secondary
  var help: String?
  var spoken: String?

  static func badges(_ extras: PullRequestRowExtras?, now: Date) -> [Self] {
    guard let extras, !extras.isEmpty else { return [] }
    var values: [Self] = []
    if let size = extras.diffSize {
      values.append(Self(text: size, help: "Added and removed lines"))
    }
    if let count = extras.changedFiles { values.append(Self(text: "\(count) files")) }
    if let date = extras.updatedAt {
      values.append(Self(text: Theme.relativeDate(date, now: now), help: date.formatted()))
    }
    if let offline = extras.offline {
      values.append(Self(text: offline.title, symbol: "moon.zzz", help: offline.hint))
    } else if extras.checksUnavailable {
      values.append(
        Self(text: "Checks unavailable", help: "Checks can’t be read with the signed-in account."))
    }
    if extras.failing > 0 {
      values.append(
        Self(
          text: String(extras.failing), symbol: "xmark.circle.fill", color: .prRed,
          help: "\(extras.failing) failed", spoken: "\(extras.failing) failed"))
    }
    if extras.pending > 0 {
      values.append(
        Self(
          text: String(extras.pending), symbol: "circle.dotted.circle", color: .prAmber,
          help: "\(extras.pending) pending", spoken: "\(extras.pending) pending"))
    }
    return values
  }
}
