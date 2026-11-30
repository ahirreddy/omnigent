public import OmnigentPlatform
public import SwiftUI

/// What Settings search needs from the page's owner: the index for what this build, server and
/// account show, and how to reach what the page itself can't (a server's pane).
public struct SettingsSearchConfiguration {
  /// Every result the page can land on.
  public var entries: [SettingsSearchEntry]
  /// Set to focus the search field (the palette's Search Settings…); the field clears it.
  public var focusRequest: Binding<Bool>
  /// Reads the selected server's settings permissions when a search starts.
  public var loadServerPanes: @MainActor () async -> Void
  /// Shows a pane of the server's settings.
  public var openServerPane: @MainActor (ServerSettingsPane) -> Void

  /// Creates the configuration.
  /// - Parameters:
  ///   - entries: The index.
  ///   - focusRequest: Focuses the field while set.
  ///   - loadServerPanes: Refreshes the selected server's results.
  ///   - openServerPane: Shows a server pane.
  public init(
    entries: [SettingsSearchEntry], focusRequest: Binding<Bool>,
    loadServerPanes: @escaping @MainActor () async -> Void = {},
    openServerPane: @escaping @MainActor (ServerSettingsPane) -> Void
  ) {
    self.entries = entries
    self.focusRequest = focusRequest
    self.loadServerPanes = loadServerPanes
    self.openServerPane = openServerPane
  }
}

/// A row Settings search scrolls to, once per pick.
public typealias SettingsReveal = SettingsRowRequest

extension EnvironmentValues {
  /// Where a search result's row waits to be revealed, for panes pushed below the search
  /// (a server's panes on iPhone and iPad); `nil` where the page reveals rows itself.
  @Entry public var settingsRevealRequest: Binding<SettingsReveal?>?
}

extension View {
  /// Scrolls to this Settings control, gives it focus when supported, and briefly marks its row.
  /// - Parameter anchor: The row's identifier in ``SettingsSearchIndex``.
  /// - Returns: The row.
  public func settingsSearchAnchor(_ anchor: String) -> some View {
    modifier(SearchableSettingsRow(anchor))
  }

  /// Scrolls to and marks a revealed row inside this content, then clears the request so the
  /// pane's next appearance stays where the user left it.
  /// - Parameter reveal: The row to reveal.
  /// - Returns: The content.
  public func revealsSettingsRows(_ reveal: Binding<SettingsReveal?>) -> some View {
    modifier(
      SettingsRowScroller(request: reveal, markStyle: AnyShapeStyle(Theme.accent.opacity(0.18))))
  }
}

/// Reveals a search result's row in a pane pushed below the search, where one asks for it.
struct PushedPaneReveal: ViewModifier {
  @Environment(\.settingsRevealRequest) private var request

  func body(content: Content) -> some View {
    if let request {
      content.revealsSettingsRows(request)
    } else {
      content
    }
  }
}

/// A result's two lines: the setting, then where it is (or a shortcut's keys).
public struct SettingsSearchResultRow: View {
  private let entry: SettingsSearchEntry

  /// Creates the row.
  /// - Parameter entry: The result.
  public init(entry: SettingsSearchEntry) { self.entry = entry }

  /// The row.
  public var body: some View {
    VStack(alignment: .leading, spacing: 1) {
      HStack(spacing: Theme.Spacing.small) {
        Text(entry.title).lineLimit(1)
        if let keys = entry.keys {
          Spacer(minLength: 0)
          Text(keys).font(.caption.monospaced()).foregroundStyle(.secondary).lineLimit(1)
        }
      }
      Text(entry.location)
        .font(.caption)
        .foregroundStyle(.secondary)
        .lineLimit(1)
    }
    .accessibilityElement(children: .combine)
  }
}
