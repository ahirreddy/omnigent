public import OmnigentPlatform

#if os(macOS)
  public import AppKit
#else
  public import UIKit
#endif

/// A workspace presentation creates a platform view once and updates it in place.
@MainActor
public protocol WorkspaceScreen {
  /// Creates and configures the content.
  func makeView() -> NativeView
  /// Creates the native content with the supplied appearance, renderers and actions.
  func makeView(in context: NativeViewContext) -> NativeView
  /// Supplies a new model and any appearance overrides from the containing panel.
  func update(_ view: NativeView, context: NativeViewContext?)
}

extension WorkspaceScreen {
  /// Creates a view with the caller's rendering options and actions.
  public func makeView(in context: NativeViewContext) -> NativeView {
    let view = makeView()
    update(view, context: context)
    return view
  }

  /// Updates the current view using explicit appearance and presentation values.
  public func update(_ view: NativeView, in context: NativeViewContext) {
    update(view, context: context)
  }

  /// Reuses a platform view with its current window and system appearance.
  public func update(_ view: NativeView) { update(view, context: nil) }
}

/// Retains a single native control hierarchy and follows the models its controls read.
@MainActor
public class WorkspaceSurface: NativeLayoutView {
  private var render: (() -> Void)?
  private let observation = NativeObservation()
  private var supplied: NativeViewContext?
  private(set) var context = NativeViewContext()
  var rtl: Bool { context.isRightToLeft }

  public override init(frame: CGRect) {
    super.init(frame: frame)
    #if os(iOS)
      registerForTraitChanges([
        UITraitUserInterfaceStyle.self, UITraitDisplayScale.self, UITraitLayoutDirection.self,
        UITraitPreferredContentSizeCategory.self, UITraitHorizontalSizeClass.self,
      ]) { (view: Self, _: UITraitCollection) in
        view.refresh()
      }
    #endif
  }

  /// Workspace surfaces are built programmatically.
  @available(*, unavailable)
  public required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

  func bind(_ context: NativeViewContext?, render: @escaping () -> Void) {
    self.supplied = context
    self.render = render
    refresh()
  }

  func refresh() {
    context = supplied ?? NativeViewContext(view: self)
    if supplied != nil {
      #if os(macOS)
        if userInterfaceLayoutDirection != context.layoutDirection {
          userInterfaceLayoutDirection = context.layoutDirection
        }
      #else
        let direction: UISemanticContentAttribute =
          context.isRightToLeft ? .forceRightToLeft : .forceLeftToRight
        if semanticContentAttribute != direction { semanticContentAttribute = direction }
      #endif
    }
    guard let render else { return }
    observation.observe { [weak self] in
      render()
      self?.requestLayout()
    }
  }

  func use(_ context: NativeViewContext) {
    self.context = context
    supplied = context
    refresh()
    requestLayout()
  }

  func position(
    _ child: NativeView, leading: CGFloat, top: CGFloat, width: CGFloat, height: CGFloat
  ) {
    child.place(
      x: rtl ? bounds.width - leading - width : leading, y: top, width: width, height: height)
  }

  public override func arrange(in rect: CGRect) { placeContents() }

  func placeContents() {}
  func attached(_ visible: Bool) {}

  #if os(macOS)
    public override func viewDidChangeEffectiveAppearance() {
      super.viewDidChangeEffectiveAppearance()
      if supplied == nil { refresh() }
    }

    public override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      attached(unsafe window != nil)
    }
  #else
    public override func didMoveToWindow() {
      super.didMoveToWindow()
      attached(window != nil)
    }

    func attach(_ controller: UIViewController) {
      guard let owner = containingController, controller.parent !== owner else { return }
      if controller.parent != nil { detach(controller) }
      owner.addChild(controller)
      if controller.view.superview !== self { addSubview(controller.view) }
      controller.didMove(toParent: owner)
    }

    func detach(_ controller: UIViewController) {
      guard controller.parent != nil else { return }
      controller.willMove(toParent: nil)
      controller.view.removeFromSuperview()
      controller.removeFromParent()
    }
  #endif
}
