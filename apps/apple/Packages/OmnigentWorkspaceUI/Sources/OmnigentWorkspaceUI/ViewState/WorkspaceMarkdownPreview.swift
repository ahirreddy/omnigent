public import OmnigentPlatform

#if os(macOS)
  public import AppKit
#else
  public import UIKit
#endif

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
  /// Renders one visible group.
  public let render: @MainActor @Sendable (Group, NativeViewContext) -> NativeView

  /// Creates the preview from its groups and their native renderer.
  /// - Parameters:
  ///   - groups: Groups in file order.
  ///   - render: Renders a visible group using its current view environment.
  public init(
    groups: [Group], render: @escaping @MainActor @Sendable (Group, NativeViewContext) -> NativeView
  ) {
    self.groups = groups
    headings = groups.filter { $0.title != nil }
    self.render = render
  }
}

/// Renders Markdown for the file viewer's preview with the host's Markdown view. Renderers with
/// the same `id` are equal, so the environment does not invalidate on every update.
public struct WorkspaceMarkdownRenderer: Equatable {
  let id: String
  let preparePreview: (@Sendable (String) async -> WorkspaceMarkdownPreview?)?
  /// Renders the formatted text with Find matches highlighted.
  public let renderMatches: (@MainActor (String, String, NativeViewContext) -> NativeView)?
  /// Renders the Markdown source.
  public let render: @MainActor (String, NativeViewContext) -> NativeView

  /// A renderer.
  /// - Parameters:
  ///   - id: Names the renderer; equal ids are the same renderer.
  ///   - preparePreview: Prepares large previews off the UI thread, in independently drawn groups.
  ///   - renderMatches: Renders Markdown with every visible occurrence of a Find query marked.
  ///   - render: Renders Markdown text.
  public init(
    id: String, preparePreview: (@Sendable (String) async -> WorkspaceMarkdownPreview?)? = nil,
    renderMatches: (@MainActor (String, String, NativeViewContext) -> NativeView)? = nil,
    render: @escaping @MainActor (String, NativeViewContext) -> NativeView
  ) {
    self.preparePreview = preparePreview
    self.renderMatches = renderMatches
    self.id = id
    self.render = render
  }

  /// Renderers with the same id are equal.
  public static func == (lhs: Self, rhs: Self) -> Bool { lhs.id == rhs.id }
}

private enum MarkdownRendererKey: NativeContextKey {
  static var defaultValue: WorkspaceMarkdownRenderer? { nil }
}

extension NativeViewContext {
  /// Optional native renderer for Markdown blocks and file previews.
  public var workspaceMarkdownRenderer: WorkspaceMarkdownRenderer? {
    get { self[MarkdownRendererKey.self] }
    set { self[MarkdownRendererKey.self] = newValue }
  }
}
