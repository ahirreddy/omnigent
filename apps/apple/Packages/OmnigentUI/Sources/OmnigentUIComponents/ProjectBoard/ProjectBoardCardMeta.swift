import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

enum ProjectBoardCardMeta {
  struct Part {
    let systemImage: String?
    let text: String
  }

  /// Wrap between parts while keeping a symbol with the text that follows it.
  static func line(_ card: ProjectBoardCard, board: ProjectBoardPane) -> NSAttributedString {
    let style = board.context.font(.caption1)
    let font = NativeFont.monospacedDigitSystemFont(ofSize: style.pointSize, weight: .regular)
    let attributes: [NSAttributedString.Key: Any] = [
      .font: font, .foregroundColor: NativeColor.secondaryText,
    ]
    let line = NSMutableAttributedString()
    for part in parts(card, in: board.state) {
      if line.length != 0 { line.append(NSAttributedString(string: " · ", attributes: attributes)) }
      var text = part.text.replacingOccurrences(of: " ", with: "\u{00A0}")
      if let symbol = part.systemImage {
        let attachment = NSTextAttachment()
        #if os(macOS)
          attachment.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        #else
          attachment.image = UIImage(systemName: symbol)?.withTintColor(.secondaryLabel)
        #endif
        let side = font.pointSize
        attachment.bounds = CGRect(x: 0, y: (font.capHeight - side) / 2, width: side, height: side)
        line.append(NSAttributedString(attachment: attachment))
        text = "\u{00A0}" + text
      }
      line.append(NSAttributedString(string: text, attributes: attributes))
    }
    return line
  }

  /// Updated, nested agents, environment, repository and branch, as the sidebar's Show choice
  /// asks.
  static func parts(_ card: ProjectBoardCard, in state: ProjectBoardViewState) -> [Part] {
    let details = state.details
    let now = state.now
    var parts: [Part] = []
    if details.contains(.updated) {
      let age = RelativeTime.short(card.session.updatedDate, now: now ?? Date())
      parts.append(.init(systemImage: nil, text: age))
    }
    if card.nestedCount > 0 {
      parts.append(
        .init(systemImage: "square.stack", text: "\(card.nestedCount) nested"))
    }
    if details.contains(.environment), let environment = card.info.environment {
      parts.append(.init(systemImage: "laptopcomputer", text: environment))
    }
    if details.contains(.repo), let repo = card.info.repo {
      parts.append(.init(systemImage: "folder", text: repo))
    }
    if details.contains(.branch), let branch = card.info.branch {
      parts.append(.init(systemImage: "arrow.triangle.branch", text: branch))
    }
    return parts
  }

  static func label(_ card: ProjectBoardCard) -> String {
    var parts = [card.session.title, card.lane.title]
    if card.nestedCount > 0 { parts.append("\(card.nestedCount) nested") }
    if let preview = card.preview, card.session.attention != .working { parts.append(preview) }
    return parts.joined(separator: ", ")
  }

  /// What a card's reply preview is read for: its head as it is now, once a turn ends.
  struct PreviewKey: Hashable {
    let id: String
    let updatedAt: Int64
    let isWorking: Bool

    init(_ card: ProjectBoardCard) {
      id = card.id
      updatedAt = card.session.updatedAt
      isWorking = card.session.attention == .working
    }
  }
}

extension SessionListActions {
  /// Whether any of a row menu's actions is offered.
  var isEmpty: Bool {
    fork == nil && rename == nil && setUnread == nil && moveToProject == nil && stop == nil
      && setArchived == nil && delete == nil && leave == nil
  }
}
