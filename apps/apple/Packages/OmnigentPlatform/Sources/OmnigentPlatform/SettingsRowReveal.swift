import Foundation

#if os(macOS)
  public import AppKit
#else
  public import UIKit
#endif

/// One selection in Settings search. Picking the same result again issues a new request.
public struct SettingsRowRequest: Equatable, Sendable {
  /// Identifier shared by the search index and its destination control.
  public let anchor: String
  private let id = UUID()

  /// Creates a fresh request for the indexed control.
  public init(anchor: String) { self.anchor = anchor }
}

/// Cross-platform Settings search highlight and scroll-reveal coordinator for a settings row.
@MainActor public final class NativeSettingsRowReveal {
  private let anchor: String
  private weak var row: NativeView?
  private weak var control: NativeControl?
  private let reveal: (NativeView) -> Void
  #if os(macOS)
    private let appKit: AppKitSettingsRow
  #endif

  /// Coordinates search highlight and focus reveal for `row` and its `control`.
  public init(
    _ anchor: String, row: NativeView, control: NativeControl,
    reveal: @escaping (NativeView) -> Void = { _ in }
  ) {
    self.anchor = anchor
    self.row = row
    self.control = control
    self.reveal = reveal
    #if os(macOS)
      appKit = AppKitSettingsRow(anchor, row: row, control: control)
    #endif
  }

  /// Returns the row highlight fill color and schedules reveal if `context` targets this row.
  public func update(in context: NativeViewContext) -> NativeColor? {
    #if os(macOS)
      return appKit.update(in: context)
    #else
      if let request = context.requestedSettingsRow, request.anchor == anchor {
        Task { @MainActor [weak self] in
          guard let self, let row, row.isAttachedToWindow else { return }
          self.reveal(row)
          context.foundSettingsRow?.value = request
          unsafe UIAccessibility.post(notification: .layoutChanged, argument: self.control)
        }
      }
      return context.markedSettingsRow?.anchor == anchor ? context.settingsMarkColor : nil
    #endif
  }

  /// Retries a pending reveal once the row attaches to a window.
  public func revealIfMounted() {
    #if os(macOS)
      appKit.revealIfMounted()
    #endif
  }
}

#if os(macOS)
  /// Connects an AppKit control to the enclosing Settings search. The row owns this object.
  @MainActor public final class AppKitSettingsRow {
    private let anchor: String
    private weak var row: NSView?
    private weak var control: NSControl?
    private var request: SettingsRowRequest?
    private var found: NativeValue<SettingsRowRequest?>?
    private var enabled = true
    private var scheduled: Task<Void, Never>?

    /// The row scrolls into view and its control receives keyboard focus.
    public init(_ anchor: String, row: NSView, control: NSControl) {
      self.anchor = anchor
      self.row = row
      self.control = control
    }

    /// Applies a request from the owning native settings controller.
    public func update(in context: NativeViewContext) -> NSColor? {
      let next = context.requestedSettingsRow.flatMap { $0.anchor == anchor ? $0 : nil }
      if request != next {
        scheduled?.cancel()
        scheduled = nil
        request = next
      }
      found = context.foundSettingsRow
      enabled = context.isEnabled
      revealIfMounted()
      guard context.markedSettingsRow?.anchor == anchor else { return nil }
      return context.settingsMarkColor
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
        found?.value = request
      }
    }
  }
#endif
