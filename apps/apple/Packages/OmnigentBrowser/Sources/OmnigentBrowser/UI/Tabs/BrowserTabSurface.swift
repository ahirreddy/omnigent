import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

/// The omnibox's suggestions float over all rows below the toolbar.
final class BrowserTabSurface: NativeLayoutView {
  #if os(macOS)
    var shortcut: ((String, BrowserModifiers) -> Bool)?
    private let toolbar: BrowserTabToolbar
    private let progress = NSProgressIndicator()
    private let loading = NativeObservation()
  #else
    private let toolbar: BrowserTouchTopBar
    private let bottom: BrowserTouchBottomBar
  #endif
  private let bookmarks: BrowserBookmarksBar
  private let divider = BrowserPlatformView()
  private let agent: BrowserAgentStrip
  private let find: BrowserFindBar
  private let page: BrowserPageArea
  private let engine = NativeObservation()
  private let chrome = NativeObservation()

  init(
    model: BrowserTabModel, environment: BrowserEnvironment,
    showSessions: (@MainActor () -> Void)?, tabsButton: BrowserPlatformView?,
    sheet: @escaping (BrowserTabSheet) -> Void, open: @escaping (URL, Bool) -> Void
  ) {
    #if os(macOS)
      toolbar = BrowserTabToolbar(model: model, environment: environment, sheet: sheet)
    #else
      toolbar = BrowserTouchTopBar(
        model: model, environment: environment,
        showSessions: showSessions, tabsButton: tabsButton, sheet: sheet)
      bottom = BrowserTouchBottomBar(model: model, environment: environment, sheet: sheet)
    #endif
    let store = environment.bookmarks(for: model.profileID)
    bookmarks = BrowserBookmarksBar(store: store, open: open, report: { model.lastError = $0 })
    agent = BrowserAgentStrip(model: model)
    find = BrowserFindBar(model: model)
    page = BrowserPageArea(model: model)
    super.init(frame: .zero)
    identify("browser.tab")
    configure(model)
    chrome.observe { [weak self] in
      guard let self else { return }
      bookmarks.isHidden =
        !environment.settings.showsBookmarksBar || (store.bar.children ?? []).isEmpty
      find.isHidden = !model.find.isVisible
      requestLayout()
    }
    attachmentDidChange = { [weak self] mounted in
      guard let self else { return }
      if mounted {
        engine.bind {
          environment.preferences.engine
        } update: { _ in
          model.activate()
        }
      } else {
        engine.cancel()
      }
    }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  private func configure(_ model: BrowserTabModel) {
    for child in [toolbar, bookmarks, divider, agent, find, page] as [BrowserPlatformView] {
      addSubview(child)
    }
    #if os(macOS)
      divider.wantsLayer = true
      divider.layer?.backgroundColor = NSColor.separatorColor.cgColor
      progress.style = .bar
      progress.isIndeterminate = false
      progress.maxValue = 1
      progress.browserID("browser.progress")
      addSubview(progress)
      loading.observe { [weak self] in
        guard let self else { return }
        progress.isHidden = !model.isLoading
        progress.doubleValue = model.isLoading ? max(0.05, model.estimatedProgress) : 0
      }
    #else
      divider.backgroundColor = .separator
      backgroundColor = .systemBackground
      addSubview(bottom)
      let traits = [UITraitHorizontalSizeClass.self]
      registerForTraitChanges(traits) { (surface: Self, _: UITraitCollection) in
        surface.requestLayout()
        surface.toolbar.requestLayout()
      }
    #endif
    toolbar.omnibox.installSuggestions(in: self)
  }

  func setCommandsActive(_ active: Bool) {
    toolbar.omnibox.commandsActive = active
    find.commandsActive = active
  }

  #if os(macOS)
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
      if let shortcut, let key = event.charactersIgnoringModifiers?.lowercased() {
        let modifiers = event.modifierFlags.intersection([.command, .option, .control, .shift])
        if key == "+" && modifiers == [.command, .shift] { return shortcut("+", .command) }
        if shortcut(key, modifiers) { return true }
      }
      return super.performKeyEquivalent(with: event)
    }

    override func viewDidChangeEffectiveAppearance() {
      super.viewDidChangeEffectiveAppearance()
      divider.layer?.backgroundColor = NSColor.separatorColor.cgColor
    }
  #endif

  override func arrange(in rect: CGRect) {
    #if os(macOS)
      let body = rect
      let findHeight: CGFloat = 38
    #else
      var body = rect.inset(by: safeAreaInsets)
      let keyboard = keyboardLayoutGuide.layoutFrame
      if keyboard.height > 0 {
        body.size.height = max(0, min(body.height, keyboard.minY - body.minY))
      }
      bottom.isHidden = traitCollection.horizontalSizeClass != .compact
      if !bottom.isHidden {
        let width = min(370, max(0, body.width - 24))
        bottom.place(
          in: CGRect(x: body.midX - width / 2, y: body.maxY - 54, width: width, height: 50))
        body.size.height = max(0, body.height - 60)
      }
      let findHeight: CGFloat = 54
    #endif
    var offset = body.minY
    func row(_ child: BrowserPlatformView, _ height: CGFloat) {
      child.place(in: CGRect(x: body.minX, y: offset, width: body.width, height: height))
      offset += height
    }
    #if os(macOS)
      row(toolbar, 40)
      row(progress, 2)
    #else
      row(toolbar, 56)
    #endif
    if !bookmarks.isHidden {
      row(bookmarks, bookmarks.contentSizeThatFits(width: body.width).height)
    }
    row(divider, 1)
    row(agent, agent.contentSizeThatFits(width: body.width).height)
    if !find.isHidden { row(find, findHeight) }
    row(page, max(0, body.maxY - offset))
    toolbar.omnibox.positionSuggestions()
  }
}

/// Only the error banner changes when a command fails. The engine and overlays stay mounted.
private final class BrowserPageArea: NativeLayoutView {
  private let page: BrowserPageView
  private let design: BrowserDesignOverlay
  private let border = BrowserAgentActivityBorder(frame: .zero)
  private var banner: BrowserBanner?
  private let errors = NativeObservation()
  private let activity = NativeObservation()

  init(model: BrowserTabModel) {
    page = BrowserPageView(controller: model.controller)
    design = BrowserDesignOverlay(model: model)
    super.init(frame: .zero)
    for view in [page, design, border] as [BrowserPlatformView] { addSubview(view) }
    activity.bind {
      model.agentControl
    } update: { [weak self] in
      self?.border.isHidden = $0 != .active
    }
    errors.bind {
      model.lastError
    } update: { [weak self] error in
      guard let self else { return }
      banner?.removeFromSuperview()
      banner = error.map { BrowserBanner(error: $0, dismiss: model.dismissError) }
      if let banner { addSubview(banner) }
      requestLayout()
    }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  override func arrange(in rect: CGRect) {
    page.place(in: rect)
    design.place(in: rect)
    border.place(in: rect)
    if let banner {
      let size = banner.contentSizeThatFits(width: max(0, rect.width - 32))
      banner.place(
        in: CGRect(
          x: floor(rect.midX - size.width / 2), y: max(0, rect.maxY - 16 - size.height),
          width: size.width, height: size.height))
    }
  }
}
