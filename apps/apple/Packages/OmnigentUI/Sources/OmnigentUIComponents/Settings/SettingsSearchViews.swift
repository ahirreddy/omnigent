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

#if os(macOS)
  import AppKit

  /// The Settings sidebar's search field: the system search field, which clears on Escape.
  /// Return picks the first result.
  struct SettingsSearchField: NSViewRepresentable {
    @Binding var text: String
    /// Takes the keyboard each time this changes.
    let focusToken: Int
    let submit: @MainActor () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSSearchField {
      let field = NSSearchField()
      field.placeholderString = "Search Settings"
      field.sendsSearchStringImmediately = true
      field.delegate = context.coordinator
      field.setAccessibilityIdentifier("settings-search")
      context.coordinator.focusToken = focusToken
      return field
    }

    func updateNSView(_ field: NSSearchField, context: Context) {
      context.coordinator.parent = self
      if field.stringValue != text { field.stringValue = text }
      guard context.coordinator.focusToken != focusToken else { return }
      context.coordinator.focusToken = focusToken
      // After this update, so SwiftUI's own focus bookkeeping doesn't take the keyboard back.
      RunLoop.main.perform {
        // AppKit declares `window` unowned(unsafe); it is read while the field is in it.
        unsafe field.window?.makeFirstResponder(field)
      }
    }

    final class Coordinator: NSObject, NSSearchFieldDelegate {
      var parent: SettingsSearchField
      /// The focus request already met.
      var focusToken = 0

      init(_ parent: SettingsSearchField) { self.parent = parent }

      func controlTextDidChange(_ notification: Notification) {
        guard let field = notification.object as? NSSearchField else { return }
        parent.text = field.stringValue
      }

      func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector)
        -> Bool
      {
        switch selector {
        case #selector(NSResponder.insertNewline(_:)):
          parent.submit()
          return true
        case #selector(NSResponder.cancelOperation(_:)) where !parent.text.isEmpty:
          // Escape clears the query; with none, it goes on to leave Settings.
          (control as? NSSearchField)?.stringValue = ""
          parent.text = ""
          return true
        default:
          return false
        }
      }
    }
  }
#endif
