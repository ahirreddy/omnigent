import Foundation
import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

extension ConversationToolbar {
  /// The others viewing the session, from its presence section.
  static func otherViewers(_ state: ConversationViewState) -> [SectionReading.Viewer] {
    guard let presence = state.section("presence") else { return [] }
    return PresenceAvatars.others(SectionReading.viewers(presence), selfName: state.viewerName)
  }
}

extension TitlebarTrailingItems {
  /// The presence avatars' width, in button widths: one for an avatar, two for more.
  static func presence(_ state: ConversationViewState, isRegular: Bool) -> Int {
    guard isRegular else { return 0 }
    return min(ConversationToolbar.otherViewers(state).count, 2)
  }
}

/// Who else is viewing the session, in the toolbar (the web's `PresenceAvatars`): up to three
/// avatars, idle ones dimmed, then "+N"; each names the viewer on hover. The viewer's own
/// presence is left out, and nothing shows while no one else is here.
struct PresenceAvatars {
  let viewers: [SectionReading.Viewer]

  /// The most avatars shown before "+N".
  static let limit = 3

  /// The viewers to show: everyone but `selfName`.
  static func others(_ viewers: [SectionReading.Viewer], selfName: String?) -> [SectionReading
    .Viewer]
  {
    viewers.filter { $0.name != selfName }
  }

  func makeView(in context: NativeViewContext) -> NativeView {
    let line = NativeStack(.horizontal, spacing: Theme.Spacing.extraSmall, alignment: .center)
    for viewer in viewers.prefix(Self.limit) {
      let avatar = AuthorAvatar(
        name: viewer.name, initials: viewer.initials, size: 22, isIdle: viewer.isIdle
      )
      .makeView(in: context)
      avatar.explain(viewer.isIdle ? "\(viewer.name) (idle)" : viewer.name)
      line.append(avatar)
    }
    let overflow = viewers.dropFirst(Self.limit)
    if !overflow.isEmpty {
      let count = contentLabel(
        "+\(overflow.count)", font: context.font(.caption2, weight: .semibold),
        color: .secondaryText, lines: 1)
      count.explain(overflow.map(\.name).joined(separator: ", "))
      line.append(count)
    }
    line.describeContent("Also viewing: \(viewers.map(\.name).joined(separator: ", "))")
    line.isHidden = viewers.isEmpty
    return line.named("header-presence")
  }
}
