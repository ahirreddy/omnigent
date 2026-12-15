import OmnigentPlatform

#if os(macOS)
  import AppKit
  typealias InboxPagingCellBase = NSTableCellView
  private typealias PagingButton = MacPressButton
#else
  import UIKit
  typealias InboxPagingCellBase = UITableViewCell
  private typealias PagingButton = TouchPrimaryActionButton
#endif

/// Each feed keeps its button as the other feeds start and finish loading.
final class InboxPagingCell: InboxPagingCellBase {
  private let buttons = InboxFeedPaging.Page.allCases.map { (page: $0, button: PagingButton()) }
  private var paging: InboxFeedPaging?

  #if os(macOS)
    private let spinner = NSProgressIndicator()
    private let caption = NSTextField(wrappingLabelWithString: InboxFeedPaging.checkingTitle)
    private lazy var status = NSStackView(views: [spinner, caption])

    override init(frame: NSRect) {
      super.init(frame: frame)
      spinner.style = .spinning
      spinner.controlSize = .small
      spinner.setAccessibilityElement(false)
      caption.font = .preferredFont(forTextStyle: .callout)
      caption.textColor = .secondaryLabelColor
      caption.setAccessibilityIdentifier("inbox-checking")
      for (_, button) in buttons {
        button.bezelStyle = .rounded
        button.target = self
        button.action = #selector(load(_:))
      }
      let stack = NSStackView(views: [status] + buttons.map(\.button))
      stack.orientation = .vertical
      stack.alignment = .leading
      stack.setHuggingPriority(.defaultHigh, for: .vertical)
      stack.spacing = Theme.Spacing.small
      stack.translatesAutoresizingMaskIntoConstraints = false
      addSubview(stack)
      NSLayoutConstraint.activate([
        stack.topAnchor.constraint(equalTo: topAnchor),
        stack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -Theme.Spacing.small),
        stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: Theme.Spacing.medium),
        stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -Theme.Spacing.medium),
      ])
    }

    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      updateSpinner()
    }

    private func updateSpinner() {
      if unsafe window != nil && paging?.checking == true {
        spinner.startAnimation(nil)
      } else {
        spinner.stopAnimation(nil)
      }
    }
  #else
    private let spinner = UIActivityIndicatorView(style: .medium)
    private let caption = UILabel()
    private lazy var status = UIStackView(arrangedSubviews: [spinner, caption])

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
      super.init(style: style, reuseIdentifier: reuseIdentifier)
      accessibilityIdentifier = "inbox-paging"
      backgroundColor = .clear
      selectionStyle = .none
      spinner.isAccessibilityElement = false
      status.alignment = .center
      status.spacing = Theme.Spacing.small
      caption.text = InboxFeedPaging.checkingTitle
      caption.numberOfLines = 0
      caption.textColor = .secondaryLabel
      caption.adjustsFontForContentSizeCategory = true
      caption.accessibilityIdentifier = "inbox-checking"
      for (_, button) in buttons {
        button.configuration = .tinted()
        button.titleLabel?.adjustsFontForContentSizeCategory = true
        let target = button.heightAnchor.constraint(
          greaterThanOrEqualToConstant: Theme.Control.target)
        target.priority = .defaultHigh
        target.isActive = true
        button.addTarget(self, action: #selector(load(_:)), for: .primaryActionTriggered)
      }
      let stack = UIStackView(arrangedSubviews: [status] + buttons.map(\.button))
      stack.axis = .vertical
      stack.alignment = .leading
      stack.spacing = Theme.Spacing.medium
      stack.translatesAutoresizingMaskIntoConstraints = false
      contentView.addSubview(stack)
      NSLayoutConstraint.activate([
        stack.topAnchor.constraint(equalTo: contentView.topAnchor, constant: Theme.Spacing.small),
        stack.bottomAnchor.constraint(
          equalTo: contentView.bottomAnchor, constant: -Theme.Spacing.small),
        stack.leadingAnchor.constraint(equalTo: contentView.layoutMarginsGuide.leadingAnchor),
        stack.trailingAnchor.constraint(equalTo: contentView.layoutMarginsGuide.trailingAnchor),
      ])
    }

    override func didMoveToWindow() {
      super.didMoveToWindow()
      updateSpinner()
    }

    private func updateSpinner() {
      if window != nil && paging?.checking == true {
        spinner.startAnimating()
      } else {
        spinner.stopAnimating()
      }
    }
  #endif

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

  func show(_ next: InboxFeedPaging, environment: NativeViewContext) {
    let previous = paging
    paging = next
    var needsMeasure = previous?.checking != next.checking
    #if os(macOS)
      userInterfaceLayoutDirection =
        environment.layoutDirection == .rightToLeft ? .rightToLeft : .leftToRight
    #else
      semanticContentAttribute =
        environment.layoutDirection == .rightToLeft ? .forceRightToLeft : .forceLeftToRight
      tintColor = Theme.accent.resolve(in: environment)
      let traits = UITraitCollection(
        preferredContentSizeCategory: environment.dynamicTypeSize.category)
      let font = UIFont.preferredFont(forTextStyle: .callout, compatibleWith: traits)
      if caption.font != font {
        caption.font = font
        needsMeasure = true
      }
    #endif
    if previous?.checking != next.checking {
      status.isHidden = !next.checking
      updateSpinner()
    }
    for (page, button) in buttons {
      let command = next.commands[page]
      button.isEnabled = environment.isEnabled && command?.load != nil
      if let previous, previous.commands[page]?.title == command?.title { continue }
      needsMeasure = true
      button.isHidden = command == nil
      #if os(macOS)
        button.setAccessibilityIdentifier(command?.id)
        button.title = command?.title ?? ""
      #else
        button.accessibilityIdentifier = command?.id
        button.configuration?.title = command?.title
      #endif
    }
    if needsMeasure { invalidateIntrinsicContentSize() }
  }

  @objc private func load(_ sender: PagingButton) {
    guard sender.isEnabled, let page = buttons.first(where: { $0.button === sender })?.page else {
      return
    }
    paging?.commands[page]?.load?()
  }

  override func prepareForReuse() {
    super.prepareForReuse()
    paging = nil
    updateSpinner()
  }
}
