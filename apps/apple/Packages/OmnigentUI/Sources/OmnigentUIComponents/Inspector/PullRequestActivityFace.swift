import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

/// A single drawing for the noninteractive activity text with a real, focusable provider link.
final class PullRequestActivityFace: ActivityPlatformView {
  struct Content {
    let activity: PullRequestActivity
    let style: PullRequestActivityStyle
    let heading: NSAttributedString
    let age: NSAttributedString
    let message: NSAttributedString
    let actionTitle: NSAttributedString
    let linkWidth: CGFloat
    let symbol: ActivityPlatformImage?
    let avatar: NSAttributedString?
    let tint: PlatformColor

    init(_ activity: PullRequestActivity, style: PullRequestActivityStyle, dateText: String) {
      self.activity = activity
      self.style = style
      heading = style.text(for: activity)
      age = style.text(dateText, font: style.caption, color: style.secondary)
      message = style.text(activity.message ?? "", font: style.caption, color: style.secondary)
      actionTitle = style.text(activity.link ?? "", font: style.code, color: style.link)
      linkWidth = activity.url == nil ? 0 : max(18, ceil(actionTitle.size().width) + 4)
      switch activity.mark {
      case .symbol(let name):
        symbol = style.symbol(name, color: style.secondary)
        tint = style.secondary
        avatar = nil
      case .avatar(let initial, let hue):
        symbol = nil
        tint =
          hue.map { NativeColor(hue: $0 / 360, saturation: 0.55, brightness: 0.62, alpha: 1) }
          ?? style.secondary.withAlphaComponent(0.2)
        avatar = style.text(
          initial, font: .systemFont(ofSize: 10, weight: .semibold),
          color: hue == nil ? style.secondary : .white)
      }
    }

    var lines: [String] {
      (activity.parts.map(\.text) + [activity.link, age.string, activity.message].compactMap { $0 })
        .filter { !$0.isEmpty }
    }
  }

  let linkButton = ActivityPlatformButton()
  private(set) var content: Content?
  private var metrics: PullRequestActivityLayout?
  private var provider = ""
  private var open: (@MainActor (URL) -> Void)?
  #if os(iOS)
    private lazy var descriptionElement = UIAccessibilityElement(accessibilityContainer: self)
  #endif

  override init(frame: CGRect) {
    super.init(frame: frame)
    addSubview(linkButton)
    #if os(macOS)
      linkButton.isBordered = false
      linkButton.target = self
      linkButton.action = #selector(openLink)
      setAccessibilityElement(true)
      setAccessibilityRole(.group)
    #else
      isOpaque = false
      isAccessibilityElement = false
      descriptionElement.accessibilityTraits = .staticText
      linkButton.addTarget(self, action: #selector(openLink), for: .touchUpInside)
    #endif
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

  func show(
    _ activity: PullRequestActivity, provider: String, style: PullRequestActivityStyle,
    open: (@MainActor (URL) -> Void)?
  ) {
    self.open = open
    let dateText = activity.date.map { Theme.relativeDate($0, now: .now) } ?? ""
    guard
      content?.activity != activity || content?.style != style || content?.age.string != dateText
        || self.provider != provider
    else { return }
    let content = Content(activity, style: style, dateText: dateText)
    self.content = content
    self.provider = provider
    self.metrics = nil
    let external =
      activity.isComment && activity.url != nil
      ? style.symbol("arrow.up.right.square", color: style.link) : nil
    linkButton.isHidden = activity.url == nil
    let actionName = "Open on \(provider)"
    let label = content.lines.joined(separator: ", ")
    #if os(macOS)
      linkButton.attributedTitle = content.actionTitle
      linkButton.image = external
      linkButton.imagePosition = external == nil ? .noImage : .imageOnly
      linkButton.toolTip = actionName
      linkButton.setAccessibilityLabel(
        [activity.link, actionName].compactMap { $0 }.joined(separator: ", "))
      setAccessibilityLabel(label)
      let help = [
        activity.previousSHA, activity.fullSHA,
        activity.date?.formatted(date: .abbreviated, time: .shortened), activity.message,
      ].compactMap { $0 }
      toolTip = help.joined(separator: "\n")
      needsDisplay = true
      needsLayout = true
    #else
      linkButton.setAttributedTitle(content.actionTitle, for: .normal)
      linkButton.setImage(external, for: .normal)
      linkButton.accessibilityLabel = [activity.link, actionName].compactMap { $0 }.joined(
        separator: ", ")
      descriptionElement.accessibilityLabel = label
      accessibilityElements =
        activity.url == nil ? [descriptionElement] : [descriptionElement, linkButton]
      setNeedsDisplay()
      setNeedsLayout()
    #endif
  }

  @objc private func openLink() {
    guard let url = content?.activity.url else { return }
    open?(url)
  }

  func layout(for width: CGFloat) -> PullRequestActivityLayout? {
    guard let content else { return nil }
    if let metrics, metrics.size.width == width { return metrics }
    let metrics = PullRequestActivityLayout(width: max(1, width), content: content)
    self.metrics = metrics
    return metrics
  }

  #if os(macOS)
    @objc var drawnText: String { content?.lines.joined(separator: "\n") ?? "" }
    override var isFlipped: Bool { true }
    override func layout() {
      super.layout()
      linkButton.frame = layout(for: bounds.width)?.action ?? .zero
    }
  #else
    override func layoutSubviews() {
      super.layoutSubviews()
      linkButton.frame = layout(for: bounds.width)?.action ?? .zero
      descriptionElement.accessibilityFrameInContainerSpace = bounds
    }
  #endif

  override func draw(_ rect: CGRect) {
    guard let content, let layout = layout(for: bounds.width) else { return }
    #if os(macOS)
      let context = NSGraphicsContext.current?.cgContext
    #else
      let context = UIGraphicsGetCurrentContext()
    #endif
    let mark = CGRect(
      x: layout.mark.minX, y: layout.mark.midY - layout.mark.width / 2, width: layout.mark.width,
      height: layout.mark.width)
    if let symbol = content.symbol {
      symbol.draw(in: mark.insetBy(dx: 1, dy: 1))
    } else if let avatar = content.avatar {
      context?.setFillColor(content.tint.cgColor)
      context?.fillEllipse(in: mark)
      let size = avatar.size()
      avatar.draw(at: CGPoint(x: mark.midX - size.width / 2, y: mark.midY - size.height / 2))
    }
    content.heading.draw(
      with: layout.heading,
      options: [.usesLineFragmentOrigin, .usesFontLeading, .truncatesLastVisibleLine], context: nil)
    content.age.draw(in: layout.age)
    content.message.draw(in: layout.message)
  }
}
