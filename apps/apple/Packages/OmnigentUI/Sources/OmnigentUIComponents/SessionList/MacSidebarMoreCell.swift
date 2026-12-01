#if os(macOS)
  import AppKit
  import SwiftUI

  struct MacSidebarMoreSource {
    let projectID: String
    let title: String
    let isWaiting: Bool
    let marker: SidebarHiddenMarker?
    let more: () -> Void
  }

  extension ProjectFolder {
    var nativeMore: MacSidebarMoreSource {
      MacSidebarMoreSource(
        projectID: project.id, title: moreTitle, isWaiting: isWaitingForMore,
        marker: moreMarker, more: pages.showMore)
    }
  }

  /// The full-width button below the loaded portion of an expanded project.
  final class MacSidebarMoreCell: NSTableCellView {
    let button = NSButton()
    private let name = NSTextField(labelWithString: "")
    private let activity = MacSidebarSessionActivity()
    private let observation = MacSidebarHiddenActivity()
    private var source: MacSidebarMoreSource?
    private var environment = EnvironmentValues()
    private var marker: SidebarMarker?

    override var isFlipped: Bool { true }

    static func reusing(in table: NSTableView) -> MacSidebarMoreCell {
      let id = NSUserInterfaceItemIdentifier("sidebar-project-more")
      let cell =
        table.makeView(withIdentifier: id, owner: nil) as? MacSidebarMoreCell
        ?? MacSidebarMoreCell()
      cell.identifier = id
      return cell
    }

    override init(frame: NSRect) {
      super.init(frame: frame)
      button.title = ""
      button.isBordered = false
      button.target = self
      button.action = #selector(loadMore)
      name.lineBreakMode = .byTruncatingTail
      for view in [name, activity] as [NSView] {
        view.setAccessibilityElement(false)
        addSubview(view)
      }
      addSubview(button)
      setAccessibilityElement(false)
      setAccessibilityChildren([button])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func show(_ next: MacSidebarMoreSource, environment: EnvironmentValues, fontSize: CGFloat) {
      if source?.projectID != next.projectID {
        observation.cancel()
        marker = nil
      }
      source = next
      self.environment = environment
      name.stringValue = next.title
      name.font = .systemFont(ofSize: fontSize)
      button.isEnabled = !next.isWaiting && environment.isEnabled
      name.textColor = button.isEnabled ? .secondaryLabelColor : .disabledControlTextColor
      button.setAccessibilityIdentifier("project-show-more-\(next.projectID)")
      showMarker(marker)
      if unsafe window != nil { observe() }
    }

    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      if unsafe window == nil { observation.cancel() } else { observe() }
    }

    private func observe() {
      observation.show(source?.marker) { [weak self] in self?.showMarker($0) }
    }

    private func showMarker(_ next: SidebarMarker?) {
      guard let source else { return }
      marker = next
      if let next {
        let help =
          if case .needsYou(let count) = next { NeedsYouCapsule.help(requests: count) } else { "" }
        activity.show(next, appearance: .init(next, in: environment), help: help)
        button.toolTip = help.isEmpty ? nil : help
      } else {
        button.toolTip = nil
      }
      activity.isHidden = next == nil
      button.setAccessibilityLabel(
        [source.title, next?.accessibilityText].compactMap { $0 }.joined(separator: ", "))
      needsLayout = true
    }

    override func layout() {
      super.layout()
      observation.startIfNeeded()
      let leading = SessionFamilyMetrics.folderNoteIndent
      let trailing = Theme.Spacing.medium
      let mark = activity.isHidden ? CGSize.zero : activity.idealSize
      let rtl = userInterfaceLayoutDirection == .rightToLeft
      name.alignment = rtl ? .right : .left
      let height = ceil(name.intrinsicContentSize.height)
      name.frame = CGRect(
        x: rtl ? trailing + mark.width : leading, y: (bounds.height - height) / 2,
        width: max(0, bounds.width - leading - trailing - mark.width), height: height)
      activity.frame = CGRect(
        x: rtl ? trailing : bounds.width - trailing - mark.width,
        y: (bounds.height - mark.height) / 2, width: mark.width, height: mark.height)
      button.frame = bounds
    }

    override func draw(_ dirtyRect: NSRect) {
      super.draw(dirtyRect)
      if let context = NSGraphicsContext.current?.cgContext {
        SidebarBoxPart.bottom.draw(in: bounds, context: context)
      }
    }

    @objc private func loadMore() {
      guard button.isEnabled else { return }
      source?.more()
    }
  }
#endif
