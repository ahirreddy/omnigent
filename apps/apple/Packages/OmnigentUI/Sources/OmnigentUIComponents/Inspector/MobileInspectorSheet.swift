#if os(iOS)
  import OmnigentPlatform
  import UIKit

  extension InspectorChrome {
    /// Reparent the panel only. The conversation, editor and transcript stay in the same viewport.
    func updatePresentation(presented: Bool, compact: Bool) {
      guard presented, window != nil else {
        closeSheet()
        return
      }
      guard compact else {
        closeSheet()
        let view = updatePanel(in: context)
        if view.superview !== self { addSubview(view) }
        return
      }
      var environment = context
      environment.showsInspectorSheetClose = context.hasDeviceHinge
      environment.dismiss = { [weak self] in self?.model.isPresented.value = false }
      let view = updatePanel(in: environment)
      if let sheet {
        sheet.panel.content = view
        return
      }
      guard let presenter = containingController ?? window?.rootViewController,
        presenter.presentedViewController == nil, !presenter.isBeingDismissed
      else { return }
      let sheet = InspectorSheet()
      self.sheet = sheet
      sheet.modalPresentationStyle = .pageSheet
      sheet.sheetPresentationController?.detents = [.medium(), .large()]
      sheet.sheetPresentationController?.prefersGrabberVisible = true
      sheet.presentationController?.delegate = sheet
      sheet.panel.content = view
      sheet.didDismiss = { [weak self, weak sheet] in
        guard let self, self.sheet === sheet else { return }
        self.sheet = nil
        self.model.isPresented.value = false
      }
      presenter.present(sheet, animated: !context.accessibilityReduceMotion)
    }

    private func closeSheet() {
      guard let sheet else { return }
      self.sheet = nil
      sheet.didDismiss = nil
      sheet.panel.content = nil
      sheet.dismiss(animated: false)
    }
  }

  final class InspectorSheet: UIViewController, UIAdaptivePresentationControllerDelegate {
    let panel = NativeSlot(frame: .zero)
    var didDismiss: (() -> Void)?

    override func viewDidLoad() {
      super.viewDidLoad()
      view.backgroundColor = .systemBackground
      view.addSubview(panel)
    }

    override func viewDidLayoutSubviews() {
      super.viewDidLayoutSubviews()
      panel.place(in: view.safeAreaLayoutGuide.layoutFrame)
    }

    func presentationControllerDidDismiss(_ presentationController: UIPresentationController) {
      didDismiss?()
    }
  }
#endif
