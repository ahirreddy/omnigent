#if os(macOS)
  import AppKit
  import SwiftUI

  /// A passive line between project and session rows.
  final class MacSidebarNoticeCell: NSTableCellView {
    enum Notice: Equatable {
      case noProjects, noSessions, loadingSessions
    }

    private struct Appearance: Equatable {
      let notice: Notice
      let fontSize: CGFloat
      let bold: Bool
      let direction: LayoutDirection
    }

    private let label = NSTextField(labelWithString: "")
    private var rendered: Appearance?
    private var progress: NSProgressIndicator?

    static func reusing(in table: NSTableView) -> MacSidebarNoticeCell {
      let id = NSUserInterfaceItemIdentifier("sidebar-notice")
      let cell =
        table.makeView(withIdentifier: id, owner: nil) as? MacSidebarNoticeCell
        ?? MacSidebarNoticeCell()
      cell.identifier = id
      return cell
    }

    override init(frame frameRect: NSRect) {
      super.init(frame: frameRect)
      label.textColor = .secondaryLabelColor
      label.lineBreakMode = .byTruncatingTail
      addSubview(label)
      setAccessibilityElement(false)
    }

    @available(*, unavailable) required init?(coder: NSCoder) {
      fatalError("init(coder:) is not supported")
    }

    func show(_ notice: Notice, environment: EnvironmentValues, fontSize: CGFloat) {
      let next = Appearance(
        notice: notice, fontSize: fontSize, bold: environment.legibilityWeight == .bold,
        direction: environment.layoutDirection)
      guard rendered != next else { return }
      rendered = next
      if notice == .loadingSessions {
        if progress == nil {
          let indicator = NSProgressIndicator()
          indicator.style = .spinning
          indicator.controlSize = .small
          indicator.setAccessibilityLabel(String(localized: "Loading sessions"))
          indicator.sizeToFit()
          addSubview(indicator)
          progress = indicator
        }
        label.isHidden = true
        progress?.isHidden = false
        if let progress { setAccessibilityChildren([progress]) }
      } else {
        progress?.isHidden = true
        label.isHidden = false
        label.stringValue =
          notice == .noProjects
          ? String(localized: "No projects") : String(localized: "No sessions")
        label.font = .systemFont(ofSize: fontSize, weight: next.bold ? .semibold : .regular)
        label.alignment = next.direction == .rightToLeft ? .right : .left
        setAccessibilityChildren([label])
      }
      updateProgress()
      invalidateIntrinsicContentSize()
      needsLayout = true
      needsDisplay = true
    }

    override var intrinsicContentSize: NSSize {
      let height =
        rendered?.notice == .loadingSessions
        ? progress?.frame.height : label.intrinsicContentSize.height
      return NSSize(
        width: NSView.noIntrinsicMetric, height: max(Theme.Control.sidebarRow, height ?? 0))
    }

    override func layout() {
      super.layout()
      guard let rendered else { return }
      let rtl = rendered.direction == .rightToLeft
      let trailing =
        rendered.notice == .noProjects ? Theme.Spacing.medium : SidebarBoxMetrics.contentInset
      let leading =
        rendered.notice == .noProjects ? trailing : trailing + SessionFamilyMetrics.folderNoteIndent
      if rendered.notice == .loadingSessions, let progress {
        progress.setFrameOrigin(
          NSPoint(
            x: rtl ? bounds.width - leading - progress.frame.width : leading,
            y: floor((bounds.height - progress.frame.height) / 2)))
      } else {
        let height = ceil(label.intrinsicContentSize.height)
        label.frame = CGRect(
          x: rtl ? trailing : leading, y: floor((bounds.height - height) / 2),
          width: max(0, bounds.width - leading - trailing), height: height)
      }
    }

    override func draw(_ dirtyRect: NSRect) {
      super.draw(dirtyRect)
      if let rendered, rendered.notice != .noProjects,
        let context = NSGraphicsContext.current?.cgContext
      {
        SidebarBoxPart.bottom.draw(in: bounds, context: context)
      }
    }

    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      updateProgress()
    }

    private func updateProgress() {
      if unsafe window != nil && rendered?.notice == .loadingSessions {
        progress?.startAnimation(nil)
      } else {
        progress?.stopAnimation(nil)
      }
    }
  }
#endif
