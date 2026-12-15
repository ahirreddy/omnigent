import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

final class CommentBody: WorkspaceSurface {
  #if os(macOS)
    private let text = WorkspaceLabel(style: .small)
  #else
    private let text = UITextView()
  #endif
  private let more = WorkspaceButton("Show more", id: "workspace.comment.expand")
  private var expanded = false
  private var long = false
  var toggle: (() -> Void)?

  override init(frame: CGRect) {
    super.init(frame: frame)
    addSubview(text)
    more.invoke = { [weak self] in self?.toggle?() }
    #if os(macOS)
      text.isSelectable = true
      more.isBordered = false
      more.contentTintColor = .controlAccentColor
      more.controlSize = .small
    #else
      text.textContainerInset = .zero
      text.textContainer.lineFragmentPadding = 0
      text.font = .preferredFont(forTextStyle: .callout)
      text.adjustsFontForContentSizeCategory = true
      text.isScrollEnabled = false
      text.isSelectable = true
      text.isEditable = false
      text.backgroundColor = .clear
    #endif
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

  func show(_ body: String, expanded: Bool, context: NativeViewContext) {
    use(context)
    self.expanded = expanded
    long = body.count > 240 || body.count { $0 == "\n" } >= 4
    #if os(macOS)
      text.value = body
      text.maximumNumberOfLines = expanded ? 0 : 4
    #else
      if text.text != body { text.text = body }
      text.textContainer.maximumNumberOfLines = expanded ? 0 : 4
    #endif
    display(more, when: long)
    more.rename(expanded ? "Show less" : "Show more")
    more.isEnabled = context.isEnabled
  }

  func moreButtonHit(_ point: CGPoint) -> Bool { long && more.frame.contains(point) }

  override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    let width = max(1, limit.width ?? bounds.width)
    #if os(macOS)
      let measured = text.height(for: width)
      let line = ceil(WorkspaceTextStyle.small.font.boundingRectForFont.height)
    #else
      let measured = ceil(
        text.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude)).height)
      let line = ceil(text.font?.lineHeight ?? 20)
    #endif
    let height = expanded ? measured : min(measured, line * 4 + 2)
    return CGSize(width: width, height: height + (long ? 2 + more.intrinsicContentSize.height : 0))
  }

  override func placeContents() {
    let button = more.intrinsicContentSize
    let titleHeight = bounds.height - (long ? button.height + 2 : 0)
    text.place(x: 0, y: 0, width: bounds.width, height: titleHeight)
    position(
      more, leading: 0, top: titleHeight + 2, width: min(bounds.width, button.width),
      height: button.height)
  }
}

final class CommentAuthor: WorkspaceSurface {
  private let avatar = WorkspaceLabel(style: .caption, lines: 1)
  private let author = WorkspaceLabel(style: .caption, secondary: true, lines: 1)
  private let time = WorkspaceLabel(style: .caption, secondary: true, lines: 1)
  private let sent = WorkspaceLabel("Sent", style: .caption, lines: 1)
  private var isSent = false

  override init(frame: CGRect) {
    super.init(frame: frame)
    avatar.align(.center)
    avatar.font = .systemFont(ofSize: 9, weight: .semibold)
    avatar.textColor = .white
    sent.align(.center)
    #if os(macOS)
      avatar.wantsLayer = true
      avatar.layer?.cornerRadius = 8
      avatar.setAccessibilityElement(false)
      sent.wantsLayer = true
      sent.layer?.backgroundColor = NSColor.quaternaryLabelColor.cgColor
      sent.layer?.cornerRadius = 4
    #else
      avatar.layer.cornerRadius = 8
      avatar.layer.masksToBounds = true
      avatar.isAccessibilityElement = false
      sent.backgroundColor = .quaternarySystemFill
      sent.layer.cornerRadius = 4
      sent.layer.masksToBounds = true
    #endif
    addSubview(avatar)
    addSubview(author)
    addSubview(time)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

  func show(_ comment: FileCommentLine, context: NativeViewContext) {
    use(context)
    let name = comment.author ?? "You"
    author.value = name
    avatar.value = String(name.prefix(1)).uppercased()
    time.value = FileCommentTime.label(comment.createdAt)
    isSent = !comment.isOpen
    display(sent, when: isSent)
    let hash = name.unicodeScalars.reduce(UInt32(0)) { ($0 &* 31) &+ $1.value }
    let color = NativeColor(
      hue: CGFloat(hash % 360) / 360, saturation: 0.6, brightness: 0.75, alpha: 1)
    #if os(macOS)
      avatar.layer?.backgroundColor = color.cgColor
    #else
      avatar.backgroundColor = color
    #endif
  }

  override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    let height = max(16, author.intrinsicContentSize.height) + 2 + time.intrinsicContentSize.height
    return CGSize(
      width: limit.width ?? bounds.width,
      height: height + (isSent ? sent.intrinsicContentSize.height + 4 : 0))
  }

  override func placeContents() {
    let line = max(16, author.intrinsicContentSize.height)
    position(avatar, leading: 0, top: 0, width: 16, height: 16)
    position(author, leading: 22, top: 0, width: bounds.width - 22, height: line)
    time.place(x: 0, y: line + 2, width: bounds.width, height: time.intrinsicContentSize.height)
    if isSent {
      position(
        sent, leading: 0, top: time.frame.maxY + 2,
        width: sent.intrinsicContentSize.width + 12, height: sent.intrinsicContentSize.height + 2)
    }
  }
}
