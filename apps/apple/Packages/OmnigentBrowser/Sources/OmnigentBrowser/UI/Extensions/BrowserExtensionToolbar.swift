#if os(macOS)
  import AppKit
  import OmnigentPlatform
  import os

  /// Toolbar buttons share the same popup route as extension keyboard commands.
  final class BrowserExtensionButtons: NativeLayoutView, NSPopoverDelegate {
    private let model: BrowserTabModel
    private let environment: BrowserEnvironment
    private let installed = NativeObservation()
    private let requests = NativeObservation()
    private var buttons: [BrowserButton] = []
    private var items: [BrowserExtension] = []
    private var popover: NSPopover?
    private var presented: String?

    init(model: BrowserTabModel, environment: BrowserEnvironment) {
      self.model = model
      self.environment = environment
      super.init(frame: .zero)
      installed.bind {
        model.toolbarExtensions
      } update: { [weak self] in
        self?.render($0)
      }
      attachmentDidChange = { [weak self] mounted in self?.attach(mounted) }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    private func attach(_ mounted: Bool) {
      guard mounted else {
        requests.cancel()
        close()
        return
      }
      let current = model.extensionPopupRequest
      requests.bind { [model] in
        model.extensionPopupRequest
      } update: { [weak self] request in
        guard let request, request != current else { return }
        self?.show(request.extensionID)
      }
    }

    private func render(_ next: [BrowserExtension]) {
      close()
      for button in buttons { button.removeFromSuperview() }
      items = next
      buttons = next.map { item in
        let button = BrowserButton(
          item.manifest?.actionTitle ?? item.name, icon: "puzzlepiece.extension",
          identifier: "browser.extension.\(item.id)", style: .plain)
        if let image = BrowserExtensionIcon.image(at: item.iconURL) {
          image.size = CGSize(width: 16, height: 16)
          button.image = image
        }
        button.pressed = { [weak self] in
          guard let self else { return }
          if presented == item.id { close() } else { show(item.id) }
        }
        addSubview(button)
        return button
      }
      isHidden = items.isEmpty
      invalidateMeasurement()
    }

    private func show(_ id: String) {
      guard window != nil, presented != id, let index = items.firstIndex(where: { $0.id == id })
      else { return }
      close()
      let button = buttons[index]
      let popup = BrowserExtensionPopup(item: items[index], model: model, environment: environment)
      let popover = NSPopover()
      popover.contentViewController = popup
      popover.behavior = .transient
      popover.delegate = self
      self.popover = popover
      presented = id
      popup.close = { [weak popover] in popover?.close() }
      popover.show(relativeTo: button.bounds, of: button, preferredEdge: .maxY)
    }

    func popoverDidClose(_ notification: Notification) { close() }

    private func close() {
      guard let popover else { return }
      self.popover = nil
      presented = nil
      popover.delegate = nil
      (popover.contentViewController as? BrowserExtensionPopup)?.finish()
      popover.close()
    }

    override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
      CGSize(width: CGFloat(buttons.count) * 26, height: 30)
    }

    override func arrange(in rect: CGRect) {
      let width = rect.width / CGFloat(max(buttons.count, 1))
      for (index, button) in buttons.enumerated() {
        let position = isLayoutRightToLeft ? buttons.count - 1 - index : index
        button.frame = CGRect(x: CGFloat(position) * width, y: 4, width: width, height: 22)
      }
    }
  }

  /// The extension page lives only for the popover's lifetime.
  final class BrowserExtensionPopup: NSViewController {
    private let item: BrowserExtension
    private let model: BrowserTabModel
    private let environment: BrowserEnvironment
    private let observation = NativeObservation()
    private var tab: (any BrowserTab)?
    private var measurement: Task<Void, Never>?
    var close: (() -> Void)?

    static let minimum = CGSize(width: 25, height: 25)
    static let maximum = CGSize(width: 800, height: 600)

    init(item: BrowserExtension, model: BrowserTabModel, environment: BrowserEnvironment) {
      self.item = item
      self.model = model
      self.environment = environment
      super.init(nibName: nil, bundle: nil)
      preferredContentSize = CGSize(width: 320, height: 200)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override func loadView() {
      let panel = NativeLayoutView(frame: CGRect(origin: .zero, size: preferredContentSize))
      panel.identify("browser.extensionPopup")
      view = panel
      guard let url = item.popupURL else { return }
      do throws(BrowserError) {
        let engine = try environment.provider.engine(for: .chromium)
        let popup = try engine.makeTab(profile: model.browserProfile, initialURL: url)
        popup.delegate = environment.presenter
        tab = popup
        panel.addSubview(BrowserPageContainer(page: popup.platformView))
        observation.observe { [weak self] in
          guard let self else { return }
          if popup.state.isClosed {
            close?()
            return
          }
          if measurement == nil && !popup.state.isLoading && popup.state.url != nil {
            measurement = Task { [weak self] in await self?.fit(popup) }
          }
        }
      } catch {
        let label = BrowserLabel.browserLabel(error.localizedDescription, secondary: true, lines: 0)
        label.alignment = .center
        panel.addSubview(label)
      }
    }

    func finish() {
      observation.cancel()
      measurement?.cancel()
      measurement = nil
      if let tab, !tab.state.isClosed { tab.close() }
      tab = nil
    }

    /// A second measurement accounts for the page reflowing at its new width.
    private func fit(_ popup: any BrowserTab) async {
      for _ in 0..<2 {
        do throws(BrowserError) {
          guard !Task.isCancelled else { return }
          let value = try await popup.evaluateJavaScript(Self.measure)
          guard !Task.isCancelled, case .array(let sides) = value, sides.count == 2,
            case .number(let width) = sides[0], case .number(let height) = sides[1]
          else { return }
          guard width.isFinite, height.isFinite else { return }
          preferredContentSize = CGSize(
            width: min(max(width, Self.minimum.width), Self.maximum.width),
            height: min(max(height, Self.minimum.height), Self.maximum.height))
        } catch {
          Logger.tabs.error(
            "Sizing \(self.item.name, privacy: .public)'s popup failed: \(error.localizedDescription, privacy: .public)"
          )
          return
        }
      }
    }

    /// The content's shrink-to-fit width and its height at that width, in CSS pixels.
    static let measure = """
      (() => {
        const root = document.documentElement;
        const width = root.style.width;
        root.style.width = 'max-content';
        const size = [Math.ceil(root.getBoundingClientRect().width), Math.ceil(root.scrollHeight)];
        root.style.width = width;
        return size;
      })()
      """
  }
#endif
