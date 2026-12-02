#if os(macOS)
  import AppKit
  import SwiftUI

  /// Keeps the decoded favicon when a tab changes its status, focus, or hover state.
  final class MacTabFaceIcon: NSView {
    private let symbol = NSImageView()
    private struct Marks {
      let pinned = NSView()
      let profile = NSView()
      let agent = NSImageView()

      init(in icon: NSView) {
        for child in [pinned, agent, profile] {
          icon.addSubview(child)
          child.setAccessibilityElement(false)
          child.wantsLayer = true
        }
        pinned.layer?.cornerRadius = 3
        profile.layer?.cornerRadius = 3
        profile.layer?.borderWidth = 1
        agent.layer?.cornerRadius = 5.5
        agent.layer?.borderWidth = 0.5
      }
    }

    private var marks: Marks?
    private var data: Data?
    private var favicon: NSImage?
    private var lastKind: TabKind?
    private var lastControl: TabAgentControl?

    override init(frame: NSRect) {
      super.init(frame: frame)
      clipsToBounds = false
      symbol.imageScaling = .scaleProportionallyUpOrDown
      addSubview(symbol)
      symbol.setAccessibilityElement(false)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func show(_ tab: TabItemState, selected: Bool, environment: EnvironmentValues) {
      let newIcon = data != tab.favicon
      if newIcon {
        data = tab.favicon
        favicon = data.flatMap(NSImage.init(data:))
      }
      if newIcon || lastKind != tab.kind {
        symbol.image =
          favicon ?? MacTabFaceView.symbol(tab.kind.systemImage, size: 12, weight: .medium)
        lastKind = tab.kind
      }
      symbol.contentTintColor =
        favicon == nil ? (selected ? .labelColor : .secondaryLabelColor) : nil
      let dot = tab.isPinned ? tab.status.pinnedDotColor : nil
      if marks == nil, dot != nil || tab.profileColor != nil || tab.agentControl != nil {
        marks = Marks(in: self)
        needsLayout = true
      }
      guard let marks else { return }
      let surface = ThemeColor.surface.resolve(in: environment).resolve(in: environment).cgColor
      marks.pinned.isHidden = dot == nil
      marks.pinned.layer?.backgroundColor =
        dot?.resolve(in: environment).resolve(in: environment).cgColor
      marks.profile.isHidden = tab.profileColor == nil
      marks.profile.layer?.backgroundColor = tab.profileColor?.resolve(in: environment).cgColor
      marks.profile.layer?.borderColor = surface
      marks.agent.isHidden = tab.agentControl == nil
      if let control = tab.agentControl {
        if control != lastControl {
          marks.agent.image = MacTabFaceView.symbol(control.badgeSymbol, size: 7, weight: .bold)
        }
        marks.agent.contentTintColor = control == .active ? .white : .secondaryLabelColor
        marks.agent.layer?.backgroundColor =
          control == .active
          ? Color.accentColor.resolve(in: environment).cgColor : surface
        marks.agent.layer?.borderColor = NSColor.separatorColor.cgColor
      }
      lastControl = tab.agentControl
    }

    override func layout() {
      super.layout()
      symbol.frame = bounds
      guard let marks else { return }
      let rtl = userInterfaceLayoutDirection == .rightToLeft
      marks.pinned.frame = NSRect(
        x: rtl ? -3 : bounds.maxX - 3, y: bounds.maxY - 4, width: 6, height: 6)
      marks.profile.frame = NSRect(x: rtl ? -3 : bounds.maxX - 3, y: -2, width: 6, height: 6)
      marks.agent.frame = NSRect(
        x: rtl ? bounds.maxX - 7 : -4, y: bounds.maxY - 8, width: 11, height: 11)
    }
  }
#endif
