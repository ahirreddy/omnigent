#if os(macOS)
  import AppKit
  import OmnigentPlatform

  final class MacBrowserEngineControl: NSView {
    private let popup = NSPopUpButton(frame: .zero, pullsDown: false)
    private let row: BrowsingControlRow
    private let warning = BrowserLabel.browserLabel("", lines: 0)
    private var choices: [BrowserEngineKind] = []
    private var preferences: BrowserPreferences?
    private var localizedLabel: String?
    private var fill: NSColor?
    private var rtl = false
    private lazy var search = AppKitSettingsRow("settings.browserEngine", row: row, control: popup)
    override var isFlipped: Bool { true }

    init() {
      row = BrowsingControlRow(control: popup)
      super.init(frame: .zero)
      popup.target = self
      popup.action = #selector(changed)
      popup.browserID("settings.browserEngine")
      warning.textColor = .systemRed
      warning.font = .preferredFont(forTextStyle: .caption1)
      addSubview(row)
      addSubview(warning)
    }

    required init?(coder: NSCoder) { nil }

    func apply(
      _ preferences: BrowserPreferences, provider: any BrowserEngineProvider,
      in context: NativeViewContext
    ) {
      self.preferences = preferences
      let title = String(localized: "Browser engine", locale: context.locale)
      if title != localizedLabel {
        localizedLabel = title
        row.label(title)
      }
      let engines = provider.offeredEngines
      if choices != engines {
        choices = engines
        popup.removeAllItems()
        popup.addItems(withTitles: choices.map(\.displayName))
      }
      let index = choices.firstIndex(of: preferences.engine) ?? -1
      if popup.indexOfSelectedItem != index { popup.selectItem(at: index) }
      popup.isEnabled = context.isEnabled
      rtl = context.isRightToLeft
      if case .unavailable(let error) = provider.availability(of: preferences.engine) {
        warning.stringValue = error.localizedDescription
        warning.isHidden = false
      } else {
        warning.isHidden = true
      }
      needsLayout = true
      let highlight = search.update(in: context)
      if highlight != fill {
        fill = highlight
        needsDisplay = true
      }
    }

    func height(at width: CGFloat) -> CGFloat {
      row.height(at: width)
        + (warning.isHidden ? 0 : warning.contentSizeThatFits(width: width).height + 8)
    }

    override func layout() {
      super.layout()
      row.frame = CGRect(x: 0, y: 0, width: bounds.width, height: row.height(at: bounds.width))
      row.place(rtl: rtl)
      guard !warning.isHidden else { return }
      warning.frame = CGRect(
        x: 0, y: row.frame.maxY + 8, width: bounds.width,
        height: warning.contentSizeThatFits(width: bounds.width).height)
    }

    override func draw(_ dirtyRect: NSRect) {
      if let fill {
        fill.setFill()
        NSBezierPath(roundedRect: row.frame, xRadius: 6, yRadius: 6).fill()
      }
    }

    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      search.revealIfMounted()
    }

    @objc private func changed() {
      let index = popup.indexOfSelectedItem
      guard choices.indices.contains(index) else { return }
      preferences?.engine = choices[index]
    }
  }

  final class MacBrowserProfileRow: NSView {
    private let label = NSTextField(labelWithString: "")
    private let chip = BrowserProfileChip(profile: nil)
    private let manage = BrowserButton("Manage…", identifier: "settings.browser.profiles")
    private var rtl = false

    init() {
      super.init(frame: .zero)
      for view in [label, chip, manage] as [NSView] { addSubview(view) }
    }

    required init?(coder: NSCoder) { nil }

    func update(_ browser: BrowserEnvironment, context: NativeViewContext) {
      label.stringValue = String(localized: "Profiles", locale: context.locale)
      chip.setProfile(browser.profiles.defaultProfile)
      manage.title = String(localized: "Manage…", locale: context.locale)
      manage.isEnabled = context.isEnabled
      manage.pressed = { [weak self] in
        guard let self else { return }
        let manager = BrowserProfileManagerView(environment: browser)
        BrowserSheets.present(manager, from: self, width: 520, height: 420)
      }
      rtl = context.isRightToLeft
      needsLayout = true
    }

    override func layout() {
      super.layout()
      let button = manage.intrinsicContentSize
      manage.frame = CGRect(
        x: rtl ? 0 : bounds.width - button.width,
        y: floor(bounds.midY - button.height / 2), width: button.width, height: button.height)
      let caption = label.intrinsicContentSize
      label.frame = CGRect(
        x: rtl ? bounds.width - caption.width : 0,
        y: floor(bounds.midY - caption.height / 2), width: caption.width, height: caption.height)
      let available = max(0, bounds.width - caption.width - button.width - 20)
      let width = min(available, chip.intrinsicContentSize.width)
      chip.isHidden = width < 22
      chip.frame = CGRect(
        x: rtl ? manage.frame.maxX + 8 : manage.frame.minX - 8 - width,
        y: floor(bounds.midY - 11), width: width, height: 22)
    }
  }
#endif
