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

final class LinkedPullRequestFace: NativeLayoutView {
  struct Appearance: Equatable {
    let titleFont: PlatformFont
    let captionFont: PlatformFont
    let primary: PlatformColor
    let secondary: PlatformColor
    private let colors: [ThemeColor: PlatformColor]

    init(_ environment: NativeViewContext) {
      (titleFont, captionFont) = (environment.font(.body), environment.font(.caption1))
      primary = ThemeColor.primary.resolve(in: environment)
      secondary = Theme.secondary.resolve(in: environment)
      let tones: [ThemeColor] = [.secondary, .prGreen, .prRed, .prAmber, .prPurple]
      colors = Dictionary(uniqueKeysWithValues: tones.map { ($0, $0.resolve(in: environment)) })
    }

    func tint(_ status: PullRequestSummary.Status) -> PlatformColor {
      colors[PullRequestStatusIcon.color(status)] ?? secondary
    }

    func text(_ value: String, caption: Bool = true) -> NSAttributedString {
      prText(value, font: caption ? captionFont : titleFont, color: caption ? secondary : primary)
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
      result.append(prText(value, font: captionFont, color: tone))
      return result
    }
  }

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
    hideFromAccessibilityTree()
    for row in [title, metadata, detail, badges] {
      row.configureAccessibility(isElement: false)
      stack.append(row)
    }
    addSubview(stack)
  }

  @objc var drawnText: String {
    [title, metadata, detail, badges].filter { !$0.isHidden }.map(\.value).joined(separator: "\n")
  }

  override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    stack.preferredSize(in: limit)
  }

  func show(
    _ request: PullRequestSummary, extras: PullRequestRowExtras?, appearance: Appearance, now: Date
  ) {
    let values = LinkedPullRequestBadge.badges(extras, now: now)
    guard self.request != request || values != badgeValues || currentStyle != appearance else {
      return
    }
    (self.request, currentStyle, badgeValues) = (request, appearance, values)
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
    (label.attributedText, label.isHidden) = (value, value.length == 0)
  }
}

final class LinkedPullRequestListView: NativeLayoutView {
  let list = NativeListView<Int, String>(
    style: .plain, rowHeight: .automatic(estimated: platformValue(mac: 52, ios: 64)))
  private(set) var source: PullRequestList?
  private var items: [String: PullRequestSummary] = [:]
  private var faceAppearance: LinkedPullRequestFace.Appearance?
  private var now = Date.now

  override init(frame: CGRect) {
    super.init(frame: frame)
    addSubview(list)
    prConfigureList(list, label: "Linked pull requests", reuseID: "linked-request-cell")
    list.activationPolicy = platformValue(mac: .none, ios: .singleClick)
    list.allowsInnerControlFocus = true
    list.typeSelectString = { [weak self] id in self?.items[id]?.title }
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
    list.makeRow = { _ in LinkedRequestRowView() }
    list.configureRow = { [weak self] view, id, state in
      guard let self, let source = self.source, let appearance = self.faceAppearance,
        let item = self.items[id], let cell = view as? LinkedRequestRowView
      else { return }
      cell.show(item, source: source, appearance: appearance, now: self.now)
      cell.measure(width: state.width)
    }
    list.onWidthChanged = { view, width in (view as? LinkedRequestRowView)?.measure(width: width) }
  }

  func update(_ next: PullRequestList, environment: NativeViewContext, now: Date) {
    source = next
    items = Dictionary(
      next.pullRequests.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    (faceAppearance, self.now) = (.init(environment), now)
    list.apply(rows: next.pullRequests.map(\.id))
  }
}

private final class LinkedRequestRowView: InspectorMeasuredRow {
  private static let menuSide: CGFloat = platformValue(mac: 26, ios: 44)
  let face = LinkedPullRequestFace()
  let primary = ContentButton(frame: .zero)
  let more = NativeMenuButton()
  private let rowStack = prRow(insets: .init(Theme.Spacing.small), alignment: .start)
  private var open: (() -> Void)?
  private var commands: [PullRequestList.Command] = []

  override init(frame: CGRect) {
    super.init(frame: frame)
    rowStack.append(face, share: 1)
    rowStack.append(SizedContent(more, width: Self.menuSide, height: Self.menuSide))
    addSubview(rowStack)
    addSubview(primary)
    enableMeasuredHeight(48)
    primary.configurePlainPress(target: self, action: #selector(activate))
    configureAccessibility(isElement: false)
    setAccessibleElements([primary, more])
    more.show("More actions", symbol: "ellipsis.circle", iconOnly: true, help: "More actions")
    let menuBuilder: @MainActor () -> [NativeMenuItem] = { [weak self] in self?.menuItems() ?? [] }
    more.items = menuBuilder
    attachContextMenu(menuBuilder)
    primary.attachContextMenu(menuBuilder)
  }

  func show(
    _ item: PullRequestSummary, source: PullRequestList,
    appearance: LinkedPullRequestFace.Appearance, now: Date
  ) {
    face.show(item, extras: source.rows[item.url], appearance: appearance, now: now)
    (open, commands) = (source.activation(for: item), source.commands(for: item))
    primary.setToolTip(item.url)
    primary.configureAccessibility(
      id: "pr-\(item.id)", label: face.spoken,
      help: [item.url, face.hints].filter { !$0.isEmpty }.joined(separator: "\n"))
    more.identify("pr-actions-\(item.id)", label: "Actions for \(item.numberLabel)")
    invalidateMeasurement()
  }

  func measure(width: CGFloat) {
    guard width > 0 else { return }
    setMeasuredHeight(preferredSize(in: .init(width: width)).height)
    requestLayout()
  }

  override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    let size = rowStack.preferredSize(in: limit)
    return CGSize(
      width: limit.width ?? size.width,
      height: ceil(max(Self.menuSide + 2 * Theme.Spacing.small, size.height)))
  }

  override func arrange(in rect: CGRect) {
    rowStack.place(in: rect)
    rowStack.layoutNow()
    let edge = Theme.Spacing.small
    primary.place(
      x: face.frame.minX - edge, y: 0, width: face.frame.width + 2 * edge, height: rect.height)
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
