public import SwiftUI

#if os(macOS)
  public import AppKit
#endif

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
  @Entry fileprivate var settingsMarkColor = Color.accentColor.opacity(0.18)
  @Entry fileprivate var foundSettingsRow: Binding<SettingsRowRequest?>?
}

#if os(macOS)
  /// Connects an AppKit control to the enclosing Settings search. The row owns this object.
  @MainActor public final class AppKitSettingsRow {
    private let anchor: String
    private weak var row: NSView?
    private weak var control: NSControl?
    private var request: SettingsRowRequest?
    private var found: Binding<SettingsRowRequest?>?
    private var enabled = true
    private var scheduled: Task<Void, Never>?

    /// The row scrolls into view and its control receives keyboard focus.
    public init(_ anchor: String, row: NSView, control: NSControl) {
      self.anchor = anchor
      self.row = row
      self.control = control
    }

    /// Reveals the control and resolves its highlight against the pane's current theme.
    public func update(in environment: EnvironmentValues) -> NSColor? {
      let next = environment.requestedSettingsRow.flatMap { $0.anchor == anchor ? $0 : nil }
      if request != next {
        scheduled?.cancel()
        scheduled = nil
        request = next
      }
      found = environment.foundSettingsRow
      enabled = environment.isEnabled
      revealIfMounted()
      guard environment.markedSettingsRow?.anchor == anchor else { return nil }
      return NSColor(Color(environment.settingsMarkColor.resolve(in: environment)))
    }

    /// Rechecks a request received before AppKit attached the control to its window.
    public func revealIfMounted() {
      guard let request, scheduled == nil, let row, let control, unsafe control.window != nil else {
        return
      }
      scheduled = Task { @MainActor [weak self, weak row, weak control] in
        guard let self, !Task.isCancelled, self.request == request else { return }
        guard let row, let control, let window = unsafe control.window else {
          scheduled = nil
          return
        }
        row.scrollToVisible(row.bounds)
        if enabled && control.isEnabled { window.makeFirstResponder(control) }
        found?.wrappedValue = request
      }
    }
  }
#endif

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
  private var markColor: (@MainActor @Sendable (EnvironmentValues) -> Color)?

  /// Uses the pane's pending selection and highlight style for its searchable rows.
  public init(request: Binding<SettingsRowRequest?>, markStyle: AnyShapeStyle) {
    _request = request
    self.markStyle = markStyle
  }

  /// Uses the same theme color for native and SwiftUI search results.
  public init<Style: ShapeStyle & Sendable>(request: Binding<SettingsRowRequest?>, markColor: Style)
  where Style.Resolved == Color {
    self.init(request: request, markStyle: AnyShapeStyle(markColor))
    self.markColor = { markColor.resolve(in: $0) }
  }

  /// Reveals the selected row when the pane presents it.
  public func body(content: Content) -> some View {
    ScrollViewReader { proxy in
      content
        .environment(\.requestedSettingsRow, request)
        .environment(\.markedSettingsRow, marked)
        .environment(\.settingsMarkStyle, markStyle)
        .transformEnvironment(\.self) { values in
          if let markColor { values.settingsMarkColor = markColor(values) }
        }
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
