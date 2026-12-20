#if os(iOS)
  import OmnigentPlatform
  import UIKit

  /// A single glass row on the cover and in portrait, with a trailing rail on the open display.
  final class PhoneWorkspaceHeader: NativeLayoutView {
    private let surface = ThemeBackdrop(.glass(), in: .init(), radius: 21)
    private let controlsViewport = UIScrollView()
    private let toggleButton = ContentAction(
      "Open sidebar", symbol: "sidebar.leading", iconOnly: true, in: .init()
    ) {}
    private let projectButton = ContentAction(
      "Projects", symbol: "folder", iconOnly: true, in: .init()
    ) {}
    private let add = ContentAction("New Tab", symbol: "plus", iconOnly: true, in: .init()) {}
    private let titleLabel = UILabel()
    private let strip = NativeSlot(frame: .zero)
    private let controls = NativeSlot(frame: .zero)
    private let conversation = NativeSlot(frame: .zero)
    private let inspector = NativeSlot(frame: .zero)
    private let harness = NativeSlot(frame: .zero)
    private var hadTabs = false
    private var vertical = false
    private var rtl = false
    var toggle: (() -> Void)?
    var projects: (() -> Void)?

    override init(frame: CGRect) {
      super.init(frame: frame)
      toggleButton.identify("phone-sidebar-toggle")
      projectButton.identify("phone-folded-projects")
      add.identify("phone-new-tab")
      toggleButton.invoke = { [weak self] in self?.toggle?() }
      projectButton.invoke = { [weak self] in self?.projects?() }
      titleLabel.textAlignment = .center
      titleLabel.lineBreakMode = .byTruncatingTail
      for button in [toggleButton, projectButton, add] {
        button.tintColor = .label
        button.configuration?.preferredSymbolConfigurationForImage = UIImage.SymbolConfiguration(
          pointSize: 15)
      }
      addSubview(surface)
      addSubview(controlsViewport)
      controlsViewport.contentInsetAdjustmentBehavior = .never
      controlsViewport.delaysContentTouches = false
      controlsViewport.showsVerticalScrollIndicator = false
      for child in [
        toggleButton, projectButton, titleLabel, strip, add, controls, conversation,
        inspector, harness,
      ] {
        controlsViewport.addSubview(child)
      }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    func sidebarShown(_ shown: Bool) {
      toggleButton.accessibilityLabel = shown ? "Close sidebar" : "Open sidebar"
    }

    func title(_ title: String, subtitle: String) {
      titleLabel.text = title
      titleLabel.accessibilityValue = subtitle
    }

    func configure(
      _ tabs: TabStripContent?, session: ConversationToolbarItems?,
      showProjects: Bool, in context: NativeViewContext
    ) {
      vertical = context.usesVerticalSessionToolbar
      rtl = context.isRightToLeft
      surface.configure(.glass(), in: context, radius: 21)
      titleLabel.font = context.font(.subheadline, weight: .semibold)
      titleLabel.isHidden = vertical || context.tabsInTitlebar
      projectButton.isHidden = !showProjects
      strip.showStrip(context.tabsInTitlebar ? tabs : nil, in: context)
      strip.isHidden = strip.content == nil
      add.isHidden = tabs == nil || (!vertical && !context.usesPhoneTabMenu)
      add.invoke = { tabs?.actions.newTab() }
      if let tabs {
        let buttons: TabStripControls
        if context.usesPhoneTabMenu {
          buttons = TabStripControls(menuFor: tabs, session: session)
        } else if !context.tabsInTitlebar {
          buttons = TabStripControls(switcherFor: tabs)
        } else {
          buttons = TabStripControls(state: tabs.state, actions: tabs.actions)
        }
        if let content = controls.content, hadTabs {
          buttons.update(content, in: context)
        } else {
          controls.content = buttons.makeView(in: context)
        }
      } else {
        controls.content = context.sessionlessNewTab?(context)
      }
      hadTabs = tabs != nil
      controls.isHidden = controls.content == nil
      conversation.showConversation(context.usesPhoneTabMenu ? nil : session, in: context)
      conversation.isHidden = conversation.content == nil
      if let session, vertical {
        inspector.content = PhoneInspectorToggle(isPresented: session.showsInspector).makeView(
          in: context)
        harness.content = session.harnessMenus.map {
          SessionHarnessToolbar(menus: $0, sessionID: session.state.header.id).makeView(in: context)
        }
      } else {
        inspector.content = nil
        harness.content = nil
      }
      inspector.isHidden = inspector.content == nil
      harness.isHidden = harness.content == nil
      requestLayout()
    }

    override func arrange(in rect: CGRect) {
      controlsViewport.place(in: rect)
      if vertical {
        var cursor = rect.minY + 4
        for view in [toggleButton, projectButton, controls, add, inspector, harness, conversation]
        where !view.isHidden {
          let height = view === harness ? view.contentSizeThatFits(width: rect.width).height : 44
          view.place(in: CGRect(x: rect.minX, y: cursor, width: rect.width, height: height))
          cursor += height + 3
        }
        let height = cursor + 1
        controlsViewport.contentSize = CGSize(width: rect.width, height: height)
        controlsViewport.isScrollEnabled = height > rect.height
        if !controlsViewport.isScrollEnabled { controlsViewport.contentOffset = .zero }
        surface.place(
          in: CGRect(x: rect.minX, y: 0, width: rect.width, height: min(rect.height, height)))
        return
      }
      controlsViewport.isScrollEnabled = false
      controlsViewport.contentSize = rect.size
      controlsViewport.contentOffset = .zero
      let row = rect.insetBy(dx: 5, dy: 0)
      surface.place(in: row.insetBy(dx: 0, dy: 1))
      var leading: CGFloat = 0
      var trailing = row.width
      func place(_ view: UIView, from start: CGFloat, width: CGFloat) {
        let origin = rtl ? row.maxX - start - width : row.minX + start
        view.place(in: CGRect(x: origin, y: row.minY, width: max(0, width), height: row.height))
      }
      for button in [toggleButton, projectButton] where !button.isHidden {
        place(button, from: leading, width: 44)
        leading += 44
      }
      for action in [conversation, controls, add] where !action.isHidden {
        let width = max(44, action.contentSizeThatFits(height: row.height).width)
        trailing -= width
        place(action, from: trailing, width: width)
      }
      place(strip.isHidden ? titleLabel : strip, from: leading, width: max(0, trailing - leading))
    }
  }
#endif
