#if os(iOS)
  import OmnigentPlatform
  import UIKit

  /// Only build the transcript's text style when a resource detail is visible.
  final class MobileSessionContext {
    let transcript = TranscriptTableEnvironment()
    private var style: TranscriptCollectionTextStyle?
    private var wrapsCode = true
    private var setCodeWrap: (Bool) -> Void = { _ in }

    var environment: NativeViewContext { transcript.unobservedValues ?? NativeViewContext() }

    var detailStyle: TranscriptCollectionTextStyle {
      if let style { return style }
      let style = TranscriptCollectionTextStyle(environment: transcript)
      style.setCodeWrap = setCodeWrap
      style.refresh(from: environment, wrapsCode: wrapsCode)
      self.style = style
      return style
    }

    func update(
      _ environment: NativeViewContext, wrapsCode: Bool, setCodeWrap: @escaping (Bool) -> Void
    ) -> Bool {
      transcript.values = environment
      self.wrapsCode = wrapsCode
      self.setCodeWrap = setCodeWrap
      style?.setCodeWrap = setCodeWrap
      return style?.refresh(from: environment, wrapsCode: wrapsCode) ?? false
    }
  }

  final class MobileSessionDetailCell: UITableViewCell {
    private let section = MobileToolDetailSection()

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
      super.init(style: style, reuseIdentifier: reuseIdentifier)
      selectionStyle = .none
      contentView.addSubview(section)
      accessibilityElements = [section]
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    func show(_ item: MobileToolDetailSection.Item, style: TranscriptCollectionTextStyle) {
      section.semanticContentAttribute =
        style.layoutDirection == .rightToLeft ? .forceRightToLeft : .forceLeftToRight
      section.show(item, style: style)
      setNeedsLayout()
    }

    override func systemLayoutSizeFitting(
      _ targetSize: CGSize, withHorizontalFittingPriority horizontal: UILayoutPriority,
      verticalFittingPriority vertical: UILayoutPriority
    ) -> CGSize {
      let margins = contentView.layoutMargins
      let height = section.place(width: max(1, targetSize.width - margins.left - margins.right))
      return CGSize(width: targetSize.width, height: ceil(height + margins.top + margins.bottom))
    }

    override func layoutSubviews() {
      super.layoutSubviews()
      let bounds = contentView.bounds.inset(by: contentView.layoutMargins)
      let width = max(1, bounds.width)
      section.frame = CGRect(
        origin: bounds.origin, size: CGSize(width: width, height: section.place(width: width)))
    }
  }

  extension MobileSessionRows.Content {
    func cell(in table: UITableView, at path: IndexPath, context: MobileSessionContext)
      -> UITableViewCell
    {
      let environment = context.environment
      switch self {
      case .progress(let fraction, let label):
        let cell = table.dequeueReusableCell(withIdentifier: "progress", for: path)
        (cell as? MobileSessionProgressCell)?.show(fraction, label: label, in: environment)
        return cell
      case .fact(let fact) where fact.face == .failure:
        let cell = table.dequeueReusableCell(withIdentifier: "text", for: path)
        (cell as? MobileSessionTextCell)?.show(
          fact.value, title: fact.title, color: Theme.failure.resolve(in: environment))
        return cell
      case .model(let line):
        let cell = table.dequeueReusableCell(withIdentifier: "text", for: path)
        (cell as? MobileSessionTextCell)?.show(line, title: nil, color: .secondaryLabel)
        return cell
      case .detail(let item):
        let cell = table.dequeueReusableCell(withIdentifier: "detail", for: path)
        (cell as? MobileSessionDetailCell)?.show(item, style: context.detailStyle)
        return cell
      default:
        let cell = table.dequeueReusableCell(withIdentifier: "info", for: path)
        configure(cell, in: environment)
        return cell
      }
    }

    private func configure(_ cell: UITableViewCell, in environment: NativeViewContext) {
      var content = UIListContentConfiguration.valueCell()
      content.textProperties.numberOfLines = 0
      content.secondaryTextProperties.numberOfLines = 0
      cell.accessoryView = nil
      cell.selectionStyle = selectable ? .default : .none
      cell.accessibilityTraits = selectable ? .button : .staticText
      cell.accessibilityCustomActions = nil
      cell.accessibilityIdentifier = nil
      cell.accessibilityLabel = nil
      cell.accessibilityHint = nil
      cell.accessibilityValue = nil
      switch self {
      case .fact(let fact):
        configure(fact, cell: cell, content: &content, in: environment)
      case .label(let title, let value):
        content.text = title
        content.secondaryText = value
      case .todo(let todo):
        let face = PlanStepAppearance(todo.state, style: PlanChecklistStyle(environment))
        content = .cell()
        content.image = face.symbol
        content.attributedText = NSAttributedString(string: todo.text, attributes: face.attributes)
        content.textProperties.numberOfLines = 0
        cell.accessibilityValue = face.accessibilityValue
      case .viewer(let viewer):
        content.text = viewer.name
        content.secondaryText =
          viewer.isIdle ? String(localized: "Idle") : String(localized: "Active")
        if !viewer.isIdle {
          content.secondaryTextProperties.color = Theme.running.resolve(in: environment)
        }
      case .file(let file):
        configure(file, cell: cell, content: &content)
      case .summary(let summary):
        content.text = summary
        content.textProperties.color = .secondaryLabel
      default: configureLink(cell, content: &content)
      }
      cell.contentConfiguration = content
    }

    private func configureLink(_ cell: UITableViewCell, content: inout UIListContentConfiguration) {
      switch self {
      case .child(let child, let enabled):
        content.image = UIImage(systemName: "arrow.triangle.branch")
        content.text = child.title
        content.secondaryText = child.summary
        if enabled {
          cell.accessibilityHint = String(localized: "Opens the subagent session")
        } else {
          cell.accessibilityTraits = [.button, .notEnabled]
          content.textProperties.color = .secondaryLabel
        }
      case .resource(let resource, let expanded):
        let section = resource.section
        if let symbol = resource.activitySymbol {
          content = .subtitleCell()
          content.textProperties.numberOfLines = 0
          content.secondaryTextProperties.numberOfLines = 0
          content.image = UIImage(systemName: symbol)
          cell.accessibilityIdentifier =
            selectable ? "activity-toggle-\(section.id)" : "activity-\(section.id)"
        }
        content.text = section.title
        content.secondaryText = section.summary
        if selectable { disclose(cell, expanded: expanded) }
      case .history(let count, let expanded):
        cell.accessibilityIdentifier = "inspector-lifecycle"
        content.text = String(localized: "Lifecycle history (\(count))")
        disclose(cell, expanded: expanded)
      default: break
      }
    }

    private func disclose(_ cell: UITableViewCell, expanded: Bool) {
      let indicator = UIImageView(
        image: UIImage(systemName: expanded ? "chevron.down" : "chevron.forward"))
      indicator.tintColor = .tertiaryLabel
      cell.accessoryView = indicator
      cell.accessibilityValue =
        expanded ? String(localized: "Expanded") : String(localized: "Collapsed")
    }

    private func configure(
      _ fact: SessionInspectorFact, cell: UITableViewCell,
      content: inout UIListContentConfiguration,
      in environment: NativeViewContext
    ) {
      content.text = fact.title
      content.secondaryText = fact.value
      switch fact.face {
      case .status(let status):
        content.image = UIImage(systemName: status.systemImage)
        let tint = status.tint.resolve(in: environment)
        content.imageProperties.tintColor = tint
        content.secondaryTextProperties.color = tint
      case .dot(let color):
        content.image = UIImage(
          systemName: "circle.fill",
          withConfiguration: UIImage.SymbolConfiguration(textStyle: .caption2, scale: .small))
        content.imageProperties.tintColor = color.resolve(in: environment)
      case .harness(let harness):
        content.image = AgentHarnessImageKey(
          identifier: harness, scheme: environment.colorScheme, scale: environment.displayScale
        ).image()
      case .sessionID:
        let size = Theme.Control.target
        let copy = MobileToolCopyButton(frame: CGRect(x: 0, y: 0, width: size, height: size))
        let label = String(localized: "Copy session ID")
        copy.show(label: label, sourceChanged: true) { fact.value }
        cell.accessibilityCustomActions = [
          UIAccessibilityCustomAction(name: label) { [weak copy] _ in
            copy?.accessibilityActivate() ?? false
          }
        ]
        cell.accessoryView = copy
        content.secondaryTextProperties.font =
          Theme.codeFont
        content.secondaryTextProperties.numberOfLines = 1
        content.secondaryTextProperties.lineBreakMode = .byTruncatingMiddle
      case .failure, .text: break
      }
    }

    private func configure(
      _ file: SectionReading.ChangedFile, cell: UITableViewCell,
      content: inout UIListContentConfiguration
    ) {
      let color: UIColor =
        switch file.letter {
        case "A": .systemGreen
        case "D": .systemRed
        case "R": .systemPurple
        default: .systemOrange
        }
      let url = URL(filePath: file.path)
      let caption = UIFont.preferredFont(forTextStyle: .caption1)
      let text = NSMutableAttributedString(
        string: file.letter + "  ",
        attributes: [
          .foregroundColor: color,
          .font: UIFont.monospacedSystemFont(ofSize: caption.pointSize, weight: .bold),
        ])
      text.append(NSAttributedString(string: url.lastPathComponent))
      content.attributedText = text
      content.textProperties.numberOfLines = 1
      content.secondaryText = url.deletingLastPathComponent().relativePath
      content.secondaryTextProperties.font = caption
      content.secondaryTextProperties.color = .tertiaryLabel
      content.secondaryTextProperties.numberOfLines = 1
      content.secondaryTextProperties.lineBreakMode = .byTruncatingHead
      cell.accessibilityLabel = "\(file.path), \(file.status)"
      cell.accessibilityCustomActions = [
        UIAccessibilityCustomAction(name: String(localized: "Copy Path")) { _ in
          Pasteboard.write(file.path)
        }
      ]
    }
  }

  final class MobileSessionTextCell: UITableViewCell {
    private let heading = UILabel()
    private let value = UITextView()

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
      super.init(style: style, reuseIdentifier: reuseIdentifier)
      selectionStyle = .none
      heading.font = .preferredFont(forTextStyle: .body)
      heading.adjustsFontForContentSizeCategory = true
      heading.numberOfLines = 0
      value.isEditable = false
      value.isScrollEnabled = false
      value.adjustsFontForContentSizeCategory = true
      value.backgroundColor = .clear
      value.textContainerInset = .zero
      value.textContainer.lineFragmentPadding = 0
      installStack([heading, value])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    func show(_ text: String, title: String?, color: UIColor) {
      heading.isHidden = title == nil
      heading.text = title
      value.font = .preferredFont(forTextStyle: title == nil ? .caption1 : .body)
      value.textColor = color
      if value.text != text { value.text = text }
    }
  }

  final class MobileSessionProgressCell: UITableViewCell {
    private let progress = UIProgressView(progressViewStyle: .default)
    private let caption = UILabel()

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
      super.init(style: style, reuseIdentifier: reuseIdentifier)
      selectionStyle = .none
      caption.font = .preferredFont(forTextStyle: .caption1)
      caption.adjustsFontForContentSizeCategory = true
      caption.textColor = .secondaryLabel
      caption.numberOfLines = 0
      isAccessibilityElement = true
      installStack([progress, caption])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    func show(_ fraction: Double, label: String, in environment: NativeViewContext) {
      progress.progress = Float(fraction)
      progress.progressTintColor =
        fraction > 0.85 ? Theme.warning.resolve(in: environment) : .secondaryLabel
      caption.text = label
      accessibilityLabel = label
    }
  }

  extension UITableViewCell {
    fileprivate func installStack(_ views: [UIView]) {
      let stack = UIStackView(arrangedSubviews: views)
      stack.axis = .vertical
      stack.spacing = Theme.Spacing.extraSmall
      stack.translatesAutoresizingMaskIntoConstraints = false
      contentView.addSubview(stack)
      let margins = contentView.layoutMarginsGuide
      NSLayoutConstraint.activate([
        stack.leadingAnchor.constraint(equalTo: margins.leadingAnchor),
        stack.trailingAnchor.constraint(equalTo: margins.trailingAnchor),
        stack.topAnchor.constraint(equalTo: margins.topAnchor),
        stack.bottomAnchor.constraint(equalTo: margins.bottomAnchor),
      ])
    }
  }
#endif
