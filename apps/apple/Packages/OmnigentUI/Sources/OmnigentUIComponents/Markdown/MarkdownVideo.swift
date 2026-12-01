import Foundation
import OmnigentWorkspaceUI
import SwiftUI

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
struct MarkdownVideoRow: View {
  let videos: [MarkdownVideoLink]
  @Environment(\.workspaceFileLinks) private var links

  var body: some View {
    let playable = Self.playable(videos, with: links)
    if !playable.isEmpty {
      ScrollView(.horizontal) {
        LazyHStack(alignment: .top, spacing: Theme.Spacing.medium) {
          ForEach(playable, id: \.source) { video in
            player(video)
              .containerRelativeFrame(.horizontal) { width, _ in min(width, 320) }
          }
        }
      }
      .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
      .accessibilityIdentifier("markdown.videos")
    }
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

  @ViewBuilder private func player(_ video: MarkdownVideoLink) -> some View {
    switch video.source {
    case .remote(let url):
      RemoteVideoView(url: url, title: video.title.isEmpty ? "Video recording" : video.title)
    case .workspace(let path):
      if let links, let source = links.videoSource {
        WorkspaceVideoView(
          path: path, source: source, download: links.downloadVideo, compact: true,
          title: video.title
        ) { links.open(WorkspaceFileTarget(path: path)) }
      }
    }
  }
}
