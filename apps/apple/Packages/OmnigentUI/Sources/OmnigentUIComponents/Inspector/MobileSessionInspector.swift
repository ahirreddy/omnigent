#if os(iOS)
  import OmnigentCoreFFI
  import OmnigentPlatform
  import UIKit

  struct MobileSessionInspector: NativeControlConfiguration {
    typealias Coordinator = Void
    typealias Control = MobileSessionInspectorView
    let sections: SessionInspectorSections
    let wrap: NativeValue<Bool>

    func makeControl(context: Context) -> MobileSessionInspectorView {
      MobileSessionInspectorView()
    }

    func refresh(_ view: MobileSessionInspectorView, context: Context) {
      let preference = wrap
      view.update(sections, environment: context.environment, wrapsCode: wrap.value) {
        preference.wrappedValue = $0
      }
    }
  }

  final class MobileSessionInspectorView: NativeLayoutView {
    private typealias ID = MobileSessionRows.ID
    private struct AppliedCell: Equatable {
      let id: ID
      let content: MobileSessionRows.Content
      let generation: Int
      let detailGeneration: Int
    }

    let list = NativeListView<MobileSessionRows.Section, ID>(
      style: .insetGrouped, rowHeight: .automatic(estimated: Theme.Control.target))
    private var expanded: Set<ID> = []
    private var sections: SessionInspectorSections?
    private var content: [ID: MobileSessionRows.Content] = [:]
    private var appliedCells: [ObjectIdentifier: AppliedCell] = [:]
    private var styleGeneration = 0
    private var detailGeneration = 0
    private let context = MobileSessionContext()

    override init(frame: CGRect) {
      super.init(frame: frame)
      addSubview(list)
      list.tableView.accessibilityIdentifier = "session-inspector"
      list.selectionMode = .none
      list.activationPolicy = .singleClick
      list.showsSeparators = true
      list.reuseID = { [weak self] id in self?.content[id]?.reuseID ?? "info" }
      list.makeUIKitCell = { _, key in MobileSessionRows.Content.makeCell(reuseID: key) }
      list.configureUIKitCell = { [weak self] cell, id, _ in
        guard let self, let row = self.content[id] else { return }
        let key = ObjectIdentifier(cell)
        let target = AppliedCell(
          id: id, content: row, generation: self.styleGeneration,
          detailGeneration: {
            if case .detail = row { return self.detailGeneration }
            return 0
          }())
        guard self.appliedCells[key] != target else { return }
        self.appliedCells[key] = target
        row.configureCell(cell, context: self.context)
      }
      list.canSelect = { [weak self] id in self?.content[id]?.selectable == true }
      list.onActivate = { [weak self] id, _ in
        guard let self, let sections = self.sections, let row = self.content[id], row.selectable
        else { return }
        switch row {
        case .child(let child, _):
          if let session = child.sessionId {
            self.context.environment.conversationActions.openSession?(session)
          }
        case .resource, .history:
          self.expanded.formSymmetricDifference([id])
          self.display(sections)
        default: break
        }
      }
      list.contextMenu = { [weak self] id in
        guard case .file(let file) = self?.content[id] else { return [] }
        return [
          NativeListAction(
            title: String(localized: "Copy Path"), symbol: "doc.on.doc"
          ) { Pasteboard.copy(file.path) }
        ]
      }
    }

    func update(
      _ next: SessionInspectorSections, environment: NativeViewContext,
      wrapsCode: Bool = true, setCodeWrap: @escaping (Bool) -> Void = { _ in }
    ) {
      let previous = context.environment
      let detailChange = context.update(environment, wrapsCode: wrapsCode, setCodeWrap: setCodeWrap)
      let refresh =
        previous.colorScheme != environment.colorScheme
        || previous.colorSchemeContrast != environment.colorSchemeContrast
        || previous.omnigentTheme != environment.omnigentTheme
        || previous.dynamicTypeSize != environment.dynamicTypeSize
        || previous.legibilityWeight != environment.legibilityWeight
        || previous.layoutDirection != environment.layoutDirection
        || previous.displayScale != environment.displayScale
      let switched = sections?.sessionID != next.sessionID
      let canOpen = environment.conversationActions.openSession != nil
      guard
        detailChange || refresh || sections != next
          || canOpen != (previous.conversationActions.openSession != nil)
      else { return }
      if switched { expanded.removeAll() }
      if refresh { styleGeneration &+= 1 }
      if detailChange { detailGeneration &+= 1 }
      sections = next
      display(next, reset: switched)
    }

    private func display(_ sections: SessionInspectorSections, reset: Bool = false) {
      let next = MobileSessionRows(
        sections, expanded: expanded,
        canOpen: context.environment.conversationActions.openSession != nil)
      expanded = expanded.filter { next.content[$0]?.selectable == true }
      content = next.content
      if reset {
        appliedCells.removeAll()
        list.apply(sections: next.sections, forceReload: true)
        list.scrollToTop()
      } else {
        list.apply(sections: next.sections)
      }
    }
  }

  // MARK: - MobileSessionRows

  struct MobileSessionRows {
    nonisolated enum Section: Hashable {
      case session, usage, plan, viewers
      case files(String, footer: String?)
      case subagents, environment
      case other, lifecycle

      var title: String? {
        switch self {
        case .session: String(localized: "Session")
        case .usage: String(localized: "Usage")
        case .plan: String(localized: "Plan")
        case .viewers: String(localized: "Viewers")
        case .files: String(localized: "Changed Files")
        case .subagents: String(localized: "Subagents")
        case .environment: String(localized: "Environment")
        case .other: String(localized: "Other")
        case .lifecycle: nil
        }
      }

      var footer: String? {
        guard case .files(_, let summary) = self else { return nil }
        return summary
      }
    }

    nonisolated enum ID: Hashable {
      case fact(String)
      case tokens, progress, cost
      case model(Int)
      case todo(String)
      case viewer(String)
      case file(String, Int)
      case summary(String)
      case child(String)
      case resource(String)
      case detail(parent: String, id: MobileToolDetailSection.ID)
      case history
      case activity(String)
      case activityDetail(parent: String, id: MobileToolDetailSection.ID)
    }

    enum Content: Equatable {
      case fact(SessionInspectorFact)
      case progress(Double, String)
      case label(String, String)
      case model(String)
      case todo(SectionReading.Todo)
      case viewer(SectionReading.Viewer)
      case file(SectionReading.ChangedFile)
      case summary(String)
      case child(EventSection, enabled: Bool)
      case resource(SessionInspectorResource, expanded: Bool)
      case detail(MobileToolDetailSection.Item)
      case history(Int, expanded: Bool)

      var selectable: Bool {
        switch self {
        case .child(_, let enabled): enabled
        case .resource(let resource, _): !resource.section.details.isEmpty
        case .history: true
        default: false
        }
      }

      var reuseID: String {
        switch self {
        case .progress: "progress"
        case .fact(let fact) where fact.face == .failure: "text"
        case .model: "text"
        case .detail: "detail"
        default: "info"
        }
      }
    }

    private(set) var sections: [NativeListSection<Section, ID>] = []
    private(set) var content: [ID: Content] = [:]

    init(_ sections: SessionInspectorSections, expanded: Set<ID>, canOpen: Bool) {
      appendSection(.session, rows: sections.facts.map { (.fact($0.id), .fact($0)) })
      if let usage = sections.usage { appendUsage(usage) }
      if !sections.todos.isEmpty {
        appendSection(.plan, rows: sections.todos.map { (.todo($0.id), .todo($0)) })
      }
      if !sections.viewers.isEmpty {
        appendSection(.viewers, rows: sections.viewers.map { (.viewer($0.id), .viewer($0)) })
      }
      for section in sections.files { appendFiles(section) }
      if !sections.children.isEmpty {
        appendSection(
          .subagents,
          rows: sections.children.map {
            (.child($0.id), .child($0, enabled: canOpen && $0.sessionId != nil))
          })
      }
      appendResources(sections.environment, in: .environment, expanded: expanded)
      appendResources(sections.others, in: .other, expanded: expanded)
      if !sections.lifecycle.isEmpty {
        appendLifecycle(sections.lifecycle, expanded: expanded)
      }
    }

    private mutating func appendSection(_ id: Section, rows: [(ID, Content)]) {
      var rowIDs: [ID] = []
      rowIDs.reserveCapacity(rows.count)
      for (key, item) in rows {
        rowIDs.append(key)
        content[key] = item
      }
      sections.append(
        NativeListSection(
          id: id, header: id.title.map(NativeListHeader.title), footer: id.footer, rows: rowIDs))
    }

    private mutating func appendFiles(_ section: EventSection) {
      let files = SectionReading.changedFiles(section)
      let sectionID = Section.files(section.id, footer: files.isEmpty ? nil : section.summary)
      if files.isEmpty {
        appendSection(sectionID, rows: [(.summary(section.id), .summary(section.summary))])
        return
      }
      appendSection(
        sectionID,
        rows: files.enumerated().map { (.file(section.id, $0.offset), .file($0.element)) })
    }

    private mutating func appendLifecycle(_ rows: [Row], expanded: Set<ID>) {
      var entries: [(ID, Content)] = [
        (.history, .history(rows.count, expanded: expanded.contains(.history)))
      ]
      if expanded.contains(.history) {
        for row in rows.reversed() {
          let id = ID.activity(row.id)
          let resource = SessionInspectorResource(activity: row, expanded: expanded.contains(id))
          addResource(resource, id: id, expanded: expanded, to: &entries)
        }
      }
      appendSection(.lifecycle, rows: entries)
    }

    private mutating func appendUsage(_ usage: SectionReading.Usage) {
      var entries: [(ID, Content)] = []
      if let fraction = usage.fraction {
        entries.append((.progress, .progress(fraction, usage.contextLabel)))
      } else if let tokens = usage.contextTokens {
        entries.append((.tokens, .label(String(localized: "Context tokens"), tokens.formatted())))
      }
      if let cost = usage.costLabel {
        entries.append((.cost, .label(String(localized: "Cost"), cost)))
      }
      for (index, line) in usage.byModel.enumerated() { entries.append((.model(index), .model(line))) }
      appendSection(.usage, rows: entries)
    }

    private mutating func appendResources(
      _ resources: [EventSection], in section: Section, expanded: Set<ID>
    ) {
      guard !resources.isEmpty else { return }
      var entries: [(ID, Content)] = []
      for resource in resources {
        addResource(
          SessionInspectorResource(resource), id: .resource(resource.id), expanded: expanded,
          to: &entries)
      }
      appendSection(section, rows: entries)
    }

    private mutating func addResource(
      _ resource: SessionInspectorResource, id: ID, expanded: Set<ID>,
      to entries: inout [(ID, Content)]
    ) {
      let section = resource.section
      let visible = expanded.contains(id) && !section.details.isEmpty
      entries.append((id, .resource(resource, expanded: visible)))
      guard visible else { return }
      MobileToolDetailSection.Item.forEach(section.details, row: section.id) { detail, item in
        let key: ID =
          resource.activitySymbol == nil
          ? .detail(parent: section.id, id: detail)
          : .activityDetail(parent: section.id, id: detail)
        entries.append((key, .detail(item)))
      }
    }
  }

  // MARK: - MobileSessionCells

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
    static func makeCell(reuseID: String) -> UITableViewCell {
      switch reuseID {
      case "progress": MobileSessionProgressCell(style: .default, reuseIdentifier: reuseID)
      case "text": MobileSessionTextCell(style: .default, reuseIdentifier: reuseID)
      case "detail": MobileSessionDetailCell(style: .default, reuseIdentifier: reuseID)
      default: UITableViewCell(style: .default, reuseIdentifier: reuseID)
      }
    }

    func configureCell(_ cell: UITableViewCell, context: MobileSessionContext) {
      let environment = context.environment
      switch self {
      case .progress(let fraction, let label):
        (cell as? MobileSessionProgressCell)?.show(fraction, label: label, in: environment)
      case .fact(let fact) where fact.face == .failure:
        (cell as? MobileSessionTextCell)?.show(
          fact.value, title: fact.title, color: Theme.failure.resolve(in: environment))
      case .model(let line):
        (cell as? MobileSessionTextCell)?.show(line, title: nil, color: .secondaryLabel)
      case .detail(let item):
        (cell as? MobileSessionDetailCell)?.show(item, style: context.detailStyle)
      default:
        configure(cell, in: environment)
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
