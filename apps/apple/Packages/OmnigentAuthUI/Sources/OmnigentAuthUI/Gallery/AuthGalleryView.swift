#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

/// Every sign-in state with inert actions. Narrow windows navigate between the list and its detail.
public struct AuthGalleryView: AuthContent {
  private let samples: [AuthSample]

  /// Creates the gallery displaying all samples by default.
  public init(samples: [AuthSample] = AuthSamples.all) {
    self.samples = samples
  }

  /// Displays the list and the currently selected sample.
  public func render(in view: AuthView) {
    view.fillsWindow = true
    view.preferredWidth = 860
    let panel = view.row("gallery", make: { GalleryPanel() }, height: { _, _ in 680 })
    panel.show(samples, host: view)
  }
}

private final class GalleryPanel: AuthSurface {
  private let list = AuthView()
  private let detail = AuthView()
  private var samples: [AuthSample] = []
  private var selected: String?
  private var browsing = true
  private var narrow = false
  private var rtl = false

  func show(_ samples: [AuthSample], host: AuthView) {
    self.samples = samples
    rtl = host.context.rtl
    if subviews.isEmpty {
      addSubview(list)
      addSubview(detail)
    }
    if !samples.contains(where: { $0.id == selected }) { selected = samples.first?.id }
    list.options = host.options
    detail.options = host.options
    updateContent()
  }

  private func select(_ id: String) {
    selected = id
    browsing = false
    updateContent()
  }

  private func updateContent() {
    list.isHidden = narrow && !browsing
    detail.isHidden = narrow && browsing
    list.display { [weak self] view in
      guard let self else { return }
      view.presentation = .window
      view.label("title", "Sign-in states", style: .title2)
      for sample in samples {
        let icon = sample.id == selected ? "checkmark" : nil
        view.action(
          AuthButton(
            title: sample.title, kind: .link, icon: icon,
            identifier: "sample.\(sample.id)"
          ) { [weak self] in self?.select(sample.id) }, gap: 4)
      }
    }
    detail.display { [weak self] view in
      guard let self else { return }
      view.presentation = .window
      if narrow {
        view.action(
          AuthButton(
            title: "Sign-in states", kind: .link, icon: "chevron.backward",
            identifier: "gallery.back"
          ) { [weak self] in
            self?.browsing = true
            self?.updateContent()
          })
      }
      guard let sample = samples.first(where: { $0.id == selected }) else {
        view.label("choose", "Choose a state", secondary: true)
        return
      }
      view.label("sample-title", sample.title, style: .headline)
      let flow = view.row(
        sample.id, make: { AuthView() }, height: { $0.sizeThatFits(width: $1).height })
      flow.options = view.options
      flow.sizeChanged = { [weak view] in view?.resize() }
      AuthFlowView(state: sample.state, actions: .inert, validator: .preview).update(flow)
      if case .connected(let account) = sample.state.phase {
        view.label("sidebar", "Sidebar footer", style: .caption1, secondary: true)
        let footer = AccountChip(account: account, style: .sidebarFooter, signOut: {}).makeView()
        footer.preferredWidth = 248
        view.embed(footer, key: "gallery.footer")
      }
    }
  }

  #if os(macOS)
    override func layout() {
      super.layout()
      position()
    }
  #else
    override func layoutSubviews() {
      super.layoutSubviews()
      position()
    }
  #endif

  private func position() {
    if narrow != (bounds.width < 700) {
      narrow.toggle()
      updateContent()
    }
    let width = narrow ? bounds.width : min(bounds.width * 0.4, 320)
    list.frame = CGRect(
      x: rtl ? bounds.width - width : 0, y: 0, width: width, height: bounds.height)
    detail.frame =
      narrow
      ? bounds
      : CGRect(x: rtl ? 0 : width, y: 0, width: bounds.width - width, height: bounds.height)
  }
}

#Preview("Gallery") {
  AuthGalleryView().makeView()
}
