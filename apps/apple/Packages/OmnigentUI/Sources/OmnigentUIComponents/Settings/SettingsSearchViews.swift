import Foundation
public import OmnigentPlatform

#if os(macOS)
  public import AppKit
#else
  public import UIKit
#endif

/// What Settings search needs from the page's owner: the index for what this build, server and
/// account show, and how to reach what the page itself can't (a server's pane).
public struct SettingsSearchConfiguration {
  /// Every result the page can land on.
  public var entries: [SettingsSearchEntry] {
    get { readEntries() }
    set { readEntries = { newValue } }
  }
  private var readEntries: @MainActor () -> [SettingsSearchEntry]
  /// Set to focus the search field (the palette's Search Settings…); the field clears it.
  public var focusRequest: NativeValue<Bool>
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
    entries: @autoclosure @escaping @MainActor () -> [SettingsSearchEntry],
    focusRequest: NativeValue<Bool>,
    loadServerPanes: @escaping @MainActor () async -> Void = {},
    openServerPane: @escaping @MainActor (ServerSettingsPane) -> Void
  ) {
    readEntries = entries
    self.focusRequest = focusRequest
    self.loadServerPanes = loadServerPanes
    self.openServerPane = openServerPane
  }
}

/// A row Settings search scrolls to, once per pick.
public typealias SettingsReveal = SettingsRowRequest

extension NativeViewContext {
  /// Where a search result's row waits to be revealed, for panes pushed below the search
  /// (a server's panes on iPhone and iPad); `nil` where the page reveals rows itself.
  public var settingsRevealRequest: NativeValue<SettingsReveal?>? {
    get { self[SettingsRevealRequestOption.self] }
    set { self[SettingsRevealRequestOption.self] = newValue }
  }

  private enum SettingsRevealRequestOption: NativeContextKey {
    static let defaultValue: NativeValue<SettingsReveal?>? = nil
  }
}

/// A result's two lines: the setting, then where it is (or a shortcut's keys).
public struct SettingsSearchResultRow {
  private let entry: SettingsSearchEntry

  /// Creates the row.
  /// - Parameter entry: The result.
  public init(entry: SettingsSearchEntry) { self.entry = entry }

  /// The row.
  public func makeView(in context: NativeViewContext = .init()) -> NativeView {
    let line = NativeStack(.horizontal, spacing: Theme.Spacing.small)
    line.append(contentLabel(entry.title, font: context.font(.body), lines: 1), share: 1)
    if let keys = entry.keys {
      let size = context.font(.caption1).pointSize
      line.append(
        contentLabel(
          keys, font: .monospacedSystemFont(ofSize: size, weight: .regular),
          color: .secondaryText, lines: 1))
    }
    let detail = contentLabel(
      entry.location, font: context.font(.caption1), color: .secondaryText,
      lines: 1)
    let row = NativeStack(spacing: 1, views: [line, detail])
    let label = [entry.title, entry.location, entry.keys].compactMap { $0 }.joined(separator: ", ")
    #if os(macOS)
      row.setAccessibilityElement(true)
      row.setAccessibilityLabel(label)
    #else
      row.isAccessibilityElement = true
      row.accessibilityLabel = label
    #endif
    return row
  }
}

/// Owns one search pick, including a pick that waits for its pane to load.
public final class NativeSettingsReveal {
  private let request: NativeValue<SettingsReveal?>
  private let observer = NativeObservation()
  private var pending: SettingsReveal?
  private var marked: SettingsReveal?
  private var clear: Task<Void, Never>?
  private var lookup: Task<Void, Never>?
  /// Reapply the context when a highlight begins or ends.
  public var changed: (@MainActor () -> Void)?

  /// Tracks this pane's search request.
  public init(request: NativeValue<SettingsReveal?>) {
    self.request = request
    observer.bind {
      request.value
    } update: { [weak self] next in
      guard let self, pending != next else { return }
      changed?()
    }
  }

  /// Pass the updated context to the mounted rows, including newly loaded controls.
  public func update(_ context: inout NativeViewContext) {
    let next = request.value
    if pending != next {
      pending = next
      lookup?.cancel()
      if next != nil {
        marked = nil
        clear?.cancel()
      }
    }
    context.requestedSettingsRow = next
    context.markedSettingsRow = marked
    context.settingsRevealRequest = request
    context.foundSettingsRow = NativeValue(
      get: { [weak self] in self?.marked },
      set: { [weak self] pick in
        guard let pick else { return }
        self?.found(pick)
      })
  }

  private func found(_ pick: SettingsReveal) {
    guard request.value == pick else { return }
    marked = pick
    request.value = nil
    changed?()
    clear?.cancel()
    clear = Task { [weak self] in
      try? await Task.sleep(for: .seconds(1.3))
      guard !Task.isCancelled, let self, marked == pick else { return }
      marked = nil
      changed?()
    }
  }

  /// Finds plain controls after layout. AppKit form rows can also report matches directly.
  public func reveal(in root: NativeView) {
    guard let pick = request.value else { return }
    lookup?.cancel()
    lookup = Task { [weak self, weak root] in
      guard let self, !Task.isCancelled, request.value == pick, let root,
        let row = find(pick.anchor, in: root)
      else { return }
      #if os(macOS)
        guard let window = unsafe row.window else { return }
        root.layoutSubtreeIfNeeded()
        row.scrollToVisible(row.bounds)
        if let control = row as? NSControl, control.isEnabled {
          window.makeFirstResponder(control)
        }
      #else
        guard row.window != nil else { return }
        root.layoutIfNeeded()
        var ancestor = row.superview
        while let view = ancestor {
          if let scroll = view as? UIScrollView {
            unsafe scroll.scrollRectToVisible(
              row.convert(row.bounds, to: scroll).insetBy(dx: 0, dy: -12),
              animated: !UIAccessibility.isReduceMotionEnabled)
          }
          ancestor = view.superview
        }
        if row is UITextField || row is UITextView { row.becomeFirstResponder() }
        unsafe UIAccessibility.post(notification: .layoutChanged, argument: row)
      #endif
      found(pick)
    }
  }

  private func find(_ anchor: String, in view: NativeView) -> NativeView? {
    guard !view.isHidden else { return nil }
    #if os(macOS)
      if view.accessibilityIdentifier() == anchor { return view }
    #else
      if view.accessibilityIdentifier == anchor { return view }
    #endif
    for child in view.subviews {
      if let row = find(anchor, in: child) { return row }
    }
    return nil
  }
}
