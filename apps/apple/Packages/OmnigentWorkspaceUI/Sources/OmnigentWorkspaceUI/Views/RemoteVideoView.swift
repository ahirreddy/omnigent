public import OmnigentPlatform

#if os(macOS)
  public import AppKit
#else
  public import UIKit
#endif

/// A direct link to a video file on the web as the web's compact `VideoPlayer` shows it: its
/// title and Open in Browser, then Play video. Nothing is fetched before Play; a video that
/// won't play offers the browser instead.
public struct RemoteVideoView: WorkspaceScreen {
  let url: URL
  let title: String

  /// What a remote video that would not play says.
  static let failureMessage = "This video couldn't be played here."

  /// A player card.
  /// - Parameters:
  ///   - url: The video file.
  ///   - title: The link's text.
  public init(url: URL, title: String) {
    self.url = url
    self.title = title
  }

  /// Creates the native remote video player.
  public func makeView() -> NativeView {
    let card = VideoCard(frame: .zero)
    update(card)
    return card
  }

  /// Updates an existing remote video player in place.
  public func update(_ view: NativeView, context: NativeViewContext?) {
    guard let card = view as? VideoCard else { return }
    card.bind(context) { [weak card] in card?.show(.remote(self)) }
  }
}
