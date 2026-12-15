#if os(macOS)
  import AppKit
  import OmnigentPlatform

  /// Project list notices and the selected draft within a folder.
  final class MacSidebarNoticeCell: NSTableCellView {
    enum Notice: Equatable {
      case noProjects, noSessions, loadingSessions
      case composing(String, SidebarBoxPart)
    }

    private struct Appearance: Equatable {
      let notice: Notice
      let fontSize: CGFloat
      let bold: Bool
      let direction: InterfaceDirection
    }

    private let label = NSTextField(labelWithString: "")
    private var draft: NSImageView?
    private var highlight: MacSidebarRowHighlight?
    override var isFlipped: Bool { true }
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

    func show(_ notice: Notice, environment: NativeViewContext, fontSize: CGFloat) {
      let next = Appearance(
        notice: notice, fontSize: fontSize, bold: environment.legibilityWeight == .bold,
        direction: environment.layoutDirection)
      if case .composing = notice {
        let paint = MacSidebarRowHighlight(selected: true, hovered: false, in: environment)
        if highlight != paint {
          highlight = paint
          needsDisplay = true
        }
      } else {
        highlight = nil
      }
      guard rendered != next else { return }
      rendered = next
      draft?.isHidden = true
      label.setAccessibilityIdentifier(nil)
      label.setAccessibilitySelected(false)
      label.textColor = .secondaryLabelColor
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
        let font = NSFont.systemFont(ofSize: fontSize, weight: next.bold ? .semibold : .regular)
        if case .composing(let project, _) = notice {
          showDraft(project, font: font)
        } else {
          label.stringValue =
            notice == .noProjects
            ? String(localized: "No projects") : String(localized: "No sessions")
          label.font = font
        }
        label.alignment = next.direction == .rightToLeft ? .right : .left
        setAccessibilityChildren([label])
      }
      updateProgress()
      invalidateIntrinsicContentSize()
      needsLayout = true
      needsDisplay = true
    }

    private func showDraft(_ project: String, font: NSFont) {
      if draft == nil {
        let icon = NSImageView()
        icon.setAccessibilityElement(false)
        icon.image = NSImage(systemSymbolName: "plus.bubble", accessibilityDescription: nil)
        icon.contentTintColor = .labelColor
        addSubview(icon)
        draft = icon
      }
      draft?.isHidden = false
      label.font = NSFontManager.shared.convert(font, toHaveTrait: .italicFontMask)
      label.textColor = .labelColor
      label.stringValue = String(localized: "New session")
      label.setAccessibilityIdentifier("sidebar-project-new-session-\(project)")
      label.setAccessibilitySelected(true)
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
      var leading =
        rendered.notice == .noProjects ? trailing : trailing + SessionFamilyMetrics.folderNoteIndent
      if let draft, !draft.isHidden {
        let size = SessionFamilyMetrics.markWidth
        draft.frame = CGRect(
          x: rtl ? bounds.width - leading - size : leading, y: bounds.midY - size / 2,
          width: size, height: size)
        leading += size + Theme.Spacing.small
      }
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
        if case .composing(_, let box) = rendered.notice {
          box.draw(in: bounds, context: context)
          highlight?.draw(in: bounds, box: box, indent: 0)
        } else {
          SidebarBoxPart.bottom.draw(in: bounds, context: context)
        }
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
