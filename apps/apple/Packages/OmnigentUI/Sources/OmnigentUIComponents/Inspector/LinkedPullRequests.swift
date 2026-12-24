import Foundation
import OmnigentCoreFFI
import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

extension PullRequestList {
  func activation(for request: PullRequestSummary) -> @MainActor () -> Void {
    let address = request.url
    if let select = actions.select { return { select(address) } }
    let url = URL(string: address)
    return { [open] in if let url { open?(url) } }
  }

  struct Command {
    let title: String
    let symbol: String
    var destructive = false
    let run: @MainActor () -> Void
  }

  func commands(for request: PullRequestSummary) -> [Command] {
    let open = open
    var commands: [Command] = []
    if let url = URL(string: request.url) {
      commands.append(Command(title: "Open in \(providerName)", symbol: "safari") { open?(url) })
      commands.append(
        Command(title: "Copy PR Link", symbol: "link") { Pasteboard.copy(request.url) })
    }
    if let unlink = actions.unlink {
      commands.append(
        Command(title: "Unlink PR", symbol: "minus.circle", destructive: true) {
          unlink(request.url)
        })
    }
    return commands
  }
}

struct LinkedPullRequestBadge: Equatable {
  let text: String
  var symbol: String?
  var color = ThemeColor.secondary
  var help: String?
  var spoken: String?

  static func badges(_ extras: PullRequestRowExtras?, now: Date) -> [Self] {
    guard let extras, !extras.isEmpty else { return [] }
    var values: [Self] = []
    if let size = extras.diffSize {
      values.append(Self(text: size, help: "Added and removed lines"))
    }
    if let count = extras.changedFiles { values.append(Self(text: "\(count) files")) }
    if let date = extras.updatedAt {
      values.append(Self(text: Theme.relativeDate(date, now: now), help: date.formatted()))
    }
    if let offline = extras.offline {
      values.append(Self(text: offline.title, symbol: "moon.zzz", help: offline.hint))
    } else if extras.checksUnavailable {
      values.append(
        Self(text: "Checks unavailable", help: "Checks can’t be read with the signed-in account."))
    }
    if extras.failing > 0 {
      values.append(
        Self(
          text: String(extras.failing), symbol: "xmark.circle.fill", color: .prRed,
          help: "\(extras.failing) failed", spoken: "\(extras.failing) failed"))
    }
    if extras.pending > 0 {
      values.append(
        Self(
          text: String(extras.pending), symbol: "circle.dotted.circle", color: .prAmber,
          help: "\(extras.pending) pending", spoken: "\(extras.pending) pending"))
    }
    return values
  }
}

// MARK: - LinkedPullRequestFace

#if os(macOS)
  typealias LinkedRequestBaseView = NSView
  private typealias RequestTextLabel = NSTextField
#else
  typealias LinkedRequestBaseView = UIView
  private typealias RequestTextLabel = UILabel
#endif

/// Reused native labels fit narrow inspectors and larger type without reserving the badge width.
final class LinkedPullRequestFace: LinkedRequestBaseView {
  #if os(macOS)
    private let stack = NSStackView()
  #else
    private let stack = UIStackView()
  #endif
  private let title = label()
  private let metadata = label()
  private let detail = label()
  private let badges = label()
  private var request: PullRequestSummary?
  private var badgeValues: [LinkedPullRequestBadge] = []
  private var currentStyle: Appearance?
  private(set) var spoken = ""
  private(set) var hints = ""

  override init(frame: CGRect) {
    super.init(frame: frame)
    #if os(macOS)
      stack.orientation = .vertical
      stack.alignment = .leading
      title.maximumNumberOfLines = 2
      setAccessibilityElement(false)
    #else
      stack.axis = .vertical
      stack.alignment = .fill
      title.numberOfLines = 2
      isUserInteractionEnabled = false
      accessibilityElementsHidden = true
    #endif
    stack.spacing = Theme.Spacing.extraSmall
    stack.translatesAutoresizingMaskIntoConstraints = false
    addSubview(stack)
    for row in [title, metadata, detail, badges] {
      stack.addArrangedSubview(row)
      #if os(macOS)
        row.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
      #endif
    }
    NSLayoutConstraint.activate([
      stack.leadingAnchor.constraint(equalTo: leadingAnchor),
      stack.trailingAnchor.constraint(equalTo: trailingAnchor),
      stack.topAnchor.constraint(equalTo: topAnchor),
      stack.bottomAnchor.constraint(equalTo: bottomAnchor),
    ])
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

  private static func label() -> RequestTextLabel {
    #if os(macOS)
      let view = NSTextField(wrappingLabelWithString: "")
      view.setAccessibilityElement(false)
    #else
      let view = UILabel()
      view.numberOfLines = 0
    #endif
    return view
  }

  #if os(macOS)
    @objc var drawnText: String {
      [title, metadata, detail, badges].filter { !$0.isHidden }.map(\.stringValue).joined(
        separator: "\n")
    }

    func measure(width: CGFloat) {
      guard title.preferredMaxLayoutWidth != width else { return }
      for row in [title, metadata, detail, badges] { row.preferredMaxLayoutWidth = width }
    }
  #endif

  /// Rebind the cell only when its display or environment changed.
  func show(
    _ request: PullRequestSummary, extras: PullRequestRowExtras?, appearance: Appearance, now: Date
  ) {
    let values = LinkedPullRequestBadge.badges(extras, now: now)
    guard self.request != request || values != badgeValues || currentStyle != appearance else {
      return
    }
    self.request = request
    currentStyle = appearance
    badgeValues = values
    set(title, appearance.text(request.title, caption: false))
    let status = appearance.fragment(
      request.status.title, symbol: PullRequestStatusIcon.symbol(request.status),
      color: PullRequestStatusIcon.color(request.status))
    let repository = "\(request.repo) \(request.numberLabel)"
    status.append(appearance.text("   \(repository)"))
    set(metadata, status)
    set(detail, appearance.text(request.detail ?? ""))
    let badgesText = NSMutableAttributedString(string: "")
    for value in values {
      if badgesText.length > 0 { badgesText.append(appearance.text("   ")) }
      badgesText.append(appearance.fragment(value.text, symbol: value.symbol, color: value.color))
    }
    set(badges, badgesText)
    let parts = [request.title, request.status.title, repository, request.detail ?? ""]
    spoken = (parts + values.map { $0.spoken ?? $0.text }).filter { !$0.isEmpty }.joined(
      separator: ", ")
    hints = values.compactMap(\.help).joined(separator: "\n")
    #if os(macOS)
      badges.toolTip = hints.isEmpty ? nil : hints
      badges.setAccessibilityIdentifier(extras?.offline == nil ? nil : "pr-row-offline")
    #else
      badges.accessibilityIdentifier = extras?.offline == nil ? nil : "pr-row-offline"
    #endif
  }

  private func set(_ label: RequestTextLabel, _ value: NSAttributedString) {
    #if os(macOS)
      label.attributedStringValue = value
    #else
      label.attributedText = value
    #endif
    label.isHidden = value.length == 0
  }
}

extension LinkedPullRequestFace {
  struct Appearance: Equatable {
    let titleFont: PlatformFont
    let captionFont: PlatformFont
    let primary: PlatformColor
    let secondary: PlatformColor
    private let colors: [ThemeColor: PlatformColor]

    init(_ environment: NativeViewContext) {
      #if os(macOS)
        titleFont = .preferredFont(forTextStyle: .body)
        captionFont = .preferredFont(forTextStyle: .caption1)
      #else
        let traits = UITraitCollection(
          preferredContentSizeCategory: environment.dynamicTypeSize.category)
        titleFont = .preferredFont(forTextStyle: .body, compatibleWith: traits)
        captionFont = .preferredFont(forTextStyle: .caption1, compatibleWith: traits)
      #endif
      primary = ThemeColor.primary.resolve(in: environment)
      secondary = Theme.secondary.resolve(in: environment)
      let tones: [ThemeColor] = [.secondary, .prGreen, .prRed, .prAmber, .prPurple]
      colors = Dictionary(
        uniqueKeysWithValues: tones.map { ($0, $0.resolve(in: environment)) })
    }

    func tint(_ status: PullRequestSummary.Status) -> PlatformColor {
      colors[PullRequestStatusIcon.color(status)] ?? secondary
    }

    func text(_ value: String, caption: Bool = true) -> NSAttributedString {
      NSAttributedString(
        string: value,
        attributes: [
          .font: caption ? captionFont : titleFont, .foregroundColor: caption ? secondary : primary,
        ])
    }

    func fragment(_ value: String, symbol: String?, color: ThemeColor) -> NSMutableAttributedString
    {
      let tone = colors[color] ?? secondary
      let result = NSMutableAttributedString(string: "")
      if let symbol {
        let attachment = NSTextAttachment()
        #if os(macOS)
          attachment.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(paletteColors: [tone]))
        #else
          attachment.image = UIImage(systemName: symbol)?.withTintColor(
            tone, renderingMode: .alwaysOriginal)
        #endif
        attachment.bounds = CGRect(
          x: 0, y: -1, width: captionFont.pointSize, height: captionFont.pointSize)
        result.append(NSAttributedString(attachment: attachment))
        result.append(text(" "))
      }
      result.append(
        NSAttributedString(string: value, attributes: [.font: captionFont, .foregroundColor: tone]))
      return result
    }
  }
}

// MARK: - MacLinkedPullRequestList

/// Cross-platform linked pull request list backed by ``NativeListView``.
struct LinkedPullRequestList: NativeControlConfiguration {
  let source: PullRequestList
  let now: Date

  typealias Coordinator = Void
  typealias Control = LinkedPullRequestListView

  func makeControl(context: Context) -> LinkedPullRequestListView { LinkedPullRequestListView() }

  func refresh(_ view: LinkedPullRequestListView, context: Context) {
    view.update(source, appearance: .init(context.environment), now: now)
  }
}

final class LinkedPullRequestListView: NativeLayoutView {
  let list: NativeListView<Int, String>
  private var source: PullRequestList?
  private var items: [String: PullRequestSummary] = [:]
  private var faceAppearance: LinkedPullRequestFace.Appearance?
  private var now = Date.now

  override init(frame: CGRect) {
    #if os(macOS)
      list = NativeListView(style: .plain, rowHeight: .automatic(estimated: 52))
    #else
      list = NativeListView(style: .plain, rowHeight: .automatic(estimated: 64))
    #endif
    super.init(frame: frame)
    addSubview(list)
    configureList()
  }

  private func configureList() {
    list.reuseID = { _ in "linked-request-cell" }
    list.onActivate = { [weak self] id, _ in
      guard let self, let source = self.source, let item = self.items[id] else { return }
      source.activation(for: item)()
    }
    #if os(macOS)
      list.tableView.setAccessibilityLabel("Linked pull requests")
      list.selectionMode = .single(allowsEmpty: true)
      list.allowsInnerControlFocus = true
      list.activatesOnReturn = true
      list.activatesOnSpace = true
      list.typeSelectString = { [weak self] id in self?.items[id]?.title }
      list.makeRow = { _ in MacLinkedRequestCell() }
      list.configureRow = { [weak self] view, id, state in
        guard let self, let source = self.source, let appearance = self.faceAppearance,
          let item = self.items[id], let cell = view as? MacLinkedRequestCell
        else { return }
        cell.show(item, source: source, appearance: appearance, now: self.now)
        cell.measure(width: state.width)
      }
      list.onWidthChanged = { view, width in
        (view as? MacLinkedRequestCell)?.measure(width: width)
      }
    #else
      list.tableView.accessibilityLabel = "Linked pull requests"
      list.selectionMode = .none
      list.activationPolicy = .singleClick
      list.makeUIKitCell = { _, key in
        MobileLinkedRequestCell(style: .default, reuseIdentifier: key)
      }
      list.configureUIKitCell = { [weak self] cell, id, _ in
        guard let self, let source = self.source, let appearance = self.faceAppearance,
          let item = self.items[id], let cell = cell as? MobileLinkedRequestCell
        else { return }
        cell.show(item, source: source, appearance: appearance, now: self.now)
      }
      list.contextMenu = { [weak self] id in
        guard let self, let source = self.source, let item = self.items[id] else { return [] }
        return source.commands(for: item).map { command in
          NativeListAction(
            title: command.title, symbol: command.symbol, isDestructive: command.destructive,
            separatorBefore: command.destructive, perform: command.run)
        }
      }
    #endif
  }

  func update(_ next: PullRequestList, appearance: LinkedPullRequestFace.Appearance, now: Date) {
    source = next
    items = Dictionary(next.pullRequests.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    self.faceAppearance = appearance
    self.now = now
    list.apply(rows: next.pullRequests.map(\.id))
  }
}

#if os(macOS)
  /// Kept for Composer's pull request preview table until Composer migrates onto ``NativeListView``.
  final class LinkedRequestTable: NSTableView {
    var activate: ((Int) -> Void)?
    override func validateProposedFirstResponder(_ responder: NSResponder, for event: NSEvent?)
      -> Bool
    {
      if responder is InspectorMenuButton { return true }
      return super.validateProposedFirstResponder(responder, for: event)
    }

    override func keyDown(with event: NSEvent) {
      guard selectedRow >= 0, ["\r", " ", "\u{3}"].contains(event.charactersIgnoringModifiers),
        event.modifierFlags.isDisjoint(with: [.command, .control, .option, .shift])
      else {
        super.keyDown(with: event)
        return
      }
      activate?(selectedRow)
    }
  }

  final class MacLinkedRequestCell: NSTableCellView {
    let face = LinkedPullRequestFace()
    let primary = InspectorMenuButton()
    let more = InspectorMenuButton()
    private var open: (() -> Void)?
    private var commands: [PullRequestList.Command] = []
    private static let menuWidth: CGFloat = 26

    override init(frame: NSRect) {
      super.init(frame: frame)
      for view in [face, primary, more] {
        view.translatesAutoresizingMaskIntoConstraints = false
        addSubview(view)
      }
      for button in [primary, more] {
        button.isBordered = false
        button.target = self
        button.menuProvider = { [weak self] in self?.actionsMenu() }
      }
      primary.title = ""
      primary.action = #selector(activate)
      more.image = NSImage(systemSymbolName: "ellipsis.circle", accessibilityDescription: nil)
      more.imagePosition = .imageOnly
      more.action = #selector(showActions)
      more.toolTip = "More actions"
      let edge = Theme.Spacing.small
      NSLayoutConstraint.activate([
        face.leadingAnchor.constraint(equalTo: leadingAnchor, constant: edge),
        face.trailingAnchor.constraint(equalTo: more.leadingAnchor, constant: -edge),
        face.topAnchor.constraint(equalTo: topAnchor, constant: edge),
        face.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -edge),
        primary.leadingAnchor.constraint(equalTo: leadingAnchor),
        primary.trailingAnchor.constraint(equalTo: more.leadingAnchor),
        primary.topAnchor.constraint(equalTo: topAnchor),
        primary.bottomAnchor.constraint(equalTo: bottomAnchor),
        more.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -edge),
        more.widthAnchor.constraint(equalToConstant: Self.menuWidth),
        more.topAnchor.constraint(equalTo: topAnchor, constant: edge),
      ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    func measure(width: CGFloat) {
      face.measure(width: max(1, width - 3 * Theme.Spacing.small - Self.menuWidth))
    }

    func show(
      _ item: PullRequestSummary, source: PullRequestList,
      appearance: LinkedPullRequestFace.Appearance, now: Date
    ) {
      face.show(item, extras: source.rows[item.url], appearance: appearance, now: now)
      open = source.activation(for: item)
      commands = source.commands(for: item)
      primary.toolTip = item.url
      primary.setAccessibilityIdentifier("pr-\(item.id)")
      primary.setAccessibilityLabel(face.spoken)
      primary.setAccessibilityHelp(
        ([item.url, face.hints].filter { !$0.isEmpty }).joined(separator: "\n"))
      more.setAccessibilityIdentifier("pr-actions-\(item.id)")
      more.setAccessibilityLabel("Actions for \(item.numberLabel)")
    }

    @objc private func activate() { open?() }
    @objc private func showActions() {
      actionsMenu()?.popUp(positioning: nil, at: NSPoint(x: 0, y: more.bounds.maxY), in: more)
    }

    override func menu(for event: NSEvent) -> NSMenu? { actionsMenu() }

    private func actionsMenu() -> NSMenu? {
      guard !commands.isEmpty else { return nil }
      let menu = NSMenu()
      for command in commands {
        if command.destructive && !menu.items.isEmpty { menu.addItem(.separator()) }
        let entry = menu.addItem(
          withTitle: command.title, action: #selector(performCommand(_:)), keyEquivalent: "")
        entry.image = NSImage(systemSymbolName: command.symbol, accessibilityDescription: nil)
        entry.target = self
        entry.representedObject = command
      }
      return menu
    }

    @objc private func performCommand(_ sender: NSMenuItem) {
      (sender.representedObject as? PullRequestList.Command)?.run()
    }
  }
#else
  final class MobileLinkedRequestCell: UITableViewCell {
    let face = LinkedPullRequestFace(frame: .zero)
    let primary = UIButton(type: .custom)
    let more = UIButton(type: .system)
    private var open: (() -> Void)?

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
      super.init(style: style, reuseIdentifier: reuseIdentifier)
      backgroundColor = .clear
      isAccessibilityElement = false
      for view in [face, primary, more] {
        view.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(view)
      }
      primary.addTarget(self, action: #selector(activate), for: .touchUpInside)
      more.setImage(UIImage(systemName: "ellipsis.circle"), for: .normal)
      more.showsMenuAsPrimaryAction = true
      accessibilityElements = [primary, more]
      let edge = Theme.Spacing.small
      NSLayoutConstraint.activate([
        face.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: edge),
        face.trailingAnchor.constraint(equalTo: more.leadingAnchor, constant: -edge),
        face.topAnchor.constraint(equalTo: contentView.topAnchor, constant: edge),
        face.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -edge),
        primary.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
        primary.trailingAnchor.constraint(equalTo: more.leadingAnchor),
        primary.topAnchor.constraint(equalTo: contentView.topAnchor),
        primary.bottomAnchor.constraint(equalTo: contentView.bottomAnchor),
        more.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
        more.widthAnchor.constraint(equalToConstant: 44),
        more.heightAnchor.constraint(equalToConstant: 44),
        more.topAnchor.constraint(equalTo: contentView.topAnchor),
      ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    func show(
      _ item: PullRequestSummary, source: PullRequestList,
      appearance: LinkedPullRequestFace.Appearance, now: Date
    ) {
      face.show(item, extras: source.rows[item.url], appearance: appearance, now: now)
      open = source.activation(for: item)
      primary.accessibilityIdentifier = "pr-\(item.id)"
      primary.accessibilityLabel = face.spoken
      primary.accessibilityHint = ([item.url, face.hints].filter { !$0.isEmpty }).joined(
        separator: "\n")
      more.accessibilityIdentifier = "pr-actions-\(item.id)"
      more.accessibilityLabel = "Actions for \(item.numberLabel)"
      more.menu = Self.menu(source.commands(for: item))
    }

    @objc private func activate() { open?() }

    static func menu(_ commands: [PullRequestList.Command]) -> UIMenu {
      UIMenu(
        children: commands.map { command in
          UIAction(
            title: command.title, image: UIImage(systemName: command.symbol),
            attributes: command.destructive ? [.destructive] : []
          ) { _ in command.run() }
        })
    }
  }
#endif
