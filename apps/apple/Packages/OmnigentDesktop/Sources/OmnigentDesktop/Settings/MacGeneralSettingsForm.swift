import AppKit
import OmnigentPlatform

/// A scrolling document that keeps the controls and their field editors across model updates.
final class MacGeneralSettingsForm: NSScrollView {
  private let observation = NativeObservation()
  private let sections: (NativeViewContext) -> [DesktopSettingsSection]
  private let owner: GeneralSettingsOwner
  private var context: NativeViewContext

  init(
    in context: NativeViewContext = .init(), retainsControls: Bool = false,
    sections: @escaping (NativeViewContext) -> [DesktopSettingsSection]
  ) {
    self.sections = sections
    self.context = context
    owner = retainsControls ? context[GeneralSettingsOwner.self] : GeneralSettingsOwner()
    super.init(frame: .zero)
    scrollerStyle = .overlay
    drawsBackground = false
    hasVerticalScroller = true
    autohidesScrollers = true
    update(in: context)
  }

  required init?(coder: NSCoder) { nil }

  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    if unsafe window != nil {
      if documentView == nil { update(in: context) }
    } else if let document = documentView as? SettingsDocument, let retention = owner.value,
      retention.scope == owner.window
    {
      observation.cancel()
      documentView = nil
      document.leave()
      retention.document = document
    }
  }

  func update(in context: NativeViewContext) {
    self.context = context
    if documentView == nil {
      let document = owner.value?.document ?? SettingsDocument()
      owner.value?.document = nil
      document.autoresizingMask = [.width]
      documentView = document
    }
    observation.observe { [weak self] in
      guard let self, let document = documentView as? SettingsDocument else { return }
      document.apply(sections(self.context), in: self.context)
    }
  }
}

final class SettingsDocument: NSView {
  private enum Part: Hashable {
    case header(Int)
    case footer(Int)
    case row(Int, Int, ObjectIdentifier)
    case control(NativeSettingsContent.ReuseID, Int)
  }

  private struct Entry {
    let key: Part
    let view: NSView
    let margin: CGFloat
    let gap: CGFloat
    let height: (CGFloat) -> CGFloat
  }

  private var entries: [Entry] = []
  private var retained: [Part: NSView] = [:]
  private var cards: [Range<Int>] = []
  private var cardFrames: [CGRect] = []
  private var separators: [CGRect] = []
  private var placing = false
  private weak var focusedControl: NSView?
  private var focusChange: NSKeyValueObservation?

  override func viewWillMove(toWindow newWindow: NSWindow?) {
    focusedControl = nil
    focusChange = newWindow?.observe(\.firstResponder, options: []) { [weak self] _, _ in
      Task { @MainActor in self?.revealFocusedControl() }
    }
    super.viewWillMove(toWindow: newWindow)
  }

  @objc private func revealFocusedControl() {
    let responder = unsafe window?.firstResponder
    let editor = responder as? NSTextView
    let control =
      (editor?.isFieldEditor == true ? editor?.delegate as? NSView : nil) ?? responder as? NSView
    guard let control, control.isDescendant(of: self) else {
      focusedControl = nil
      return
    }
    guard focusedControl !== control else { return }
    focusedControl = control
    if !visibleRect.contains(convert(control.bounds, from: control)) {
      control.scrollToVisible(control.bounds)
    }
  }

  override var isFlipped: Bool { true }

  func leave() {
    entries.removeAll()
    cards.removeAll()
    cardFrames.removeAll()
    separators.removeAll()
    retained = retained.filter { key, _ in
      if case .control(_, 0) = key { return true }
      return false
    }
    subviews = []
    setAccessibilityChildren([])
  }

  func apply(_ sections: [DesktopSettingsSection], in environment: NativeViewContext) {
    entries.removeAll(keepingCapacity: true)
    cards.removeAll(keepingCapacity: true)
    var instances: [NativeSettingsContent.ReuseID: Int] = [:]
    var gap: CGFloat = 20
    for (index, section) in sections.enumerated() where !section.rows.isEmpty {
      if let title = section.title {
        appendLabel(.header(index), title: title, heading: true, gap: gap, in: environment)
        gap = 10
      }
      let start = entries.count
      let margin: CGFloat = section.drawsCard ? 10 : 0
      for (row, control) in section.rows.enumerated() {
        let part: Part
        if let id = control.reuseID {
          part = .control(id, instances[id, default: 0])
          instances[id, default: 0] += 1
        } else {
          part = .row(index, row, control.viewType)
        }
        let view = retained[part] ?? control.makeView()
        control.update(view, environment)
        (view as? NativeLayoutView)?.sizeDidChange = { [weak self] in self?.needsLayout = true }
        entries.append(
          Entry(
            key: part, view: view, margin: margin, gap: row == 0 ? gap + margin : 20,
            height: { control.height(view, $0) }))
      }
      if section.drawsCard { cards.append(start..<entries.count) }
      gap = section.drawsCard ? 40 : 0
      if let footer = section.footer {
        appendLabel(.footer(index), title: footer, heading: false, gap: 16, in: environment)
        gap = 32
      }
    }
    let current = Dictionary(uniqueKeysWithValues: entries.map { ($0.key, $0.view) })
    for (key, view) in retained where current[key] == nil { view.removeFromSuperview() }
    let ordered = entries.map(\.view)
    if !subviews.elementsEqual(ordered, by: { $0 === $1 }) {
      subviews = ordered
      setAccessibilityChildren(subviews)
      Task { @MainActor [weak self] in unsafe self?.window?.recalculateKeyViewLoop() }
    }
    retained = current
    needsLayout = true
  }

  private func appendLabel(
    _ key: Part, title: LocalizedStringResource, heading: Bool, gap: CGFloat,
    in environment: NativeViewContext
  ) {
    var resource = title
    resource.locale = environment.locale
    let label = retained[key] as? NSTextField ?? NSTextField(wrappingLabelWithString: "")
    label.font = .preferredFont(forTextStyle: heading ? .headline : .caption1)
    label.textColor = heading ? .labelColor : .secondaryLabelColor
    label.alignment = environment.isRightToLeft ? .right : .left
    let text = String(localized: resource)
    if label.stringValue != text { label.stringValue = text }
    if heading { label.setAccessibilityRole(.init(rawValue: "AXHeading")) }
    entries.append(
      Entry(
        key: key, view: label, margin: 10, gap: gap,
        height: { width in
          ceil(
            label.cell?.cellSize(
              forBounds: CGRect(x: 0, y: 0, width: width, height: .greatestFiniteMagnitude)
            ).height ?? 0)
        }))
  }

  override func layout() {
    super.layout()
    guard !placing, let clip = unsafe superview, clip.bounds.width > 1 else { return }
    placing = true
    defer { placing = false }
    let inset: CGFloat = 20
    let width = clip.bounds.width
    var top: CGFloat = 0
    for entry in entries {
      top += entry.gap
      let left = inset + entry.margin
      let available = max(1, width - 2 * left)
      let rect = CGRect(
        x: left, y: top, width: available, height: ceil(max(0, entry.height(available))))
      if entry.view.frame != rect { entry.view.frame = rect }
      top = rect.maxY
    }
    cardFrames = cards.map { range in
      entries[range.lowerBound].view.frame.union(entries[range.upperBound - 1].view.frame)
        .insetBy(dx: -10, dy: -10)
    }
    separators = cards.flatMap { range in
      range.dropFirst().map { index in
        let rect = entries[index].view.frame
        return CGRect(x: rect.minX, y: rect.minY - 10, width: rect.width, height: 1)
      }
    }
    let size = CGSize(width: width, height: max(clip.bounds.height, top + 24))
    if frame.size != size { setFrameSize(size) }
    needsDisplay = true
  }

  override func draw(_ dirtyRect: NSRect) {
    NSColor.labelColor.withAlphaComponent(0.035).setFill()
    for card in cardFrames where card.intersects(dirtyRect) {
      NSBezierPath(roundedRect: card, xRadius: 12, yRadius: 12).fill()
    }
    NSColor.separatorColor.withAlphaComponent(0.12).setFill()
    for divider in separators where divider.intersects(dirtyRect) { divider.fill() }
  }
}
