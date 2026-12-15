public import OmnigentPlatform

#if os(macOS)
  public import AppKit
#else
  public import UIKit
#endif

/// Session title, status and metadata share one row when space allows.
public struct SessionHeaderView {
  private let state: ConversationViewState
  private let showsTitle: Bool

  /// Configures a session header and whether it includes the title.
  public init(state: ConversationViewState, showsTitle: Bool = true) {
    self.state = state
    self.showsTitle = showsTitle
  }

  /// Builds a header for the session title, status and metadata.
  public func makeView(in context: NativeViewContext = .init()) -> NativeView {
    let view = SessionHeaderContent(frame: .zero)
    update(view, in: context)
    return view
  }

  /// Updates the header as session status or available space changes.
  public func update(_ view: NativeView, in context: NativeViewContext) {
    guard let header = view as? SessionHeaderContent else { return }
    header.show(primary: primary(context), secondary: secondary(context), in: context)
  }

  private func primary(_ context: NativeViewContext) -> NativeStack {
    let row = NativeStack(.horizontal, spacing: Theme.Spacing.small)
    if showsTitle {
      let text = NativeStack(spacing: Theme.Spacing.tiny)
      let title = contentLabel(state.header.title, font: context.font(.headline), lines: 1)
      #if os(macOS)
        title.setAccessibilityRole(.init(rawValue: "AXHeading"))
      #else
        title.accessibilityTraits.insert(.header)
      #endif
      text.append(title)
      if let project = state.projectName {
        text.append(
          contentLabel(project, font: Theme.Typography.section, color: .secondaryText, lines: 1))
      }
      row.append(text, share: 1)
    }
    let status = SessionStatusLine(state)
    row.append(
      inspectorBadge(status.text, symbol: status.systemImage, tint: status.tint, in: context)
        .named("session-status-line"), share: showsTitle ? 0 : 1)
    if state.header.readOnly { row.append(inspectorBadge("Read only", symbol: "eye", in: context)) }
    if state.header.archived {
      row.append(inspectorBadge("Archived", symbol: "archivebox", in: context))
    }
    return row
  }

  private func secondary(_ context: NativeViewContext) -> NativeStack? {
    let row = NativeStack(.horizontal, spacing: Theme.Spacing.small)
    if let settings = state.header.settings {
      let model = NativeStack(.horizontal, spacing: Theme.Spacing.extraSmall)
      model.append(HarnessGlyph(harness: settings.harness, size: 16).makeView(in: context))
      model.append(
        contentLabel(
          settings.modelLabel, font: context.font(.caption1), color: .secondaryText, lines: 1),
        share: 1)
      model.describeContent(
        "\(HarnessAppearance(harness: settings.harness).label), \(settings.modelLabel)")
      row.append(model, share: 1)
    }
    if let usage = state.section("usage").map(SectionReading.usage), let fraction = usage.fraction {
      row.append(gauge(usage, fraction: fraction, in: context))
    }
    if let presence = state.section("presence") {
      let viewers = SectionReading.viewers(presence)
      if !viewers.isEmpty { row.append(avatars(viewers, in: context)) }
    }
    return row.subviews.isEmpty ? nil : row
  }

  private func gauge(_ usage: SectionReading.Usage, fraction: Double, in context: NativeViewContext)
    -> NativeView
  {
    let tokens = usage.contextTokens.map { $0.formatted() } ?? "?"
    let window = usage.contextWindow.map { $0.formatted() } ?? "?"
    let help = "\(tokens) of \(window) context tokens"
    let size = context.font(.caption1).pointSize
    let label = contentLabel(
      fraction.formatted(.percent.precision(.fractionLength(0))),
      font: .monospacedDigitSystemFont(ofSize: size, weight: .regular), color: .secondaryText)
    let gauge = NativeStack(
      .horizontal, spacing: Theme.Spacing.extraSmall,
      views: [
        ProgressRing(fraction: fraction, size: 14, warnsNearFull: true).makeView(in: context),
        label,
      ])
    gauge.explain(help)
    gauge.describeContent("Context used")
    #if os(macOS)
      gauge.setAccessibilityElement(true)
      gauge.setAccessibilityRole(.levelIndicator)
      gauge.setAccessibilityValue(help)
    #else
      gauge.isAccessibilityElement = true
      gauge.accessibilityValue = help
    #endif
    return gauge
  }

  private func avatars(_ viewers: [SectionReading.Viewer], in context: NativeViewContext)
    -> NativeView
  {
    let stack = NativeStack(.horizontal, spacing: -6)
    for viewer in viewers.prefix(4) {
      let avatar = AuthorAvatar(
        name: viewer.name, initials: viewer.initials, size: 24, isIdle: viewer.isIdle
      )
      .makeView(in: context)
      #if os(macOS)
        avatar.wantsLayer = true
        avatar.layer?.borderColor = NSColor.windowBackgroundColor.cgColor
        avatar.layer?.borderWidth = 1.5
        avatar.layer?.cornerRadius = 12
      #else
        avatar.layer.borderColor = UIColor.systemBackground.cgColor
        avatar.layer.borderWidth = 1.5
        avatar.layer.cornerRadius = 12
      #endif
      stack.append(avatar)
    }
    if viewers.count > 4 {
      let count = contentLabel(
        "+\(viewers.count - 4)", font: context.font(.caption2, weight: .semibold),
        color: .secondaryText)
      stack.append(NativeStack(insets: .init(leading: Theme.Spacing.medium), views: [count]))
    }
    let names = viewers.map(\.name).joined(separator: ", ")
    stack.explain(names)
    stack.describeContent("\(viewers.count) viewers: \(names)")
    return stack
  }
}

private final class SessionHeaderContent: NativeLayoutView {
  private let primary = NativeSlot(frame: .zero)
  private let secondary = NativeSlot(frame: .zero)
  private var margin: CGFloat = 18
  private var rtl = false

  override init(frame: CGRect) {
    super.init(frame: frame)
    addSubview(primary)
    addSubview(secondary)
    identify("session-header")
  }

  func show(primary: NativeView, secondary: NativeView?, in context: NativeViewContext) {
    margin = context.layoutWidth == .compact ? 14 : 18
    rtl = context.isRightToLeft
    self.primary.content = primary
    self.secondary.content = secondary
  }

  override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    measure(width: limit.width, placing: false)
  }

  override func arrange(in rect: CGRect) {
    _ = measure(width: rect.width, placing: true)
  }

  private func measure(width: CGFloat?, placing: Bool) -> CGSize {
    let inset = Theme.Spacing.small
    let first = primary.preferredSize(in: .init())
    let second = secondary.preferredSize(in: .init())
    let ideal = first.width + (second.width > 0 ? second.width + Theme.Spacing.medium : 0)
    let available = max(0, width.map { $0 - 2 * margin } ?? ideal)
    let stacked = second.width > 0 && ideal > available
    let height = stacked ? first.height + inset + second.height : max(first.height, second.height)
    if placing {
      let leading = min(available, first.width)
      let trailing = min(available, second.width)
      primary.place(
        in: CGRect(
          x: margin + (rtl ? available - leading : 0),
          y: inset + (stacked ? 0 : (height - first.height) / 2), width: leading,
          height: first.height))
      secondary.place(
        in: CGRect(
          x: margin + (rtl == stacked ? available - trailing : 0),
          y: inset + (stacked ? first.height + inset : (height - second.height) / 2),
          width: trailing, height: second.height))
    }
    return CGSize(width: available + 2 * margin, height: height + 2 * inset)
  }
}

extension SessionStatusLine {
  /// A glyph that never suggests progress while the session waits.
  var systemImage: String {
    switch kind {
    case .waiting: "hand.raised.fill"
    case .failed: "exclamationmark.triangle.fill"
    case .running: "circle.dotted.circle"
    case .finished: "checkmark.circle"
    case .ready: "circle"
    }
  }

  /// Pink only for "needs you".
  var tint: ThemeColor {
    switch kind {
    case .waiting: Theme.attention
    case .failed: Theme.failure
    case .running: Theme.running
    case .finished, .ready: Theme.secondary
    }
  }
}
