#if os(iOS)
  import UIKit

  /// The editor, reachability probes, and scanner belong to this presentation of the directory.
  struct MobileServerPicker {
    let directory: ServerDirectory
    let prefill: String
    let validator: ServerURLValidator
    let actions: AuthActions
    let back: (() -> Void)?
    let join: (String) -> Void
    let startLocalIfNeeded: (String, ServerReachability?) -> Bool

    private final class State {
      var prefill: String?
      var revealed = false
      var statuses: [String: ServerReachability] = [:]
      var checks: [String: Task<Void, Never>] = [:]

      deinit { for check in checks.values { check.cancel() } }

      func probe(_ recent: [String], actions: AuthActions, host: AuthView) {
        let urls = Set(recent)
        for url in Set(checks.keys).subtracting(urls) { checks.removeValue(forKey: url)?.cancel() }
        statuses = statuses.filter { urls.contains($0.key) }
        for url in recent where statuses[url] == nil && checks[url] == nil {
          checks[url] = Task { @MainActor [weak self, weak host] in
            let status = await actions.checkServer(url)
            guard let self, !Task.isCancelled else { return }
            checks[url] = nil
            statuses[url] = status
            host?.refresh()
          }
        }
      }
    }

    func show(in view: AuthView) {
      let state = view.state(State())
      let field = editor(in: view, state: state)
      let connect: () -> Void = { [weak view, weak field] in
        guard let field, field.isEnabled else { return }
        state.revealed = true
        view?.refresh()
        if case .valid(let normalized) = validator.check(field.value) { join(normalized) }
      }
      field.submit = connect
      PairedMacsSection().render(in: view)
      state.probe(directory.recentServers, actions: actions, host: view)
      servers(in: view, state: state) { [weak field] url in
        guard !startLocalIfNeeded(url, state.statuses[url]) else { return }
        field?.text = url
        connect()
      }
      var buttons: [AuthButton] = []
      if let back {
        buttons.append(
          AuthButton(title: "Back", kind: .cancel, identifier: "auth.back", action: back))
      }
      let scan: () -> Void = { [weak view] in
        if let view { presentScanner(in: view) }
      }
      buttons.append(
        AuthButton(title: "Scan Pairing Code", identifier: "auth.scan-pairing-code", action: scan))
      buttons.append(
        AuthButton(
          title: "Connect", kind: .primary,
          enabled: validator.check(field.value).canConnect, identifier: "auth.connect",
          action: connect))
      view.buttons(buttons)
    }

    private func editor(in view: AuthView, state: State) -> MobileAuthField {
      let field = view.field(
        "auth.server-url", title: "Server URL", content: .URL,
        prompt: "https://omnigent.example.com", initial: true)
      if prefill != state.prefill {
        state.prefill = prefill
        state.revealed = false
        field.text = prefill
      }
      field.changed = { [weak view] in
        state.revealed = false
        view?.refresh()
      }
      field.ended = { [weak view] in
        state.revealed = true
        view?.refresh()
      }
      if let hint = validator.hint(for: field.value, revealed: state.revealed) {
        view.fieldMessage(
          hint.isError ? "auth.url-error" : "auth.url-hint", hint.text, error: hint.isError)
      }
      return field
    }

    private func servers(
      in view: AuthView, state: State,
      choose: @escaping (String) -> Void
    ) {
      if !directory.managed.isEmpty {
        view.label("managed", "Provided by your organization", style: .headline)
        for server in directory.managed {
          view.server("managed.\(server.url)", option: .init(managed: server)) {
            choose(server.url)
          }
        }
        if directory.serversAreForced {
          view.label(
            "managed.footer", "Your organization manages this list.",
            style: .caption1, secondary: true, gap: 6)
        }
      }
      if !directory.recentServers.isEmpty {
        view.label("recents", "Recent servers", style: .headline)
        for (index, url) in directory.recentServers.enumerated() {
          view.server(
            "recent.\(url)",
            option: .init(
              url: url, reachability: state.statuses[url],
              isLastUsed: index == 0), forget: { actions.forgetServer(url) },
            choose: { choose(url) })
        }
      }
    }

    private func presentScanner(in view: AuthView) {
      var responder = view.next
      while let current = responder, !(current is UIViewController) { responder = current.next }
      guard let owner = responder as? UIViewController, owner.presentedViewController == nil else {
        return
      }
      view.endEditing(true)
      let sheet = UIViewController()
      sheet.view.backgroundColor = .systemBackground
      var options = view.options
      options.dismiss = { [weak sheet] in sheet?.dismiss(animated: true) }
      let scanner = PairingScannerSheet(validator: validator, connect: actions.connect).makeView(
        options: options)
      scanner.translatesAutoresizingMaskIntoConstraints = false
      sheet.view.addSubview(scanner)
      let guide = sheet.view.safeAreaLayoutGuide
      NSLayoutConstraint.activate([
        scanner.leadingAnchor.constraint(equalTo: guide.leadingAnchor),
        scanner.trailingAnchor.constraint(equalTo: guide.trailingAnchor),
        scanner.topAnchor.constraint(equalTo: guide.topAnchor),
        scanner.bottomAnchor.constraint(equalTo: sheet.view.keyboardLayoutGuide.topAnchor),
      ])
      owner.present(sheet, animated: true)
    }
  }

  extension AuthView {
    fileprivate func server(
      _ key: String, option: ServerPickerOption, forget: (() -> Void)? = nil,
      choose: @escaping () -> Void
    ) {
      let row = row(
        key, gap: 2, make: { MobileServerRow(frame: .zero) }, height: { $0.height(at: $1) })
      row.show(option, choose: choose, forget: forget, host: self)
    }
  }

  private final class MobileServerRow: UIView, UIContextMenuInteractionDelegate {
    private let connect = UIButton(type: .system)
    private let forget = UIButton(type: .system)
    private var choose: (() -> Void)?
    private var remove: (() -> Void)?
    private var rtl = false

    override init(frame: CGRect) {
      super.init(frame: frame)
      backgroundColor = .secondarySystemBackground
      layer.cornerRadius = AuthMetrics.radius
      connect.addTarget(self, action: #selector(pick), for: .primaryActionTriggered)
      connect.contentHorizontalAlignment = .leading
      forget.setImage(UIImage(systemName: "xmark.circle.fill"), for: .normal)
      forget.tintColor = .tertiaryLabel
      forget.accessibilityIdentifier = "auth.forget-server"
      forget.toolTip = "Forget this server"
      forget.addTarget(self, action: #selector(forgetServer), for: .primaryActionTriggered)
      for button in [connect, forget] {
        button.isPointerInteractionEnabled = true
        addSubview(button)
      }
      addInteraction(UIContextMenuInteraction(delegate: self))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func show(
      _ option: ServerPickerOption, choose: @escaping () -> Void,
      forget: (() -> Void)?, host: AuthView
    ) {
      self.choose = choose
      self.remove = forget
      rtl = host.context.rtl
      semanticContentAttribute = rtl ? .forceRightToLeft : .forceLeftToRight
      var style = UIButton.Configuration.plain()
      style.title = [option.title, option.badge, option.isManaged ? "Managed" : nil]
        .compactMap { $0 }.joined(separator: " · ")
      style.subtitle = option.subtitle
      style.titleAlignment = .leading
      style.titleLineBreakMode = .byTruncatingMiddle
      style.subtitleLineBreakMode = .byWordWrapping
      style.image = UIImage(systemName: option.systemImage)
      style.imagePadding = 8
      style.baseForegroundColor = .label
      style.subtitleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { input in
        var attributes = input
        attributes.foregroundColor = option.subtitleIsError ? .systemRed : .secondaryLabel
        return attributes
      }
      connect.configuration = style
      connect.isEnabled = host.options.isEnabled
      connect.accessibilityIdentifier = option.identifier
      connect.accessibilityLabel = option.accessibilityLabel
      self.forget.isHidden = forget == nil
      self.forget.isEnabled = host.options.isEnabled
      self.forget.accessibilityLabel = "Forget \(option.title)"
      setNeedsLayout()
    }

    @objc private func pick() { if connect.isEnabled { choose?() } }
    @objc private func forgetServer() { if forget.isEnabled { remove?() } }

    func contextMenuInteraction(
      _ interaction: UIContextMenuInteraction,
      configurationForMenuAtLocation location: CGPoint
    ) -> UIContextMenuConfiguration? {
      guard remove != nil, forget.isEnabled else { return nil }
      return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { [weak self] _ in
        let item = UIAction(
          title: "Forget Server", image: UIImage(systemName: "trash"),
          attributes: .destructive
        ) { [weak self] _ in self?.forgetServer() }
        return UIMenu(children: [item])
      }
    }

    private var trailing: CGFloat { forget.isHidden ? 0 : 44 }

    func height(at width: CGFloat) -> CGFloat {
      max(
        48,
        connect.sizeThatFits(
          CGSize(width: max(1, width - trailing), height: .greatestFiniteMagnitude)
        ).height)
    }

    override func layoutSubviews() {
      super.layoutSubviews()
      connect.frame = CGRect(
        x: rtl ? trailing : 0, y: 0, width: max(1, bounds.width - trailing), height: bounds.height)
      forget.frame = CGRect(
        x: rtl ? 0 : bounds.width - trailing, y: 0, width: trailing, height: bounds.height)
    }
  }
#endif
