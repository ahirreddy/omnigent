#if os(macOS)
  import AppKit
  public import SwiftUI

  /// General preferences that share their controls, copy and bindings with the mobile form.
  public struct MacGeneralPreferenceSections: View {
    private var composer = ComposerPreferenceRows()
    private var projects = ProjectPreferenceRows()
    private var sessions = SessionPreferenceRows()
    private var links = LinkPreferenceRows()

    /// Creates the General pane's preference sections.
    public init() {}

    /// The four preference sections in their reading order.
    public var body: some View {
      // The header slot spans the form without adding a rounded row behind the native sections.
      Section {
        EmptyView()
      } header: {
        SwitchGroups(groups: [composer.group, projects.group, sessions.group, links.group])
          .padding(.horizontal, -10)
      }
      .commandReturnPreference(composer.$submitWithCommandReturn)
    }
  }

  private struct SwitchGroups: NSViewRepresentable {
    let groups: [SettingsSwitchGroup]

    func makeNSView(context: Context) -> SwitchGroupsView { SwitchGroupsView(groups) }

    func updateNSView(_ view: SwitchGroupsView, context: Context) {
      view.apply(groups, in: context.environment)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: SwitchGroupsView, context: Context)
      -> CGSize?
    {
      guard let width = proposal.width, width.isFinite else { return nil }
      return CGSize(width: width, height: nsView.height(at: width, placing: false))
    }
  }

  private final class SwitchGroupsView: NSView {
    private struct SectionViews {
      let heading = NSTextField(labelWithString: "")
      let rows: [SettingsSwitchView]
      var card: CGRect {
        guard let first = rows.first, let last = rows.last else { return .zero }
        return first.frame.union(last.frame).insetBy(dx: -10, dy: -10)
      }
    }

    private let sections: [SectionViews]
    override var isFlipped: Bool { true }

    init(_ groups: [SettingsSwitchGroup]) {
      sections = groups.map { group in
        SectionViews(rows: group.rows.map { _ in SettingsSwitchView(frame: .zero) })
      }
      super.init(frame: .zero)
      for section in sections {
        section.heading.font = .preferredFont(forTextStyle: .headline)
        section.heading.setAccessibilityRole(.init(rawValue: "AXHeading"))
        addSubview(section.heading)
        for row in section.rows { addSubview(row) }
      }
    }

    required init?(coder: NSCoder) { nil }

    func apply(_ groups: [SettingsSwitchGroup], in environment: EnvironmentValues) {
      for (group, section) in zip(groups, sections) {
        var title = group.title
        title.locale = environment.locale
        let label = String(localized: title)
        if section.heading.stringValue != label { section.heading.stringValue = label }
        section.heading.alignment = environment.layoutDirection == .rightToLeft ? .right : .left
        for (row, view) in zip(group.rows, section.rows) { view.apply(row, in: environment) }
      }
      needsLayout = true
    }

    func height(at width: CGFloat, placing: Bool) -> CGFloat {
      let inset: CGFloat = 10
      let contentWidth = max(0, width - 2 * inset)
      var top: CGFloat = 0
      for (index, section) in sections.enumerated() {
        if index > 0 { top += 30 }
        let headerHeight = ceil(section.heading.intrinsicContentSize.height)
        if placing {
          section.heading.frame = CGRect(
            x: inset, y: top, width: contentWidth, height: headerHeight)
        }
        top += headerHeight + 10
        for row in section.rows {
          top += 10
          let size = row.size(at: contentWidth)
          if placing { row.frame = CGRect(origin: CGPoint(x: inset, y: top), size: size) }
          top += size.height + 10
        }
      }
      return top
    }

    override func layout() {
      super.layout()
      _ = height(at: bounds.width, placing: true)
      needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
      for section in sections where section.card.intersects(dirtyRect) {
        NSColor.labelColor.withAlphaComponent(0.035).setFill()
        NSBezierPath(roundedRect: section.card, xRadius: 12, yRadius: 12).fill()
        NSColor.separatorColor.withAlphaComponent(0.12).setFill()
        for row in section.rows.dropLast() {
          CGRect(x: row.frame.minX, y: row.frame.maxY + 10, width: row.frame.width, height: 1)
            .fill()
        }
      }
    }
  }
#endif
