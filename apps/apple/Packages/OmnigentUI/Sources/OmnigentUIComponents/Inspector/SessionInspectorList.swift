import CoreGraphics
import Foundation
import OmnigentCoreFFI
import OmnigentPlatform

#if os(macOS)
  import AppKit
  typealias MacInspectorResourceCell = SessionResourceRowView
  typealias DetailKey = Int
  private typealias DetailItem = EventSection
#else
  import UIKit
  private typealias DetailKey = MobileToolDetailSection.ID
  private typealias DetailItem = MobileToolDetailSection.Item
#endif
extension NativeSelectableText {
  fileprivate var textControl: NativeView {
    #if os(macOS)
      textField
    #else
      textView
    #endif
  }
  fileprivate func configureText(singleLine: Bool, selectable: Bool) {
    let mode: NSLineBreakMode = singleLine ? .byTruncatingMiddle : .byWordWrapping
    #if os(macOS)
      (textField.maximumNumberOfLines, textField.lineBreakMode) = (singleLine ? 1 : 0, mode)
      textField.isSelectable = selectable
    #else
      textView.textContainer.maximumNumberOfLines = singleLine ? 1 : 0
      textView.textContainer.lineBreakMode = mode
      textView.isSelectable = selectable
    #endif
  }
}
final class SessionInspectorListView: NativeLayoutView {
  typealias ID = SessionInspectorRows.ID
  private static let wrap = NativeValue(
    { UserDefaults.standard.object(forKey: codeBlockWordWrapKey) as? Bool ?? true },
    { UserDefaults.standard.set($0, forKey: codeBlockWordWrapKey) })
  let list = NativeListView<String, ID>(style: .insetGrouped, rowHeight: .automatic(estimated: 36))
  private var (expanded, sections): (Set<ID>, SessionInspectorSections?) = ([], nil)
  private var content: [ID: SessionInspectorRows.Content] = [:]
  fileprivate var environment = NativeViewContext()
  fileprivate var wrap: NativeValue<Bool> { Self.wrap }
  private var (wrapsCode, defaultsObserver): (Bool, NativeDefaultsObservation?) = (true, nil)
  #if os(iOS)
    private let transcriptEnv = TranscriptTableEnvironment()
    private var cachedDetailStyle: TranscriptCollectionTextStyle?
    fileprivate var detailStyle: TranscriptCollectionTextStyle {
      if let cachedDetailStyle { return cachedDetailStyle }
      let created = TranscriptCollectionTextStyle(environment: transcriptEnv)
      created.setCodeWrap = { Self.wrap.value = $0 }
      created.refresh(from: transcriptEnv.unobservedValues ?? .init(), wrapsCode: Self.wrap.value)
      cachedDetailStyle = created
      return created
    }
  #endif
  override init(frame: CGRect) {
    super.init(frame: frame)
    identify("session-inspector")
    addSubview(list)
    list.tableView.identify("session-inspector")
    list.configureNonSelectable(separators: true)
    list.allowsInnerControlFocus = true
    list.reuseID = { [weak self] id in self?.content[id]?.reuseID ?? "fact" }
    list.makeRow = {
      switch $0 {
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
    list.onWidthChanged = { ($0 as? InspectorAutoRow)?.measure(width: $1) }
    list.contextMenu = { [weak self] id in
      if case .file(let file) = self?.content[id] { copyPathListAction(file.path) } else { [] }
    }
    defaultsObserver = NativeDefaultsObservation(.standard) { [weak self] in
      if let self, wrapsCode != Self.wrap.value, let sections {
        update(sections, environment: environment)
      }
    }
  }
  private func signature(_ env: NativeViewContext) -> (InspectorRenderKey, [Bool]) {
    (
      InspectorRenderKey(env),
      [env.isEnabled, env.markdownBlockIsOpen, env.conversationActions.openSession != nil]
    )
  }
  func update(_ next: SessionInspectorSections, environment: NativeViewContext) {
    let previous = signature(self.environment)
    self.environment = environment
    #if os(iOS)
      transcriptEnv.values = environment
      cachedDetailStyle?.setCodeWrap = { Self.wrap.value = $0 }
      let detailChanged =
        cachedDetailStyle?.refresh(from: environment, wrapsCode: Self.wrap.value) ?? false
    #else
      let detailChanged = false
    #endif
    guard
      detailChanged || sections != next || wrapsCode != Self.wrap.value
        || previous != signature(environment)
    else { return }
    let switched = sections?.sessionID != next.sessionID
    if switched { expanded.removeAll() }
    (wrapsCode, sections) = (Self.wrap.value, next)
    display(next, reset: switched)
  }
  private func display(_ sections: SessionInspectorSections, reset: Bool = false) {
    let next = SessionInspectorRows(
      sections, expanded: expanded, canOpen: environment.conversationActions.openSession != nil)
    (expanded, content) = (expanded.filter { next.content[$0]?.selectable == true }, next.content)
    list.apply(sections: next.sections, forceReload: reset)
    if reset { list.scrollToTop() }
  }
  private func activate(_ id: ID) {
    guard let sections, let row = content[id], row.selectable else { return }
    switch row {
    case .child(let child, _):
      if let dest = child.sessionId { environment.conversationActions.openSession?(dest) }
    case .resource:
      expanded.formSymmetricDifference([id])
      display(sections)
    case .history:
      if expanded.contains(.key("history")) {
        expanded = expanded.filter { $0 != .key("history") && !$0.isActivity }
      } else {
        expanded.insert(.key("history"))
      }
      display(sections)
    default: break
    }
  }
  private func configure(_ view: NativeView, id: ID, width: CGFloat) {
    guard let row = content[id] else { return }
    switch row {
    case .fact(let fact):
      (view as? SessionFactRowView)?.show(fact: fact, environment: environment, width: width)
    case .note(let text, let caption):
      (view as? SessionFactRowView)?.show(
        note: text, caption: caption, environment: environment, width: width)
    case .progress(let fraction, let label):
      (view as? SessionProgressRowView)?.show(
        fraction, label: label, environment: environment, width: width)
    case .todo(let todo):
      (view as? SessionTodoRowView)?.show(todo, environment: environment, width: width)
    case .file(let file): (view as? SessionFileRowView)?.show(file, width: width)
    case .child, .resource, .history:
      (view as? SessionResourceRowView)?.show(row, environment: environment, width: width) {
        [weak self] in
        self?.activate(id)
      }
    case .detail(let item): (view as? SessionDetailRowView)?.show(item, host: self, width: width)
    }
  }
}
struct SessionInspectorRows {
  nonisolated enum ID: Hashable {
    case key(String)
    case detail(parent: String, isActivity: Bool, key: DetailKey)
    var isActivity: Bool {
      if case .key(let raw) = self { raw.hasPrefix("activity:") } else { false }
    }
  }
  fileprivate enum Content: Equatable {
    case fact(SessionInspectorFact)
    case note(String, caption: Bool)
    case progress(Double, String)
    case todo(SectionReading.Todo)
    case file(SectionReading.ChangedFile)
    case child(EventSection, enabled: Bool)
    case resource(SessionInspectorResource, expanded: Bool)
    case history(Int, expanded: Bool)
    case detail(DetailItem)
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
      case .detail: "detail"
      default: "fact"
      }
    }
  }
  private(set) var sections: [NativeListSection<String, ID>] = []
  fileprivate private(set) var content: [ID: Content] = [:]
  init(_ sections: SessionInspectorSections, expanded: Set<ID>, canOpen: Bool) {
    append(
      "session", title: sloc("Session"),
      rows: sections.facts.map { (.key("fact:\($0.id)"), .fact($0)) }, skipEmpty: false)
    if let usage = sections.usage {
      var entries: [(ID, Content)] = []
      if let fraction = usage.fraction {
        entries.append((.key("progress"), .progress(fraction, usage.contextLabel)))
      } else if let tokens = usage.contextTokens {
        let title = sloc("Context tokens")
        entries.append(
          (.key("tokens"), .fact(.init(id: title, title: title, value: tokens.formatted()))))
      }
      if let cost = usage.costLabel {
        let title = sloc("Cost")
        entries.append((.key("cost"), .fact(.init(id: title, title: title, value: cost))))
      }
      entries += usage.byModel.enumerated().map {
        (.key("model:\($0.offset)"), .note($0.element, caption: true))
      }
      append("usage", title: sloc("Usage"), rows: entries, skipEmpty: false)
    }
    append(
      "plan", title: sloc("Plan"),
      rows: sections.todos.map { (.key("todo:\($0.id)"), .todo($0)) })
    append(
      "viewers", title: sloc("Viewers"),
      rows: sections.viewers.map { viewer in
        let text = viewer.isIdle ? sloc("Idle") : sloc("Active")
        return (
          .key("viewer:\(viewer.id)"),
          .fact(
            .init(
              id: viewer.id, title: viewer.name, value: text, face: viewer.isIdle ? .text : .active)
          )
        )
      })
    for section in sections.files {
      let files = SectionReading.changedFiles(section)
      let rows: [(ID, Content)] =
        files.isEmpty
        ? [(.key("summary:\(section.id)"), .note(section.summary, caption: false))]
        : files.enumerated().map { (.key("file:\(section.id):\($0.offset)"), .file($0.element)) }
      append(
        "files:\(section.id)", title: sloc("Changed Files"),
        footer: files.isEmpty ? nil : section.summary, rows: rows, skipEmpty: false)
    }
    append(
      "subagents", title: sloc("Subagents"),
      rows: sections.children.map {
        (.key("child:\($0.id)"), .child($0, enabled: canOpen && $0.sessionId != nil))
      })
    for (section, title) in [
      ("environment", sloc("Environment")), ("other", sloc("Other")),
    ] {
      let resources = section == "environment" ? sections.environment : sections.others
      guard !resources.isEmpty else { continue }
      var entries: [(ID, Content)] = []
      for resource in resources {
        addResource(
          .init(resource), id: .key("resource:\(resource.id)"), expanded: expanded, to: &entries)
      }
      append(section, title: title, rows: entries, skipEmpty: false)
    }
    if !sections.lifecycle.isEmpty {
      let isOpen = expanded.contains(.key("history"))
      var entries: [(ID, Content)] = [
        (.key("history"), .history(sections.lifecycle.count, expanded: isOpen))
      ]
      if isOpen {
        for row in sections.lifecycle.reversed() {
          let id = ID.key("activity:\(row.id)")
          addResource(
            .init(activity: row, expanded: expanded.contains(id)), id: id, expanded: expanded,
            to: &entries)
        }
      }
      append("lifecycle", rows: entries, skipEmpty: false)
    }
  }
  private mutating func append(
    _ id: String, title: String? = nil, footer: String? = nil, rows: [(ID, Content)],
    skipEmpty: Bool = true
  ) {
    if skipEmpty && rows.isEmpty { return }
    for (key, item) in rows { content[key] = item }
    sections.append(
      .init(id: id, header: title.map(NativeListHeader.title), footer: footer, rows: rows.map(\.0)))
  }
  private mutating func addResource(
    _ resource: SessionInspectorResource, id: ID, expanded: Set<ID>,
    to entries: inout [(ID, Content)]
  ) {
    let section = resource.section
    let visible = expanded.contains(id) && !section.details.isEmpty
    entries.append((id, .resource(resource, expanded: visible)))
    guard visible else { return }
    let isActivity = resource.activitySymbol != nil
    #if os(macOS)
      entries.append(
        (.detail(parent: section.id, isActivity: isActivity, key: 0), .detail(section)))
    #else
      MobileToolDetailSection.Item.forEach(section.details, row: section.id) { detail, item in
        entries.append(
          (.detail(parent: section.id, isActivity: isActivity, key: detail), .detail(item)))
      }
    #endif
  }
}
private final class SessionFactRowView: InspectorAutoRow {
  private let (titleField, valueField) = (NativeLabel(), NativeSelectableText())
  private var (iconView, iconWidth): (NativeIcon?, CGFloat) = (nil, 0)
  private var (rtl, hasTitle, isSingleLineValue) = (false, true, false)
  #if os(macOS)
    private var copyButton: MacToolCopyButton?
  #else
    private var copyButton: MobileToolCopyButton?
  #endif
  override init(frame: CGRect) {
    super.init(frame: frame)
    titleField.configureAccessibility(isElement: false)
    addSubviews([titleField, valueField])
    configureAccessibility(isElement: true)
  }
  func show(fact: SessionInspectorFact, environment: NativeViewContext, width: CGFloat) {
    let isSessionID = fact.face == .sessionID
    let independent = fact.face == .sessionID || fact.face == .failure
    apply(
      title: fact.title, value: fact.value,
      font: isSessionID ? Theme.codeFont : environment.font(.body),
      singleLine: isSessionID, selectable: true, environment: environment)
    var valueColor: NativeColor = .secondaryLabel
    switch fact.face {
    case .status(let status):
      valueColor = environment.tint(status.tint)
      showIcon(symbol: status.systemImage, width: 14, tint: valueColor)
    case .dot(let color):
      showIcon(symbol: "circle.fill", width: 7, tint: environment.tint(color))
    case .harness(let harness):
      let key = AgentHarnessImageKey(
        identifier: harness, scheme: environment.colorScheme, scale: environment.displayScale,
        monogram: true)
      showIcon(image: key.image(), width: 16)
    case .active: valueColor = environment.tint(Theme.running)
    case .failure: valueColor = environment.tint(Theme.failure)
    case .sessionID: showCopyButton(label: sloc("Copy session ID"), value: fact.value)
    case .text: break
    }
    valueField.textColor = valueColor
    configureAccessibility(
      label: fact.title, value: independent ? nil : fact.value,
      role: independent ? .group : .staticText)
    valueField.textControl.configureAccessibility(isElement: independent)
    if independent {
      setAccessibleElements([valueField.textControl] + [copyButton].compactMap(\.self))
    }
    refreshRow(width: width)
  }
  func show(note text: String, caption: Bool, environment: NativeViewContext, width: CGFloat) {
    apply(
      title: nil, value: text, font: environment.font(caption ? .caption1 : .body),
      singleLine: false, selectable: caption, environment: environment)
    valueField.textColor = .secondaryLabel
    configureAccessibility(label: text, value: nil, role: .staticText)
    refreshRow(width: width)
  }
  private func apply(
    title: String?, value: String, font: NativeFont, singleLine: Bool, selectable: Bool,
    environment: NativeViewContext
  ) {
    (rtl, hasTitle, isSingleLineValue) = (environment.isRightToLeft, title != nil, singleLine)
    iconWidth = 0
    iconView?.isHidden = true
    copyButton?.isHidden = true
    (titleField.isHidden, titleField.font) = (!hasTitle, environment.font(.body))
    (titleField.textColor, titleField.value) = (.primaryLabel, title ?? "")
    titleField.align(rtl ? .right : .left)
    (valueField.font, valueField.text) = (font, value)
    valueField.alignment = hasTitle ? (rtl ? .left : .right) : (rtl ? .right : .left)
    valueField.configureText(singleLine: singleLine, selectable: selectable)
  }
  private func showCopyButton(label: String, value: String) {
    #if os(macOS)
      let copy = ensure(&copyButton) {
        let btn = MacToolCopyButton()
        btn.configureAccessibility(role: .button, isElement: true)
        btn.setAccessibleElements([])
        return btn
      }
      copy.isHidden = false
      copy.show(label: label, enabled: true) { value }
    #else
      let side = Theme.Control.target
      let copy = ensure(&copyButton) {
        MobileToolCopyButton(frame: CGRect(x: 0, y: 0, width: side, height: side))
      }
      copy.isHidden = false
      copy.show(label: label, sourceChanged: true) { value }
      setCustomAccessibilityActions([
        (label, { @MainActor @Sendable [weak copy] in copy?.accessibilityActivate() ?? false })
      ])
    #endif
  }
  private func showIcon(
    symbol: String? = nil, image: NativeImage? = nil, width: CGFloat, tint: NativeColor? = nil
  ) {
    let view = ensure(&iconView) { NativeIcon() }
    (iconWidth, view.isHidden) = (width, false)
    if let symbol {
      view.show(symbol: symbol, pointSize: width, tintColor: tint)
    } else {
      view.image = image
      view.setIconTint(tint)
    }
  }
  private func layoutPass(width: CGFloat, placing: Bool) -> CGFloat {
    let (insetH, insetV) = (Space.medium, CGFloat(8))
    let (innerW, hasCopy) = (max(1, width - 2 * insetH), copyButton?.isHidden == false)
    let copyW: CGFloat = hasCopy ? Theme.Control.target + Space.extraSmall : 0
    let iconInset: CGFloat = iconWidth > 0 ? iconWidth + Space.extraSmall : 0
    let available = max(1, innerW - copyW - iconInset)
    if !hasTitle {
      let valH = max(valueField.font.lineHeight, valueField.height(for: available))
      if placing {
        titleField.place(in: .zero)
        valueField.place(x: insetH, y: insetV, width: available, height: ceil(valH))
        iconView?.place(in: .zero)
        copyButton?.place(in: .zero)
      }
      return ceil(valH + 2 * insetV)
    }
    let titleNaturalW = min(innerW, titleField.lineWidth)
    let valueNatural = valueField.preferredSize(in: .init(width: available))
    let stacked = !hasCopy && titleNaturalW + Space.small + valueNatural.width > available
    let titleW = stacked ? innerW : min(titleNaturalW, max(1, innerW * 0.5))
    let remaining = available - titleW - Space.small
    let valueW = max(
      1, stacked ? available : (isSingleLineValue ? remaining : min(remaining, valueNatural.width)))
    let titleH = titleField.height(for: titleW)
    let valueH =
      isSingleLineValue
      ? ceil(valueField.font.lineHeight)
      : max(ceil(valueField.font.lineHeight), valueField.height(for: valueW))
    let middle = stacked ? titleH + Space.small + valueH : max(titleH, valueH)
    let contentH = hasCopy ? max(middle, Theme.Control.target - 4) : middle
    if placing {
      let (end, side) = (innerW - copyW, Theme.Control.target)
      let valueY = stacked ? insetV + titleH + Space.small : insetV + (contentH - valueH) / 2
      let titleY = stacked ? insetV : insetV + (contentH - titleH) / 2
      titleField.placeDirected(
        0, floor(titleY), titleW, titleH, in: innerW, inset: insetH, rtl: rtl)
      valueField.placeDirected(
        stacked ? iconInset : end - valueW, floor(valueY), valueW, valueH, in: innerW,
        inset: insetH, rtl: rtl)
      iconView?.placeDirected(
        stacked ? 0 : end - valueW - iconInset, floor(valueY + (valueH - iconWidth) / 2), iconWidth,
        iconWidth, in: innerW, inset: insetH, rtl: rtl)
      copyButton?.placeDirected(
        innerW - side, floor(insetV + (contentH - side) / 2), side, side, in: innerW, inset: insetH,
        rtl: rtl)
    }
    return ceil(contentH + 2 * insetV)
  }
  override func rowHeight(for width: CGFloat) -> CGFloat {
    layoutPass(width: width, placing: false)
  }
  override func layoutRow(in rect: CGRect) -> CGFloat {
    layoutPass(width: rect.width, placing: true)
  }
}
private final class SessionProgressRowView: InspectorStackRow {
  private let caption: NativeLabel
  override var defaultRowHeight: CGFloat { 36 }
  #if os(macOS)
    private let bar: NSLevelIndicator
  #else
    private let bar: UIProgressView
  #endif
  init() {
    let caption = NativeLabel(secondary: true)
    #if os(macOS)
      let bar = NSLevelIndicator()
      (bar.levelIndicatorStyle, bar.minValue, bar.maxValue) = (.continuousCapacity, 0, 1)
    #else
      let bar = UIProgressView(progressViewStyle: .default)
    #endif
    (self.bar, self.caption) = (bar, caption)
    super.init(
      vCol(
        4, insets: .init(horizontal: Space.medium, vertical: 8),
        [SizedContent(bar, height: 8), caption]))
    configureAccessibility(isElement: true)
  }
  func show(_ fraction: Double, label: String, environment: NativeViewContext, width: CGFloat) {
    let tint: NativeColor = fraction > 0.85 ? environment.tint(Theme.warning) : .secondaryLabel
    #if os(macOS)
      (bar.doubleValue, bar.fillColor) = (fraction, tint)
    #else
      (bar.progress, bar.progressTintColor) = (Float(fraction), tint)
    #endif
    (caption.font, caption.value) = (environment.font(.caption1), label)
    caption.align(environment.isRightToLeft ? .right : .left)
    configureAccessibility(label: label)
    refreshRow(width: width)
  }
}
private final class SessionTodoRowView: InspectorAutoRow {
  private let step = PlanChecklistStep()
  override init(frame: CGRect) {
    super.init(frame: frame)
    addSubview(step)
  }
  func show(_ todo: SectionReading.Todo, environment: NativeViewContext, width: CGFloat) {
    step.configure(
      todo, appearance: PlanStepAppearance(todo.state, style: PlanChecklistStyle(environment)))
    refreshRow(width: width)
  }
  override func rowHeight(for width: CGFloat) -> CGFloat {
    ceil(step.height(at: max(1, width - 2 * Space.medium)) + 12)
  }
  override func layoutRow(in rect: CGRect) -> CGFloat {
    let inner = max(1, rect.width - 2 * Space.medium)
    let height = step.height(at: inner)
    step.place(x: Space.medium, y: 6, width: inner, height: height)
    return ceil(height + 12)
  }
}
final class SessionFileRowView: InspectorAutoRow {
  private let status = NativeLabel(lines: 1)
  private let (name, folder) = (NativeLabel(lines: 1), NativeLabel(lines: 1))
  private var file: SectionReading.ChangedFile?
  override init(frame: CGRect) {
    super.init(frame: frame)
    status.align(.center)
    status.font = .monospaced(
      size: NativeFont.preferredFont(forTextStyle: .caption1).pointSize, weight: .bold)
    name.font = .preferredFont(forTextStyle: .body)
    (folder.font, folder.textColor) = (.preferredFont(forTextStyle: .caption1), .tertiaryLabel)
    (name.lineBreakMode, folder.lineBreakMode) = (.byTruncatingTail, .byTruncatingHead)
    addPassive([status, name, folder])
    configureAccessibility(role: .staticText, isElement: true)
    let copyTitle = sloc("Copy Path")
    attachContextMenu { [weak self] in
      self?.file.map { path in
        [NativeMenuItem(title: copyTitle, symbol: "doc.on.doc") { Pasteboard.copy(path.path) }]
      }
        ?? []
    }
    setCustomAccessibilityActions([
      (
        copyTitle,
        { @MainActor @Sendable [weak self] in self?.file.map { Pasteboard.write($0.path) } ?? false
        }
      )
    ])
  }
  func show(_ file: SectionReading.ChangedFile, width: CGFloat = 0) {
    guard self.file != file else {
      if width > 1 { measure(width: width) }
      return
    }
    self.file = file
    let url = URL(filePath: file.path)
    (status.value, name.value) = (file.letter, url.lastPathComponent)
    folder.value = url.deletingLastPathComponent().relativePath
    status.textColor =
      ["A": .systemGreen, "D": .systemRed, "R": .systemPurple][file.letter] ?? .systemOrange
    setToolTip(file.path)
    configureAccessibility(label: "\(file.path), \(file.status)")
    if width > 1 { measure(width: width) }
    requestLayout()
  }
  override func rowHeight(for width: CGFloat) -> CGFloat {
    max(28, ceil(NativeFont.preferredFont(forTextStyle: .body).pointSize) + 16)
  }
  override func layoutRow(in rect: CGRect) -> CGFloat {
    let (innerW, nameStart) = (max(0, rect.width - 2 * Space.medium), 14 + Space.small)
    let space = max(0, innerW - 14 - 2 * Space.small)
    let nameW = min(name.lineWidth, max(0.6 * space, space - folder.lineWidth))
    for (field, pos, span) in [
      (status, CGFloat(0), CGFloat(14)), (name, nameStart, nameW),
      (folder, nameStart + nameW + Space.small, max(0, space - nameW)),
    ] {
      let height = ceil(field.contentSizeThatFits().height)
      field.placeDirected(
        pos, floor((rect.height - height) / 2), span, height, in: innerW, inset: Space.medium,
        rtl: isLayoutRightToLeft)
    }
    return rowHeight(for: rect.width)
  }
}
final class SessionResourceButton: ContentButton {
  enum RowAction: Equatable {
    case none, session
    case disclosure(expanded: Bool)
  }
  var (rowAction, rtl) = (RowAction.none, false)
  var onPress: (@MainActor () -> Void)?
  override init(frame: CGRect) {
    super.init(frame: frame)
    configurePlainPress(target: self, action: #selector(pressed))
    configureAccessibility(role: .button, isElement: true)
  }
  @available(*, unavailable) required init?(coder: NSCoder) { nil }
  @objc private func pressed() { if isEnabled { onPress?() } }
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
final class SessionResourceRowView: InspectorStackRow {
  let button = SessionResourceButton(frame: .zero)
  private let (chevron, activityIcon) = (NativeIcon(), NativeIcon())
  private let (titleField, summaryField) = (NativeLabel(), NativeLabel(secondary: true))
  private let (chevronBox, activityBox): (NativeView, NativeView)
  private var minimumRowHeight: CGFloat = 0
  override var defaultRowHeight: CGFloat { max(32, minimumRowHeight) }
  init() {
    chevronBox = SizedContent(chevron, width: 13, height: 13)
    activityBox = SizedContent(activityIcon, width: 15, height: 15)
    let row = hRow(
      Space.extraSmall, insets: .init(horizontal: Space.medium, vertical: Space.small),
      alignment: .center)
    row.append(chevronBox)
    row.append(activityBox)
    row.append(titleField, share: 1)
    row.append(summaryField)
    super.init(row)
    for view: NativeView in [chevron, activityIcon, titleField, summaryField] {
      view.configureAccessibility(isElement: false)
    }
    row.setInteractionEnabled(false)
    addSubview(button)
  }
  fileprivate func show(
    _ row: SessionInspectorRows.Content, environment: NativeViewContext, width: CGFloat,
    activate: @escaping @MainActor () -> Void
  ) {
    let rtl = environment.isRightToLeft
    let closed = rtl ? "chevron.left" : "chevron.right"
    func stateText(_ open: Bool) -> String { open ? sloc("Expanded") : sloc("Collapsed") }
    var (title, summary, buttonID) = ("", "", "")
    var (chevronSym, activitySym): (String?, String?) = (nil, nil)
    var (help, value): (String?, String?) = (nil, nil)
    var (action, enabled) = (SessionResourceButton.RowAction.none, false)
    minimumRowHeight = 0
    switch row {
    case .child(let section, let canOpen):
      (minimumRowHeight, title, summary) = (37, section.title, section.summary)
      (buttonID, chevronSym) = ("inspector-section-\(section.id)", "arrow.triangle.branch")
      (help, action, enabled) = (sloc("Opens the subagent session"), .session, canOpen)
    case .resource(let resource, let open):
      let (section, isActivity) = (resource.section, resource.activitySymbol != nil)
      let interactive = !section.details.isEmpty
      if isActivity { identify("activity-\(section.id)") }
      (title, summary) = (section.title, section.summary)
      let prefix = isActivity ? "activity-toggle" : "inspector-section"
      (buttonID, activitySym) = ("\(prefix)-\(section.id)", resource.activitySymbol)
      if interactive {
        (chevronSym, value) = (open ? "chevron.down" : closed, stateText(open))
        (action, enabled) = (.disclosure(expanded: open), true)
      }
    case .history(let count, let open):
      (title, buttonID) = (sloc("Lifecycle history (\(count))"), "inspector-lifecycle")
      (chevronSym, value) = (open ? "chevron.down" : closed, stateText(open))
      (action, enabled) = (.disclosure(expanded: open), true)
    default: return
    }
    let (font, hasButton) = (environment.font(.body), action != .none)
    let disabled = hasButton && !enabled
    (titleField.font, summaryField.font) = (font, font)
    (titleField.value, summaryField.value) = (title, summary)
    summaryField.isHidden = summary.isEmpty
    titleField.align(rtl ? .right : .left)
    summaryField.align(rtl ? .left : .right)
    titleField.textColor = disabled ? .disabledLabel : .primaryLabel
    summaryField.textColor = disabled ? .disabledLabel : .secondaryLabel
    (chevronBox.isHidden, activityBox.isHidden) = (chevronSym == nil, activitySym == nil)
    chevron.show(symbol: chevronSym, pointSize: 10, tintColor: .secondaryLabel)
    activityIcon.show(symbol: activitySym, pointSize: font.pointSize, tintColor: .secondaryLabel)
    let spoken = [title, summary].filter { !$0.isEmpty }.joined(separator: ", ")
    (button.isHidden, button.isEnabled) = (!hasButton, enabled)
    (button.rowAction, button.rtl, button.onPress) = (action, rtl, hasButton ? activate : nil)
    if hasButton {
      button.configureAccessibility(
        id: buttonID, label: spoken, value: value, help: help, role: .button, isElement: true)
      configureAccessibility(role: .group, isElement: false)
    } else {
      configureAccessibility(label: spoken, role: .staticText, isElement: true)
    }
    refreshRow(width: width)
  }
  override func rowHeight(for width: CGFloat) -> CGFloat {
    max(minimumRowHeight, super.rowHeight(for: width))
  }
  override func layoutRow(in rect: CGRect) -> CGFloat {
    let height = super.layoutRow(in: rect)
    button.place(x: 0, y: 0, width: rect.width, height: height)
    return height
  }
}
private final class SessionDetailRowView: InspectorAutoRow {
  override var defaultRowHeight: CGFloat { 1 }
  #if os(macOS)
    private let detailView = MacToolRawSections()
    fileprivate func show(_ item: DetailItem, host: SessionInspectorListView, width: CGFloat) {
      detailView.show(
        item.details, row: item.id, style: MacToolDetailStyle(host.environment, wrap: host.wrap))
      refreshRow(width: width)
    }
  #else
    private let detailView = MobileToolDetailSection()
    fileprivate func show(_ item: DetailItem, host: SessionInspectorListView, width: CGFloat) {
      let style = host.detailStyle
      detailView.semanticContentAttribute =
        style.layoutDirection == .rightToLeft ? .forceRightToLeft : .forceLeftToRight
      detailView.show(item, style: style)
      refreshRow(width: width)
    }
  #endif
  override init(frame: CGRect) {
    super.init(frame: frame)
    addSubview(detailView)
    setAccessibleElements([detailView])
  }
  override func rowHeight(for width: CGFloat) -> CGFloat {
    let inner = max(1, width - 2 * Space.medium)
    let height = detailView.place(width: inner)
    detailView.place(x: Space.medium, y: Space.small, width: inner, height: height)
    return ceil(height + 2 * Space.small)
  }
}
