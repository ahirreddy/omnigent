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

typealias LinkedRequestBaseView = NativeView

/// Reused native labels fit narrow inspectors and larger type without reserving the badge width.
final class LinkedPullRequestFace: NativeLayoutView {
  private let stack = NativeStack(spacing: Theme.Spacing.extraSmall)
  private let title = NativeLabel(lines: 2)
  private let metadata = NativeLabel(lines: 0)
  private let detail = NativeLabel(lines: 0)
  private let badges = NativeLabel(lines: 0)
  private var request: PullRequestSummary?
  private var badgeValues: [LinkedPullRequestBadge] = []
  private var currentStyle: Appearance?
  private(set) var spoken = ""
  private(set) var hints = ""

  override init(frame: CGRect) {
    super.init(frame: frame)
    configureAccessibility(isElement: false)
    #if os(iOS)
      isUserInteractionEnabled = false
      accessibilityElementsHidden = true
    #endif
    for row in [title, metadata, detail, badges] {
      row.configureAccessibility(isElement: false)
      stack.append(row)
    }
    addSubview(stack)
  }

  #if os(macOS)
    @objc var drawnText: String {
      [title, metadata, detail, badges].filter { !$0.isHidden }.map(\.value).joined(
        separator: "\n")
    }
  #endif

  override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    stack.preferredSize(in: limit)
  }

  override func arrange(in rect: CGRect) {
    stack.place(in: rect)
  }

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
    badges.setToolTip(hints.isEmpty ? nil : hints)
    badges.identify(extras?.offline == nil ? nil : "pr-row-offline")
    invalidateMeasurement()
  }

  private func set(_ label: NativeLabel, _ value: NSAttributedString) {
    label.attributedText = value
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
      titleFont = environment.font(.body)
      captionFont = environment.font(.caption1)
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
        attachment.image = NativeImage.symbol(symbol, pointSize: captionFont.pointSize, tint: tone)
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

// MARK: - LinkedPullRequestList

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
    list.reuseID = { _ in "linked-request-cell" }
    list.tableView.configureAccessibility(label: "Linked pull requests")
    list.onActivate = { [weak self] id, _ in
      guard let self, let source = self.source, let item = self.items[id] else { return }
      source.activation(for: item)()
    }
    list.contextMenu = { [weak self] id in
      guard let self, let source = self.source, let item = self.items[id] else { return [] }
      return source.commands(for: item).map { command in
        NativeListAction(
          title: command.title, symbol: command.symbol, isDestructive: command.destructive,
          separatorBefore: command.destructive, perform: command.run)
      }
    }
    #if os(macOS)
      list.selectionMode = .single(allowsEmpty: true)
      list.allowsInnerControlFocus = true
      list.activatesOnReturn = true
      list.activatesOnSpace = true
      list.typeSelectString = { [weak self] id in self?.items[id]?.title }
    #else
      list.selectionMode = .none
      list.activationPolicy = .singleClick
    #endif
    list.makeRow = { _ in LinkedRequestRowView(frame: .zero) }
    list.configureRow = { [weak self] view, id, state in
      guard let self, let source = self.source, let appearance = self.faceAppearance,
        let item = self.items[id], let cell = view as? LinkedRequestRowView
      else { return }
      cell.show(item, source: source, appearance: appearance, now: self.now)
      cell.measure(width: state.width)
    }
    list.onWidthChanged = { view, width in
      (view as? LinkedRequestRowView)?.measure(width: width)
    }
  }

  func update(_ next: PullRequestList, appearance: LinkedPullRequestFace.Appearance, now: Date) {
    source = next
    items = Dictionary(next.pullRequests.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    self.faceAppearance = appearance
    self.now = now
    list.apply(rows: next.pullRequests.map(\.id))
  }
}

private final class LinkedRequestRowView: NativeLayoutView {
  let face = LinkedPullRequestFace(frame: .zero)
  let primary = ContentButton(frame: .zero)
  let more = NativeMenuButton()
  private var open: (() -> Void)?
  private var commands: [PullRequestList.Command] = []
  #if os(macOS)
    private static let menuWidth: CGFloat = 26
    private static let menuHeight: CGFloat = 26
    private lazy var rowHeight = heightAnchor.constraint(equalToConstant: 48)
  #else
    private static let menuWidth: CGFloat = 44
    private static let menuHeight: CGFloat = 44
  #endif

  override init(frame: CGRect) {
    super.init(frame: frame)
    for view in [face, primary, more] as [NativeView] { addSubview(view) }
    #if os(macOS)
      primary.title = ""
      primary.isBordered = false
      primary.target = self
      primary.action = #selector(activate)
      rowHeight.isActive = true
    #else
      isAccessibilityElement = false
      primary.addTarget(self, action: #selector(activate), for: .touchUpInside)
      accessibilityElements = [primary, more]
    #endif
    more.show("More actions", symbol: "ellipsis.circle", iconOnly: true, help: "More actions")
    more.items = { [weak self] in self?.menuItems() ?? [] }
    let menuBuilder: @MainActor () -> [NativeMenuItem] = { [weak self] in
      self?.menuItems() ?? []
    }
    attachContextMenu(menuBuilder)
    primary.attachContextMenu(menuBuilder)
  }

  func show(
    _ item: PullRequestSummary, source: PullRequestList,
    appearance: LinkedPullRequestFace.Appearance, now: Date
  ) {
    face.show(item, extras: source.rows[item.url], appearance: appearance, now: now)
    open = source.activation(for: item)
    commands = source.commands(for: item)
    primary.setToolTip(item.url)
    primary.configureAccessibility(
      id: "pr-\(item.id)", label: face.spoken,
      help: [item.url, face.hints].filter { !$0.isEmpty }.joined(separator: "\n"))
    more.identify("pr-actions-\(item.id)", label: "Actions for \(item.numberLabel)")
    invalidateMeasurement()
  }

  func measure(width: CGFloat) {
    guard width > 0 else { return }
    let height = preferredSize(in: .init(width: width)).height
    #if os(macOS)
      if rowHeight.constant != height { rowHeight.constant = height }
    #endif
    requestLayout()
  }

  override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    let width = limit.width ?? bounds.width
    let edge = Theme.Spacing.small
    let faceWidth = max(1, width - 3 * edge - Self.menuWidth)
    let faceHeight = face.preferredSize(in: .init(width: faceWidth)).height
    return CGSize(width: width, height: ceil(max(Self.menuHeight, faceHeight) + 2 * edge))
  }

  override func arrange(in rect: CGRect) {
    let edge = Theme.Spacing.small
    let rtl = isLayoutRightToLeft
    let moreX = rtl ? edge : max(0, rect.width - edge - Self.menuWidth)
    let primaryWidth = max(0, rect.width - edge - Self.menuWidth)
    let faceWidth = max(0, primaryWidth - 2 * edge)
    face.place(
      x: rtl ? moreX + Self.menuWidth + edge : edge, y: edge,
      width: faceWidth, height: max(0, rect.height - 2 * edge))
    primary.place(
      x: rtl ? moreX + Self.menuWidth : 0, y: 0, width: primaryWidth, height: rect.height)
    more.place(x: moreX, y: edge, width: Self.menuWidth, height: Self.menuHeight)
  }

  private func menuItems() -> [NativeMenuItem] {
    commands.enumerated().map { index, command in
      NativeMenuItem(
        title: command.title, symbol: command.symbol, isDestructive: command.destructive,
        separatorBefore: command.destructive && index > 0, perform: command.run)
    }
  }

  @objc private func activate() { open?() }
}
