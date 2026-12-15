public import OmnigentPlatform

#if os(macOS)
  public import AppKit
#else
  public import UIKit
#endif

/// A workspace video as the web's `VideoPlayer` card shows it: its name and Download, then Play
/// recording, which streams the file into the system player; a recording with a chapters file
/// lists its chapters beside the player (below it when narrow), each seeking to its start.
public struct WorkspaceVideoView: WorkspaceScreen {
  let path: String
  let name: String?
  let source: any WorkspaceDataSource
  let download: ((String) -> Void)?
  let compact: Bool
  let openFile: (() -> Void)?

  /// What a video that would not play says, as on the web.
  static let failureMessage =
    "This video couldn't be played. Download the file to open it in another app."
  /// Wider than this and the chapters sit beside the player.
  static let wideWidth: CGFloat = 640
  /// The chat card's stage: 16:10 at its 320-point width, as on the web.
  static let compactStageHeight: CGFloat = 200

  /// A player card.
  /// - Parameters:
  ///   - path: The environment-relative video.
  ///   - source: Reads it.
  ///   - download: Saves a file where the person picks; `nil` hides Download.
  ///   - compact: The small card the chat embeds.
  ///   - title: The card's name, as a chat link labels it; `nil` names the file.
  ///   - openFile: Opens the video in the file viewer, from its name; `nil` keeps the name plain.
  public init(
    path: String, source: any WorkspaceDataSource, download: ((String) -> Void)?,
    compact: Bool = false, title: String? = nil, openFile: (() -> Void)? = nil
  ) {
    self.path = path
    name = title.flatMap { $0.isEmpty ? nil : $0 }
    self.source = source
    self.download = download
    self.compact = compact
    self.openFile = openFile
  }

  /// Creates the native workspace video player.
  public func makeView() -> NativeView {
    let card = VideoCard(frame: .zero)
    update(card)
    return card
  }

  /// Updates an existing workspace video player in place.
  public func update(_ view: NativeView, context: NativeViewContext?) {
    guard let card = view as? VideoCard else { return }
    card.bind(context) { [weak card] in card?.show(.workspace(self)) }
  }
}

nonisolated enum WorkspaceVideoTime {
  /// `m:ss`, the whole seconds of `seconds`.
  static func clock(_ seconds: Double) -> String {
    let whole = seconds.isFinite ? max(0, Int(seconds.rounded(.down))) : 0
    let remainder = whole % 60
    return "\(whole / 60):\(remainder < 10 ? "0" : "")\(remainder)"
  }
}
