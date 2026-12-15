#if os(macOS)
  import AppKit
  import OmnigentUIComponents
  import OmnigentPlatform

  struct SessionlessNewTabPanel: PageContent {
    let tabs: WindowTabs
    let close: () -> Void

    private var panel: MacAttachedPanel<SessionlessTabPanel> {
      let options = tabs.sessionlessTabOptions()
      let issue = tabs.session.remoteBrowserLaunchIssue
      return MacAttachedPanel { dismiss in
        SessionlessTabPanel(dismiss: dismiss)
      } update: { panel, environment in
        panel.show(
          options, issue: issue,
          locale: environment.locale, newSession: { tabs.groups.show(.newSession) },
          choose: { tabs.openRemoteBrowserFromPicker(in: $0) })
      } dismissed: {
        close()
      }
    }

    func makeView(in context: NativeViewContext) -> NativeView {
      panel.makeView(in: context)
    }

    func update(_ view: NativeView, in context: NativeViewContext) {
      (view as? BoundControl<MacAttachedPanel<SessionlessTabPanel>>)?.apply(panel, in: context)
    }
  }

  final class SessionlessTabPanel: NSPanel, NSSearchFieldDelegate {
    let search = NSSearchField()
    let choices = SessionlessTabList()
    private let heading = NSTextField(labelWithString: "")
    private let done = NSButton()
    private let newSession = NSButton()
    private let browser = NSTextField(labelWithString: "")
    private let instruction = NSTextField(wrappingLabelWithString: "")
    private let dismiss: MacAttachedPanel<SessionlessTabPanel>.Dismiss
    private var create: (() -> Void)?

    init(dismiss: @escaping MacAttachedPanel<SessionlessTabPanel>.Dismiss) {
      self.dismiss = dismiss
      super.init(
        contentRect: CGRect(x: 0, y: 0, width: 440, height: 420),
        styleMask: [.titled, .resizable], backing: .buffered, defer: false)
      contentMinSize = NSSize(width: 370, height: 320)
      isReleasedWhenClosed = false
      isRestorable = false
      setAccessibilityIdentifier("newtab-session-picker")
      initialFirstResponder = search
      search.delegate = self
      search.sendsSearchStringImmediately = true
      search.setAccessibilityIdentifier("newtab-session-search")
      done.target = self
      done.action = #selector(finish)
      done.bezelStyle = .push
      newSession.target = self
      newSession.action = #selector(createSession)
      newSession.bezelStyle = .push
      newSession.imagePosition = .imageLeading
      newSession.image = NSImage(
        systemSymbolName: "square.and.pencil", accessibilityDescription: nil)
      heading.font = .preferredFont(forTextStyle: .title2)
      heading.setAccessibilityRole(.init(rawValue: "AXHeading"))
      heading.cell?.setAccessibilityRole(.init(rawValue: "AXHeading"))
      browser.font = .preferredFont(forTextStyle: .headline)
      instruction.font = .preferredFont(forTextStyle: .callout)
      instruction.textColor = .secondaryLabelColor
      makeContent()
    }

    private func makeContent() {
      let header = NSStackView(views: [heading, NSView(), done])
      let line = NSBox()
      line.boxType = .separator
      let icon = NSImageView()
      icon.image = NSImage(
        systemSymbolName: TabKind.remoteBrowser.systemImage, accessibilityDescription: nil)
      icon.setAccessibilityElement(false)
      let browserHeading = NSStackView(views: [icon, browser])
      let column = NSStackView(views: [
        header, newSession, line, browserHeading, instruction, search, choices,
      ])
      column.orientation = .vertical
      column.alignment = .leading
      column.spacing = 12
      column.edgeInsets = NSEdgeInsets(top: 16, left: 16, bottom: 16, right: 16)
      contentView = column
      for fullWidth in [header, line, instruction, search, choices] as [NSView] {
        fullWidth.widthAnchor.constraint(equalTo: column.widthAnchor, constant: -32).isActive = true
      }
      choices.setContentHuggingPriority(.defaultLow, for: .vertical)
    }

    func show(
      _ options: [SessionlessTabOption], issue: RemoteBrowserLaunchIssue?, locale: Locale,
      newSession: @escaping () -> Void, choose: @escaping (String) -> Void
    ) {
      create = newSession
      let name = String(localized: "New Tab", locale: locale)
      title = name
      heading.stringValue = name
      done.title = String(localized: "Done", locale: locale)
      self.newSession.title = String(localized: "New Session", locale: locale)
      browser.stringValue = String(localized: "Remote Browser", locale: locale)
      instruction.stringValue =
        issue?.detail
        ?? String(
          localized: "Choose the session whose host will stream the browser.", locale: locale)
      search.placeholderString = String(localized: "Find a session", locale: locale)
      search.setAccessibilityLabel(search.placeholderString)
      choices.show(options, enabled: issue != .missingConnector, locale: locale) { [weak self] id in
        self?.dismiss { choose(id) }
      }
    }

    func controlTextDidChange(_ note: Notification) { choices.filter(search.stringValue) }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy command: Selector) -> Bool
    {
      switch command {
      case #selector(NSResponder.moveDown(_:)): choices.move(1)
      case #selector(NSResponder.moveUp(_:)): choices.move(-1)
      case #selector(NSResponder.insertNewline(_:)): choices.activateSelection()
      case #selector(NSResponder.cancelOperation(_:)): cancelOperation(nil)
      default: return false
      }
      return true
    }

    @objc private func createSession() { dismiss(create) }
    @objc private func finish() { dismiss(nil) }
    override func cancelOperation(_ sender: Any?) { dismiss(nil) }
  }
#endif
