import CoreGraphics
import Foundation
import OmnigentCoreFFI
import OmnigentPlatform

#if os(macOS)
  import AppKit
  typealias MacInspectorResourceCell = SessionResourceRowView
  typealias MacInspectorResourceButton = SessionResourceButton
  typealias DetailKey = Int
  private typealias DetailItem = EventSection
  extension NativeSelectableText {
    fileprivate var textControl: NativeView { textField }
    fileprivate func configureText(singleLine: Bool, selectable: Bool) {
      (textField.maximumNumberOfLines, textField.lineBreakMode, textField.isSelectable) = (
        singleLine ? 1 : 0, singleLine ? .byTruncatingMiddle : .byWordWrapping, selectable
      )
    }
  }
#else
  import UIKit
  typealias DetailKey = MobileToolDetailSection.ID
  private typealias DetailItem = MobileToolDetailSection.Item
  extension NativeSelectableText {
    fileprivate var textControl: NativeView { textView }
    fileprivate func configureText(singleLine: Bool, selectable: Bool) {
      textView.textContainer.maximumNumberOfLines = singleLine ? 1 : 0
      textView.textContainer.lineBreakMode = singleLine ? .byTruncatingMiddle : .byWordWrapping
      textView.isSelectable = selectable
    }
  }
#endif

// MARK: - SessionInspectorListView

final class SessionInspectorListView: NativeLayoutView {
  typealias ID = SessionInspectorRows.ID
  private static let wrap = NativeValue(
    get: { UserDefaults.standard.object(forKey: codeBlockWordWrapKey) as? Bool ?? true },
    set: { UserDefaults.standard.set($0, forKey: codeBlockWordWrapKey) })

  let list = NativeListView<String, ID>(style: .insetGrouped, rowHeight: .automatic(estimated: 36))
  private var expanded: Set<ID> = []
  private var sections: SessionInspectorSections?
  private var content: [ID: SessionInspectorRows.Content] = [:]
  fileprivate var environment = NativeViewContext()
  fileprivate var wrap: NativeValue<Bool> { Self.wrap }
  private var wrapsCode = true
  private var defaultsObserver: NativeDefaultsObservation?

  #if os(iOS)
    fileprivate final class DetailContext {
      let transcript = TranscriptTableEnvironment()
      private var style: TranscriptCollectionTextStyle?
      private var wrapsCode = true
      private var setCodeWrap: (Bool) -> Void = { _ in }
      var detailStyle: TranscriptCollectionTextStyle {
        if let style { return style }
        let created = TranscriptCollectionTextStyle(environment: transcript)
        created.setCodeWrap = setCodeWrap
        created.refresh(
          from: transcript.unobservedValues ?? NativeViewContext(), wrapsCode: wrapsCode)
        style = created
        return created
      }
      func update(
        _ env: NativeViewContext, wrapsCode: Bool, setCodeWrap: @escaping (Bool) -> Void
      ) -> Bool {
        (transcript.values, self.wrapsCode, self.setCodeWrap) = (env, wrapsCode, setCodeWrap)
        style?.setCodeWrap = setCodeWrap
        return style?.refresh(from: env, wrapsCode: wrapsCode) ?? false
      }
    }
    fileprivate let detailContext = DetailContext()
    private func updateDetailContext(_ env: NativeViewContext) -> Bool {
      detailContext.update(env, wrapsCode: Self.wrap.value) { Self.wrap.value = $0 }
    }
  #else
    private func updateDetailContext(_ env: NativeViewContext) -> Bool { false }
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
      guard case .file(let file) = self?.content[id] else { return [] }
      return copyPathListAction(file.path)
    }
    defaultsObserver = NativeDefaultsObservation(.standard) { [weak self] in
      if let self, self.wrapsCode != Self.wrap.value, let sections = self.sections {
        self.update(sections, environment: self.environment)
      }
    }
  }

  private struct RenderSignature: Equatable {
    let flags: [Bool]
    let scheme: InterfaceScheme
    let contrast: InterfaceContrast
    let theme: OmnigentTheme
    let typeSize: InterfaceTextSize
    let weight: InterfaceTextWeight?
    let direction: InterfaceDirection
    let scale: CGFloat
    let locale: Locale
    init(_ env: NativeViewContext) {
      flags = [env.isEnabled, env.markdownBlockIsOpen, env.conversationActions.openSession != nil]
      (scheme, contrast, theme, typeSize) = (
        env.colorScheme, env.colorSchemeContrast, env.omnigentTheme, env.dynamicTypeSize
      )
      (weight, direction, scale, locale) = (
        env.legibilityWeight, env.layoutDirection, env.displayScale, env.locale
      )
    }
  }

  func update(_ next: SessionInspectorSections, environment: NativeViewContext) {
    let previous = RenderSignature(self.environment)
    self.environment = environment
    let detailChanged = updateDetailContext(environment)
    guard
      detailChanged || sections != next || wrapsCode != Self.wrap.value
        || previous != RenderSignature(environment)
    else { return }
    let switched = sections?.sessionID != next.sessionID
    if switched { expanded.removeAll() }
    (wrapsCode, sections) = (Self.wrap.value, next)
    display(next, reset: switched)
  }

  private func display(_ sections: SessionInspectorSections, reset: Bool = false) {
    let next = SessionInspectorRows(
      sections, expanded: expanded, canOpen: environment.conversationActions.openSession != nil)
    expanded = expanded.filter { next.content[$0]?.selectable == true }
    content = next.content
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
        [weak self] in self?.activate(id)
      }
    case .detail(let item): (view as? SessionDetailRowView)?.show(item, host: self, width: width)
    }
  }
}

// MARK: - SessionInspectorRows

struct SessionInspectorRows {
  nonisolated enum ID: Hashable {
    case key(String)
    case detail(parent: String, isActivity: Bool, key: DetailKey)
    var isActivity: Bool {
      if case .key(let raw) = self { return raw.hasPrefix("activity:") }
      return false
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
      "session", title: String(localized: "Session"),
      rows: sections.facts.map { (.key("fact:\($0.id)"), .fact($0)) }, skipEmpty: false)
    if let usage = sections.usage {
      var entries: [(ID, Content)] = []
      if let fraction = usage.fraction {
        entries.append((.key("progress"), .progress(fraction, usage.contextLabel)))
      } else if let tokens = usage.contextTokens {
        let title = String(localized: "Context tokens")
        let fact = SessionInspectorFact(id: title, title: title, value: tokens.formatted())
        entries.append((.key("tokens"), .fact(fact)))
      }
      if let cost = usage.costLabel {
        let title = String(localized: "Cost")
        entries.append((.key("cost"), .fact(.init(id: title, title: title, value: cost))))
      }
      entries += usage.byModel.enumerated().map {
        (.key("model:\($0.offset)"), .note($0.element, caption: true))
      }
      append("usage", title: String(localized: "Usage"), rows: entries, skipEmpty: false)
    }
    append(
      "plan", title: String(localized: "Plan"),
      rows: sections.todos.map { (.key("todo:\($0.id)"), .todo($0)) })
    append(
      "viewers", title: String(localized: "Viewers"),
      rows: sections.viewers.map { viewer in
        let text = viewer.isIdle ? String(localized: "Idle") : String(localized: "Active")
        let fact = SessionInspectorFact(
          id: viewer.id, title: viewer.name, value: text, face: viewer.isIdle ? .text : .active)
        return (.key("viewer:\(viewer.id)"), .fact(fact))
      })
    for section in sections.files {
      let files = SectionReading.changedFiles(section)
      let rows: [(ID, Content)] =
        files.isEmpty
        ? [(.key("summary:\(section.id)"), .note(section.summary, caption: false))]
        : files.enumerated().map { (.key("file:\(section.id):\($0.offset)"), .file($0.element)) }
      append(
        "files:\(section.id)", title: String(localized: "Changed Files"),
        footer: files.isEmpty ? nil : section.summary, rows: rows, skipEmpty: false)
    }
    append(
      "subagents", title: String(localized: "Subagents"),
      rows: sections.children.map {
        (.key("child:\($0.id)"), .child($0, enabled: canOpen && $0.sessionId != nil))
      })
    appendResources(
      sections.environment, id: "environment", title: String(localized: "Environment"),
      expanded: expanded)
    appendResources(
      sections.others, id: "other", title: String(localized: "Other"), expanded: expanded)
    if !sections.lifecycle.isEmpty {
      let isOpen = expanded.contains(.key("history"))
      var entries: [(ID, Content)] = [
        (.key("history"), .history(sections.lifecycle.count, expanded: isOpen))
      ]
      if isOpen {
        for row in sections.lifecycle.reversed() {
          let id = ID.key("activity:\(row.id)")
          addResource(
            SessionInspectorResource(activity: row, expanded: expanded.contains(id)), id: id,
            expanded: expanded, to: &entries)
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
      NativeListSection(
        id: id, header: title.map(NativeListHeader.title), footer: footer, rows: rows.map(\.0)))
  }

  private mutating func appendResources(
    _ resources: [EventSection], id: String, title: String, expanded: Set<ID>
  ) {
    guard !resources.isEmpty else { return }
    var entries: [(ID, Content)] = []
    for resource in resources {
      addResource(
        SessionInspectorResource(resource), id: .key("resource:\(resource.id)"), expanded: expanded,
        to: &entries)
    }
    append(id, title: title, rows: entries, skipEmpty: false)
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

// MARK: - Row Views

private final class SessionFactRowView: InspectorAutoRow {
  private let titleField = NativeLabel()
  private let valueField = NativeSelectableText()
  private var iconView: NativeIcon?
  private var iconWidth: CGFloat = 0
  private var rtl = false
  private var hasTitle = true
  private var isSingleLineValue = false

  #if os(macOS)
    private var copyButton: MacToolCopyButton?
    private func showCopyButton(label: String, value: String) {
      let copy = copyButton ?? MacToolCopyButton()
      if copyButton == nil {
        copy.configureAccessibility(role: .button, isElement: true)
        copy.setAccessibleElements([])
        addSubview(copy)
        copyButton = copy
      }
      copy.isHidden = false
      copy.show(label: label, enabled: true) { value }
    }
  #else
    private var copyButton: MobileToolCopyButton?
    private func showCopyButton(label: String, value: String) {
      let side = Theme.Control.target
      let copy =
        copyButton ?? MobileToolCopyButton(frame: CGRect(x: 0, y: 0, width: side, height: side))
      if copyButton == nil {
        addSubview(copy)
        copyButton = copy
      }
      copy.isHidden = false
      copy.show(label: label, sourceChanged: true) { value }
      setAccessibleCustomActions([
        (label, { [weak copy] in copy?.accessibilityActivate() ?? false })
      ])
    }
  #endif

  override init(frame: CGRect) {
    super.init(frame: frame)
    titleField.configureAccessibility(isElement: false)
    addSubviews([titleField, valueField])
    configureAccessibility(isElement: true)
  }

  func show(fact: SessionInspectorFact, environment: NativeViewContext, width: CGFloat) {
    let isSessionID = fact.face == .sessionID
    let independent = isSessionID || fact.face == .failure
    apply(
      title: fact.title, value: fact.value,
      font: isSessionID ? Theme.codeFont : environment.font(.body), environment: environment)
    isSingleLineValue = isSessionID
    valueField.configureText(singleLine: isSessionID, selectable: true)
    applyFace(fact, environment: environment)
    configureAccessibility(
      label: fact.title, value: independent ? nil : fact.value,
      role: independent ? .group : .staticText)
    valueField.textControl.configureAccessibility(isElement: independent)
    if independent {
      setAccessibleElements([valueField.textControl] + [copyButton].compactMap { $0 })
    }
    refreshRow(width: width)
  }

  func show(note text: String, caption: Bool, environment: NativeViewContext, width: CGFloat) {
    apply(
      title: nil, value: text, font: environment.font(caption ? .caption1 : .body),
      environment: environment)
    isSingleLineValue = false
    valueField.configureText(singleLine: false, selectable: caption)
    valueField.textColor = .secondaryLabel
    configureAccessibility(label: text, value: nil, role: .staticText)
    refreshRow(width: width)
  }

  private func apply(
    title: String?, value: String, font: NativeFont, environment: NativeViewContext
  ) {
    (rtl, hasTitle, iconWidth) = (environment.layoutDirection == .rightToLeft, title != nil, 0)
    iconView?.isHidden = true
    copyButton?.isHidden = true
    titleField.isHidden = !hasTitle
    (titleField.font, titleField.textColor, titleField.value) = (
      environment.font(.body), .primaryLabel, title ?? ""
    )
    titleField.align(rtl ? .right : .left)
    (valueField.font, valueField.text) = (font, value)
    valueField.alignment = hasTitle ? (rtl ? .left : .right) : (rtl ? .right : .left)
  }

  private func applyFace(_ fact: SessionInspectorFact, environment: NativeViewContext) {
    var valueColor: NativeColor = .secondaryLabel
    switch fact.face {
    case .status(let status):
      valueColor = status.tint.resolve(in: environment)
      showIcon(symbol: status.systemImage, width: 14, tint: valueColor)
    case .dot(let color):
      showIcon(symbol: "circle.fill", width: 7, tint: color.resolve(in: environment))
    case .harness(let harness):
      let img = AgentHarnessImageKey(
        identifier: harness, scheme: environment.colorScheme, scale: environment.displayScale,
        monogram: true
      ).image()
      showIcon(image: img, width: 16)
    case .active: valueColor = Theme.running.resolve(in: environment)
    case .failure: valueColor = Theme.failure.resolve(in: environment)
    case .sessionID: showCopyButton(label: String(localized: "Copy session ID"), value: fact.value)
    case .text: break
    }
    valueField.textColor = valueColor
  }

  private func showIcon(
    symbol: String? = nil, image: NativeImage? = nil, width: CGFloat, tint: NativeColor? = nil
  ) {
    let view = iconView ?? NativeIcon()
    if iconView == nil {
      addSubview(view)
      iconView = view
    }
    (iconWidth, view.isHidden) = (width, false)
    if let symbol {
      view.show(symbol: symbol, pointSize: width, tintColor: tint)
    } else {
      view.image = image
      view.setIconTint(tint)
    }
  }

  private func layoutPass(width: CGFloat, placing: Bool) -> CGFloat {
    let (insetH, insetV) = (Theme.Spacing.medium, CGFloat(8))
    let innerW = max(1, width - 2 * insetH)
    let hasCopy = copyButton?.isHidden == false
    let copyW: CGFloat = hasCopy ? Theme.Control.target + Theme.Spacing.extraSmall : 0
    let iconInset: CGFloat = iconWidth > 0 ? iconWidth + Theme.Spacing.extraSmall : 0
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
    let stacked = !hasCopy && titleNaturalW + Theme.Spacing.small + valueNatural.width > available
    let titleW = stacked ? innerW : min(titleNaturalW, max(1, innerW * 0.5))
    let remaining = available - titleW - Theme.Spacing.small
    let valueW = max(
      1, stacked ? available : (isSingleLineValue ? remaining : min(remaining, valueNatural.width)))
    let titleH = titleField.height(for: titleW)
    let valueH =
      isSingleLineValue
      ? ceil(valueField.font.lineHeight)
      : max(ceil(valueField.font.lineHeight), valueField.height(for: valueW))
    let middle = stacked ? titleH + Theme.Spacing.small + valueH : max(titleH, valueH)
    let contentH = hasCopy ? max(middle, Theme.Control.target - 4) : middle
    if placing {
      func put(
        _ view: NativeView?, _ left: CGFloat, _ top: CGFloat, _ span: CGFloat, _ height: CGFloat
      ) {
        view?.placeDirected(
          CGRect(x: left, y: floor(top), width: span, height: height),
          in: innerW, inset: insetH, rtl: rtl)
      }
      let valueY =
        stacked ? insetV + titleH + Theme.Spacing.small : insetV + (contentH - valueH) / 2
      let (end, titleY, side) = (
        innerW - copyW, stacked ? insetV : insetV + (contentH - titleH) / 2, Theme.Control.target
      )
      put(titleField, 0, titleY, titleW, titleH)
      put(valueField, stacked ? iconInset : end - valueW, valueY, valueW, valueH)
      put(
        iconView, stacked ? 0 : end - valueW - iconInset, valueY + (valueH - iconWidth) / 2,
        iconWidth, iconWidth)
      put(copyButton, innerW - side, insetV + (contentH - side) / 2, side, side)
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

private final class SessionProgressRowView: InspectorAutoRow {
  private let caption = NativeLabel(secondary: true)
  override var defaultRowHeight: CGFloat { 36 }
  #if os(macOS)
    private let bar = NSLevelIndicator()
    private func setupBar() {
      (bar.levelIndicatorStyle, bar.minValue, bar.maxValue) = (.continuousCapacity, 0, 1)
    }
    private func updateBar(_ fraction: Double, tint: NativeColor) {
      (bar.doubleValue, bar.fillColor) = (fraction, tint)
    }
  #else
    private let bar = UIProgressView(progressViewStyle: .default)
    private func setupBar() {}
    private func updateBar(_ fraction: Double, tint: NativeColor) {
      (bar.progress, bar.progressTintColor) = (Float(fraction), tint)
    }
  #endif

  override init(frame: CGRect) {
    super.init(frame: frame)
    setupBar()
    addSubviews([bar, caption])
    configureAccessibility(isElement: true)
  }

  func show(_ fraction: Double, label: String, environment: NativeViewContext, width: CGFloat) {
    updateBar(
      fraction, tint: fraction > 0.85 ? Theme.warning.resolve(in: environment) : .secondaryLabel)
    (caption.font, caption.value) = (environment.font(.caption1), label)
    caption.align(environment.layoutDirection == .rightToLeft ? .right : .left)
    configureAccessibility(label: label)
    refreshRow(width: width)
  }

  override func rowHeight(for width: CGFloat) -> CGFloat {
    ceil(28 + caption.height(for: max(1, width - 2 * Theme.Spacing.medium)))
  }

  override func layoutRow(in rect: CGRect) -> CGFloat {
    let (insetH, inner) = (Theme.Spacing.medium, max(1, rect.width - 2 * Theme.Spacing.medium))
    let captionH = caption.height(for: inner)
    bar.place(x: insetH, y: 8, width: inner, height: 8)
    caption.place(x: insetH, y: 20, width: inner, height: captionH)
    return ceil(28 + captionH)
  }
}

private final class SessionTodoRowView: InspectorAutoRow {
  private let step = PlanChecklistStep(frame: .zero)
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
    ceil(step.height(at: max(1, width - 2 * Theme.Spacing.medium)) + 12)
  }
  override func layoutRow(in rect: CGRect) -> CGFloat {
    let (insetH, inner) = (Theme.Spacing.medium, max(1, rect.width - 2 * Theme.Spacing.medium))
    let height = step.height(at: inner)
    step.place(x: insetH, y: 6, width: inner, height: height)
    return ceil(height + 12)
  }
}

final class SessionFileRowView: InspectorAutoRow {
  private let status = NativeLabel(lines: 1)
  private let name = NativeLabel(lines: 1)
  private let folder = NativeLabel(lines: 1)
  private var file: SectionReading.ChangedFile?

  override init(frame: CGRect) {
    super.init(frame: frame)
    status.align(.center)
    status.font = .monospaced(
      size: NativeFont.preferredFont(forTextStyle: .caption1).pointSize, weight: .bold)
    (name.font, folder.font, folder.textColor) = (
      .preferredFont(forTextStyle: .body), .preferredFont(forTextStyle: .caption1), .tertiaryLabel
    )
    (name.lineBreakMode, folder.lineBreakMode) = (.byTruncatingTail, .byTruncatingHead)
    for label in [status, name, folder] { label.configureAccessibility(isElement: false) }
    addSubviews([status, name, folder])
    configureAccessibility(role: .staticText, isElement: true)
    let copyTitle = String(localized: "Copy Path")
    attachContextMenu { [weak self] in
      guard let path = self?.file?.path else { return [] }
      return [NativeMenuItem(title: copyTitle, symbol: "doc.on.doc") { Pasteboard.copy(path) }]
    }
    setAccessibleCustomActions([
      (
        copyTitle,
        { @MainActor [weak self] in self?.file.map { Pasteboard.write($0.path) } ?? false }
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
    (status.value, name.value, folder.value) = (
      file.letter, url.lastPathComponent, url.deletingLastPathComponent().relativePath
    )
    status.textColor =
      switch file.letter {
      case "A": .systemGreen
      case "D": .systemRed
      case "R": .systemPurple
      default: .systemOrange
      }
    setToolTip(file.path)
    configureAccessibility(label: "\(file.path), \(file.status)")
    if width > 1 { measure(width: width) }
    requestLayout()
  }

  override func rowHeight(for width: CGFloat) -> CGFloat {
    max(28, ceil(NativeFont.preferredFont(forTextStyle: .body).pointSize) + 16)
  }

  override func layoutRow(in rect: CGRect) -> CGFloat {
    let (edge, gap) = (Theme.Spacing.medium, Theme.Spacing.small)
    let innerW = max(0, rect.width - 2 * edge)
    let (nameStart, space) = (14 + gap, max(0, innerW - 14 - 2 * gap))
    let nameW = min(name.lineWidth, max(0.6 * space, space - folder.lineWidth))
    let rtl = isLayoutRightToLeft
    for (field, pos, span) in [
      (status, CGFloat(0), CGFloat(14)), (name, nameStart, nameW),
      (folder, nameStart + nameW + gap, max(0, space - nameW)),
    ] {
      let height = ceil(field.contentSizeThatFits().height)
      field.placeDirected(
        CGRect(x: pos, y: floor((rect.height - height) / 2), width: span, height: height),
        in: innerW, inset: edge, rtl: rtl)
    }
    return rowHeight(for: rect.width)
  }
}

// MARK: - SessionResourceRowView & SessionDetailRowView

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
    configurePlainPress(target: self, action: #selector(pressed))
    configureAccessibility(role: .button, isElement: true)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }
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

final class SessionResourceRowView: InspectorAutoRow {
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
  override var defaultRowHeight: CGFloat { max(32, minimumRowHeight) }

  override init(frame: CGRect) {
    super.init(frame: frame)
    let passive: [NativeView] = [chevron, activityIcon, titleField, summaryField]
    for child in passive {
      child.configureAccessibility(isElement: false)
      child.setInteractionEnabled(false)
    }
    addSubviews(passive + [button])
  }

  fileprivate func show(
    _ row: SessionInspectorRows.Content, environment: NativeViewContext, width: CGFloat,
    activate: @escaping @MainActor () -> Void
  ) {
    rtl = environment.layoutDirection == .rightToLeft
    func chevronName(_ open: Bool) -> String {
      open ? "chevron.down" : (rtl ? "chevron.left" : "chevron.right")
    }
    func stateText(_ open: Bool) -> String {
      open ? String(localized: "Expanded") : String(localized: "Collapsed")
    }
    var title = ""
    var summary = ""
    var chevronSym: String?
    var activitySym: String?
    var action = SessionResourceButton.RowAction.none
    var enabled = true
    var buttonID = ""
    var help: String?
    var value: String?
    minimumRowHeight = 0
    switch row {
    case .child(let section, let canOpen):
      (title, summary, chevronSym, action, enabled) = (
        section.title, section.summary, "arrow.triangle.branch", .session, canOpen
      )
      (buttonID, help, minimumRowHeight) = (
        "inspector-section-\(section.id)", String(localized: "Opens the subagent session"), 37
      )
    case .resource(let resource, let open):
      let (section, isActivity) = (resource.section, resource.activitySymbol != nil)
      let interactive = !section.details.isEmpty
      (title, summary, chevronSym, activitySym) = (
        section.title, section.summary, interactive ? chevronName(open) : nil,
        resource.activitySymbol
      )
      (action, enabled, value) = (
        interactive ? .disclosure(expanded: open) : .none, interactive,
        interactive ? stateText(open) : nil
      )
      buttonID = isActivity ? "activity-toggle-\(section.id)" : "inspector-section-\(section.id)"
      if isActivity { identify("activity-\(section.id)") }
    case .history(let count, let open):
      (title, chevronSym, action, buttonID, value) = (
        String(localized: "Lifecycle history (\(count))"), chevronName(open),
        .disclosure(expanded: open), "inspector-lifecycle", stateText(open)
      )
    default: return
    }
    let (font, hasButton) = (environment.font(.body), action != .none)
    let disabledLink = hasButton && !enabled
    bodyPointSize = font.pointSize
    (titleField.font, summaryField.font, titleField.value, summaryField.value) = (
      font, font, title, summary
    )
    titleField.align(rtl ? .right : .left)
    summaryField.align(rtl ? .left : .right)
    titleField.textColor = disabledLink ? .disabledLabel : .primaryLabel
    summaryField.textColor = disabledLink ? .disabledLabel : .secondaryLabel
    (hasChevron, chevron.isHidden, hasActivity, activityIcon.isHidden) = (
      chevronSym != nil, chevronSym == nil, activitySym != nil, activitySym == nil
    )
    chevron.show(symbol: chevronSym, pointSize: 10, tintColor: .secondaryLabel)
    activityIcon.show(symbol: activitySym, pointSize: font.pointSize, tintColor: .secondaryLabel)
    let spoken = [title, summary].filter { !$0.isEmpty }.joined(separator: ", ")
    (button.isHidden, button.isEnabled, button.rowAction, button.rtl) = (
      !hasButton, enabled, action, rtl
    )
    if hasButton {
      button.onPress = activate
      button.configureAccessibility(
        id: buttonID, label: spoken, value: value, help: help, role: .button, isElement: true)
      configureAccessibility(role: .group, isElement: false)
    } else {
      button.onPress = nil
      configureAccessibility(label: spoken, role: .staticText, isElement: true)
    }
    refreshRow(width: width)
  }

  private func layoutPass(width: CGFloat, rect: CGRect?) -> CGFloat {
    let (insetH, insetV, gap) = (Theme.Spacing.medium, Theme.Spacing.small, Theme.Spacing.small)
    let glyphW: CGFloat = hasChevron ? 13 : 0
    let activityStart = insetH + (glyphW > 0 ? glyphW + Theme.Spacing.extraSmall : 0)
    let activityW: CGFloat = hasActivity ? ceil(bodyPointSize) + 2 : 0
    let textStart = activityStart + (activityW > 0 ? activityW + Theme.Spacing.extraSmall : 0)
    let available = max(1, width - textStart - insetH)
    let hasSummary = !summaryField.value.isEmpty
    let titleW = min(
      titleField.lineWidth, hasSummary ? max(1, floor(available * 0.55)) : available)
    let summaryW = hasSummary ? max(1, available - titleW - gap) : 0
    let (titleH, summaryH) = (
      titleField.height(for: titleW), hasSummary ? summaryField.height(for: summaryW) : 0
    )
    let rowH = ceil(max(minimumRowHeight, max(titleH, summaryH) + 2 * insetV))
    if let rect {
      for (view, left, span, height) in [
        (chevron as NativeView, insetH, glyphW, glyphW),
        (activityIcon, activityStart, activityW, activityW),
        (titleField, textStart, titleW, titleH),
        (summaryField, textStart + titleW + gap, summaryW, summaryH),
      ] {
        view.placeDirected(
          CGRect(x: left, y: floor((rowH - height) / 2), width: span, height: height),
          in: width, rtl: rtl)
      }
      button.place(in: rect)
    }
    return rowH
  }

  override func rowHeight(for width: CGFloat) -> CGFloat { layoutPass(width: width, rect: nil) }
  override func layoutRow(in rect: CGRect) -> CGFloat { layoutPass(width: rect.width, rect: rect) }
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
      let style = host.detailContext.detailStyle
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
    let (insetH, insetV) = (Theme.Spacing.medium, Theme.Spacing.small)
    let inner = max(1, width - 2 * insetH)
    let height = detailView.place(width: inner)
    detailView.place(x: insetH, y: insetV, width: inner, height: height)
    return ceil(height + 2 * insetV)
  }
}
