#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

extension AuthView {
  func logTail(_ lines: [String]) {
    let output = row("log-tail", make: { LogTail(frame: .zero) }, height: { _, _ in 150 })
    output.update(lines, font: authFont(.caption1))
  }

  func choice(
    _ key: String, title: String, detail: String, icon: String? = nil,
    selected: Bool, enabled: Bool = true, action: @escaping () -> Void
  ) {
    let button = row(key, make: { SetupChoice(frame: .zero) }, height: { $0.height(at: $1) })
    button.identify(icon == nil ? key : "auth.join-choice")
    button.configure(title, detail: detail, icon: icon, selected: selected, host: self)
    button.press = action
    button.isEnabled = options.isEnabled && enabled
  }
}

private final class SetupChoice: AuthControl {
  var press: (() -> Void)?

  override init(frame: CGRect) {
    super.init(frame: frame)
    #if os(macOS)
      target = self
      action = #selector(choose)
      cell?.wraps = true
    #else
      addTarget(self, action: #selector(choose), for: .primaryActionTriggered)
    #endif
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

  @objc private func choose() { press?() }

  func configure(_ name: String, detail: String, icon: String?, selected: Bool, host: AuthView) {
    #if os(macOS)
      setButtonType(icon == nil ? .switch : .radio)
      state = selected ? .on : .off
      let title = NSMutableAttributedString(
        string: name,
        attributes: [
          .font: host.authFont(.body),
          .foregroundColor: NSColor.labelColor,
        ])
      title.append(
        NSAttributedString(
          string: "\n" + detail,
          attributes: [
            .font: host.authFont(.caption1),
            .foregroundColor: NSColor.secondaryLabelColor,
          ]))
      attributedTitle = title
      setAccessibilityLabel(name + ". " + detail)
      userInterfaceLayoutDirection = host.context.rtl ? .rightToLeft : .leftToRight
    #else
      var config = UIButton.Configuration.plain()
      config.title = name
      config.subtitle = detail
      config.titleAlignment = .leading
      config.titleLineBreakMode = .byWordWrapping
      config.subtitleLineBreakMode = .byWordWrapping
      config.image = UIImage(systemName: selected ? "checkmark.circle.fill" : (icon ?? "circle"))
      config.imagePadding = 8
      configuration = config
      contentHorizontalAlignment = .leading
      isSelected = selected
      semanticContentAttribute = host.context.rtl ? .forceRightToLeft : .forceLeftToRight
    #endif
  }

  func height(at width: CGFloat) -> CGFloat {
    #if os(macOS)
      let text = attributedTitle.boundingRect(
        with: CGSize(width: max(1, width - 32), height: .greatestFiniteMagnitude),
        options: [.usesLineFragmentOrigin, .usesFontLeading])
      return max(32, ceil(text.height) + 4)
    #else
      return max(44, sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude)).height)
    #endif
  }
}

private final class LogTail: AuthSurface {
  #if os(macOS)
    private let scroll = NSScrollView()
    private let text = NSTextView()
  #else
    private let text = UITextView()
  #endif
  private var follow = false
  private var previous: [String] = []
  private var initialized = false

  override init(frame: CGRect) {
    super.init(frame: frame)
    text.isEditable = false
    text.isSelectable = true
    text.identify("auth.local-log")
    #if os(macOS)
      text.setAccessibilityLabel("Server output")
      text.textContainerInset = CGSize(width: 6, height: 10)
      text.autoresizingMask = [.width]
      text.isVerticallyResizable = true
      unsafe text.textContainer?.widthTracksTextView = true
      text.backgroundColor = .controlBackgroundColor
      scroll.hasVerticalScroller = true
      scroll.autohidesScrollers = true
      scroll.documentView = text
      addSubview(scroll)
      wantsLayer = true
      layer?.cornerRadius = AuthMetrics.radius
      layer?.masksToBounds = true
      layer?.borderWidth = 0.5
      layer?.borderColor = NSColor.separatorColor.cgColor
    #else
      text.accessibilityLabel = "Server output"
      text.textContainerInset = UIEdgeInsets(top: 10, left: 6, bottom: 10, right: 6)
      text.backgroundColor = .secondarySystemBackground
      text.layer.cornerRadius = AuthMetrics.radius
      text.layer.borderWidth = 0.5
      addSubview(text)
    #endif
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

  func update(_ lines: [String], font: AuthFont) {
    text.font = .monospacedSystemFont(ofSize: font.pointSize, weight: .regular)
    guard !initialized || previous != lines else { return }
    initialized = true
    previous = lines
    let message = lines.isEmpty ? "Waiting for output\u{2026}" : lines.joined(separator: "\n")
    #if os(macOS)
      text.string = message
      text.textColor = lines.isEmpty ? .secondaryLabelColor : .labelColor
    #else
      text.text = message
      text.textColor = lines.isEmpty ? .secondaryLabel : .label
    #endif
    follow = !lines.isEmpty
    requestLayout()
  }

  #if os(macOS)
    override func layout() {
      super.layout()
      scroll.frame = bounds
      text.setFrameSize(CGSize(width: scroll.contentSize.width, height: max(1, text.frame.height)))
      if follow {
        text.scrollToEndOfDocument(nil)
        follow = false
      }
    }
  #else
    override func layoutSubviews() {
      super.layoutSubviews()
      text.frame = bounds
      text.layer.borderColor = UIColor.separator.resolvedColor(with: traitCollection).cgColor
      if follow {
        text.scrollRangeToVisible(NSRange(location: text.text.utf16.count, length: 0))
        follow = false
      }
    }
  #endif
}
