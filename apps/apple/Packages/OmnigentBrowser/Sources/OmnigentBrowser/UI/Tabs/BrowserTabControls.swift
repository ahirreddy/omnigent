#if os(iOS)
  import LinkPresentation
  import OmnigentPlatform
  import UIKit

  final class BrowserTouchBottomBar: NativeLayoutView {
    private let glass: UIVisualEffectView
    private let controls: [UIView]

    init(
      model: BrowserTabModel, environment: BrowserEnvironment,
      sheet: @escaping (BrowserTabSheet) -> Void
    ) {
      let effect = UIGlassEffect(style: .regular)
      effect.isInteractive = true
      glass = UIVisualEffectView(effect: effect)
      let bookmarks = BrowserButton(
        "Bookmarks", icon: "book", identifier: "browser.bookmarks", style: .plain
      ) {
        sheet(.bookmarks)
      }
      bookmarks.configuration?.baseForegroundColor = .label
      controls = [
        BrowserNavigationButton(model: model, action: .back),
        BrowserNavigationButton(model: model, action: .forward),
        BrowserShareButton(model: model), bookmarks,
        BrowserPageMenu(model: model, environment: environment, sheet: sheet),
      ]
      super.init(frame: .zero)
      identify("browser.bottomBar")
      glass.cornerConfiguration = .capsule()
      addSubview(glass)
      for button in controls { glass.contentView.addSubview(button) }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override func arrange(in rect: CGRect) {
      glass.place(in: rect)
      let width = max(0, rect.width - 12) / CGFloat(controls.count)
      for (index, button) in controls.enumerated() {
        let position = isLayoutRightToLeft ? controls.count - index - 1 : index
        button.frame = CGRect(
          x: 6 + CGFloat(position) * width, y: 0, width: width, height: rect.height)
      }
    }
  }

  /// The system share sheet receives both the address and the page's title.
  final class BrowserShareButton: NativeLayoutView {
    private let action = BrowserButton(
      "Share", icon: "square.and.arrow.up", identifier: "browser.share", style: .plain)
    private let observation = NativeObservation()

    init(model: BrowserTabModel) {
      super.init(frame: .zero)
      action.configuration?.baseForegroundColor = .label
      addSubview(action)
      observation.bind {
        model.url
      } update: { [weak self] url in
        self?.action.isEnabled = url.map(BrowserHistoryStore.isRecordable) == true
      }
      action.pressed = { [weak self] in
        guard let self, let url = model.url, BrowserHistoryStore.isRecordable(url) else { return }
        let source = BrowserShareSource(url: url, title: model.title, preview: model.displayTitle)
        let sheet = UIActivityViewController(activityItems: [source], applicationActivities: nil)
        sheet.popoverPresentationController?.sourceView = action
        sheet.popoverPresentationController?.sourceRect = action.bounds
        BrowserSheets.presenter(of: self)?.present(sheet, animated: true)
      }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }
  }

  private final class BrowserShareSource: NSObject, UIActivityItemSource {
    let url: URL
    let title: String
    let preview: String

    init(url: URL, title: String, preview: String) {
      self.url = url
      self.title = title
      self.preview = preview
    }

    func activityViewControllerPlaceholderItem(_ activityViewController: UIActivityViewController)
      -> Any
    { url }

    func activityViewController(
      _ activityViewController: UIActivityViewController,
      itemForActivityType activityType: UIActivity.ActivityType?
    ) -> Any? { url }

    func activityViewController(
      _ activityViewController: UIActivityViewController,
      subjectForActivityType activityType: UIActivity.ActivityType?
    ) -> String { title }

    func activityViewControllerLinkMetadata(_ activityViewController: UIActivityViewController)
      -> LPLinkMetadata?
    {
      let metadata = LPLinkMetadata()
      metadata.originalURL = url
      metadata.url = url
      metadata.title = preview
      return metadata
    }
  }
#endif
