import Foundation
import OmnigentPlatform
import OmnigentWorkspaceUI

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

/// Where a recording a message links to plays from (the web's `isVideoFile` and
/// `isRemoteVideoUrl`): a workspace file, or a direct `http(s)` link to a video file.
nonisolated enum MarkdownVideoSource: Hashable, Sendable {
  /// A workspace file, as cited.
  case workspace(String)
  /// A video file on the web.
  case remote(URL)

  /// The names the web plays as video.
  static let extensions: Set<String> = ["mp4", "webm", "mov", "m4v", "ogv"]

  init?(_ destination: String) {
    let address = destination.hasPrefix("//") ? "https:" + destination : destination
    if let url = MarkdownParser.safeURL(address) {
      guard url.scheme?.lowercased() != "mailto", Self.isVideoName(url.path()) else {
        return nil
      }
      self = .remote(url)
      return
    }
    guard let path = WorkspacePaths.linkedPath(destination), Self.isVideoName(path) else {
      return nil
    }
    self = .workspace(path)
  }

  /// Whether a path or URL path names a video, read up to a `?` or `#`.
  static func isVideoName(_ path: String) -> Bool {
    let path = path.prefix { $0 != "?" && $0 != "#" }
    guard let file = path.split(separator: "/", omittingEmptySubsequences: false).last,
      let dot = file.lastIndex(of: "."), dot != file.startIndex
    else { return false }
    return extensions.contains(file[file.index(after: dot)...].lowercased())
  }
}

nonisolated extension MarkdownBlock {
  /// Text-only renderers label images and linked recordings.
  func mediaLabel(namingSource: Bool) -> String {
    switch self {
    case .image(let source, let alt):
      let name = alt.isEmpty && namingSource ? source : alt
      return name.isEmpty ? "[Image]" : "[Image: \(name)]"
    case .videos(let videos):
      return videos.map { "[Video: \($0.title)]" }.joined(separator: " ")
    default: return "[Media]"
    }
  }
}

/// Plays recordings side by side beneath the message that linked them.
struct MarkdownVideoRow {
  let videos: [MarkdownVideoLink]

  func makeView(in context: NativeViewContext) -> NativeView {
    let view = VideoStrip(frame: .zero)
    view.observe(videos, in: context)
    return view
  }

  /// The workspace listing must identify a file. Resolved aliases share its first preview.
  static func playable(_ videos: [MarkdownVideoLink], with links: WorkspaceFileLinks?)
    -> [MarkdownVideoLink]
  {
    var seen: Set<MarkdownVideoSource> = []
    return videos.compactMap { video in
      var source = video.source
      if case .workspace(let cited) = source {
        guard let links, links.videoSource != nil,
          let target = links.target(for: cited, explicit: true), !target.isFolder,
          links.videoPath(cited) != nil
        else { return nil }
        source = .workspace(target.path)
      }
      return seen.insert(source).inserted ? MarkdownVideoLink(source, title: video.title) : nil
    }
  }

}

private final class VideoStrip: NativeSlot {
  private let observation = NativeObservation()
  private var row: VideoPlayers?

  func observe(_ videos: [MarkdownVideoLink], in context: NativeViewContext) {
    identify("markdown.videos")
    let links = context.workspaceFileLinks
    observation.bind {
      MarkdownVideoRow.playable(videos, with: links)
    } update: { [weak self] resolved in
      guard let self else { return }
      let players: [NativeView] = resolved.compactMap { video in
        switch video.source {
        case .remote(let url):
          return RemoteVideoView(
            url: url, title: video.title.isEmpty ? "Video recording" : video.title
          )
          .makeView(in: context)
        case .workspace(let path):
          guard let links, let source = links.videoSource else { return nil }
          return WorkspaceVideoView(
            path: path, source: source, download: links.downloadVideo, compact: true,
            title: video.title
          ) { links.open(WorkspaceFileTarget(path: path)) }.makeView(in: context)
        }
      }
      guard !players.isEmpty else {
        self.row = nil
        self.content = nil
        return
      }
      let row = VideoPlayers(players: players) { [weak self] in self?.bounds.width }
      self.row = row
      self.content = NativeScrollPane(content: row, axis: .horizontal)
    }
  }

  override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    let size = row?.playerSize(for: limit.width) ?? .zero
    return CGSize(width: limit.width ?? size.width, height: size.height)
  }
}

/// The horizontal scroll pane measures its document without a width limit. Each player
/// follows the viewport so a resize preserves playback and the reader's scroll position.
private final class VideoPlayers: NativeLayoutView {
  private let players: [NativeView]
  private let viewport: () -> CGFloat?
  private let spacing = Theme.Spacing.medium

  init(players: [NativeView], viewport: @escaping () -> CGFloat?) {
    self.players = players
    self.viewport = viewport
    super.init(frame: .zero)
    for player in players { addSubview(player) }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  func playerSize(for available: CGFloat?) -> CGSize {
    let width = min(320, max(1, available ?? 320))
    let height = players.map { $0.contentSizeThatFits(width: width).height }.max() ?? 0
    return CGSize(width: width, height: height)
  }

  override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    let size = playerSize(for: viewport())
    return CGSize(
      width: size.width * CGFloat(players.count) + spacing * CGFloat(players.count - 1),
      height: size.height)
  }

  override func arrange(in rect: CGRect) {
    let width = min(320, max(1, viewport() ?? rect.width))
    for (index, player) in players.enumerated() {
      player.place(
        in: CGRect(x: CGFloat(index) * (width + spacing), y: 0, width: width, height: rect.height))
    }
  }
}
