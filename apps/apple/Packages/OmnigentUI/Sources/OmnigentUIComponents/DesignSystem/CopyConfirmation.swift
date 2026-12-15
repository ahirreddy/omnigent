public import OmnigentPlatform

#if os(macOS)
  public import AppKit
#else
  public import UIKit
#endif

/// Copies text and confirms it, as the web's toasts do ("Link copied"): a short banner, and a
/// haptic on touch. Outside a confirmation host it only copies. It holds no
/// closure, so it stays equal across updates.
public struct CopyAction: Equatable {
  let presenter: CopyConfirmationPresenter?

  /// Copies `text` and shows `confirmation`.
  /// - Parameters:
  ///   - text: What to copy.
  ///   - confirmation: For example "Link copied".
  @MainActor public func callAsFunction(_ text: String, confirmation: String) {
    Pasteboard.copy(text)
    presenter?.confirm?(confirmation)
  }

  /// A file citation may be copied before its location has been verified.
  func filePath(_ text: String) {
    let accepted = Pasteboard.write(text)
    presenter?.confirm?(accepted ? "Copied path" : "Couldn't copy the path")
  }

  /// Equal for the same window's presenter.
  public static func == (lhs: Self, rhs: Self) -> Bool { lhs.presenter === rhs.presenter }
}

/// Shows a window's copy confirmations; the host refreshes ``confirm`` on each update.
@MainActor
final class CopyConfirmationPresenter {
  var confirm: (@MainActor (String) -> Void)?
}

extension NativeViewContext {
  var copyFileCitation: @MainActor (String) -> Void {
    let links = workspaceFileLinks
    let copy = copyWithConfirmation
    return { cited in
      copy.filePath(links?.copyPath(for: cited) ?? WorkspacePaths.citation(cited).path)
    }
  }

  /// Copies with a confirmation; only copies outside a confirmation host.
  public var copyWithConfirmation: CopyAction {
    get { self[CopyWithConfirmationOption.self] }
    set { self[CopyWithConfirmationOption.self] = newValue }
  }

  private enum CopyWithConfirmationOption: NativeContextKey {
    static let defaultValue = CopyAction(presenter: nil)
  }
}

/// One confirmation overlay and presenter per window. Updating the context preserves the timer.
public final class CopyConfirmationHost: NativeLayoutView {
  private let presenter = CopyConfirmationPresenter()
  private let banner = NativeValue<TransientBanner?>.local(nil)
  private let overlay: TransientBannerPresenter
  /// The child context whose copy action displays this host's confirmation banner.
  public private(set) var context: NativeViewContext

  /// Create this before building the workspace and pass its context to the content.
  public init(in context: NativeViewContext) {
    self.context = context
    overlay = TransientBannerPresenter(content: nil, banner: banner, context: context)
    super.init(frame: .zero)
    presenter.confirm = { [weak self] message in
      guard let self else { return }
      let current = TransientBanner(message: message)
      banner.value = current
      overlay.display(current)
      #if os(iOS)
        UINotificationFeedbackGenerator(view: self).notificationOccurred(.success)
      #endif
    }
    update(context)
    addSubview(overlay)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  /// Refreshes the window values and keeps the same copy action.
  public func update(_ context: NativeViewContext) {
    self.context = context
    self.context.copyWithConfirmation = CopyAction(presenter: presenter)
    overlay.context = self.context
  }

  /// The workspace, kept below the transient banner.
  public var content: NativeView? {
    get { overlay.content }
    set { overlay.content = newValue }
  }

  public override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    overlay.preferredSize(in: limit)
  }
}

extension NativeViewContext {
  /// Wraps a fixed root in a window's copy-confirmation host.
  public func copyConfirmations(_ build: (NativeViewContext) -> NativeView) -> NativeView {
    let host = CopyConfirmationHost(in: self)
    host.content = build(host.context)
    return host
  }
}

/// A copy action shared by menus and context menus.
struct ConfirmedCopyButton {
  let title: String
  let systemImage: String
  let text: String
  let confirmation: String

  func entry(in context: NativeViewContext) -> TabMenuEntry {
    .action(
      .init(title: title, symbol: systemImage) { [copy = context.copyWithConfirmation] in
        copy(text, confirmation: confirmation)
      })
  }
}

/// A local confirmation restores the previous title and symbol after the last click.
struct CopyButton {
  let text: String
  var label = "Copy"
  var showsLabel = false
  var confirmationDuration: Duration = .seconds(2)

  func makeView(in context: NativeViewContext) -> ContentAction {
    let button = ContentAction(
      label, symbol: "doc.on.doc", iconOnly: !showsLabel, in: context
    ) {}
    let copy = context.copyWithConfirmation
    var restore: Task<Void, Never>?
    button.invoke = { [weak button] in
      guard let button else { return }
      copy(text, confirmation: "Copied")
      show(true, on: button)
      restore?.cancel()
      restore = Task { [weak button] in
        do { try await Task.sleep(for: Theme.Timing.pause(confirmationDuration)) } catch { return }
        if let button { show(false, on: button) }
      }
    }
    return button
  }

  private func show(_ copied: Bool, on button: ContentAction) {
    let title = copied ? "Copied" : label
    let symbol = copied ? "checkmark" : "doc.on.doc"
    #if os(macOS)
      button.setAccessibilityLabel(title)
      if showsLabel { button.title = title } else { button.toolTip = title }
      button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
    #else
      button.accessibilityLabel = title
      if showsLabel { button.configuration?.title = title }
      button.configuration?.image = UIImage(systemName: symbol)
    #endif
    (button.contentParent as? NativeLayoutView)?.invalidateMeasurement()
  }
}
