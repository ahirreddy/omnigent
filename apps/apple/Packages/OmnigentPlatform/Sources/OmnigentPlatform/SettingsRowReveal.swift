public import SwiftUI

/// One selection in Settings search. Picking the same result again issues a new request.
public struct SettingsRowRequest: Equatable, Sendable {
  /// Identifier shared by the search index and its destination control.
  public let anchor: String
  private let id = UUID()

  /// Creates a fresh request for the indexed control.
  public init(anchor: String) { self.anchor = anchor }
}

extension EnvironmentValues {
  @Entry fileprivate var requestedSettingsRow: SettingsRowRequest?
  @Entry fileprivate var markedSettingsRow: SettingsRowRequest?
  @Entry fileprivate var settingsMarkStyle = AnyShapeStyle(.tint)
  @Entry fileprivate var foundSettingsRow: Binding<SettingsRowRequest?>?
}

/// A row whose own control receives keyboard focus when the user picks its search result.
public struct SearchableSettingsRow: ViewModifier {
  private let anchor: String
  @Environment(\.requestedSettingsRow) private var requested
  @Environment(\.markedSettingsRow) private var marked
  @Environment(\.settingsMarkStyle) private var markStyle
  @Environment(\.foundSettingsRow) private var found
  @Environment(\.isEnabled) private var enabled
  @FocusState private var focused: Bool

  /// Associates the control with the corresponding search entry.
  public init(_ anchor: String) { self.anchor = anchor }

  /// Reports when the row appears and moves focus to its control.
  public func body(content: Content) -> some View {
    content
      .focused($focused)
      .id(anchor)
      .listRowBackground(marked?.anchor == anchor ? Rectangle().fill(markStyle) : nil)
      .task(id: requested) {
        guard let requested, requested.anchor == anchor else { return }
        found?.wrappedValue = requested
        if enabled { focused = true }
      }
  }
}

/// Scrolls a search result into view and starts its highlight once its control has appeared.
public struct SettingsRowScroller: ViewModifier {
  @Binding private var request: SettingsRowRequest?
  @State private var marked: SettingsRowRequest?
  private let markStyle: AnyShapeStyle

  /// Uses the pane's pending selection and highlight style for its searchable rows.
  public init(request: Binding<SettingsRowRequest?>, markStyle: AnyShapeStyle) {
    _request = request
    self.markStyle = markStyle
  }

  /// Reveals the selected row when the pane presents it.
  public func body(content: Content) -> some View {
    ScrollViewReader { proxy in
      content
        .environment(\.requestedSettingsRow, request)
        .environment(\.markedSettingsRow, marked)
        .environment(\.settingsMarkStyle, markStyle)
        .environment(\.foundSettingsRow, $marked)
        .onChange(of: marked) { _, found in
          guard let found, request == found else { return }
          withAnimation { proxy.scrollTo(found.anchor, anchor: .center) }
          request = nil
        }
        .task(id: request) {
          guard let request else { return }
          // Bring a lazily created row on screen. A pane can also mount it after a server read.
          await Task.yield()
          guard !Task.isCancelled else { return }
          proxy.scrollTo(request.anchor, anchor: .center)
        }
        .task(id: marked) {
          guard marked != nil else { return }
          do { try await Task.sleep(for: .seconds(2)) } catch { return }
          withAnimation { marked = nil }
        }
    }
  }
}
