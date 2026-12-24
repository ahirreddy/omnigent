import CoreGraphics
import Foundation
import OmnigentCoreFFI
import OmnigentPlatform

#if os(macOS)
  import AppKit
  typealias MacInspectorResourceCell = SessionResourceRowView
  typealias MacInspectorResourceButton = SessionResourceButton
#else
  import UIKit
#endif

// MARK: - SessionInspectorList

/// Cross-platform session inspector backed by a single ``NativeListView``.
struct SessionInspectorList: NativeControlConfiguration {
  typealias Coordinator = Void
  typealias Control = SessionInspectorListView
  let sections: SessionInspectorSections
  let wrap: NativeValue<Bool>

  func makeControl(context: Context) -> SessionInspectorListView { SessionInspectorListView() }

  func refresh(_ view: SessionInspectorListView, context: Context) {
    view.update(sections, environment: context.environment, wrap: wrap)
  }
}

final class SessionInspectorListView: NativeLayoutView {
  typealias ID = SessionInspectorRows.ID

  let list = NativeListView<SessionInspectorRows.Section, ID>(
    style: .insetGrouped, rowHeight: .automatic(estimated: 36))
  private var expanded: Set<ID> = []
  private var sections: SessionInspectorSections?
  private var content: [ID: SessionInspectorRows.Content] = [:]
  private var environment = NativeViewContext()
  private var wrap = NativeValue.constant(true)
  private var wrapsCode = true
  #if os(iOS)
    private let detailContext = SessionDetailContext()
  #endif

  override init(frame: CGRect) {
    super.init(frame: frame)
    addSubview(list)
    list.tableView.identify("session-inspector")
    list.selectionMode = .none
    list.highlightStyle = .none
    list.allowsInnerControlFocus = true
    list.showsSeparators = true
    list.reuseID = { [weak self] id in self?.content[id]?.reuseID ?? "fact" }
    list.makeRow = { key in
      switch key {
      case "progress": SessionProgressRowView()
      case "todo": SessionTodoRowView()
      case "file": SessionFileRowView()
      case "resource": SessionResourceRowView()
      case "detail": SessionDetailRowView()
      default: SessionFactRowView()
      }
    }
    list.configureRow = { [weak self] view, id, state in
      self?.configure(view, id: id, width: state.width)
    }
    list.onWidthChanged = { view, width in
      (view as? any SessionMeasurableRow)?.measure(width: width)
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
    _ next: SessionInspectorSections, environment: NativeViewContext, wrap: NativeValue<Bool>
  ) {
    let previous = self.environment
    self.environment = environment
    self.wrap = wrap
    #if os(iOS)
      let detailChanged = detailContext.update(environment, wrapsCode: wrap.value) {
        wrap.wrappedValue = $0
      }
    #else
      let detailChanged = false
    #endif
    let canOpen = environment.conversationActions.openSession != nil
    let changed =
      detailChanged || sections != next || wrapsCode != wrap.value
      || previous.isEnabled != environment.isEnabled
      || previous.markdownBlockIsOpen != environment.markdownBlockIsOpen
      || previous.colorScheme != environment.colorScheme
      || previous.colorSchemeContrast != environment.colorSchemeContrast
      || previous.omnigentTheme != environment.omnigentTheme
      || previous.dynamicTypeSize != environment.dynamicTypeSize
      || previous.legibilityWeight != environment.legibilityWeight
      || previous.layoutDirection != environment.layoutDirection
      || previous.displayScale != environment.displayScale
      || previous.locale != environment.locale
      || canOpen != (previous.conversationActions.openSession != nil)
    guard changed else { return }
    let switched = sections?.sessionID != next.sessionID
    if switched { expanded.removeAll() }
    wrapsCode = wrap.value
    sections = next
    display(next, reset: switched)
  }

  private func display(_ sections: SessionInspectorSections, reset: Bool = false) {
    let next = SessionInspectorRows(
      sections, expanded: expanded,
      canOpen: environment.conversationActions.openSession != nil)
    expanded = expanded.filter { next.content[$0]?.selectable == true }
    content = next.content
    if reset {
      list.apply(sections: next.sections, forceReload: true)
      list.scrollToTop()
    } else {
      list.apply(sections: next.sections)
    }
  }

  private func activate(_ id: ID) {
    guard let sections, let row = content[id], row.selectable else { return }
    switch row {
    case .child(let child, _):
      if let destination = child.sessionId {
        environment.conversationActions.openSession?(destination)
      }
    case .resource:
      expanded.formSymmetricDifference([id])
      display(sections)
    case .history:
      if expanded.contains(.history) {
        expanded.remove(.history)
        expanded = expanded.filter {
          if case .activity = $0 { return false }
          return true
        }
      } else {
        expanded.insert(.history)
      }
      display(sections)
    default: break
    }
  }

  private func configure(_ view: NativeView, id: ID, width: CGFloat) {
    guard let row = content[id] else { return }
    switch row {
    case .fact(let fact):
      (view as? SessionFactRowView)?.show(fact, environment: environment, width: width)
    case .label(let title, let value):
      (view as? SessionFactRowView)?.show(
        SessionInspectorFact(id: title, title: title, value: value),
        environment: environment, width: width)
    case .viewer(let viewer):
      (view as? SessionFactRowView)?.show(viewer: viewer, environment: environment, width: width)
    case .summary(let text):
      (view as? SessionFactRowView)?.show(
        text: text, title: nil, color: .secondaryLabel, font: environment.font(.body),
        selectable: false, environment: environment, width: width)
    case .model(let line):
      (view as? SessionFactRowView)?.show(
        text: line, title: nil, color: .secondaryLabel, font: environment.font(.caption1),
        selectable: true, environment: environment, width: width)
    case .progress(let fraction, let label):
      (view as? SessionProgressRowView)?.show(
        fraction, label: label, environment: environment, width: width)
    case .todo(let todo):
      (view as? SessionTodoRowView)?.show(todo, environment: environment, width: width)
    case .file(let file):
      (view as? SessionFileRowView)?.show(file, width: width)
    case .child(let section, let enabled):
      (view as? SessionResourceRowView)?.show(
        child: section, enabled: enabled, environment: environment, width: width
      ) { [weak self] in self?.activate(id) }
    case .resource(let resource, let isExpanded):
      (view as? SessionResourceRowView)?.show(
        resource: resource, expanded: isExpanded, environment: environment, width: width
      ) { [weak self] in self?.activate(id) }
    case .history(let count, let isExpanded):
      (view as? SessionResourceRowView)?.show(
        historyCount: count, expanded: isExpanded, environment: environment, width: width
      ) { [weak self] in self?.activate(id) }
    #if os(macOS)
      case .rawDetails(let section):
        (view as? SessionDetailRowView)?.show(
          section, environment: environment, wrap: wrap, width: width)
    #else
      case .detail(let item):
        (view as? SessionDetailRowView)?.show(item, style: detailContext.detailStyle, width: width)
    #endif
    }
  }
}

// MARK: - SessionInspectorRows

struct SessionInspectorRows {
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
    case history
    case activity(String)
    #if os(macOS)
      case rawDetails(parent: String, isActivity: Bool)
    #else
      case detail(parent: String, id: MobileToolDetailSection.ID)
      case activityDetail(parent: String, id: MobileToolDetailSection.ID)
    #endif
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
    case history(Int, expanded: Bool)
    #if os(macOS)
      case rawDetails(EventSection)
    #else
      case detail(MobileToolDetailSection.Item)
    #endif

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
      case .todo: "todo"
      case .file: "file"
      case .child, .resource, .history: "resource"
      #if os(macOS)
        case .rawDetails: "detail"
      #else
        case .detail: "detail"
      #endif
      default: "fact"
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
    if !sections.lifecycle.isEmpty { appendLifecycle(sections.lifecycle, expanded: expanded) }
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
    for (index, line) in usage.byModel.enumerated() {
      entries.append((.model(index), .model(line)))
    }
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
    #if os(macOS)
      entries.append(
        (.rawDetails(parent: section.id, isActivity: resource.activitySymbol != nil),
         .rawDetails(section)))
    #else
      MobileToolDetailSection.Item.forEach(section.details, row: section.id) { detail, item in
        let key: ID =
          resource.activitySymbol == nil
          ? .detail(parent: section.id, id: detail)
          : .activityDetail(parent: section.id, id: detail)
        entries.append((key, .detail(item)))
      }
    #endif
  }
}

// MARK: - Shared Row Views

private protocol SessionMeasurableRow: NativeView {
  func measure(width: CGFloat)
}

private final class SessionFactRowView: NativeLayoutView, SessionMeasurableRow {
  private let titleField = NativeLabel()
  private let valueField = NativeSelectableText()
  private var iconView: NativeIcon?
  #if os(macOS)
    private var copyButton: MacToolCopyButton?
    private lazy var measuredHeight = heightAnchor.constraint(equalToConstant: 28)
  #else
    private var copyButton: MobileToolCopyButton?
  #endif
  private var iconWidth: CGFloat = 0
  private var rtl = false
  private var hasTitle = true
  private var isSingleLineValue = false

  override init(frame: CGRect) {
    super.init(frame: frame)
    titleField.configureAccessibility(isElement: false)
    addSubview(titleField)
    addSubview(valueField)
    configureAccessibility(isElement: true)
    #if os(macOS)
      measuredHeight.isActive = true
    #endif
  }

  func show(_ fact: SessionInspectorFact, environment: NativeViewContext, width: CGFloat) {
    rtl = environment.layoutDirection == .rightToLeft
    hasTitle = true
    let bodyFont = environment.font(.body)
    let isSessionID = fact.face == .sessionID
    isSingleLineValue = isSessionID
    titleField.isHidden = false
    titleField.font = bodyFont
    titleField.textColor = .primaryLabel
    titleField.value = fact.title
    titleField.align(rtl ? .right : .left)
    valueField.font = isSessionID ? Theme.codeFont : bodyFont
    valueField.text = fact.value
    valueField.alignment = rtl ? .left : .right
    applySingleLineValue(isSessionID)
    applyFace(fact, environment: environment)
    let independent = isSessionID || fact.face == .failure
    configureAccessibility(
      label: fact.title, value: independent ? nil : fact.value,
      role: independent ? .group : .staticText)
    #if os(macOS)
      valueField.textField.configureAccessibility(isElement: independent)
      if independent {
        let children: [NSView] = [valueField.textField] + [copyButton].compactMap { $0 }
        setAccessibilityChildren(children)
        setAccessibilityChildrenInNavigationOrder(children)
      }
    #else
      valueField.textView.configureAccessibility(isElement: independent)
    #endif
    measure(width: width)
    invalidateMeasurement()
  }

  func show(viewer: SectionReading.Viewer, environment: NativeViewContext, width: CGFloat) {
    rtl = environment.layoutDirection == .rightToLeft
    hasTitle = true
    isSingleLineValue = false
    applySingleLineValue(false)
    clearDecorations()
    let font = environment.font(.body)
    titleField.isHidden = false
    titleField.font = font
    titleField.textColor = .primaryLabel
    titleField.value = viewer.name
    titleField.align(rtl ? .right : .left)
    valueField.font = font
    valueField.text = viewer.isIdle ? String(localized: "Idle") : String(localized: "Active")
    valueField.textColor =
      viewer.isIdle ? .secondaryLabel : Theme.running.resolve(in: environment)
    valueField.alignment = rtl ? .left : .right
    configureAccessibility(label: viewer.name, value: valueField.text, role: .staticText)
    measure(width: width)
    invalidateMeasurement()
  }

  func show(
    text: String, title: String?, color: NativeColor, font: NativeFont, selectable: Bool,
    environment: NativeViewContext, width: CGFloat
  ) {
    rtl = environment.layoutDirection == .rightToLeft
    hasTitle = title != nil
    isSingleLineValue = false
    applySingleLineValue(false)
    clearDecorations()
    titleField.isHidden = title == nil
    titleField.font = environment.font(.body)
    titleField.value = title ?? ""
    titleField.align(rtl ? .right : .left)
    valueField.font = font
    valueField.text = text
    valueField.textColor = color
    valueField.alignment = rtl ? .right : .left
    #if os(macOS)
      valueField.textField.isSelectable = selectable
    #else
      valueField.textView.isSelectable = selectable
    #endif
    configureAccessibility(label: title ?? text, value: title == nil ? nil : text, role: .staticText)
    measure(width: width)
    invalidateMeasurement()
  }

  private func applySingleLineValue(_ single: Bool) {
    #if os(macOS)
      valueField.textField.maximumNumberOfLines = single ? 1 : 0
      valueField.textField.lineBreakMode = single ? .byTruncatingMiddle : .byWordWrapping
      valueField.textField.isSelectable = true
    #else
      valueField.textView.textContainer.maximumNumberOfLines = single ? 1 : 0
      valueField.textView.textContainer.lineBreakMode =
        single ? .byTruncatingMiddle : .byWordWrapping
      valueField.textView.isSelectable = true
    #endif
  }

  private func clearDecorations() {
    iconView?.isHidden = true
    iconWidth = 0
    copyButton?.isHidden = true
  }

  private func applyFace(_ fact: SessionInspectorFact, environment: NativeViewContext) {
    clearDecorations()
    var valueColor: NativeColor = .secondaryLabel
    switch fact.face {
    case .status(let status):
      let tint = status.tint.resolve(in: environment)
      showIcon(symbol: status.systemImage, width: 14, tint: tint)
      valueColor = tint
    case .dot(let color):
      showIcon(symbol: "circle.fill", width: 7, tint: color.resolve(in: environment))
    case .harness(let harness):
      let image = AgentHarnessImageKey(
        identifier: harness, scheme: environment.colorScheme, scale: environment.displayScale,
        monogram: true
      ).image()
      showIcon(image: image, width: 16)
    case .failure:
      valueColor = Theme.failure.resolve(in: environment)
    case .sessionID:
      let label = String(localized: "Copy session ID")
      #if os(macOS)
        let copy = copyButton ?? MacToolCopyButton()
        if copyButton == nil {
          copy.configureAccessibility(role: .button, isElement: true)
          copy.setAccessibilityChildren([])
          addSubview(copy)
          copyButton = copy
        }
        copy.isHidden = false
        copy.show(label: label, enabled: true) { fact.value }
      #else
        let size = Theme.Control.target
        let copy = copyButton ?? MobileToolCopyButton(frame: CGRect(x: 0, y: 0, width: size, height: size))
        if copyButton == nil {
          addSubview(copy)
          copyButton = copy
        }
        copy.isHidden = false
        copy.show(label: label, sourceChanged: true) { fact.value }
        accessibilityCustomActions = [
          UIAccessibilityCustomAction(name: label) { [weak copy] _ in
            copy?.accessibilityActivate() ?? false
          }
        ]
      #endif
    case .text: break
    }
    valueField.textColor = valueColor
  }

  private func showIcon(symbol: String? = nil, image: NativeImage? = nil, width: CGFloat, tint: NativeColor? = nil) {
    let view = iconView ?? NativeIcon()
    if iconView == nil {
      addSubview(view)
      iconView = view
    }
    iconWidth = width
    view.isHidden = false
    if let symbol {
      view.show(symbol: symbol, pointSize: width, tintColor: tint)
    } else {
      view.image = image
      #if os(macOS)
        view.contentTintColor = tint
      #else
        view.tintColor = tint
      #endif
    }
  }

  private func computeLayout(width: CGFloat) -> (
    title: CGRect, value: CGRect, icon: CGRect, copy: CGRect, height: CGFloat
  ) {
    let insetH = Theme.Spacing.medium
    let insetV: CGFloat = 8
    let innerW = max(1, width - 2 * insetH)
    let hasCopy = copyButton?.isHidden == false
    let copyW: CGFloat = hasCopy ? Theme.Control.target + Theme.Spacing.extraSmall : 0
    let iconInset: CGFloat = iconWidth > 0 ? iconWidth + Theme.Spacing.extraSmall : 0
    let available = max(1, innerW - copyW - iconInset)

    if !hasTitle {
      let valH = max(valueField.font.lineHeight, valueField.height(for: available))
      let rect = CGRect(x: insetH, y: insetV, width: available, height: ceil(valH))
      return (.zero, rect, .zero, .zero, ceil(valH + 2 * insetV))
    }

    let titleNaturalW = min(innerW, titleField.lineWidth)
    let valueNatural = valueField.preferredSize(in: .init(width: available))
    let stacked =
      !hasCopy && titleNaturalW + Theme.Spacing.small + valueNatural.width > available
    let titleW = stacked ? innerW : min(titleNaturalW, max(1, innerW * 0.5))
    let valueW =
      stacked
      ? available
      : (isSingleLineValue
        ? max(1, available - titleW - Theme.Spacing.small)
        : min(available - titleW - Theme.Spacing.small, max(1, valueNatural.width)))
    let titleH = titleField.height(for: titleW)
    let valueH =
      isSingleLineValue
      ? ceil(valueField.font.lineHeight)
      : max(ceil(valueField.font.lineHeight), valueField.height(for: max(1, valueW)))
    let middle = stacked ? titleH + Theme.Spacing.small + valueH : max(titleH, valueH)
    let contentH = hasCopy ? max(middle, Theme.Control.target - 4) : middle
    let totalH = ceil(contentH + 2 * insetV)

    func piece(_ leading: CGFloat, y top: CGFloat, width span: CGFloat, height: CGFloat) -> CGRect {
      CGRect(
        x: insetH + (rtl ? innerW - leading - span : leading),
        y: floor(top), width: max(0, span), height: height)
    }
    func centered(_ size: CGFloat) -> CGFloat { insetV + (contentH - size) / 2 }
    let valueY = stacked ? insetV + titleH + Theme.Spacing.small : centered(valueH)
    let end = innerW - copyW
    let finalValW = max(1, valueW)
    let titleRect = piece(
      0, y: stacked ? insetV : centered(titleH), width: titleW, height: titleH)
    let valueRect = piece(
      stacked ? iconInset : end - finalValW, y: valueY, width: finalValW, height: valueH)
    let iconRect = piece(
      (stacked ? 0 : end - finalValW - iconInset), y: valueY + (valueH - iconWidth) / 2,
      width: iconWidth, height: iconWidth)
    let copyRect = piece(
      innerW - Theme.Control.target, y: centered(Theme.Control.target),
      width: Theme.Control.target, height: Theme.Control.target)
    return (titleRect, valueRect, iconRect, copyRect, totalH)
  }

  override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    let width = limit.width ?? bounds.width
    guard width > 1 else { return CGSize(width: width, height: 28) }
    return CGSize(width: width, height: computeLayout(width: width).height)
  }

  func measure(width: CGFloat) {
    guard width > 1 else { return }
    let height = computeLayout(width: width).height
    #if os(macOS)
      if measuredHeight.constant != height { measuredHeight.constant = height }
    #endif
  }

  override func arrange(in rect: CGRect) {
    guard rect.width > 1 else { return }
    let layout = computeLayout(width: rect.width)
    titleField.place(in: layout.title)
    valueField.place(in: layout.value)
    iconView?.place(in: layout.icon)
    copyButton?.place(in: layout.copy)
    #if os(macOS)
      if measuredHeight.constant != layout.height { measuredHeight.constant = layout.height }
    #endif
  }
}

private final class SessionProgressRowView: NativeLayoutView, SessionMeasurableRow {
  #if os(macOS)
    private let bar = NSLevelIndicator()
    private lazy var measuredHeight = heightAnchor.constraint(equalToConstant: 36)
  #else
    private let bar = UIProgressView(progressViewStyle: .default)
  #endif
  private let caption = NativeLabel(secondary: true)

  override init(frame: CGRect) {
    super.init(frame: frame)
    #if os(macOS)
      bar.levelIndicatorStyle = .continuousCapacity
      bar.minValue = 0
      bar.maxValue = 1
      measuredHeight.isActive = true
    #endif
    addSubview(bar)
    addSubview(caption)
    configureAccessibility(isElement: true)
  }

  func show(_ fraction: Double, label: String, environment: NativeViewContext, width: CGFloat) {
    let tint: NativeColor =
      fraction > 0.85 ? Theme.warning.resolve(in: environment) : .secondaryLabel
    #if os(macOS)
      bar.doubleValue = fraction
      bar.fillColor = tint
    #else
      bar.progress = Float(fraction)
      bar.progressTintColor = tint
    #endif
    caption.font = environment.font(.caption1)
    caption.value = label
    caption.align(environment.layoutDirection == .rightToLeft ? .right : .left)
    configureAccessibility(label: label)
    measure(width: width)
    invalidateMeasurement()
  }

  override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    let width = limit.width ?? bounds.width
    let inner = max(1, width - 2 * Theme.Spacing.medium)
    let height = ceil(8 + 4 + caption.height(for: inner) + 16)
    return CGSize(width: width, height: height)
  }

  func measure(width: CGFloat) {
    guard width > 1 else { return }
    let height = preferredSize(in: .init(width: width)).height
    #if os(macOS)
      if measuredHeight.constant != height { measuredHeight.constant = height }
    #endif
  }

  override func arrange(in rect: CGRect) {
    let insetH = Theme.Spacing.medium
    let insetV: CGFloat = 8
    let inner = max(1, rect.width - 2 * insetH)
    bar.place(x: insetH, y: insetV, width: inner, height: 8)
    let captionH = caption.height(for: inner)
    caption.place(x: insetH, y: insetV + 12, width: inner, height: captionH)
    #if os(macOS)
      let total = ceil(insetV + 12 + captionH + insetV)
      if measuredHeight.constant != total { measuredHeight.constant = total }
    #endif
  }
}

private final class SessionTodoRowView: NativeLayoutView, SessionMeasurableRow {
  private let step = PlanChecklistStep(frame: .zero)
  #if os(macOS)
    private lazy var measuredHeight = heightAnchor.constraint(equalToConstant: 28)
  #endif

  override init(frame: CGRect) {
    super.init(frame: frame)
    addSubview(step)
    #if os(macOS)
      measuredHeight.isActive = true
    #endif
  }

  func show(_ todo: SectionReading.Todo, environment: NativeViewContext, width: CGFloat) {
    let appearance = PlanStepAppearance(todo.state, style: PlanChecklistStyle(environment))
    step.configure(todo, appearance: appearance)
    measure(width: width)
    invalidateMeasurement()
  }

  override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    let width = limit.width ?? bounds.width
    let inner = max(1, width - 2 * Theme.Spacing.medium)
    return CGSize(width: width, height: ceil(step.height(at: inner) + 12))
  }

  func measure(width: CGFloat) {
    guard width > 1 else { return }
    let height = preferredSize(in: .init(width: width)).height
    #if os(macOS)
      if measuredHeight.constant != height { measuredHeight.constant = height }
    #endif
  }

  override func arrange(in rect: CGRect) {
    let insetH = Theme.Spacing.medium
    let inner = max(1, rect.width - 2 * insetH)
    let height = step.height(at: inner)
    step.place(x: insetH, y: 6, width: inner, height: height)
    #if os(macOS)
      let total = ceil(height + 12)
      if measuredHeight.constant != total { measuredHeight.constant = total }
    #endif
  }
}

final class SessionFileRowView: NativeLayoutView, SessionMeasurableRow {
  private let status = NativeLabel(lines: 1)
  private let name = NativeLabel(lines: 1)
  private let folder = NativeLabel(lines: 1)
  private var file: SectionReading.ChangedFile?
  #if os(macOS)
    private lazy var measuredHeight = heightAnchor.constraint(equalToConstant: 28)
  #endif

  override init(frame: CGRect) {
    super.init(frame: frame)
    status.align(.center)
    status.font = .monospaced(size: NativeFont.preferredFont(forTextStyle: .caption1).pointSize, weight: .bold)
    name.font = .preferredFont(forTextStyle: .body)
    folder.font = .preferredFont(forTextStyle: .caption1)
    folder.textColor = .tertiaryLabel
    name.lineBreakMode = .byTruncatingTail
    folder.lineBreakMode = .byTruncatingHead
    for label in [status, name, folder] {
      label.configureAccessibility(isElement: false)
      addSubview(label)
    }
    configureAccessibility(role: .staticText, isElement: true)
    attachContextMenu { [weak self] in
      guard let path = self?.file?.path else { return [] }
      return [
        NativeMenuItem(title: String(localized: "Copy Path"), symbol: "doc.on.doc") {
          Pasteboard.copy(path)
        }
      ]
    }
    #if os(macOS)
      let action = NSAccessibilityCustomAction(name: "Copy Path") { [weak self] in
        guard let path = self?.file?.path else { return false }
        return Pasteboard.write(path)
      }
      setAccessibilityCustomActions([action])
      measuredHeight.isActive = true
    #else
      accessibilityCustomActions = [
        UIAccessibilityCustomAction(name: String(localized: "Copy Path")) { [weak self] _ in
          guard let path = self?.file?.path else { return false }
          return Pasteboard.write(path)
        }
      ]
    #endif
  }

  func show(_ file: SectionReading.ChangedFile, width: CGFloat = 0) {
    guard self.file != file else {
      if width > 1 { measure(width: width) }
      return
    }
    self.file = file
    let url = URL(filePath: file.path)
    status.value = file.letter
    name.value = url.lastPathComponent
    folder.value = url.deletingLastPathComponent().relativePath
    switch file.letter {
    case "A": status.textColor = .systemGreen
    case "D": status.textColor = .systemRed
    case "R": status.textColor = .systemPurple
    default: status.textColor = .systemOrange
    }
    setToolTip(file.path)
    configureAccessibility(label: "\(file.path), \(file.status)")
    if width > 1 { measure(width: width) }
    requestLayout()
  }

  override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    let height = ceil(NativeFont.preferredFont(forTextStyle: .body).pointSize) + 16
    return CGSize(width: limit.width ?? bounds.width, height: max(28, height))
  }

  func measure(width: CGFloat) {
    let height = preferredSize(in: .init(width: width)).height
    #if os(macOS)
      if measuredHeight.constant != height { measuredHeight.constant = height }
    #endif
  }

  override func arrange(in rect: CGRect) {
    let edge = Theme.Spacing.medium
    let gap = Theme.Spacing.small
    let innerW = max(0, rect.width - 2 * edge)
    let nameStart = 14 + gap
    let space = max(0, innerW - nameStart - gap)
    let nameWidth = min(name.lineWidth, max(0.6 * space, space - folder.lineWidth))
    let rtl = isLayoutRightToLeft
    func place(_ field: NativeLabel, position: CGFloat, width: CGFloat) {
      let height = ceil(field.contentSizeThatFits().height)
      field.place(
        x: edge + (rtl ? innerW - position - width : position),
        y: floor((rect.height - height) / 2), width: width, height: height)
    }
    place(status, position: 0, width: 14)
    place(name, position: nameStart, width: nameWidth)
    place(folder, position: nameStart + nameWidth + gap, width: max(0, space - nameWidth))
  }
}

// MARK: - SessionResourceRowView

final class SessionResourceButton: ContentButton {
  enum RowAction: Equatable {
    case none
    case disclosure(expanded: Bool)
    case session
  }

  var rowAction = RowAction.none
  var rtl = false
  var onPress: (@MainActor () -> Void)?

  override init(frame: CGRect) {
    super.init(frame: frame)
    #if os(macOS)
      title = ""
      isBordered = false
      target = self
      action = #selector(pressed)
    #else
      backgroundColor = .clear
      addTarget(self, action: #selector(pressed), for: .primaryActionTriggered)
    #endif
    configureAccessibility(role: .button, isElement: true)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  @objc private func pressed() {
    guard isEnabled else { return }
    onPress?()
  }

  #if os(macOS)
    override func keyDown(with event: NSEvent) {
      guard case .disclosure(let open) = rowAction,
        event.modifierFlags.isDisjoint(with: [.command, .option, .control, .shift]),
        event.keyCode == 123 || event.keyCode == 124
      else {
        super.keyDown(with: event)
        return
      }
      if open != (event.keyCode == (rtl ? 123 : 124)) { performClick(nil) }
    }
  #endif
}

final class SessionResourceRowView: NativeLayoutView, SessionMeasurableRow {
  let button = SessionResourceButton(frame: .zero)
  private let chevron = NativeIcon()
  private let activityIcon = NativeIcon()
  private let titleField = NativeLabel()
  private let summaryField = NativeLabel(secondary: true)
  private var rtl = false
  private var hasChevron = false
  private var hasActivity = false
  private var bodyPointSize: CGFloat = 13
  private var minimumRowHeight: CGFloat = 0
  #if os(macOS)
    private lazy var measuredHeight = heightAnchor.constraint(equalToConstant: 32)
  #endif

  override init(frame: CGRect) {
    super.init(frame: frame)
    for child in [chevron, activityIcon, titleField, summaryField] as [NativeView] {
      child.configureAccessibility(isElement: false)
      #if os(iOS)
        child.isUserInteractionEnabled = false
      #endif
      addSubview(child)
    }
    addSubview(button)
    #if os(macOS)
      measuredHeight.isActive = true
    #endif
  }

  func show(
    child section: EventSection, enabled: Bool, environment: NativeViewContext, width: CGFloat,
    activate: @escaping @MainActor () -> Void
  ) {
    configure(
      title: section.title, summary: section.summary, chevronSymbol: "arrow.triangle.branch",
      activitySymbol: nil, action: .session, enabled: enabled,
      buttonID: "inspector-section-\(section.id)", rowID: nil,
      help: String(localized: "Opens the subagent session"), value: nil,
      minHeight: 37, environment: environment, width: width, activate: activate)
  }

  func show(
    resource: SessionInspectorResource, expanded: Bool, environment: NativeViewContext,
    width: CGFloat, activate: @escaping @MainActor () -> Void
  ) {
    let section = resource.section
    let interactive = !section.details.isEmpty
    let isRTL = environment.layoutDirection == .rightToLeft
    let symbol =
      interactive ? (expanded ? "chevron.down" : (isRTL ? "chevron.left" : "chevron.right")) : nil
    let buttonID =
      resource.activitySymbol == nil
      ? "inspector-section-\(section.id)" : "activity-toggle-\(section.id)"
    let rowID = resource.activitySymbol == nil ? nil : "activity-\(section.id)"
    configure(
      title: section.title, summary: section.summary, chevronSymbol: symbol,
      activitySymbol: resource.activitySymbol,
      action: interactive ? .disclosure(expanded: expanded) : .none,
      enabled: interactive, buttonID: buttonID, rowID: rowID, help: nil,
      value: interactive
        ? (expanded ? String(localized: "Expanded") : String(localized: "Collapsed")) : nil,
      minHeight: 0, environment: environment, width: width, activate: activate)
  }

  func show(
    historyCount count: Int, expanded: Bool, environment: NativeViewContext, width: CGFloat,
    activate: @escaping @MainActor () -> Void
  ) {
    let isRTL = environment.layoutDirection == .rightToLeft
    let symbol = expanded ? "chevron.down" : (isRTL ? "chevron.left" : "chevron.right")
    configure(
      title: String(localized: "Lifecycle history (\(count))"), summary: "",
      chevronSymbol: symbol, activitySymbol: nil, action: .disclosure(expanded: expanded),
      enabled: true, buttonID: "inspector-lifecycle", rowID: nil, help: nil,
      value: expanded ? String(localized: "Expanded") : String(localized: "Collapsed"),
      minHeight: 0, environment: environment, width: width, activate: activate)
  }

  private func configure(
    title: String, summary: String, chevronSymbol: String?, activitySymbol: String?,
    action: SessionResourceButton.RowAction, enabled: Bool, buttonID: String, rowID: String?,
    help: String?, value: String?, minHeight: CGFloat, environment: NativeViewContext,
    width: CGFloat, activate: @escaping @MainActor () -> Void
  ) {
    rtl = environment.layoutDirection == .rightToLeft
    minimumRowHeight = minHeight
    let font = environment.font(.body)
    bodyPointSize = font.pointSize
    let hasButton = action != .none
    let disabledLink = hasButton && !enabled
    titleField.font = font
    summaryField.font = font
    titleField.value = title
    summaryField.value = summary
    titleField.align(rtl ? .right : .left)
    summaryField.align(rtl ? .left : .right)
    #if os(macOS)
      titleField.textColor = disabledLink ? .disabledControlTextColor : .labelColor
      summaryField.textColor = disabledLink ? .disabledControlTextColor : .secondaryLabelColor
    #else
      titleField.textColor = disabledLink ? .tertiaryLabel : .label
      summaryField.textColor = disabledLink ? .tertiaryLabel : .secondaryLabel
    #endif
    hasChevron = chevronSymbol != nil
    chevron.isHidden = !hasChevron
    chevron.show(symbol: chevronSymbol, pointSize: 10, tintColor: .secondaryLabel)
    hasActivity = activitySymbol != nil
    activityIcon.isHidden = !hasActivity
    activityIcon.show(symbol: activitySymbol, pointSize: font.pointSize, tintColor: .secondaryLabel)

    let spoken = [title, summary].filter { !$0.isEmpty }.joined(separator: ", ")
    if let rowID { identify(rowID) }
    button.isHidden = !hasButton
    button.isEnabled = enabled
    button.rowAction = action
    button.rtl = rtl
    button.onPress = hasButton ? activate : nil
    if hasButton {
      button.configureAccessibility(
        id: buttonID, label: spoken, value: value, help: help, role: .button, isElement: true)
      configureAccessibility(role: .group, isElement: false)
    } else {
      configureAccessibility(label: spoken, role: .staticText, isElement: true)
    }
    measure(width: width)
    invalidateMeasurement()
  }

  private func computeLayout(width: CGFloat) -> (
    chevron: CGRect, activity: CGRect, title: CGRect, summary: CGRect, height: CGFloat
  ) {
    let insetH = Theme.Spacing.medium
    let insetV = Theme.Spacing.small
    let gap = Theme.Spacing.small
    let glyphW: CGFloat = hasChevron ? 13 : 0
    let activityStart = insetH + (glyphW > 0 ? glyphW + Theme.Spacing.extraSmall : 0)
    let activityW: CGFloat = hasActivity ? ceil(bodyPointSize) + 2 : 0
    let textStart = activityStart + (activityW > 0 ? activityW + Theme.Spacing.extraSmall : 0)
    let available = max(1, width - textStart - insetH)
    let hasSummary = !summaryField.value.isEmpty
    let titleW = min(
      titleField.lineWidth, hasSummary ? max(1, floor(available * 0.55)) : available)
    let summaryW = hasSummary ? max(1, available - titleW - gap) : 0
    let titleH = titleField.height(for: titleW)
    let summaryH = hasSummary ? summaryField.height(for: summaryW) : 0
    let contentH = max(titleH, summaryH)
    let rowH = ceil(max(minimumRowHeight, contentH + 2 * insetV))

    func slot(_ left: CGFloat, _ span: CGFloat, _ height: CGFloat) -> CGRect {
      CGRect(
        x: rtl ? width - left - span : left, y: floor((rowH - height) / 2),
        width: max(0, span), height: height)
    }
    return (
      slot(insetH, glyphW, glyphW),
      slot(activityStart, activityW, activityW),
      slot(textStart, titleW, titleH),
      slot(textStart + titleW + gap, summaryW, summaryH),
      rowH
    )
  }

  override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    let width = limit.width ?? bounds.width
    guard width > 1 else { return CGSize(width: width, height: max(32, minimumRowHeight)) }
    return CGSize(width: width, height: computeLayout(width: width).height)
  }

  func measure(width: CGFloat) {
    guard width > 1 else { return }
    let height = computeLayout(width: width).height
    #if os(macOS)
      if measuredHeight.constant != height { measuredHeight.constant = height }
    #endif
  }

  override func arrange(in rect: CGRect) {
    guard rect.width > 1 else { return }
    let layout = computeLayout(width: rect.width)
    chevron.place(in: layout.chevron)
    activityIcon.place(in: layout.activity)
    titleField.place(in: layout.title)
    summaryField.place(in: layout.summary)
    button.place(in: rect)
    #if os(macOS)
      if measuredHeight.constant != layout.height { measuredHeight.constant = layout.height }
    #endif
  }
}

// MARK: - SessionDetailRowView

#if os(iOS)
  /// Lazily constructs transcript text styling only when a resource detail expands on iOS.
  private final class SessionDetailContext {
    let transcript = TranscriptTableEnvironment()
    private var style: TranscriptCollectionTextStyle?
    private var wrapsCode = true
    private var setCodeWrap: (Bool) -> Void = { _ in }

    var detailStyle: TranscriptCollectionTextStyle {
      if let style { return style }
      let style = TranscriptCollectionTextStyle(environment: transcript)
      style.setCodeWrap = setCodeWrap
      style.refresh(from: transcript.unobservedValues ?? NativeViewContext(), wrapsCode: wrapsCode)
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
#endif

private final class SessionDetailRowView: NativeLayoutView, SessionMeasurableRow {
  #if os(macOS)
    private let raw = MacToolRawSections()
    private lazy var measuredHeight = heightAnchor.constraint(equalToConstant: 1)
  #else
    private let section = MobileToolDetailSection()
  #endif

  override init(frame: CGRect) {
    super.init(frame: frame)
    #if os(macOS)
      addSubview(raw)
      measuredHeight.isActive = true
    #else
      addSubview(section)
      accessibilityElements = [section]
    #endif
  }

  #if os(macOS)
    func show(
      _ section: EventSection, environment: NativeViewContext, wrap: NativeValue<Bool>,
      width: CGFloat
    ) {
      raw.show(section.details, row: section.id, style: MacToolDetailStyle(environment, wrap: wrap))
      measure(width: width)
      invalidateMeasurement()
    }
  #else
    func show(
      _ item: MobileToolDetailSection.Item, style: TranscriptCollectionTextStyle, width: CGFloat
    ) {
      section.semanticContentAttribute =
        style.layoutDirection == .rightToLeft ? .forceRightToLeft : .forceLeftToRight
      section.show(item, style: style)
      measure(width: width)
      invalidateMeasurement()
    }
  #endif

  private func placedHeight(for width: CGFloat) -> CGFloat {
    let insetH = Theme.Spacing.medium
    let insetV = Theme.Spacing.small
    let inner = max(1, width - 2 * insetH)
    #if os(macOS)
      let height = raw.place(width: inner)
      raw.place(x: insetH, y: insetV, width: inner, height: height)
      return ceil(height + 2 * insetV)
    #else
      let height = section.place(width: inner)
      section.place(x: insetH, y: insetV, width: inner, height: height)
      return ceil(height + 2 * insetV)
    #endif
  }

  override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    let width = limit.width ?? bounds.width
    guard width > 1 else { return CGSize(width: width, height: 1) }
    return CGSize(width: width, height: placedHeight(for: width))
  }

  func measure(width: CGFloat) {
    guard width > 1 else { return }
    let height = placedHeight(for: width)
    #if os(macOS)
      if measuredHeight.constant != height { measuredHeight.constant = height }
    #endif
  }

  override func arrange(in rect: CGRect) {
    guard rect.width > 1 else { return }
    measure(width: rect.width)
  }
}
