#if os(iOS)
  import OmnigentPlatform
  import UIKit

  /// The same terminal page in a session's Terminal mode and in a shell tab.
  final class MobileTerminalPage: UIView {
    let links = TerminalLinkHandler()
    private weak var controller: TerminalSurfaceController?
    private let notices = UIStackView()
    private var backgroundAppearance: TerminalAppearance?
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
        if controller.view.superview === self { controller.view.removeFromSuperview() }
      }
      links.unbind(from: controller)
      controller = nil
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
      let appearance = controller.runtime.appearance
      if backgroundAppearance != appearance {
        backgroundAppearance = appearance
        backgroundColor = appearance.color(for: .background)
      }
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
      let label = MobileTerminalControls.label(pending.confirmationText)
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

  // MARK: - Controls and find bar

  enum MobileTerminalControls {
    static func label(_ value: String, style: UIFont.TextStyle = .callout) -> UILabel {
      let label = UILabel()
      label.text = value
      label.font = .preferredFont(forTextStyle: style)
      label.adjustsFontForContentSizeCategory = true
      label.numberOfLines = 0
      return label
    }

    static func icon(_ symbol: String) -> UIImageView {
      let icon = UIImageView(image: UIImage(systemName: symbol))
      icon.tintColor = .secondaryLabel
      icon.contentMode = .scaleAspectFit
      icon.isAccessibilityElement = false
      icon.setContentHuggingPriority(.required, for: .horizontal)
      return icon
    }

    static func spinner() -> UIActivityIndicatorView {
      let spinner = UIActivityIndicatorView(style: .medium)
      spinner.startAnimating()
      return spinner
    }

    static func button(
      _ label: String, symbol: String? = nil, prominent: Bool = false,
      action: @escaping @MainActor () -> Void
    ) -> UIButton {
      var config = prominent ? UIButton.Configuration.filled() : .plain()
      config.buttonSize = .small
      if let symbol { config.image = UIImage(systemName: symbol) } else { config.title = label }
      let button = UIButton(configuration: config, primaryAction: UIAction { _ in action() })
      button.accessibilityLabel = label
      button.setContentCompressionResistancePriority(.required, for: .horizontal)
      return button
    }

    static func row(_ elements: [UIView], axis: NSLayoutConstraint.Axis = .horizontal) -> UIView {
      let material = UIVisualEffectView(effect: UIBlurEffect(style: .regular))
      material.layer.cornerRadius = 10
      material.clipsToBounds = true
      let stack = UIStackView(arrangedSubviews: elements)
      stack.axis = axis
      stack.spacing = 8
      stack.alignment = .center
      stack.translatesAutoresizingMaskIntoConstraints = false
      material.contentView.addSubview(stack)
      let pad: CGFloat = axis == .vertical ? 14 : 8
      NSLayoutConstraint.activate([
        stack.topAnchor.constraint(equalTo: material.contentView.topAnchor, constant: pad),
        stack.bottomAnchor.constraint(equalTo: material.contentView.bottomAnchor, constant: -pad),
        stack.leadingAnchor.constraint(equalTo: material.contentView.leadingAnchor, constant: pad),
        stack.trailingAnchor.constraint(
          equalTo: material.contentView.trailingAnchor, constant: -pad),
      ])
      return material
    }

    enum Alignment { case center, trailing }

    static func aligned(_ child: UIView, in alignment: Alignment, maxWidth: CGFloat? = nil)
      -> UIView
    {
      let holder = TerminalNoticeLine()
      child.translatesAutoresizingMaskIntoConstraints = false
      holder.addSubview(child)
      NSLayoutConstraint.activate([
        child.topAnchor.constraint(equalTo: holder.topAnchor),
        child.bottomAnchor.constraint(equalTo: holder.bottomAnchor),
        child.widthAnchor.constraint(lessThanOrEqualTo: holder.widthAnchor),
      ])
      switch alignment {
      case .center: child.centerXAnchor.constraint(equalTo: holder.centerXAnchor).isActive = true
      case .trailing:
        child.trailingAnchor.constraint(equalTo: holder.trailingAnchor).isActive = true
      }
      if let maxWidth {
        child.widthAnchor.constraint(lessThanOrEqualToConstant: maxWidth).isActive = true
        let fill = child.widthAnchor.constraint(equalTo: holder.widthAnchor)
        fill.priority = .defaultHigh
        fill.isActive = true
      }
      return holder
    }
  }

  private final class TerminalNoticeLine: UIView {
    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
      let hit = super.hitTest(point, with: event)
      return hit === self ? nil : hit
    }
  }

  final class MobileTerminalFind: UIView, UITextFieldDelegate {
    let field = UITextField()
    private let count = UILabel()
    private weak var controller: TerminalSurfaceController?

    init(controller: TerminalSurfaceController) {
      self.controller = controller
      super.init(frame: .zero)
      field.placeholder = String(localized: "Find")
      field.accessibilityLabel = String(localized: "Find in terminal")
      field.autocapitalizationType = .none
      field.autocorrectionType = .no
      field.returnKeyType = .search
      field.font = .preferredFont(forTextStyle: .body)
      field.adjustsFontForContentSizeCategory = true
      field.setContentHuggingPriority(.defaultLow, for: .horizontal)
      field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
      field.delegate = self
      field.addTarget(self, action: #selector(edited), for: .editingChanged)
      count.font = UIFontMetrics(forTextStyle: .caption1).scaledFont(
        for: .monospacedDigitSystemFont(ofSize: 12, weight: .regular))
      count.adjustsFontForContentSizeCategory = true
      count.textColor = .secondaryLabel
      let previous = MobileTerminalControls.button(
        "Previous match", symbol: "chevron.up"
      ) { [weak self] in
        self?.controller?.searchNext(backwards: true)
      }
      let next = MobileTerminalControls.button(
        "Next match", symbol: "chevron.down"
      ) { [weak self] in
        self?.controller?.searchNext()
      }
      let close = MobileTerminalControls.button(
        "Close find", symbol: "xmark"
      ) { [weak self] in
        self?.controller?.endSearch()
      }
      let row = MobileTerminalControls.row([
        MobileTerminalControls.icon("magnifyingglass"), field, count, previous, next, close,
      ])
      row.translatesAutoresizingMaskIntoConstraints = false
      addSubview(row)
      NSLayoutConstraint.activate([
        row.topAnchor.constraint(equalTo: topAnchor),
        row.bottomAnchor.constraint(equalTo: bottomAnchor),
        row.leadingAnchor.constraint(equalTo: leadingAnchor),
        row.trailingAnchor.constraint(equalTo: trailingAnchor),
      ])
    }

    required init?(coder: NSCoder) { nil }

    func detach() { controller = nil }

    func show(_ search: TerminalSearch) {
      if field.markedTextRange == nil && field.text != search.needle { field.text = search.needle }
      count.text = search.matchText
      count.isHidden = count.text == nil
    }

    @objc private func edited() {
      if field.markedTextRange == nil { controller?.updateSearch(field.text ?? "") }
    }

    func textFieldShouldReturn(_ textField: UITextField) -> Bool {
      controller?.searchNext()
      return false
    }

    override var keyCommands: [UIKeyCommand] {
      [
        UIKeyCommand(
          input: UIKeyCommand.inputEscape, modifierFlags: [], action: #selector(closeFind))
      ]
    }

    @objc private func closeFind() { controller?.endSearch() }
  }
#endif
