#if os(macOS)
  import AppKit
  import OmnigentPlatform

  final class MacSidebarNavigationCell: NSTableCellView {
    struct Fonts: Equatable {
      var body = NSFont.preferredFont(forTextStyle: .body).pointSize
      var badge = NSFont.preferredFont(forTextStyle: .caption1).pointSize
    }

    private let observation = SidebarCellObservation()
    let button = MacSidebarNavigationButton()
    private var source: SidebarNavigationSource?

    override init(frame: NSRect) {
      super.init(frame: frame)
      button.translatesAutoresizingMaskIntoConstraints = false
      addSubview(button)
      NSLayoutConstraint.activate([
        button.leadingAnchor.constraint(equalTo: leadingAnchor),
        button.trailingAnchor.constraint(equalTo: trailingAnchor),
        button.topAnchor.constraint(equalTo: topAnchor),
        button.bottomAnchor.constraint(equalTo: bottomAnchor),
      ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func show(
      _ source: SidebarNavigationSource, environment: NativeViewContext, fonts: Fonts,
      select: @escaping @MainActor () -> Void
    ) {
      let reused = self.source?.item != source.item
      self.source = source
      button.show(source, environment: environment, fonts: fonts, press: source.toggle ?? select)
      if reused || source.liveBadge == nil { button.showBadge(source.snapshotBadge) }
      if let liveBadge = source.liveBadge {
        observation.observe(liveBadge) { [weak button] value in button?.showBadge(value) }
      } else {
        observation.cancel()
      }
    }

    override func viewWillDraw() {
      observation.startIfNeeded()
      super.viewWillDraw()
    }

    override func prepareForReuse() {
      super.prepareForReuse()
      observation.cancel()
      source = nil
    }

    // Destination clicks belong to the table, including its first-responder and bulk selection.
    override func hitTest(_ point: NSPoint) -> NSView? {
      guard source?.toggle != nil else { return nil }
      return super.hitTest(point) == nil ? nil : button
    }
  }
#endif
