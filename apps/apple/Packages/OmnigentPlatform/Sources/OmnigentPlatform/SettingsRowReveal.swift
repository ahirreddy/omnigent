import Foundation

#if os(macOS)
  public import AppKit
#else
  public import UIKit
#endif

/// One selection in Settings search targeting an indexed row anchor.
public struct SettingsRowRequest: Equatable, Sendable {
  /// Identifier shared by the search index and destination control.
  public let anchor: String
  private let id = UUID()
  /// Creates a fresh request for `anchor`.
  public init(anchor: String) { self.anchor = anchor }
}

/// Cross-platform Settings search highlight and scroll-reveal coordinator.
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
    (self.anchor, self.row, self.control, self.reveal) = (anchor, row, control, reveal)
    #if os(macOS)
      appKit = AppKitSettingsRow(anchor, row: row, control: control)
    #endif
  }
  /// Returns the row highlight fill color and schedules reveal when `context` targets this row.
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
  /// Connects an AppKit settings control to Settings search reveal and focus.
  @MainActor public final class AppKitSettingsRow {
    private let anchor: String
    private weak var row: NSView?
    private weak var control: NSControl?
    private var request: SettingsRowRequest?
    private var found: NativeValue<SettingsRowRequest?>?
    private var enabled = true
    private var scheduled: Task<Void, Never>?
    /// Creates a reveal coordinator for `row` and `control` matching `anchor`.
    public init(_ anchor: String, row: NSView, control: NSControl) {
      (self.anchor, self.row, self.control) = (anchor, row, control)
    }
    /// Applies search reveal state from `context` and returns any active highlight color.
    public func update(in context: NativeViewContext) -> NSColor? {
      let next = context.requestedSettingsRow.flatMap { $0.anchor == anchor ? $0 : nil }
      if request != next {
        scheduled?.cancel()
        scheduled = nil
        request = next
      }
      (found, enabled) = (context.foundSettingsRow, context.isEnabled)
      revealIfMounted()
      return context.markedSettingsRow?.anchor == anchor ? context.settingsMarkColor : nil
    }
    /// Retries a pending reveal once the control attaches to a window.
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

  /// Type-erased AppKit settings section view, updater, and height measurer.
  public struct NativeSettingsContent: Sendable {
    /// Stable identity for rebinding a settings control across presentations.
    public struct ReuseID: Hashable, Sendable {
      fileprivate let name: String
      fileprivate let type: ObjectIdentifier
    }
    /// Optional reuse identifier for rebinding across presentations.
    public let reuseID: ReuseID?
    /// Concrete control type for matching a row in a retained form.
    public let viewType: ObjectIdentifier
    /// Creates the section's control tree once.
    public let makeView: @MainActor @Sendable () -> NSView
    /// Applies updated values and Settings search state to the view.
    public let update: @MainActor @Sendable (NSView, NativeViewContext) -> Void
    /// Measures the view's height for the given content width.
    public let height: @MainActor @Sendable (NSView, CGFloat) -> CGFloat
    /// Builds a settings section from typed create, update, and measure closures.
    public init<Content: NSView>(
      reuseID: String? = nil, makeView: @escaping @MainActor @Sendable () -> Content,
      update: @escaping @MainActor @Sendable (Content, NativeViewContext) -> Void,
      height: @escaping @MainActor @Sendable (Content, CGFloat) -> CGFloat
    ) {
      viewType = ObjectIdentifier(Content.self)
      self.reuseID = reuseID.map { ReuseID(name: $0, type: ObjectIdentifier(Content.self)) }
      self.makeView = makeView
      self.update = { view, environment in
        if let view = view as? Content { update(view, environment) }
      }
      self.height = { view, width in (view as? Content).map { height($0, width) } ?? 0 }
    }
  }
#endif
