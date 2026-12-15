import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

/// The size one render of an entry takes, and whether its height follows its content. Whole
/// pages take their screen, or the whole drawn device when framed.
struct CatalogLayout: Hashable {
  let width: CGFloat
  /// `nil` grows to fit the content.
  let height: CGFloat?
  let screen: CatalogScreen
  /// A whole page on a screen, rather than a component.
  let isPage: Bool
  /// The page is drawn in its device frame.
  let isFramed: Bool

  init(canvas: CatalogCanvas, screen: CatalogScreen, framed: Bool = true) {
    self.screen = screen
    isPage = !canvas.devices.isEmpty
    isFramed = isPage && framed && screen.device != .mac
    switch canvas {
    case .column(let width):
      self.width = screen.layoutWidth == .compact ? min(width, screen.size.width) : width
      height = nil
    case .fixed(let width, let height):
      self.width = width
      self.height = height
    case .device:
      let size = isFramed ? screen.framedSize : screen.size
      width = size.width
      height = size.height
    }
  }

  /// The scale that fits `columns` renders side by side in `available`, for whole pages; 1 for
  /// renders whose height follows their content.
  func fitScale(in available: CGSize, columns: Int) -> CGFloat {
    guard let height else { return 1 }
    let count = CGFloat(max(columns, 1))
    let gutter = Theme.Spacing.extraLarge
    let byWidth = (available.width - gutter * (count + 1)) / (width * count)
    // The frame's label and padding sit above the page.
    let byHeight = (available.height - gutter * 2 - 30) / height
    return max(0.2, min(1, byWidth, byHeight))
  }
}

#if os(macOS)
  enum CatalogAppearanceName {
    static func appearance(for traits: CatalogTraits) -> NSAppearance? {
      let name: NSAppearance.Name =
        switch (traits.scheme, traits.increaseContrast) {
        case (.dark, true): .accessibilityHighContrastDarkAqua
        case (.dark, false): .darkAqua
        case (_, true): .accessibilityHighContrastAqua
        default: .aqua
        }
      return NSAppearance(named: name)
    }
  }
#endif

/// One render shared by the live catalog and export. The content is created only once.
final class CatalogCanvasView: NativeLayoutView {
  let layout: CatalogLayout
  private let root: NativeView
  private let backdrop: ThemeBackdrop?

  init(state: CatalogState, context: CatalogContext, traits: CatalogTraits, layout: CatalogLayout) {
    self.layout = layout
    var model = context.applying(traits)
    let rendered = NativeSlot()
    model.environment.presentationAnchor = rendered
    #if os(macOS)
      let appearance =
        CatalogAppearanceName.appearance(for: traits) ?? NSAppearance.currentDrawing()
      appearance.performAsCurrentDrawingAppearance { rendered.content = state.make(model) }
    #else
      let properties = UITraitCollection { config in
        config.userInterfaceStyle = traits.scheme == .dark ? .dark : .light
        config.horizontalSizeClass =
          traits.screen.horizontalSizeClass == .compact ? .compact : .regular
        config.verticalSizeClass = traits.screen.verticalSizeClass == .compact ? .compact : .regular
        config.preferredContentSizeCategory = traits.dynamicType.category
        config.accessibilityContrast = traits.increaseContrast ? .high : .normal
        config.layoutDirection = traits.rightToLeft ? .rightToLeft : .leftToRight
        config.displayScale = traits.screen.displayScale
      }
      properties.performAsCurrent { rendered.content = state.make(model) }
    #endif
    if layout.isPage {
      root = CatalogDeviceView(
        screen: layout.screen, framed: layout.isFramed, content: rendered, in: model.environment)
      backdrop = nil
    } else {
      root = rendered
      backdrop = ThemeBackdrop(.canvas, in: model.environment)
    }
    super.init(frame: .zero)
    #if os(macOS)
      self.appearance = appearance
      userInterfaceLayoutDirection = model.environment.layoutDirection
    #else
      semanticContentAttribute = traits.rightToLeft ? .forceRightToLeft : .forceLeftToRight
      overrideUserInterfaceStyle = properties.userInterfaceStyle
      traitOverrides.preferredContentSizeCategory = properties.preferredContentSizeCategory
      traitOverrides.accessibilityContrast = properties.accessibilityContrast
      traitOverrides.horizontalSizeClass = properties.horizontalSizeClass
      traitOverrides.verticalSizeClass = properties.verticalSizeClass
      traitOverrides.displayScale = properties.displayScale
    #endif
    if let backdrop { addSubview(backdrop) }
    addSubview(root)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    let height =
      layout.height ?? max(40, ceil(root.contentSizeThatFits(width: layout.width).height))
    return CGSize(width: layout.width, height: height)
  }
}

/// Changing the preview scale never changes the device layout being measured.
final class CatalogScaledCanvas: NativeLayoutView {
  private let canvas: CatalogCanvasView
  var scale: CGFloat = 1 {
    didSet { if scale != oldValue { invalidateMeasurement() } }
  }

  init(_ canvas: CatalogCanvasView) {
    self.canvas = canvas
    super.init(frame: .zero)
    addSubview(canvas)
  }
  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    let size = canvas.contentSizeThatFits()
    return CGSize(width: size.width * scale, height: size.height * scale)
  }

  override func arrange(in rect: CGRect) {
    let size = canvas.contentSizeThatFits()
    #if os(macOS)
      canvas.place(in: CGRect(x: 0, y: 0, width: size.width * scale, height: size.height * scale))
      if canvas.bounds.size != size { canvas.bounds.size = size }
    #else
      canvas.bounds = CGRect(origin: .zero, size: size)
      canvas.center = CGPoint(x: size.width * scale / 2, y: size.height * scale / 2)
      canvas.transform = CGAffineTransform(scaleX: scale, y: scale)
    #endif
  }
}
