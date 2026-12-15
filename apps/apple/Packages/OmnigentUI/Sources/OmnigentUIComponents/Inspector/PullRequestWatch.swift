public import OmnigentPlatform

#if os(macOS)
  public import AppKit
#else
  public import UIKit
#endif

/// Runs one watcher while the owning view is attached, foregrounded and on the active tab.
public final class VisibleActivity: NSObject {
  private var watch: (@MainActor (Bool) async -> Void)?
  private var running: Task<Void, Never>?
  private var wasHidden = false
  private var visible = false
  private var backgrounded = false
  #if os(iOS)
    private weak var scene: UIWindowScene?
  #endif

  public override convenience init() {
    self.init(notifications: .default)
  }

  init(notifications center: NotificationCenter) {
    super.init()
    #if os(macOS)
      backgrounded = NSApplication.shared.isHidden
      center.addObserver(
        self, selector: #selector(hide), name: NSApplication.didHideNotification, object: nil)
      center.addObserver(
        self, selector: #selector(show), name: NSApplication.didUnhideNotification, object: nil)
    #else
      center.addObserver(
        self, selector: #selector(hide), name: UIScene.didEnterBackgroundNotification, object: nil)
      center.addObserver(
        self, selector: #selector(show), name: UIScene.willEnterForegroundNotification, object: nil)
    #endif
  }

  isolated deinit { running?.cancel() }

  /// Reconciles the watcher with the view’s attachment, tab visibility and foreground state.
  public func update(
    _ next: (@MainActor (Bool) async -> Void)?, attached: Bool, in context: NativeViewContext
  ) {
    watch = next
    visible = attached && !context.isTabContentHidden
    #if os(iOS)
      if let windowScene = context.presentationAnchor?.window?.windowScene, scene !== windowScene {
        scene = windowScene
        backgrounded = windowScene.activationState == .background
      }
    #endif
    if !attached && running == nil && !wasHidden { return }
    apply()
  }

  @objc private func hide(_ note: Notification) {
    #if os(iOS)
      guard let scene, note.object as? UIWindowScene === scene else { return }
    #endif
    backgrounded = true
    apply()
  }

  @objc private func show(_ note: Notification) {
    #if os(iOS)
      guard let scene, note.object as? UIWindowScene === scene else { return }
    #endif
    backgrounded = false
    apply()
  }

  private func apply() {
    guard let watch, visible, !backgrounded else {
      wasHidden = watch != nil && (wasHidden || running != nil || backgrounded)
      running?.cancel()
      running = nil
      return
    }
    guard running == nil else { return }
    let resumed = wasHidden
    wasHidden = false
    running = Task {
      guard !Task.isCancelled else { return }
      await watch(resumed)
    }
  }
}
