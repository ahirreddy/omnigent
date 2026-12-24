import Foundation
import OmnigentCoreFFI
import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

struct RemoteHostList {
  let provider: RemoteHostProvider
  let defaultType: NativeValue<String>
  let records: [RemoteHostRecord]
  let run: (RemoteHostOperation, String) -> Void
  private let readings: RemoteHostReadings
  private let search = NativeValue.local("")
  private let archived = NativeValue.local(false)
  private var context = NativeViewContext()
  private var locale: Locale { context.locale }

  init(
    provider: RemoteHostProvider, defaultType: String, records: [RemoteHostRecord],
    run: @escaping (RemoteHostOperation, String) -> Void
  ) {
    self.init(provider: provider, defaultType: .constant(defaultType), records: records, run: run)
  }

  init(
    provider: RemoteHostProvider, defaultType: NativeValue<String>, records: [RemoteHostRecord],
    run: @escaping (RemoteHostOperation, String) -> Void
  ) {
    self.provider = provider
    self.defaultType = defaultType
    self.records = records
    self.run = run
    readings = RemoteHostReadings(known: provider.knownInstances)
  }

  func makeView(in context: NativeViewContext) -> NativeView {
    var scoped = self
    scoped.context = context
    return scoped.inventory()
  }

  private var historical: Set<String> {
    Set(records.filter { $0.hostname != nil || $0.exitCode == 0 }.map(\.name))
  }

  private func inventoryHeader(for form: NativeStack) -> NativeView {
    let header = NativeStack(.horizontal, spacing: Theme.Spacing.small, alignment: .center)
    header.append(context.formHeading(provider.live == nil ? "Known hosts" : "Hosts"), share: 1)
    if let live = provider.live {
      let watch = VisibleActivity()
      form.attachmentDidChange = { attached in
        watch.update(
          { _ in
            while !Task.isCancelled {
              await readings.refresh(live, historical: historical)
              do { try await Task.sleep(for: .seconds(30)) } catch { return }
            }
          }, attached: attached, in: context)
      }
      let button = ContentAction(
        "Refresh hosts", symbol: "arrow.clockwise", iconOnly: true, in: context
      ) {
        Task { await readings.refresh(live, historical: historical) }
      }.named("remote-host-refresh")
      header.append(
        ObservedContent(
          reading: { readings.refreshing },
          render: { working in
            button.isEnabled = !working && context.isEnabled
            if working {
              return NativeStack(
                .horizontal, views: [LoadingCaptionView(title: "Checking…"), button])
            }
            return button
          }))
    }
    return header
  }

  private func inventory() -> NativeView {
    if historical.isEmpty, readings.discovered.isEmpty, provider.live == nil {
      return NativeSlot(frame: .zero)
    }
    let form = context.formSection()
    let header = inventoryHeader(for: form)
    form.append(header)
    form.append(
      ObservedContent {
        let messages = [
          readings.discoveryError, readings.aliases.configError.map { "Configured hosts: \($0)" },
          readings.aliases.sshError.map { "SSH aliases: \($0)" },
        ].compactMap(\.self)
        return messages.isEmpty ? nil : context.formDetail(messages.joined(separator: "\n"))
      })
    let filter = SearchField(
      String(localized: "Find hosts by name or hostname", locale: locale),
      text: search, identifier: "remote-host-search"
    ).makeView(in: context)
    form.append(filter)
    #if os(macOS)
      form.append(MacHostInventoryScrollAnchor().makeView(in: context), fixed: 0)
    #endif
    form.append(ObservedContent(reading: { results() }, render: { matches in rows(matches) }))
    form.append(
      ObservedContent(
        reading: { readings.updated },
        render: { date in
          date.map {
            context.formDetail("Checked \($0.formatted(date: .omitted, time: .standard))")
          }
        }))
    return form
  }

  private enum Entry: Equatable {
    case machine(String)
    case alias(RemoteHostAlias)
  }

  private struct Matches: Equatable {
    var active: [Entry] = []
    var archived: [Entry] = []
    var searching = false
  }

  private func results() -> Matches {
    let term = search.value.trimmingCharacters(in: .whitespacesAndNewlines)
    let aliases = readings.aliases
    var matches = Matches(searching: !term.isEmpty)
    for name in historical.union(readings.discovered.keys).sorted() {
      if !term.isEmpty {
        let parts = [displayName(name), hostname(for: name), aliases.byHost[name]?.id].compactMap {
          $0
        }
        guard parts.contains(where: { $0.localizedCaseInsensitiveContains(term) }) else { continue }
      }
      if term.isEmpty, aliases.byHost[name]?.state == .archived {
        matches.archived.append(.machine(name))
      } else {
        matches.active.append(.machine(name))
      }
    }
    for alias in aliases.matching(term) {
      if term.isEmpty, alias.state == .archived {
        matches.archived.append(.alias(alias))
      } else {
        matches.active.append(.alias(alias))
      }
    }
    return matches
  }

  private func rows(_ matches: Matches) -> NativeView {
    if matches.active.isEmpty, matches.archived.isEmpty {
      return context.formDetail(
        matches.searching ? "No matching hosts." : "No hosts found on this Mac.")
    }
    let stack = NativeStack(.vertical, spacing: Theme.Spacing.large)
    if !matches.active.isEmpty { stack.append(hostRows(matches.active)) }
    if !matches.archived.isEmpty {
      stack.append(
        contentDisclosure(
          "Archived hosts (\(matches.archived.count))", expanded: archived, in: context
        ) {
          hostRows(matches.archived)
        })
    }
    return stack
  }

  private func hostRows(_ entries: [Entry]) -> NativeView {
    func row(_ index: Int) -> NativeView {
      switch entries[index] {
      case .machine(let name): hostRow(name)
      case .alias(let alias): RemoteHostAliasDetail(alias: alias).makeView(in: context)
      }
    }
    #if os(macOS)
      if entries.count > 8 {
        return MacInventoryColumn(count: entries.count, estimatedHeight: 104, build: row)
      }
    #endif
    return NativeStack(.vertical, spacing: Theme.Spacing.large, views: entries.indices.map(row))
  }

  private func hostActions(_ name: String) -> NativeView {
    #if os(macOS)
      return MacRemoteHostActions(name: displayName(name)) { commands(for: name) }.makeView(
        in: context)
    #else
      return contentMenu("Actions", iconOnly: false, in: context) { commands(for: name) }
    #endif
  }

  private func hostRow(_ name: String) -> NativeView {
    let reading = readings.reading(for: name)
    let summary = ObservedContent(
      reading: {
        RemoteHostSummary(
          title: displayName(name), live: provider.live != nil,
          hostname: hostname(for: name), reading: reading)
      },
      render: { value in
        #if os(macOS)
          return MacRemoteHostSummary(summary: value).makeView(in: context)
        #else
          let details = NativeStack(
            .vertical, spacing: 3, views: [context.formHeading(value.title)])
          for detail in [
            value.status, value.hostname, value.hardware, value.shutdown, value.launched,
            value.failure,
          ].compactMap(\.self) {
            details.append(
              contentLabel(
                detail, font: context.font(.caption1), color: .secondaryText, selectable: true))
          }
          return details
        #endif
      })
    let actions = hostActions(name)
    let stack = NativeStack(
      .vertical, spacing: Theme.Spacing.small, views: [ContentPair(summary, actions)])
    stack.append(
      ObservedContent(
        reading: { readings.aliases.byHost[name] },
        render: { value in
          value.map { RemoteHostAliasDetail(alias: $0, showsName: false).makeView(in: context) }
        }))
    if let read = provider.live?.resources {
      stack.append(
        ObservedContent(
          reading: { reading.report?.state.lowercased() == "running" },
          render: { running in
            running ? RemoteHostResources(name: name, read: read).makeView(in: context) : nil
          }))
    }
    if let load = provider.live?.portHistory {
      stack.append(
        RemoteHostPortHistory(name: name, load: load) { local, remote in
          run(.forward(local: local, remote: remote, reverse: false), name)
        }.makeView(in: context))
    }
    return stack
  }

}

extension RemoteHostList {
  private func forward(_ name: String) {
    context.presentSheet("Forward Port", size: CGSize(width: 380, height: 320)) { sheet in
      RemoteHostForwardForm(name: displayName(name)) { local, remote, reverse in
        run(.forward(local: local, remote: remote, reverse: reverse), name)
      }.makeView(in: sheet)
    }
  }

  private func confirm(operation: RemoteHostOperation, name: String, message: String) {
    context.confirm(
      "\(operation.label) \(displayName(name))?", message: message, accept: operation.label,
      destructive: true
    ) {
      run(operation, name)
    }
  }

  private func hostname(for name: String) -> String? {
    if let live = readings.reading(for: name).report?.hostname, !live.isEmpty { return live }
    if let cached = readings.discovered[name], !cached.isEmpty { return cached }
    return records.first { $0.name == name && $0.hostname?.isEmpty == false }?.hostname
  }

  private func commands(for name: String) -> [TabMenuEntry] {
    func action(_ label: String.LocalizationValue, _ perform: @escaping @MainActor () -> Void)
      -> TabMenuEntry
    {
      .action(.init(title: String(localized: label, locale: locale), run: perform))
    }
    var entries: [TabMenuEntry] = []
    if provider.live != nil {
      entries += [
        action("Start") { run(.powerOn(instanceType(for: name)), name) },
        action("Connect Omni") { run(.connect, name) },
        action("Forward Port…") { forward(name) },
      ]
    }
    entries.append(action("Start and connect") { run(.start(instanceType(for: name)), name) })
    if !provider.extensionModes.isEmpty {
      let modes = provider.extensionModes.map { mode in
        TabMenuEntry.action(.init(title: mode.capitalized) { run(.extend(mode), name) })
      }
      entries.append(.submenu(String(localized: "Extend", locale: locale), modes))
    }
    if provider.canRestart {
      entries.append(
        action("Stop…") {
          confirm(
            operation: .stop, name: name, message: "Running work on this host will be interrupted.")
        })
      entries.append(
        action("Restart…") {
          let size = instanceType(for: name)
          confirm(
            operation: .restart(size), name: name,
            message:
              "Running work will be interrupted. Omni will reconnect after the host restarts as \(size)."
          )
        })
    }
    if let tools = provider.live?.tools, !tools.isEmpty {
      let commands = tools.map { toolCommand($0, for: name) }
      entries += [.divider, .submenu(String(localized: "Tools", locale: locale), commands)]
    }
    return entries
  }

  private func toolCommand(_ tool: RemoteHostInventory.Tool, for name: String) -> TabMenuEntry {
    .action(
      .init(title: tool.title) {
        let operation = RemoteHostOperation.tool(id: tool.id, title: tool.title)
        if let message = tool.confirmation {
          confirm(operation: operation, name: name, message: message)
        } else {
          run(operation, name)
        }
      })
  }

  private func instanceType(for name: String) -> String {
    let reported = readings.reading(for: name).report?.type
    if let reported,
      let size = provider.instanceTypes.first(where: {
        $0.caseInsensitiveCompare(reported) == .orderedSame
      })
    {
      return size
    }
    for record in records
    where record.name == name && (record.hostname != nil || record.exitCode == 0) {
      if let size = record.operation.instanceType, provider.instanceTypes.contains(size) {
        return size
      }
    }
    return defaultType.value
  }

  private func displayName(_ name: String) -> String { name.isEmpty ? "Default instance" : name }
}

/// Display strings shared by the live and remembered inventory rows.
struct RemoteHostSummary: Equatable {
  let title: String
  let hostname: String?
  private let live: Bool
  private let report: RemoteHostInventory.Status?
  private let error: String?

  init(title: String, live: Bool, hostname: String?, reading: RemoteHostReading) {
    self.title = title
    self.live = live
    self.hostname = hostname
    self.report = reading.report
    self.error = reading.failure
  }

  var status: String? {
    guard live else { return nil }
    return error == nil ? report?.state.capitalized ?? "Checking…" : "Status unavailable"
  }

  var hardware: String? {
    let parts = [report?.type, report?.region].compactMap(\.self).joined(separator: " · ")
    return parts.isEmpty ? nil : parts
  }

  var shutdown: String? { report?.shutdown.map { "Scheduled shutdown: \(Self.localTime($0))" } }
  var launched: String? { report?.launched.map { "Started \(Self.localTime($0))" } }
  var failure: String? {
    error.map { error in report.map { "Last known: \($0.state). \(error)" } ?? error }
  }

  private static let plainDate = ISO8601DateFormatter()
  private static let fractionalDate: ISO8601DateFormatter = {
    let formatter = ISO8601DateFormatter()
    formatter.formatOptions.insert(.withFractionalSeconds)
    return formatter
  }()

  private static func localTime(_ raw: String) -> String {
    let parsed = plainDate.date(from: raw) ?? fractionalDate.date(from: raw)
    return parsed?.formatted(date: .abbreviated, time: .shortened) ?? raw
  }
}

#if os(macOS)
  struct MacHostActivityRow: NativeControlConfiguration {
    let name: String
    let summary: String
    let date: String
    let open: (() -> Void)?

    typealias Coordinator = Void
    typealias Control = HostActivityView
    func makeControl(context: Context) -> HostActivityView { HostActivityView(frame: .zero) }

    func refresh(_ view: HostActivityView, context: Context) {
      view.show(self, environment: context.environment)
    }

    func measure(_ proposal: ControlSizeLimit, control nsView: HostActivityView, context: Context)
      -> CGSize?
    {
      guard let width = proposal.width, width.isFinite else { return nil }
      return CGSize(width: width, height: nsView.place(at: width, apply: false))
    }
  }

  final class HostActivityView: NSView {
    private let name = NSTextField(wrappingLabelWithString: "")
    private let status = NSTextField(wrappingLabelWithString: "")
    private let time = NSTextField(wrappingLabelWithString: "")
    private var terminal: NSButton?
    private var open: (() -> Void)?
    private var rtl = false

    override var isFlipped: Bool { true }

    override init(frame: NSRect) {
      super.init(frame: frame)
      name.font = .systemFont(ofSize: NSFont.systemFontSize, weight: .medium)
      status.font = .preferredFont(forTextStyle: .callout)
      time.font = .preferredFont(forTextStyle: .caption1)
      status.textColor = .secondaryLabelColor
      time.textColor = .secondaryLabelColor
      for field in [name, status, time] {
        field.lineBreakMode = .byWordWrapping
        field.maximumNumberOfLines = 0
        addSubview(field)
      }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    func show(_ row: MacHostActivityRow, environment: NativeViewContext) {
      open = row.open
      let rightToLeft = environment.layoutDirection == .rightToLeft
      let title = open.map { _ in String(localized: "Open Terminal", locale: environment.locale) }
      guard
        name.stringValue != row.name || status.stringValue != row.summary
          || time.stringValue != row.date || terminal?.title != title || rtl != rightToLeft
      else { return }
      rtl = rightToLeft
      name.stringValue = row.name
      status.stringValue = row.summary
      time.stringValue = row.date
      if let title {
        let button = terminal ?? NSButton(title: "", target: self, action: #selector(openTerminal))
        button.title = title
        if terminal == nil {
          button.bezelStyle = .rounded
          addSubview(button)
          terminal = button
        }
      } else {
        terminal?.removeFromSuperview()
        terminal = nil
      }
      needsLayout = true
    }

    override func layout() {
      super.layout()
      _ = place(at: bounds.width, apply: true)
    }

    func place(at width: CGFloat, apply: Bool) -> CGFloat {
      let size = terminal?.intrinsicContentSize ?? .zero
      let available = max(0, width - (terminal == nil ? 0 : size.width + 8))
      var offset: CGFloat = 0
      for field in [name, status, time] {
        let limit = NSRect(x: 0, y: 0, width: max(1, available), height: .greatestFiniteMagnitude)
        let height = ceil(field.cell?.cellSize(forBounds: limit).height ?? 0)
        if apply {
          field.frame = NSRect(
            x: rtl ? width - available : 0, y: offset, width: available, height: height)
        }
        offset += height + 2
      }
      let height = max(offset - 2, size.height)
      if apply, let terminal {
        terminal.frame = CGRect(
          x: rtl ? 0 : width - size.width, y: (height - size.height) / 2, width: size.width,
          height: size.height)
      }
      return height
    }

    @objc private func openTerminal() { open?() }
  }

  /// Keeps a jump to the bottom at the bottom as newly visible host reports take their full height.
  struct MacHostInventoryScrollAnchor: NativeControlConfiguration {
    typealias Coordinator = Void
    typealias Control = Anchor
    func makeControl(context: Context) -> Anchor { Anchor() }
    func refresh(_ nsView: Anchor, context: Context) {}

    final class Anchor: NSView {
      private weak var scroll: NSScrollView?
      private var lastY: CGFloat = 0
      private var followsEnd = false
      private var scheduled = false

      override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        let center = NotificationCenter.default
        center.removeObserver(
          self, name: NSView.boundsDidChangeNotification, object: scroll?.contentView)
        center.removeObserver(
          self, name: NSView.frameDidChangeNotification, object: scroll?.documentView)
        followsEnd = false
        scroll = unsafe window == nil ? nil : enclosingScrollView
        guard let scroll, let document = scroll.documentView else { return }
        let clip = scroll.contentView
        lastY = clip.bounds.minY
        clip.postsBoundsChangedNotifications = true
        document.postsFrameChangedNotifications = true
        center.addObserver(
          self, selector: #selector(moved), name: NSView.boundsDidChangeNotification, object: clip)
        center.addObserver(
          self, selector: #selector(resized), name: NSView.frameDidChangeNotification,
          object: document)
      }

      override func hitTest(_ point: NSPoint) -> NSView? { nil }

      @objc private func moved() {
        guard let scroll else { return }
        let origin = scroll.contentView.bounds.minY
        guard origin != lastY else { return }
        followsEnd = origin > lastY && bottom(in: scroll).map { origin >= $0.y - 0.5 } == true
        lastY = origin
      }

      @objc private func resized() {
        guard followsEnd, !scheduled else { return }
        scheduled = true
        DispatchQueue.main.async { [weak self] in
          guard let self else { return }
          scheduled = false
          guard followsEnd, let scroll, let bottom = bottom(in: scroll),
            bottom.y > scroll.contentView.bounds.minY + 0.5
          else { return }
          scroll.contentView.scroll(to: bottom)
          scroll.reflectScrolledClipView(scroll.contentView)
        }
      }

      private func bottom(in scroll: NSScrollView) -> CGPoint? {
        guard let document = scroll.documentView, document.isFlipped else { return nil }
        let clip = scroll.contentView
        var end = clip.bounds
        end.origin.y = document.frame.maxY
        return clip.constrainBoundsRect(end).origin
      }
    }
  }

  /// Only mount the rows near the clip view. Keep measurements when scrolling them out.
  final class MacInventoryColumn: NativeLayoutView {
    private let count: Int
    private let build: (Int) -> NativeView
    private var heights: [CGFloat]
    private var mounted: [Int: NativeView] = [:]
    private weak var clip: NSClipView?
    private var queued = false

    init(count: Int, estimatedHeight: CGFloat, build: @escaping (Int) -> NativeView) {
      self.count = count
      self.build = build
      heights = Array(repeating: estimatedHeight, count: count)
      super.init(frame: .zero)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      let center = NotificationCenter.default
      if let clip {
        center.removeObserver(self, name: NSView.boundsDidChangeNotification, object: clip)
      }
      clip = unsafe window == nil ? nil : enclosingScrollView?.contentView
      guard let clip else { return }
      clip.postsBoundsChangedNotifications = true
      center.addObserver(
        self, selector: #selector(scrolled), name: NSView.boundsDidChangeNotification, object: clip)
      requestLayout()
    }

    @objc private func scrolled() { requestLayout() }

    override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
      CGSize(width: limit.width ?? 480, height: heights.reduce(0, +))
    }

    override func arrange(in rect: CGRect) {
      guard rect.width > 0 else { return }
      let visible = clip.map { convert($0.bounds, from: $0).insetBy(dx: 0, dy: -220) } ?? rect
      var top = rect.minY
      var keep = Set<Int>()
      for index in 0..<count {
        if top > visible.maxY { break }
        guard top + heights[index] >= visible.minY else {
          top += heights[index]
          continue
        }
        let row = mounted[index] ?? build(index)
        if mounted[index] == nil {
          mounted[index] = row
          addSubview(row)
          (row as? NativeLayoutView)?.sizeDidChange = { [weak self] in self?.requestLayout() }
        }
        keep.insert(index)
        let height = ceil(row.contentSizeThatFits(width: rect.width).height) + 20
        row.place(in: CGRect(x: rect.minX, y: top + 10, width: rect.width, height: height - 20))
        top += height
        if heights[index] != height {
          heights[index] = height
          publishHeight()
        }
      }
      for index in mounted.keys where !keep.contains(index) {
        mounted.removeValue(forKey: index)?.removeFromSuperview()
      }
    }

    private func publishHeight() {
      guard !queued else { return }
      queued = true
      Task { @MainActor [weak self] in
        guard let self else { return }
        queued = false
        invalidateMeasurement()
      }
    }
  }

  struct MacRemoteHostActions: NativeControlConfiguration {
    let name: String
    let entries: () -> [TabMenuEntry]

    typealias Coordinator = Void
    typealias Control = MacDeferredMenuButton
    func makeControl(context: Context) -> MacDeferredMenuButton {
      let button = MacDeferredMenuButton(frame: .zero, pullsDown: true)
      button.addItem(withTitle: "")
      return button
    }

    func refresh(_ button: MacDeferredMenuButton, context: Context) {
      let locale = context.environment.locale
      let title = String(localized: "Actions", locale: locale)
      if button.item(at: 0)?.title != title {
        button.item(at: 0)?.title = title
        button.synchronizeTitleAndSelectedItem()
      }
      let label = String(localized: "Actions for \(name)", locale: locale)
      button.setAccessibilityLabel(label)
      button.cell?.setAccessibilityLabel(label)
      button.isEnabled = context.environment.isEnabled
      button.entries = entries
    }
  }

  struct MacRemoteHostSummary: NativeControlConfiguration {
    let summary: RemoteHostSummary

    typealias Coordinator = Void
    typealias Control = HostSummaryField
    func makeControl(context: Context) -> HostSummaryField { HostSummaryField() }
    func refresh(_ view: HostSummaryField, context: Context) { view.update(summary) }
    func measure(_ proposal: ControlSizeLimit, control nsView: HostSummaryField, context: Context)
      -> CGSize?
    {
      nsView.measured(width: proposal.width)
    }
  }

  final class HostSummaryField: NSTextField {
    private var summary: RemoteHostSummary?
    private var hostnameRange: NSRange?
    private var natural: CGSize = .zero
    private var heights = [CGFloat: CGFloat]()
    private static let caption = NSFont.preferredFont(forTextStyle: .caption1)
    private static let titleFont = NSFont.systemFont(ofSize: NSFont.systemFontSize, weight: .medium)
    private static let paragraph: NSParagraphStyle = {
      let style = NSMutableParagraphStyle()
      style.lineBreakMode = .byWordWrapping
      style.paragraphSpacing = 3
      return style
    }()

    override init(frame: NSRect) {
      super.init(frame: frame)
      isBordered = false
      isBezeled = false
      drawsBackground = false
      isEditable = false
      isSelectable = true
      cell?.wraps = true
      cell?.isScrollable = false
      maximumNumberOfLines = 0
      lineBreakMode = .byWordWrapping
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    func update(_ next: RemoteHostSummary) {
      guard summary != next else { return }
      let editor = currentEditor() as? NSTextView
      let previousSelection = editor?.selectedRange()
      let oldHostname = hostnameRange
      let text = NSMutableAttributedString(
        string: next.title,
        attributes: [
          .font: Self.titleFont, .foregroundColor: NSColor.labelColor,
          .paragraphStyle: Self.paragraph,
        ])
      func append(_ string: String?, prefix: String = "\n", secondary: Bool) {
        guard let string else { return }
        text.append(
          NSAttributedString(
            string: prefix + string,
            attributes: [
              .font: Self.caption,
              .foregroundColor: secondary ? NSColor.secondaryLabelColor : .labelColor,
              .paragraphStyle: Self.paragraph,
            ]))
      }
      append(next.status, prefix: "  ", secondary: true)
      hostnameRange = next.hostname.map {
        NSRange(location: text.length + 1, length: $0.utf16.count)
      }
      append(next.hostname, secondary: true)
      append(next.hardware, secondary: false)
      append(next.shutdown, secondary: false)
      append(next.launched, secondary: true)
      append(next.failure, secondary: true)
      attributedStringValue = text
      if let editor, let previousSelection {
        // A changed status can move the hostname while it is selected for copying.
        var selected = previousSelection
        if summary?.hostname == next.hostname, let oldHostname, let hostnameRange,
          previousSelection.location >= oldHostname.location,
          NSMaxRange(previousSelection) <= NSMaxRange(oldHostname)
        {
          selected.location =
            hostnameRange.location + previousSelection.location - oldHostname.location
        }
        selected.location = min(selected.location, text.length)
        selected.length = min(selected.length, text.length - selected.location)
        // The active field editor owns its text storage throughout this main-thread update.
        unsafe editor.textStorage?.setAttributedString(text)
        editor.setSelectedRange(selected)
      }
      summary = next
      natural = cell?.cellSize ?? .zero
      heights.removeAll(keepingCapacity: true)
      invalidateIntrinsicContentSize()
    }

    func measured(width proposed: CGFloat?) -> CGSize {
      let width = min(proposed ?? natural.width, natural.width)
      guard width > 0 else { return .zero }
      if width >= natural.width { return natural }
      if let height = heights[width] { return CGSize(width: width, height: height) }
      let height = ceil(
        cell?.cellSize(
          forBounds: NSRect(x: 0, y: 0, width: width, height: .greatestFiniteMagnitude)
        ).height ?? natural.height)
      if heights.count >= 4 { heights.removeAll(keepingCapacity: true) }
      heights[width] = height
      return CGSize(width: width, height: height)
    }
  }
#endif
