#if os(iOS)
  import UIKit

  enum MobileTerminalControls {
    static func label(_ value: String, style: UIFont.TextStyle = .callout) -> UILabel {
      let label = UILabel()
      label.text = value
      label.font = .preferredFont(forTextStyle: style)
      label.adjustsFontForContentSizeCategory = true
      label.numberOfLines = 0
      return label
    }

    static func icon(_ symbol: String) -> UIImageView {
      let icon = UIImageView(image: UIImage(systemName: symbol))
      icon.tintColor = .secondaryLabel
      icon.contentMode = .scaleAspectFit
      icon.isAccessibilityElement = false
      icon.setContentHuggingPriority(.required, for: .horizontal)
      return icon
    }

    static func spinner() -> UIActivityIndicatorView {
      let spinner = UIActivityIndicatorView(style: .medium)
      spinner.startAnimating()
      return spinner
    }

    static func button(
      _ label: String, symbol: String? = nil, prominent: Bool = false,
      action: @escaping @MainActor () -> Void
    ) -> UIButton {
      var config = prominent ? UIButton.Configuration.filled() : .plain()
      config.buttonSize = .small
      if let symbol { config.image = UIImage(systemName: symbol) } else { config.title = label }
      let button = UIButton(configuration: config, primaryAction: UIAction { _ in action() })
      button.accessibilityLabel = label
      button.setContentCompressionResistancePriority(.required, for: .horizontal)
      return button
    }

    static func row(_ elements: [UIView], axis: NSLayoutConstraint.Axis = .horizontal) -> UIView {
      let material = UIVisualEffectView(effect: UIBlurEffect(style: .regular))
      material.layer.cornerRadius = 10
      material.clipsToBounds = true
      let stack = UIStackView(arrangedSubviews: elements)
      stack.axis = axis
      stack.spacing = 8
      stack.alignment = .center
      stack.translatesAutoresizingMaskIntoConstraints = false
      material.contentView.addSubview(stack)
      let pad: CGFloat = axis == .vertical ? 14 : 8
      NSLayoutConstraint.activate([
        stack.topAnchor.constraint(equalTo: material.contentView.topAnchor, constant: pad),
        stack.bottomAnchor.constraint(equalTo: material.contentView.bottomAnchor, constant: -pad),
        stack.leadingAnchor.constraint(equalTo: material.contentView.leadingAnchor, constant: pad),
        stack.trailingAnchor.constraint(
          equalTo: material.contentView.trailingAnchor, constant: -pad),
      ])
      return material
    }

    enum Alignment { case center, trailing }

    static func aligned(_ child: UIView, in alignment: Alignment, maxWidth: CGFloat? = nil)
      -> UIView
    {
      let holder = TerminalNoticeLine()
      child.translatesAutoresizingMaskIntoConstraints = false
      holder.addSubview(child)
      NSLayoutConstraint.activate([
        child.topAnchor.constraint(equalTo: holder.topAnchor),
        child.bottomAnchor.constraint(equalTo: holder.bottomAnchor),
        child.widthAnchor.constraint(lessThanOrEqualTo: holder.widthAnchor),
      ])
      switch alignment {
      case .center: child.centerXAnchor.constraint(equalTo: holder.centerXAnchor).isActive = true
      case .trailing:
        child.trailingAnchor.constraint(equalTo: holder.trailingAnchor).isActive = true
      }
      if let maxWidth {
        child.widthAnchor.constraint(lessThanOrEqualToConstant: maxWidth).isActive = true
        let fill = child.widthAnchor.constraint(equalTo: holder.widthAnchor)
        fill.priority = .defaultHigh
        fill.isActive = true
      }
      return holder
    }
  }

  private final class TerminalNoticeLine: UIView {
    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
      let hit = super.hitTest(point, with: event)
      return hit === self ? nil : hit
    }
  }

  final class MobileTerminalFind: UIView, UITextFieldDelegate {
    let field = UITextField()
    private let count = UILabel()
    private weak var controller: TerminalSurfaceController?

    init(controller: TerminalSurfaceController) {
      self.controller = controller
      super.init(frame: .zero)
      field.placeholder = String(localized: "Find")
      field.accessibilityLabel = String(localized: "Find in terminal")
      field.autocapitalizationType = .none
      field.autocorrectionType = .no
      field.returnKeyType = .search
      field.font = .preferredFont(forTextStyle: .body)
      field.adjustsFontForContentSizeCategory = true
      field.setContentHuggingPriority(.defaultLow, for: .horizontal)
      field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
      field.delegate = self
      field.addTarget(self, action: #selector(edited), for: .editingChanged)
      count.font = UIFontMetrics(forTextStyle: .caption1).scaledFont(
        for: .monospacedDigitSystemFont(ofSize: 12, weight: .regular))
      count.adjustsFontForContentSizeCategory = true
      count.textColor = .secondaryLabel
      let previous = MobileTerminalControls.button(
        "Previous match", symbol: "chevron.up"
      ) { [weak self] in
        self?.controller?.searchNext(backwards: true)
      }
      let next = MobileTerminalControls.button(
        "Next match", symbol: "chevron.down"
      ) { [weak self] in
        self?.controller?.searchNext()
      }
      let close = MobileTerminalControls.button(
        "Close find", symbol: "xmark"
      ) { [weak self] in
        self?.controller?.endSearch()
      }
      let row = MobileTerminalControls.row([
        MobileTerminalControls.icon("magnifyingglass"), field, count, previous, next, close,
      ])
      row.translatesAutoresizingMaskIntoConstraints = false
      addSubview(row)
      NSLayoutConstraint.activate([
        row.topAnchor.constraint(equalTo: topAnchor),
        row.bottomAnchor.constraint(equalTo: bottomAnchor),
        row.leadingAnchor.constraint(equalTo: leadingAnchor),
        row.trailingAnchor.constraint(equalTo: trailingAnchor),
      ])
    }

    required init?(coder: NSCoder) { nil }

    func detach() { controller = nil }

    func show(_ search: TerminalSearch) {
      if field.markedTextRange == nil && field.text != search.needle { field.text = search.needle }
      count.text = search.total.map {
        TerminalFindBar.matchText(total: $0, selected: search.selected)
      }
      count.isHidden = count.text == nil
    }

    @objc private func edited() {
      if field.markedTextRange == nil { controller?.updateSearch(field.text ?? "") }
    }

    func textFieldShouldReturn(_ textField: UITextField) -> Bool {
      controller?.searchNext()
      return false
    }

    override var keyCommands: [UIKeyCommand] {
      [
        UIKeyCommand(
          input: UIKeyCommand.inputEscape, modifierFlags: [], action: #selector(closeFind))
      ]
    }

    @objc private func closeFind() { controller?.endSearch() }
  }
#endif
