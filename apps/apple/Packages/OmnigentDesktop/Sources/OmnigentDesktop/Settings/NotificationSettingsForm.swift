import AppKit
import OmnigentPlatform

struct NotificationSettingsForm {
  struct PermissionAction {
    let title: String
    let enabled: Bool
    let perform: () -> Void
  }

  let permission: String
  let permissionAction: PermissionAction?
  @NativeValue var turnEnded: Bool
  @NativeValue var asksForInput: Bool
  @NativeValue var runnerOffline: Bool
  @NativeValue var playSound: Bool
  @NativeValue var sound: String
  let choices: [String]
  let error: String?

  final class Form: NSScrollView {
    var owner: NotificationSettingsTab?
    private let observation = NativeObservation()

    func update(in context: NativeViewContext) {
      observation.observe { [weak self] in
        guard let self, let owner else { return }
        apply(owner.model, in: context)
      }
    }

    private let permission = NSTextField(labelWithString: "")
    private let authorization = NSButton(title: "", target: nil, action: nil)
    private let actionRow = NSStackView()
    private let turnEnded = NSSwitch()
    private let asksForInput = NSSwitch()
    private let runnerOffline = NSSwitch()
    private let playSound = NSSwitch()
    private let sounds = NSPopUpButton(frame: .zero, pullsDown: false)
    private let error = NSTextField(wrappingLabelWithString: "")
    private let soundRow: BackgroundStack
    private lazy var reveal = AppKitSettingsRow(Self.soundID, row: soundRow, control: playSound)
    private var model: NotificationSettingsForm?
    static let soundID = "settings.notifications.play-sound"

    init() {
      soundRow = Self.row("Play sound", control: playSound)
      super.init(frame: .zero)
      drawsBackground = false
      hasVerticalScroller = true
      autohidesScrollers = true
      let column = Column()
      column.orientation = .vertical
      column.alignment = .leading
      column.spacing = 8
      column.edgeInsets = NSEdgeInsets(top: 12, left: 20, bottom: 20, right: 20)
      column.translatesAutoresizingMaskIntoConstraints = false

      configureControls()
      let permissionGroup = Self.group([Self.row("Permission", control: permission), actionRow])
      let notificationGroup = Self.group([
        Self.row("A turn finishes", control: turnEnded),
        Self.row("An agent asks for input", control: asksForInput),
        Self.row("A runner goes offline", control: runnerOffline),
      ])
      let soundGroup = Self.group([soundRow, Self.row("Sound", control: sounds)])
      let footer = NSTextField(
        wrappingLabelWithString:
          "The conversation you are viewing in the frontmost window never notifies.")
      footer.font = .preferredFont(forTextStyle: .caption1)
      footer.textColor = .secondaryLabelColor
      error.font = .preferredFont(forTextStyle: .callout)
      error.textColor = .systemRed
      for view in [
        permissionGroup, Self.heading("Notify when"), notificationGroup, footer,
        Self.heading("Sound"), soundGroup, error,
      ] {
        column.addArrangedSubview(view)
        view.widthAnchor.constraint(equalTo: column.widthAnchor, constant: -40).isActive = true
      }
      column.setCustomSpacing(16, after: permissionGroup)
      column.setCustomSpacing(16, after: footer)
      documentView = column
      NSLayoutConstraint.activate([
        column.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
        column.topAnchor.constraint(equalTo: contentView.topAnchor),
        column.widthAnchor.constraint(equalTo: contentView.widthAnchor),
      ])
    }

    private func configureControls() {
      authorization.bezelStyle = .rounded
      authorization.target = self
      authorization.action = #selector(performPermissionAction)
      actionRow.addArrangedSubview(authorization)
      actionRow.alignment = .centerY
      actionRow.edgeInsets = NSEdgeInsets(top: 4, left: 10, bottom: 4, right: 10)
      playSound.setAccessibilityIdentifier(Self.soundID)
      for toggle in [turnEnded, asksForInput, runnerOffline, playSound] {
        toggle.target = self
        toggle.action = #selector(toggleChanged)
      }
      sounds.target = self
      sounds.action = #selector(soundChanged)
    }

    required init?(coder: NSCoder) { nil }

    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      reveal.revealIfMounted()
    }

    func apply(_ model: NotificationSettingsForm, in environment: NativeViewContext) {
      self.model = model
      if permission.stringValue != model.permission { permission.stringValue = model.permission }
      if let action = model.permissionAction {
        if authorization.title != action.title { authorization.title = action.title }
        authorization.isEnabled = environment.isEnabled && action.enabled
      }
      actionRow.isHidden = model.permissionAction == nil
      for (toggle, value) in [
        (turnEnded, model.turnEnded), (asksForInput, model.asksForInput),
        (runnerOffline, model.runnerOffline), (playSound, model.playSound),
      ] {
        if (toggle.state == .on) != value { toggle.state = value ? .on : .off }
        toggle.isEnabled = environment.isEnabled
      }
      if sounds.itemTitles != model.choices {
        sounds.removeAllItems()
        sounds.addItems(withTitles: model.choices)
      }
      if sounds.titleOfSelectedItem != model.sound { sounds.selectItem(withTitle: model.sound) }
      sounds.isEnabled = environment.isEnabled && model.playSound && !model.choices.isEmpty
      if error.stringValue != model.error ?? "" { error.stringValue = model.error ?? "" }
      error.isHidden = model.error == nil
      soundRow.fill = reveal.update(in: environment)
    }

    @objc private func toggleChanged(_ sender: NSSwitch) {
      guard let model else { return }
      let enabled = sender.state == .on
      switch sender {
      case turnEnded: model.turnEnded = enabled
      case asksForInput: model.asksForInput = enabled
      case runnerOffline: model.runnerOffline = enabled
      case playSound:
        model.playSound = enabled
        sounds.isEnabled = sender.isEnabled && enabled && !model.choices.isEmpty
      default: break
      }
    }

    @objc private func soundChanged() {
      if let title = sounds.titleOfSelectedItem { model?.sound = title }
    }

    @objc private func performPermissionAction() { model?.permissionAction?.perform() }

    private static func heading(_ title: String) -> NSTextField {
      let label = NSTextField(labelWithString: title)
      label.font = .preferredFont(forTextStyle: .headline)
      label.setAccessibilityRole(.init(rawValue: "AXHeading"))
      return label
    }

    private static func row(_ title: String, control: NSView) -> BackgroundStack {
      let label = NSTextField(wrappingLabelWithString: title)
      control.setAccessibilityLabel(title)
      control.setContentHuggingPriority(.required, for: .horizontal)
      label.setContentHuggingPriority(.defaultLow, for: .horizontal)
      let row = BackgroundStack(views: [label, control])
      row.alignment = .centerY
      row.edgeInsets = NSEdgeInsets(top: 5, left: 10, bottom: 5, right: 10)
      row.heightAnchor.constraint(greaterThanOrEqualToConstant: 33).isActive = true
      return row
    }

    private static func group(_ rows: [NSStackView]) -> NSView {
      let group = BackgroundStack()
      group.orientation = .vertical
      group.alignment = .leading
      group.spacing = 0
      group.fill = .controlBackgroundColor
      for row in rows {
        group.addArrangedSubview(row)
        row.widthAnchor.constraint(equalTo: group.widthAnchor).isActive = true
      }
      return group
    }
  }

  private final class BackgroundStack: NSStackView {
    var fill: NSColor? {
      didSet { if oldValue != fill { needsDisplay = true } }
    }

    override func draw(_ dirtyRect: NSRect) {
      if let fill {
        fill.setFill()
        NSBezierPath(roundedRect: bounds, xRadius: 8, yRadius: 8).fill()
      }
      super.draw(dirtyRect)
    }
  }

  private final class Column: NSStackView {
    override var isFlipped: Bool { true }
  }
}
