import OmnigentAuthUI
import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

/// A file link requires a successful permission check for the currently selected file.
struct ShareMobileSection {
  let session: URL
  let state: ShareViewState
  let actions: ShareActions

  func makeView(in context: NativeViewContext) -> NativeView {
    let view = ShareMobileContent(frame: .zero)
    update(view, in: context)
    return view
  }

  func update(_ view: NativeView, in context: NativeViewContext) {
    (view as? ShareMobileContent)?.show(self, in: context)
  }
}

private final class ShareMobileContent: NativeSlot {
  private struct Code: Equatable {
    let link: URL
    var path: String?
  }

  private let observation = NativeObservation()
  private var session: URL?
  private var current: Code?
  private var permission = false
  private var shown: Code?
  private var sheet: NativeSheet?
  private var pending: Task<Void, Never>?
  private var failed = false
  private var input: ShareMobileSection?
  private var context = NativeViewContext()

  override init(frame: CGRect) {
    super.init(frame: frame)
    attachmentDidChange = { [weak self] attached in
      if !attached {
        self?.stopRequest()
        self?.sheet?.dismiss()
      }
    }
  }

  private var file: Code? {
    input?.actions.mobileFile?().map { Code(link: $0.link, path: $0.path) }
  }

  func show(_ input: ShareMobileSection, in context: NativeViewContext) {
    self.input = input
    self.context = context
    if input.session != session {
      stopRequest()
      sheet?.dismiss()
      session = input.session
    } else if permission && !input.state.workspaceFiles, shown?.path != nil {
      sheet?.dismiss()
    }
    permission = input.state.workspaceFiles
    observation.bind { [weak self] in
      self?.file
    } update: { [weak self] next in
      guard let self else { return }
      if current != next {
        stopRequest()
        if shown?.path != nil { sheet?.dismiss() }
        current = next
      }
      refresh()
    }
  }

  private func refresh() {
    guard let input else { return }
    let section = context.formSection()
    section.append(
      ContentAction("Open in mobile app", symbol: "qrcode", in: context) { [weak self] in
        self?.stopRequest()
        self?.present(Code(link: input.session))
      }.named("share-mobile"))
    if let file = current {
      let button = ContentAction(
        "Open file in mobile app", symbol: "qrcode.viewfinder",
        in: context
      ) { [weak self] in self?.request(file) }
      button.isEnabled =
        context.isEnabled && input.actions.prepareMobileFile != nil
        && pending == nil && !input.state.isSaving
      section.append(button.named("share-mobile-file"))
      section.append(context.formDetail(file.path ?? ""))
      if !input.state.workspaceFiles, input.actions.prepareMobileFile != nil {
        section.append(
          context.formDetail(
            "Opening this file link turns on workspace browsing for people with session access."))
      }
      if failed, input.state.errorMessage == nil {
        section.append(
          contentLabel(
            "Workspace file access could not be confirmed. Try opening the file link again.",
            font: context.font(.body), color: Theme.failure.resolve(in: context)))
      }
    }
    content = section
  }

  private func stopRequest() {
    pending?.cancel()
    pending = nil
    failed = false
  }

  private func request(_ code: Code) {
    guard pending == nil, let prepare = input?.actions.prepareMobileFile else { return }
    failed = false
    pending = Task { [weak self] in
      let confirmed = await prepare()
      guard !Task.isCancelled, let self else { return }
      pending = nil
      if file == code {
        if confirmed { present(code) } else { failed = true }
      }
      refresh()
    }
    refresh()
  }

  private func present(_ code: Code) {
    var anchor = context
    anchor.presentationAnchor = self
    sheet = anchor.presentSheet(
      "Open in mobile app", size: CGSize(width: 360, height: 390),
      showsDone: false,
      onDismiss: { [weak self] in
        self?.shown = nil
        self?.sheet = nil
        self?.refresh()
      },
      content: { sheet in
        let body = NativeStack(
          spacing: Theme.Spacing.medium, insets: .init(Theme.Spacing.large),
          alignment: .center)
        let type = code.path == nil ? "session" : "file"
        body.append(
          contentLabel(
            "Scan with your phone’s camera to open this \(type) in Omnigent.",
            font: sheet.font(.body)))
        let tile = QRCodeTile(
          text: code.link.absoluteString,
          label: "QR code to open \(code.path ?? "this session")")
        body.append(SizedContent(tile.makeView(), width: 224, height: 224))
        body.append(sheet.formDetail("Existing session permissions apply."))
        body.append(
          InspectorFormSheet.action(
            "Close", id: "share-mobile-close", cancel: true,
            in: sheet, perform: sheet.dismiss))
        return NativeScrollPane(content: body, centersShortContent: true)
      })
    if sheet != nil { shown = code }
  }
}
