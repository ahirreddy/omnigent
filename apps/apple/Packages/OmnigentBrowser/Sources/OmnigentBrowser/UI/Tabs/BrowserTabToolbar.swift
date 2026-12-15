#if os(macOS)
  import AppKit
  import OmnigentPlatform

  /// The browser toolbar keeps navigation, the field and the tab menu mounted through navigation.
  final class BrowserTabToolbar: NativeLayoutView {
    let omnibox: BrowserOmniboxField
    private let history: [BrowserNavigationButton]
    private let design: BrowserDesignToolButtons
    private let extensions: BrowserExtensionButtons
    private let mute = BrowserButton("", identifier: "browser.mute", style: .plain)
    private let zoom = BrowserButton("", identifier: "browser.zoom", style: .plain)
    private let downloads: BrowserDownloadsButton
    private let profiles: BrowserProfileMenu
    private let pageMenu: BrowserPageMenu
    private let observation = NativeObservation()

    init(
      model: BrowserTabModel, environment: BrowserEnvironment,
      sheet: @escaping (BrowserTabSheet) -> Void
    ) {
      history = [.back, .forward, .reload].map { BrowserNavigationButton(model: model, action: $0) }
      omnibox = BrowserOmniboxField(model: model, environment: environment)
      design = BrowserDesignToolButtons(tools: model.designTools)
      extensions = BrowserExtensionButtons(model: model, environment: environment)
      downloads = BrowserDownloadsButton(
        presenter: environment.presenter, profileIdentifier: model.browserProfile.identifier)
      profiles = BrowserProfileMenu(model: model, environment: environment, sheet: sheet)
      pageMenu = BrowserPageMenu(model: model, environment: environment, sheet: sheet)
      super.init(frame: .zero)
      zoom.toolTip = "Reset zoom"
      zoom.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
      zoom.pressed = model.resetZoom
      mute.pressed = model.toggleMute
      for button in history { addSubview(button) }
      for child in [omnibox, design, extensions, mute, zoom, downloads, profiles, pageMenu]
        as [NSView]
      {
        addSubview(child)
      }
      observation.observe { [weak self] in
        guard let self else { return }
        design.isHidden = !model.offersDesignTools
        mute.isHidden = !model.isAudible && !model.isMuted
        mute.setLabel(
          model.isMuted ? "Unmute Tab" : "Mute Tab",
          icon: model.isMuted ? "speaker.slash.fill" : "speaker.wave.2.fill")
        let factor = model.zoomFactor
        zoom.isHidden = !factor.isFinite || abs(factor - 1) <= 0.001
        if !zoom.isHidden {
          zoom.setLabel(factor.formatted(.percent.precision(.fractionLength(0))))
        }
        requestLayout()
      }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override func arrange(in rect: CGRect) {
      let width = max(0, rect.width - 16)
      let button = min(28, max(14, floor(width / 16)))
      let profile = min(profiles.intrinsicContentSize.width, max(22, width * 0.15))
      var trailing: [(NSView, CGFloat)] = []
      if !design.isHidden { trailing.append((design, button * 2)) }
      if !extensions.isHidden {
        trailing.append((extensions, extensions.intrinsicContentSize.width))
      }
      if !mute.isHidden { trailing.append((mute, button)) }
      if !zoom.isHidden { trailing.append((zoom, max(36, ceil(zoom.intrinsicContentSize.width)))) }
      trailing += [(downloads, button), (profiles, profile), (pageMenu, button)]
      var left: CGFloat = 8
      let rtl = isLayoutRightToLeft
      func position(_ view: NSView, _ span: CGFloat) {
        view.place(
          in: CGRect(x: rtl ? rect.width - left - span : left, y: 5, width: span, height: 30))
        left += span
      }
      for view in history { position(view, button) }
      let reserved = trailing.reduce(0) { $0 + $1.1 }
      position(omnibox, max(0, width - button * 3 - reserved))
      for (item, span) in trailing { position(item, span) }
      omnibox.positionSuggestions()
    }
  }
#endif
