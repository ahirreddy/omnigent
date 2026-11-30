public import SwiftUI

/// A parsed file preview. Sections start at headings or at a group of offscreen blocks.
nonisolated public struct WorkspaceMarkdownPreview: Sendable {
  /// One independently drawn group. Its identifier is also the heading's scroll target.
  nonisolated public struct Group: Identifiable, Sendable {
    /// The group's position.
    public let id: Int
    /// The group's heading, when it starts one.
    public let title: String?
    /// Markdown heading level, or zero for a continuation.
    public let level: Int

    /// Creates a group.
    /// - Parameters:
    ///   - id: The group's position.
    ///   - title: Its heading, if any.
    ///   - level: Its heading level.
    public init(id: Int, title: String? = nil, level: Int = 0) {
      self.id = id
      self.title = title
      self.level = level
    }
  }

  let groups: [Group]
  let headings: [Group]
  let render: @MainActor @Sendable (Group) -> AnyView

  /// Creates the preview from its groups and their native renderer.
  /// - Parameters:
  ///   - groups: Groups in file order.
  ///   - render: Renders a visible group using its current view environment.
  public init(groups: [Group], render: @escaping @MainActor @Sendable (Group) -> AnyView) {
    self.groups = groups
    headings = groups.filter { $0.title != nil }
    self.render = render
  }
}
