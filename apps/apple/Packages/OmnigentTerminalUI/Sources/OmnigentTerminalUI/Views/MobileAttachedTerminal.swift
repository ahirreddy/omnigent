#if os(iOS)
  import OmnigentPlatform
  import SwiftUI
  import UIKit

  /// The same terminal page in a session's Terminal mode and in a shell tab.
  struct MobileAttachedTerminal: UIViewRepresentable {
    let controller: TerminalSurfaceController

    func makeUIView(context: Context) -> MobileTerminalPage { MobileTerminalPage() }

    func updateUIView(_ page: MobileTerminalPage, context: Context) {
      page.mount(controller)
      TerminalSurfaceRepresentable(controller: controller)
        .updateLinkHandler(page.links, environment: context.environment)
    }

    static func dismantleUIView(_ page: MobileTerminalPage, coordinator: Void) {
      page.unmount()
    }
  }

  final class MobileTerminalPage: UIView {
    let links = TerminalLinkHandler()
    private weak var controller: TerminalSurfaceController?
    private let notices = UIStackView()
    private var readOnly: UIView?
    private var finder: MobileTerminalFind?
    private var restoresSurfaceFocus = false
    private var clipboard: UIView?
    private var clipboardID: UUID?
    private var error: UIView?
    private var errorText: String?
    private var statusView: UIView?
    private var status: Status = .hidden
    private var grace: Task<Void, Never>?

    private enum Status: Equatable {
      case hidden, connecting
      case reconnecting(wasAttached: Bool)
      case card(TerminalStatusCard)
    }

    override init(frame: CGRect) {
      super.init(frame: frame)
      notices.axis = .vertical
      notices.alignment = .fill
      notices.spacing = 8
      notices.translatesAutoresizingMaskIntoConstraints = false
      addSubview(notices)
      NSLayoutConstraint.activate([
        notices.topAnchor.constraint(equalTo: safeAreaLayoutGuide.topAnchor, constant: 8),
        notices.leadingAnchor.constraint(equalTo: safeAreaLayoutGuide.leadingAnchor, constant: 8),
        notices.trailingAnchor.constraint(
          equalTo: safeAreaLayoutGuide.trailingAnchor, constant: -8),
      ])
      accessibilityContainerType = .semanticGroup
    }

    required init?(coder: NSCoder) { nil }

    func mount(_ surface: TerminalSurfaceController) {
      guard controller !== surface else { return }
      unmount()
      controller = surface
      // The construction frame seeds the renderer. Only a laid-out grid belongs on the wire.
      if !bounds.isEmpty || surface.gridSize == nil { surface.view.frame = bounds }
      insertSubview(surface.view, at: 0)
      setNeedsLayout()
      setNeedsUpdateProperties()
    }

    override func layoutSubviews() {
      super.layoutSubviews()
      if !bounds.isEmpty, let surface = controller?.view, surface.superview === self,
        surface.frame != bounds
      {
        surface.frame = bounds
      }
    }

    func unmount() {
      if let controller {
        if controller.linkHandler === links { controller.linkHandler = nil }
        if controller.view.superview === self { controller.view.removeFromSuperview() }
      }
      controller = nil
      links.open = nil
      grace?.cancel()
      grace = nil
      finder?.detach()
      for row in notices.arrangedSubviews { row.removeFromSuperview() }
      readOnly = nil
      finder = nil
      clipboard = nil
      clipboardID = nil
      error = nil
      errorText = nil
      statusView?.removeFromSuperview()
      statusView = nil
      status = .hidden
    }

    override func updateProperties() {
      super.updateProperties()
      guard let controller, controller.view.superview === self else { return }
      accessibilityLabel = controller.title ?? "Terminal"
      backgroundColor =
        controller.runtime.appearance.colorScheme == .dark ? UIColor(white: 0.04, alpha: 1) : .white
      showReadOnly(controller.state == .attached(readOnly: true))
      showFind(controller.search, controller: controller)
      showClipboard(controller.pendingClipboard, controller: controller)
      showError(controller.lastError, controller: controller)
      showStatus(controller)
    }

    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
      let hit = super.hitTest(point, with: event)
      // The spaces between banners and beside Find remain part of the terminal surface.
      if hit === notices, let surface = controller?.view {
        return surface.hitTest(convert(point, to: surface), with: event)
      }
      return hit
    }

    private func showReadOnly(_ shown: Bool) {
      if !shown {
        readOnly?.removeFromSuperview()
        readOnly = nil
      } else if readOnly == nil {
        let label = MobileTerminalControls.label("Read-only", style: .caption1)
        label.accessibilityLabel = "Read-only terminal"
        let badge = MobileTerminalControls.row([MobileTerminalControls.icon("eye"), label])
        let line = MobileTerminalControls.aligned(badge, in: .trailing)
        notices.insertArrangedSubview(line, at: 0)
        readOnly = line
      }
    }

    private func showFind(_ search: TerminalSearch?, controller: TerminalSurfaceController) {
      guard let search else {
        if let finder {
          if finder.field.isFirstResponder {
            if restoresSurfaceFocus, window?.isKeyWindow == true {
              _ = controller.view.becomeFirstResponder()
            } else {
              // The field disappears with Find. Keep its keyboard from animating the next page.
              UIView.performWithoutAnimation { finder.field.resignFirstResponder() }
            }
          }
          finder.detach()
          finder.superview?.removeFromSuperview()
          self.finder = nil
        }
        return
      }
      if let finder {
        finder.show(search)
        return
      }
      restoresSurfaceFocus = controller.view.isFirstResponder
      let bar = MobileTerminalFind(controller: controller)
      bar.show(search)
      let row = MobileTerminalControls.aligned(bar, in: .center, maxWidth: 420)
      notices.insertArrangedSubview(row, at: readOnly == nil ? 0 : 1)
      finder = bar
      bar.field.becomeFirstResponder()
    }

    private func showClipboard(
      _ pending: PendingClipboardWrite?, controller: TerminalSurfaceController
    ) {
      guard clipboardID != pending?.id else { return }
      clipboard?.removeFromSuperview()
      clipboardID = pending?.id
      clipboard = nil
      guard let pending else { return }
      let label = MobileTerminalControls.label(
        "The terminal copied \(pending.text.count) characters.")
      let copy = MobileTerminalControls.button("Copy", prominent: true) { [weak self] in
        guard let controller = self?.controller, controller.pendingClipboard?.id == pending.id
        else { return }
        controller.acceptPendingClipboard()
      }
      let ignore = MobileTerminalControls.button("Ignore") { [weak self] in
        guard let controller = self?.controller, controller.pendingClipboard?.id == pending.id
        else { return }
        controller.declinePendingClipboard()
      }
      let row = MobileTerminalControls.row([
        MobileTerminalControls.icon("doc.on.clipboard"), label, copy, ignore,
      ])
      notices.insertArrangedSubview(
        row, at: notices.arrangedSubviews.count - (error == nil ? 0 : 1))
      clipboard = row
    }

    private func showError(_ message: String?, controller: TerminalSurfaceController) {
      guard errorText != message else { return }
      errorText = message
      error?.removeFromSuperview()
      error = nil
      guard let message else { return }
      let icon = MobileTerminalControls.icon("exclamationmark.triangle.fill")
      icon.tintColor = .systemOrange
      let label = MobileTerminalControls.label(message)
      label.numberOfLines = 3
      let dismiss = MobileTerminalControls.button("Dismiss") { [weak controller] in
        if controller?.lastError == message { controller?.clearError() }
      }
      let row = MobileTerminalControls.row([icon, label, dismiss])
      notices.addArrangedSubview(row)
      error = row
    }

    private func showStatus(_ controller: TerminalSurfaceController) {
      let next: Status
      switch controller.state {
      case .connecting: next = .connecting
      case .reconnecting: next = .reconnecting(wasAttached: controller.wasAttached)
      case .idle, .attached: next = .hidden
      case .failed, .closed: next = TerminalStatusCard(controller.state).map(Status.card) ?? .hidden
      }
      guard status != next else { return }
      status = next
      grace?.cancel()
      grace = nil
      statusView?.removeFromSuperview()
      statusView = nil
      if case .reconnecting(wasAttached: true) = next {
        grace = Task { [weak self] in
          do { try await Task.sleep(for: HostReconnectNotice.gracePeriod) } catch { return }
          self?.installStatus(next)
        }
      } else {
        installStatus(next)
      }
    }

    private func installStatus(_ next: Status) {
      guard let controller, status == next else { return }
      let view: UIView
      let vertical: NSLayoutConstraint
      switch next {
      case .hidden: return
      case .connecting:
        view = MobileTerminalControls.row(
          [MobileTerminalControls.spinner(), MobileTerminalControls.label("Connecting…")],
          axis: .vertical)
        vertical = view.centerYAnchor.constraint(equalTo: safeAreaLayoutGuide.centerYAnchor)
      case .reconnecting:
        let retry = MobileTerminalControls.button("Retry") { [weak controller] in
          controller?.connection?.foreground()
        }
        view = MobileTerminalControls.row([
          MobileTerminalControls.spinner(),
          MobileTerminalControls.label("Reconnecting to the host…"), retry,
        ])
        vertical = view.bottomAnchor.constraint(
          equalTo: safeAreaLayoutGuide.bottomAnchor, constant: -12)
      case .card(let card):
        let heading = MobileTerminalControls.label(card.title, style: .headline)
        let detail = MobileTerminalControls.label(card.detail)
        detail.textAlignment = .center
        var elements: [UIView] = [MobileTerminalControls.icon(card.symbol), heading, detail]
        if card.canRetry {
          let connection = controller.connection
          let retry = MobileTerminalControls.button("Reattach", prominent: true) {
            connection?.start()
          }
          retry.accessibilityIdentifier = "terminal-reattach"
          elements.append(retry)
        }
        view = MobileTerminalControls.row(elements, axis: .vertical)
        view.accessibilityIdentifier = "terminal-status-card"
        vertical = view.centerYAnchor.constraint(equalTo: safeAreaLayoutGuide.centerYAnchor)
      }
      addSubview(view)
      view.translatesAutoresizingMaskIntoConstraints = false
      NSLayoutConstraint.activate([
        vertical, view.centerXAnchor.constraint(equalTo: safeAreaLayoutGuide.centerXAnchor),
        view.widthAnchor.constraint(lessThanOrEqualToConstant: 360),
        view.widthAnchor.constraint(
          lessThanOrEqualTo: safeAreaLayoutGuide.widthAnchor, constant: -16),
      ])
      statusView = view
    }
  }
#endif
