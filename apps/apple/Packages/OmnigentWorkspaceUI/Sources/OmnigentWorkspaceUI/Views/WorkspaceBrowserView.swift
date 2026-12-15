public import OmnigentPlatform

#if os(macOS)
  public import AppKit
#else
  public import UIKit
#endif

/// The whole browser: the document beside the panel, as an inspector would place it on a Mac.
/// On a compact width the panel fills the screen and the document is pushed on top.
public struct WorkspaceBrowserView: WorkspaceScreen {
  let model: WorkspaceBrowserModel
  let actions: WorkspaceActions

  /// A browser.
  /// - Parameters:
  ///   - model: The browser state.
  ///   - actions: Host hooks.
  public init(model: WorkspaceBrowserModel, actions: WorkspaceActions = .none) {
    self.model = model
    self.actions = actions
  }

  /// Creates the native browser.
  public func makeView() -> NativeView {
    let pane = WorkspaceBrowserPane(frame: .zero)
    update(pane)
    return pane
  }

  /// Updates an existing browser in place.
  public func update(_ view: NativeView, context: NativeViewContext?) {
    guard let pane = view as? WorkspaceBrowserPane else { return }
    pane.bind(context) { [weak pane] in pane?.show(self) }
  }
}

private final class WorkspaceBrowserPane: WorkspaceSurface {
  private let panel = WorkspacePage(frame: .zero)
  private let document = WorkspacePage(frame: .zero)
  private let divider = WorkspaceRule()
  private var browser: WorkspaceBrowserModel?
  private var showsDocument = false
  #if os(macOS)
    private let back = WorkspaceButton(
      "Back", symbol: "chevron.backward", id: "workspace.panel.back")
  #else
    private var navigation: UINavigationController?
    private let panelController = UIViewController()
    private let documentController = UIViewController()
  #endif

  func show(_ next: WorkspaceBrowserView) {
    browser = next.model
    showsDocument = next.model.document != nil
    panel.show(WorkspacePanel(model: next.model, actions: next.actions), context: context)
    document.show(WorkspaceDocumentView(model: next.model, actions: next.actions), context: context)
    #if os(macOS)
      back.invoke = { [weak model = next.model] in model?.close() }
      back.isEnabled = context.isEnabled
    #endif
  }

  override func placeContents() {
    guard bounds.width > 0 else { return }
    #if os(macOS)
      let compact = bounds.width < 640
      display(panel, when: !compact || !showsDocument)
      display(document, when: !compact || showsDocument)
      display(back, when: compact && showsDocument)
      if compact {
        divider.removeFromSuperview()
        if showsDocument {
          position(back, leading: 8, top: 4, width: 84, height: 24)
          document.place(x: 0, y: 32, width: bounds.width, height: bounds.height - 32)
        } else {
          panel.place(in: bounds)
        }
        return
      }
    #else
      if traitCollection.horizontalSizeClass == .compact {
        showNavigation()
        return
      }
      removeNavigation()
      display(panel, when: true)
      display(document, when: true)
    #endif
    display(divider, when: true)
    let width = max(0, bounds.width - 321)
    position(document, leading: 0, top: 0, width: width, height: bounds.height)
    position(divider, leading: width, top: 0, width: 1, height: bounds.height)
    position(panel, leading: width + 1, top: 0, width: 320, height: bounds.height)
  }

  #if os(iOS)
    override func attached(_ visible: Bool) {
      if !visible { removeNavigation() } else { requestLayout() }
    }

    private func showNavigation() {
      guard window != nil else { return }
      if navigation == nil {
        divider.removeFromSuperview()
        for (controller, page) in [(panelController, panel), (documentController, document)] {
          controller.view.backgroundColor = .systemBackground
          controller.view.addSubview(page)
          page.translatesAutoresizingMaskIntoConstraints = false
          let guide = controller.view.safeAreaLayoutGuide
          NSLayoutConstraint.activate([
            page.topAnchor.constraint(equalTo: guide.topAnchor),
            page.leadingAnchor.constraint(equalTo: guide.leadingAnchor),
            page.trailingAnchor.constraint(equalTo: guide.trailingAnchor),
            page.bottomAnchor.constraint(equalTo: guide.bottomAnchor),
          ])
        }
        panelController.title = "Workspace"
        let navigation = UINavigationController(rootViewController: panelController)
        self.navigation = navigation
        attach(navigation)
        navigation.delegate = self
      }
      guard let navigation else { return }
      navigation.view.place(in: bounds)
      if showsDocument, navigation.topViewController !== documentController {
        navigation.pushViewController(documentController, animated: WorkspaceTheme.animates)
      } else if !showsDocument, navigation.topViewController === documentController {
        navigation.popToRootViewController(animated: WorkspaceTheme.animates)
      }
    }

    private func removeNavigation() {
      guard let navigation else { return }
      navigation.delegate = nil
      detach(navigation)
      for page in [panel, document] {
        page.removeFromSuperview()
        page.translatesAutoresizingMaskIntoConstraints = true
      }
      self.navigation = nil
    }
  #endif
}

#if os(iOS)
  extension WorkspaceBrowserPane: UINavigationControllerDelegate {
    func navigationController(
      _ navigationController: UINavigationController,
      didShow viewController: UIViewController, animated: Bool
    ) {
      if viewController === panelController,
        navigationController.topViewController === panelController, showsDocument
      {
        showsDocument = false
        browser?.close()
      }
    }
  }
#endif
