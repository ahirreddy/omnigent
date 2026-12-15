import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

struct SidebarBarAction {
  struct Choice {
    let id: String?
    let title: String
    let run: () -> Void
  }

  let id: String
  let title: String
  var symbol: String?
  var enabled = true
  var hint: String?
  var choices: [Choice] = []
  var run: (() -> Void)?
}

struct SidebarNativeBar {
  enum Kind: String {
    case bulk = "bulk-action-bar"
    case undo = "undo-banner"
    case offline = "sidebar-offline"
    case refreshing = "sidebar-refreshing"
    case error = "session-list-error"

    var symbol: String? {
      switch self {
      case .offline: "wifi.slash"
      case .error: "exclamationmark.triangle.fill"
      default: nil
      }
    }
  }

  let kind: Kind
  let message: String
  let note: String?
  let controls: [SidebarBarAction]

  init(_ kind: Kind, message: String, note: String? = nil, controls: [SidebarBarAction] = []) {
    self.kind = kind
    self.message = message
    self.note = note
    self.controls = controls
  }

  init(_ kind: Kind, message: String, retry: (@MainActor () -> Void)?) {
    let identifier = kind == .offline ? "sidebar-offline-retry" : "session-list-retry"
    let controls = retry.map { action in
      [SidebarBarAction(id: identifier, title: String(localized: "Retry"), run: action)]
    }
    self.init(kind, message: message, controls: controls ?? [])
  }

  func makeView(in context: NativeViewContext = .init()) -> SidebarBarView {
    let view = SidebarBarView(frame: .zero)
    view.show(self, in: context)
    return view
  }
}

/// Keeps the buttons and their keyboard equivalents mounted as the selection changes.
final class SidebarBarView: NativeLayoutView {
  private let face = SidebarBarFace(frame: .zero)
  private var backdrop: ThemeBackdrop?
  private var inset: CGFloat = 0
  private var padding = ContentInsets.zero
  #if os(iOS)
    private var undo: (() -> Void)?
    private let shortcut = UIKeyCommand(
      input: "z", modifierFlags: .command,
      action: #selector(UIViewController.undoSidebarAction(_:)))
    private weak var registeredController: UIViewController?
  #endif

  func show(_ bar: SidebarNativeBar, in context: NativeViewContext) {
    let floating = bar.kind == .bulk || bar.kind == .undo
    inset = floating ? Theme.Spacing.small : 0
    padding = ContentInsets(
      horizontal: Theme.Spacing.medium,
      vertical: floating ? Theme.Spacing.small : Theme.Spacing.medium)
    let style: ThemeBackdrop.Style = floating ? .glass() : .bar
    let radius = floating ? Theme.Radius.medium : 0
    if let backdrop {
      backdrop.configure(style, in: context, radius: radius)
    } else {
      let background = ThemeBackdrop(style, in: context, radius: radius)
      backdrop = background
      addSubview(background)
      addSubview(face)
    }
    face.show(bar, environment: context)
    #if os(iOS)
      undo = context.isEnabled ? bar.controls.first(where: { $0.id == "undo-action" })?.run : nil
      syncShortcut()
    #endif
    invalidateMeasurement()
  }

  override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    let width = limit.width.map { max(0, $0 - 2 * inset - padding.horizontal) }
    let content = face.size(width: width)
    return CGSize(
      width: limit.width ?? content.width + padding.horizontal + 2 * inset,
      height: content.height + padding.vertical + 2 * inset)
  }

  override func arrange(in rect: CGRect) {
    let frame = ContentInsets(inset).inset(rect, rtl: false)
    backdrop?.place(in: frame)
    face.place(in: padding.inset(frame, rtl: false))
  }

  #if os(iOS)
    override func didMoveToWindow() {
      super.didMoveToWindow()
      syncShortcut()
    }

    private func syncShortcut() {
      let next = undo == nil ? nil : window?.rootViewController
      guard next !== registeredController else { return }
      registeredController?.removeKeyCommand(shortcut)
      next?.addKeyCommand(shortcut)
      registeredController = next
    }

    fileprivate func performUndo() -> Bool {
      guard let undo else { return false }
      undo()
      return true
    }
  #endif
}

#if os(iOS)
  extension UIViewController {
    /// ⌘Z is offered to the window only while a banner is attached.
    @objc fileprivate func undoSidebarAction(_ sender: UIKeyCommand) {
      func findBanner(_ view: UIView) -> Bool {
        guard !view.isHidden, view.alpha > 0 else { return false }
        if let banner = view as? SidebarBarView, banner.performUndo() { return true }
        return view.subviews.contains(where: findBanner)
      }
      _ = findBanner(view)
    }
  }
#endif
