import AppKit
import OmnigentPlatform
import SwiftUI

/// The General pane's scrolling document. Native controls retain their models, focus and
/// accessibility elements; settings supplied by an edition can still use ordinary SwiftUI rows.
struct MacGeneralSettingsForm<Content: View>: View {
  @ViewBuilder let content: () -> Content

  var body: some View {
    Group(sections: content()) { sections in SettingsSectionList(sections: sections) }
  }
}

private struct SettingsSectionList: NSViewRepresentable {
  let sections: SectionCollection

  final class Coordinator {
    var owner = GeneralSettingsOwner()
  }

  func makeCoordinator() -> Coordinator {
    Coordinator()
  }

  func makeNSView(context: Context) -> NSScrollView {
    let owner = context.environment.generalSettingsOwner
    context.coordinator.owner = owner
    let scroll = NSScrollView()
    scroll.scrollerStyle = .overlay
    scroll.drawsBackground = false
    scroll.hasVerticalScroller = true
    scroll.autohidesScrollers = true
    let document = owner.value?.document ?? SettingsDocument()
    owner.value?.document = nil
    document.autoresizingMask = [.width]
    scroll.documentView = document
    return scroll
  }

  static func dismantleNSView(_ scroll: NSScrollView, coordinator: Coordinator) {
    guard let document = scroll.documentView as? SettingsDocument,
      let owner = coordinator.owner.value, owner.scope == coordinator.owner.window
    else { return }
    scroll.documentView = nil
    document.leave()
    owner.document = document
  }

  func updateNSView(_ scroll: NSScrollView, context: Context) {
    guard let document = scroll.documentView as? SettingsDocument else { return }
    document.apply(sections, in: context.environment)
  }
}

final class SettingsDocument: NSView {
  private enum Part: Hashable {
    case nativeSection(SectionConfiguration.ID)
    case hostedSections(SectionConfiguration.ID)
    case header(SectionConfiguration.ID)
    case footer(SectionConfiguration.ID)
    case nativeRow(Subview.ID)
    case hostedRow(Subview.ID)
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
  private var nativeKeys: [Part: AppKitSettingsContent.ReuseID] = [:]
  private var parked: [AppKitSettingsContent.ReuseID: NSView] = [:]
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
    parked.removeAll()
    let groups = Dictionary(grouping: nativeKeys, by: \.value)
    for (id, occurrences) in groups where occurrences.count == 1 {
      if let key = occurrences.first?.key { parked[id] = retained[key] }
    }
    retained.removeAll()
    nativeKeys.removeAll()
    subviews = []
    setAccessibilityChildren([])
  }

  func apply(_ sections: SectionCollection, in environment: EnvironmentValues) {
    entries.removeAll(keepingCapacity: true)
    cards.removeAll(keepingCapacity: true)
    nativeKeys.removeAll(keepingCapacity: true)
    var hosted: [SectionConfiguration] = []
    func flushHosted() {
      guard let first = hosted.first else { return }
      appendHosted(
        .hostedSections(first.id), .init(views: [], role: .rows, sections: hosted),
        margin: 0, gap: sectionGap, in: environment)
      hosted.removeAll(keepingCapacity: true)
    }
    for section in sections {
      if let control = section.containerValues.appKitSettingsContent {
        flushHosted()
        appendNative(
          .nativeSection(section.id), control, margin: 0, gap: sectionGap, in: environment)
      } else if section.content.contains(where: { $0.containerValues.appKitSettingsContent != nil })
      {
        flushHosted()
        appendRows(section, in: environment)
      } else {
        hosted.append(section)
      }
    }
    flushHosted()
    let current = Dictionary(uniqueKeysWithValues: entries.map { ($0.key, $0.view) })
    for (key, view) in retained where current[key] == nil { view.removeFromSuperview() }
    let ordered = entries.map(\.view)
    if !subviews.elementsEqual(ordered, by: { $0 === $1 }) {
      subviews = ordered
      setAccessibilityChildren(subviews)
      unsafe window?.recalculateKeyViewLoop()
    }
    parked.removeAll()
    retained = current
    needsLayout = true
  }

  private var sectionGap: CGFloat {
    guard let last = entries.last else { return 20 }
    switch last.key {
    case .nativeSection: return 0
    case .footer: return 32
    default: return 40
    }
  }

  private func appendRows(_ section: SectionConfiguration, in environment: EnvironmentValues) {
    let gap = sectionGap
    appendLabel(
      .header(section.id), views: section.header, heading: true, gap: gap, in: environment)
    let start = entries.count
    let firstGap: CGFloat = section.header.isEmpty ? gap + 10 : 20
    for row in section.content {
      let rowGap = entries.count == start ? firstGap : 20
      if let control = row.containerValues.appKitSettingsContent {
        appendNative(.nativeRow(row.id), control, margin: 10, gap: rowGap, in: environment)
      } else {
        appendHosted(
          .hostedRow(row.id), .init(views: [row], role: .rows),
          margin: 10, gap: rowGap, in: environment)
      }
    }
    cards.append(start..<entries.count)
    appendLabel(
      .footer(section.id), views: section.footer, heading: false, gap: 16, in: environment)
  }

  private func appendLabel(
    _ key: Part, views: SubviewsCollection, heading: Bool,
    gap: CGFloat, in environment: EnvironmentValues
  ) {
    guard let first = views.first else { return }
    guard views.count == 1, var resource = first.containerValues.settingsFormLabel else {
      appendHosted(
        key, .init(views: Array(views), role: heading ? .header : .footer),
        margin: 10, gap: gap, in: environment)
      return
    }
    resource.locale = environment.locale
    let label = retained[key] as? NSTextField ?? NSTextField(wrappingLabelWithString: "")
    label.font = .preferredFont(forTextStyle: heading ? .headline : .caption1)
    label.textColor = heading ? .labelColor : .secondaryLabelColor
    label.alignment = environment.layoutDirection == .rightToLeft ? .right : .left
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

  private func appendNative(
    _ key: Part, _ control: AppKitSettingsContent, margin: CGFloat,
    gap: CGFloat, in environment: EnvironmentValues
  ) {
    nativeKeys[key] = control.reuseID
    let view =
      retained[key] ?? control.reuseID.flatMap { parked.removeValue(forKey: $0) }
      ?? control.makeView()
    control.update(view, environment)
    entries.append(
      Entry(
        key: key, view: view, margin: margin, gap: gap,
        height: { control.height(view, $0) }))
  }

  private func appendHosted(
    _ key: Part, _ content: SettingsFragment, margin: CGFloat,
    gap: CGFloat, in environment: EnvironmentValues
  ) {
    let existing = retained[key] as? SettingsFragmentHost
    let measurement = existing?.controller.rootView.measurement ?? FragmentMeasurement()
    measurement.document = self
    let root = HostedFragment(content: content, environment: environment, measurement: measurement)
    let host: SettingsFragmentHost
    if let existing {
      host = existing
      host.controller.rootView = root
    } else {
      host = SettingsFragmentHost(rootView: root)
    }
    entries.append(
      Entry(
        key: key, view: host, margin: margin, gap: gap,
        height: { width in
          if measurement.size.width == width { return measurement.size.height }
          return host.controller.sizeThatFits(
            in: CGSize(width: width, height: .greatestFiniteMagnitude)
          ).height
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

private final class FragmentMeasurement {
  weak var document: NSView?
  private(set) var size: CGSize = .zero

  func update(_ next: CGSize) {
    guard size != next else { return }
    size = next
    document?.needsLayout = true
  }
}

private struct HostedFragment: View {
  let content: SettingsFragment
  let environment: EnvironmentValues

  let measurement: FragmentMeasurement

  var body: some View {
    content.environment(\.self, environment)
      .fixedSize(horizontal: false, vertical: true)
      .onGeometryChange(for: CGSize.self, of: { $0.size }, action: { measurement.update($0) })
  }
}

private final class SettingsFragmentHost: NSView {
  let controller: NSHostingController<HostedFragment>

  init(rootView: HostedFragment) {
    controller = NSHostingController(rootView: rootView)
    super.init(frame: .zero)
    let hosted = controller.view
    hosted.frame = bounds
    hosted.autoresizingMask = [.width, .height]
    addSubview(hosted)
  }

  required init?(coder: NSCoder) { nil }
}

private struct SettingsFragment: View {
  enum Role { case header, rows, footer }
  let views: [Subview]
  let role: Role
  var sections: [SectionConfiguration] = []

  @ViewBuilder var body: some View {
    if sections.isEmpty {
      rows
    } else {
      VStack(alignment: .leading, spacing: 30) {
        ForEach(sections) { section in
          VStack(alignment: .leading, spacing: 10) {
            if !section.header.isEmpty {
              Self(views: Array(section.header), role: .header).rows.padding(
                .horizontal, 10)
            }
            if !section.content.isEmpty {
              Self(views: Array(section.content), role: .rows).rows.padding(10)
                .background(.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 12))
            }
            if !section.footer.isEmpty {
              Self(views: Array(section.footer), role: .footer).rows.padding(
                .horizontal, 10)
            }
          }
        }
      }
    }
  }

  private var rows: some View {
    VStack(alignment: .leading, spacing: role == .rows ? 10 : 0) {
      ForEach(views) { child in
        if role == .rows, child.id != views.first?.id { Divider() }
        child
      }
    }
    .font(role == .header ? .headline : (role == .footer ? .caption : .body))
    .foregroundStyle(role == .footer ? .secondary : .primary)
    .toggleStyle(.switch)
    .pickerStyle(.menu)
    .frame(maxWidth: .infinity, alignment: .leading)
  }
}
