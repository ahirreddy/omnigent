import AppKit
import Observation

/// Native controls for the status popover, created only while the panel is in use.
final class StatusPanelController: NSViewController {
  private let desktop: DesktopController
  private let sessions: (any MenuBarSessionSource)?
  var openWorkspace: (ServerWindowID) -> Void
  var showSettings: () -> Void
  private let column = NSStackView()
  private let badge = NSTextField(labelWithString: "")
  private let serverRow = ServiceRow(title: "Local Server")
  private let hostRow = ServiceRow(title: "Host on This Mac")
  private let attention = NSStackView()
  private var attentionRows: [AttentionSession] = []

  init(
    desktop: DesktopController, sessions: (any MenuBarSessionSource)?,
    openWorkspace: @escaping (ServerWindowID) -> Void, showSettings: @escaping () -> Void
  ) {
    self.desktop = desktop
    self.sessions = sessions
    self.openWorkspace = openWorkspace
    self.showSettings = showSettings
    super.init(nibName: nil, bundle: nil)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  override func loadView() {
    column.orientation = .vertical
    column.alignment = .leading
    column.spacing = 8
    column.edgeInsets = NSEdgeInsets(top: 14, left: 14, bottom: 14, right: 14)
    column.widthAnchor.constraint(equalToConstant: 340).isActive = true
    view = column

    let title = NSTextField(labelWithString: "Omnigent")
    title.font = .systemFont(ofSize: 16, weight: .semibold)
    badge.font = .preferredFont(forTextStyle: .caption1)
    badge.textColor = .controlAccentColor
    add(NSStackView(views: [title, NSView(), badge]))
    addServices()
    if sessions != nil {
      divide()
      let heading = NSTextField(labelWithString: String(localized: "Needs Attention"))
      heading.font = .systemFont(ofSize: NSFont.smallSystemFontSize, weight: .semibold)
      heading.textColor = .secondaryLabelColor
      add(heading)
      attention.orientation = .vertical
      attention.alignment = .leading
      attention.spacing = 3
      add(attention)
      updateAttention([])
    }
    divide()
    action("New Session", image: "square.and.pencil") { [weak self] in self?.newSession() }
    action("Open Omnigent", image: "macwindow") { [weak self] in self?.openOmnigent() }
    if desktop.localServer.capability.isAvailable {
      action("Show Server Logs", image: "text.alignleft") { [weak self] in
        guard let self else { return }
        desktop.showServerLogs(openServerWindow: openWorkspace)
      }
    }
    action("Settings…", image: "gearshape") { [weak self] in
      NSApp.activate()
      self?.showSettings()
    }
    divide()
    action("Quit Omnigent", image: "power") { NSApp.terminate(nil) }
    observe()
  }

  private func addServices() {
    let manager = desktop.localServer
    if case .unavailable(let reason) = manager.capability {
      let explanation = NSTextField(wrappingLabelWithString: reason.explanation)
      explanation.textColor = .secondaryLabelColor
      add(explanation)
    } else {
      add(serverRow)
      add(hostRow)
      serverRow.button.invoke = {
        if manager.server.canStop {
          LocalServerActions.stopServer(manager)
        } else if manager.server.canStart {
          LocalServerActions.startServer(manager)
        }
      }
      hostRow.button.invoke = { [weak self] in
        if manager.host.canStop {
          LocalServerActions.stopHost(manager)
        } else if manager.host.canStart {
          LocalServerActions.startHost(
            manager, fallback: self?.desktop.preferences.defaultServerURL)
        }
      }
    }
  }

  override func viewWillAppear() {
    super.viewWillAppear()
    desktop.router.attachWindowOpener(openWorkspace)
  }

  private func observe() {
    let manager = desktop.localServer
    let (server, host, defaultURL, count, rows) = withObservationTracking {
      (
        manager.server, manager.host, desktop.preferences.defaultServerURL,
        sessions?.unreadCount ?? 0, sessions.map { Array($0.sessionsNeedingAttention.prefix(6)) }
      )
    } onChange: { [weak self] in
      Task { @MainActor in self?.observe() }
    }
    badge.stringValue = count > 0 ? String(localized: "\(count) need you") : ""
    badge.isHidden = count == 0
    if manager.capability.isAvailable {
      serverRow.apply(
        tone: server.tone, summary: server.summary, startTitle: "Start", canStart: server.canStart,
        canStop: server.canStop)
      hostRow.apply(
        tone: host.tone, summary: host.summary, startTitle: "Start…",
        canStart: host.canStart && (server.endpoint?.url ?? defaultURL) != nil,
        canStop: host.canStop)
      if host.canStop {
        hostRow.button.setAccessibilityLabel(String(localized: "Stop hosting"))
      } else {
        hostRow.button.setAccessibilityLabel(hostRow.button.title)
      }
    }
    if let rows, rows != attentionRows {
      attentionRows = rows
      updateAttention(rows)
    }
    let size = column.fittingSize
    if preferredContentSize != size { preferredContentSize = size }
  }

  private func updateAttention(_ rows: [AttentionSession]) {
    for old in attention.arrangedSubviews { old.removeFromSuperview() }
    if rows.isEmpty {
      let quiet = NSTextField(labelWithString: String(localized: "Nothing needs you right now."))
      quiet.textColor = .secondaryLabelColor
      attention.addArrangedSubview(quiet)
      return
    }
    for session in rows {
      let button = PanelButton()
      let detail = session.panelDetail
      button.configure(title: session.title, symbol: session.panelSymbol) { [weak self] in
        NSApp.activate()
        self?.desktop.router.open(.conversation(sessionID: session.id), onServer: session.serverURL)
      }
      let title = NSMutableAttributedString(string: session.title + "\n")
      title.append(
        NSAttributedString(
          string: detail,
          attributes: [
            .font: NSFont.preferredFont(forTextStyle: .caption1),
            .foregroundColor: NSColor.secondaryLabelColor,
          ]))
      button.attributedTitle = title
      button.cell?.wraps = true
      button.cell?.lineBreakMode = .byTruncatingTail
      button.setAccessibilityLabel(session.title)
      button.setAccessibilityHelp(detail)
      button.image?.isTemplate = true
      button.symbolConfiguration = NSImage.SymbolConfiguration(hierarchicalColor: session.panelTint)
      attention.addArrangedSubview(button)
      button.widthAnchor.constraint(equalTo: attention.widthAnchor).isActive = true
      button.heightAnchor.constraint(equalToConstant: 36).isActive = true
    }
  }

  private func newSession() {
    NSApp.activate()
    if let url = desktop.localServer.server.endpoint?.url ?? desktop.preferences.defaultServerURL {
      desktop.router.open(.home, onServer: url)
    } else {
      openWorkspace(.newWindow(serverURL: nil))
    }
  }

  private func openOmnigent() {
    if let window = desktop.registry.workspaceToReopen(in: NSApp.orderedWindows) {
      window.presentWithSheets()
    } else {
      NSApp.activate()
      openWorkspace(.newWindow(serverURL: desktop.preferences.defaultServerURL))
    }
  }

  private func action(
    _ title: String.LocalizationValue, image: String, perform: @escaping () -> Void
  ) {
    let button = PanelButton()
    button.configure(title: String(localized: title), symbol: image, perform: perform)
    add(button)
    column.setCustomSpacing(2, after: button)
  }

  private func add(_ row: NSView) {
    column.addArrangedSubview(row)
    row.widthAnchor.constraint(equalTo: column.widthAnchor, constant: -28).isActive = true
  }

  private func divide() {
    let separator = NSBox()
    separator.boxType = .separator
    add(separator)
  }
}

final class PanelButton: NSButton {
  var invoke: (() -> Void)?

  func configure(title: String, symbol: String, perform: @escaping () -> Void) {
    self.title = title
    image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
    imagePosition = .imageLeading
    alignment = .left
    bezelStyle = .accessoryBarAction
    showsBorderOnlyWhileMouseInside = true
    target = self
    action = #selector(pressed)
    invoke = perform
  }

  @objc func pressed() { invoke?() }
}

final class ServiceRow: NSStackView {
  let button = PanelButton()
  private let dot = NSImageView()
  private let summary = NSTextField(wrappingLabelWithString: "")

  init(title: String.LocalizationValue) {
    super.init(frame: .zero)
    let label = NSTextField(labelWithString: String(localized: title))
    label.font = .preferredFont(forTextStyle: .headline)
    summary.font = .preferredFont(forTextStyle: .callout)
    summary.maximumNumberOfLines = 3
    summary.isSelectable = true
    let text = NSStackView(views: [label, summary])
    text.orientation = .vertical
    text.alignment = .leading
    text.spacing = 2
    summary.widthAnchor.constraint(equalTo: text.widthAnchor).isActive = true
    text.setHuggingPriority(.defaultLow, for: .horizontal)
    dot.image = NSImage(systemSymbolName: "circle.fill", accessibilityDescription: nil)
    dot.setAccessibilityElement(false)
    dot.widthAnchor.constraint(equalToConstant: 8).isActive = true
    dot.heightAnchor.constraint(equalToConstant: 8).isActive = true
    button.bezelStyle = .push
    button.target = button
    button.action = #selector(PanelButton.pressed)
    button.setContentCompressionResistancePriority(.required, for: .horizontal)
    for view in [dot, text, button] { addArrangedSubview(view) }
    alignment = .centerY
    spacing = 8
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  func height(at width: CGFloat) -> CGFloat {
    let available = max(1, width - button.fittingSize.width - 24)
    if summary.preferredMaxLayoutWidth != available { summary.preferredMaxLayoutWidth = available }
    return fittingSize.height
  }

  func apply(
    tone: LocalServiceTone, summary: String, startTitle: String.LocalizationValue,
    canStart: Bool, canStop: Bool
  ) {
    dot.contentTintColor = tone.color
    if self.summary.stringValue != summary { self.summary.stringValue = summary }
    self.summary.textColor = tone == .bad ? .systemRed : .secondaryLabelColor
    button.title = canStop ? String(localized: "Stop") : String(localized: startTitle)
    button.isEnabled = canStart || canStop
  }
}

extension AttentionSession {
  fileprivate var panelDetail: String {
    let description =
      switch reason {
      case .awaitingInput: String(localized: "Waiting for your answer")
      case .failed: String(localized: "Turn failed")
      case .unread(let count):
        if count == 1 {
          String(localized: "1 unread")
        } else {
          String(localized: "\(count) unread")
        }
      }
    let server = serverURL.host(percentEncoded: false) ?? serverURL.absoluteString
    return "\(description) · \(server) · \(updatedAt.formatted(.relative(presentation: .named)))"
  }

  fileprivate var panelSymbol: String {
    switch reason {
    case .awaitingInput: "questionmark.bubble.fill"
    case .failed: "exclamationmark.triangle.fill"
    case .unread: "circle.fill"
    }
  }

  fileprivate var panelTint: NSColor {
    switch reason {
    case .awaitingInput: .systemOrange
    case .failed: .systemRed
    case .unread: .controlAccentColor
    }
  }
}
