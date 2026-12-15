import OmnigentPlatform
import QuartzCore

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

extension NativeView {
  var catalogLayer: CALayer {
    #if os(macOS)
      wantsLayer = true
      guard let layer else { preconditionFailure("Layer backing unavailable") }
      return layer
    #else
      return layer
    #endif
  }
}

/// The app area is independent of the display size for a split-screen device.
final class CatalogDeviceView: NativeLayoutView {
  private let screen: CatalogScreen
  private let framed: Bool
  private let application: NativeView
  private let display = CatalogDisplay(frame: .zero)
  private let surface: ThemeBackdrop

  init(screen: CatalogScreen, framed: Bool, content: NativeView, in context: NativeViewContext) {
    self.screen = screen
    self.framed = framed
    application = content
    surface = ThemeBackdrop(.canvas, in: context)
    super.init(frame: .zero)
    addSubview(display)
    display.addSubview(surface)
    display.addSubview(application)
    if framed {
      drawBezel()
      let corners = screen.cornerRadii
      let mask = CAShapeLayer()
      mask.frame = CGRect(origin: .zero, size: screen.displaySize)
      mask.path = corners.path(size: screen.displaySize)
      display.catalogLayer.mask = mask
      if screen.device.family == .split { drawSplit(in: context) }
      drawStatus()
      drawIndicators(in: context)
    }
    if let crease = screen.crease {
      let shadow = CAGradientLayer()
      shadow.frame = CGRect(x: crease.midX - 5, y: 0, width: 10, height: crease.height)
      let edge = NativeColor.clear.cgColor
      let center = (context.isDark ? NativeColor.white : .black).withAlphaComponent(0.08).cgColor
      shadow.colors = [edge, center, edge]
      shadow.startPoint = CGPoint(x: 0, y: 0.5)
      shadow.endPoint = CGPoint(x: 1, y: 0.5)
      display.catalogLayer.addSublayer(shadow)
    }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  override func arrange(in rect: CGRect) {
    let bounds = CGRect(origin: .zero, size: screen.size)
    let frame = framed ? screen.bezel.inset(rect, rtl: false) : bounds
    display.place(in: frame)
    surface.place(in: bounds)
    application.place(in: framed ? screen.safeArea.inset(bounds, rtl: false) : bounds)
  }

  private func drawBezel() {
    let side = min(screen.bezel.leading, screen.bezel.top)
    let radii = screen.cornerRadii
    let corners =
      screen.device == .iPhoneSE
      ? CatalogCorners(topLeading: 52, bottomLeading: 52, bottomTrailing: 52, topTrailing: 52)
      : CatalogCorners(
        topLeading: radii.topLeading + side, bottomLeading: radii.bottomLeading + side,
        bottomTrailing: radii.bottomTrailing + side, topTrailing: radii.topTrailing + side)
    let outline = CAShapeLayer()
    outline.frame = CGRect(origin: .zero, size: screen.framedSize)
    outline.path = corners.path(size: screen.framedSize)
    outline.fillColor = NativeColor(white: 0.09, alpha: 1).cgColor
    outline.strokeColor = NativeColor(white: 0.38, alpha: 1).cgColor
    outline.lineWidth = 2
    catalogLayer.insertSublayer(outline, at: 0)
    guard screen.device == .iPhoneSE else { return }
    let frame = CGRect(origin: .zero, size: screen.framedSize)
    let button =
      screen.isLandscape
      ? CGRect(x: frame.maxX - 74, y: frame.midY - 28, width: 56, height: 56)
      : CGRect(x: frame.midX - 28, y: frame.maxY - 74, width: 56, height: 56)
    let earpiece =
      screen.isLandscape
      ? CGRect(x: 42, y: frame.midY - 26, width: 6, height: 52)
      : CGRect(x: frame.midX - 26, y: 42, width: 52, height: 6)
    let ring = capsule(button, in: self, color: .clear)
    ring.borderWidth = 3
    ring.borderColor = NativeColor(white: 0.3, alpha: 1).cgColor
    capsule(earpiece, in: self, color: NativeColor(white: 0.2, alpha: 1))
  }

  @discardableResult
  private func capsule(_ frame: CGRect, in container: NativeView, color: NativeColor) -> CALayer {
    let shape = CALayer()
    shape.frame = frame
    shape.cornerRadius = min(frame.width, frame.height) / 2
    shape.backgroundColor = color.cgColor
    container.catalogLayer.addSublayer(shape)
    return shape
  }

  private func drawIndicators(in context: NativeViewContext) {
    let display = CGRect(origin: .zero, size: screen.displaySize)
    switch (screen.device, screen.isLandscape) {
    case (.iPhone, false):
      capsule(
        CGRect(x: display.midX - 63, y: 11, width: 126, height: 37), in: self.display, color: .black
      )
    case (.iPhone, true):
      capsule(
        CGRect(x: 11, y: display.midY - 63, width: 37, height: 126), in: self.display, color: .black
      )
    case (.duo, _) where !screen.isUnfolded:
      capsule(DuoDisplays.outerIsland, in: self.display, color: .black)
    default: break
    }
    if screen.safeArea.bottom > 0 {
      let phone = screen.device.family == .phone || screen.hingePosture == .closed
      let width = min(phone ? 139 : 300, display.width / 2)
      capsule(
        CGRect(x: display.midX - width / 2, y: display.maxY - 13, width: width, height: 5),
        in: self.display, color: context.isDark ? .white : .black)
    }
  }

  private func drawStatus() {
    let top = screen.safeArea.top
    let width = screen.displaySize.width
    let size: CGFloat = screen.device == .iPhone ? 16 : 13
    let time = contentLabel("9:41", font: .systemFont(ofSize: size, weight: .semibold))
    let wifi = contentIcon("wifi", size: size, color: .primaryText)
    let battery = contentIcon("battery.100", size: size + 3, color: .primaryText)
    let signal = contentIcon("cellularbars", size: size, color: .primaryText)
    func icons() -> NativeStack {
      NativeStack(.horizontal, spacing: 5, alignment: .center, views: [signal, wifi, battery])
    }
    let bar = NativeStack(.horizontal, spacing: 4, alignment: .center)
    switch screen.device {
    case .duo where !screen.isUnfolded:
      let column = NativeStack(spacing: 10, alignment: .center, views: [time, wifi, battery])
      addDecoration(
        column,
        at: CGRect(x: width - 84, y: DuoDisplays.outerIsland.maxY + 10, width: 84, height: 85))
      return
    case .iPhone where top > 0:
      bar.appendSpace()
      bar.append(time)
      bar.appendSpace()
      bar.append(NativeView(frame: .zero), fixed: 150)
      bar.appendSpace()
      bar.append(icons())
      bar.appendSpace()
      addDecoration(bar, at: CGRect(x: 0, y: 11, width: width, height: 37))
      return
    case .iPhoneSE where top > 0:
      bar.append(signal)
      bar.append(wifi)
      bar.appendSpace()
      bar.append(time)
      bar.appendSpace()
      bar.append(battery)
    default:
      guard top > 0 else { return }
      time.setContent("9:41  Mon Nov 2")
      bar.append(time)
      bar.appendSpace()
      bar.append(icons())
    }
    let padding = screen.device == .iPhoneSE ? 6 : max(22, screen.cornerRadii.topLeading * 0.7)
    addDecoration(bar, at: CGRect(x: padding, y: 0, width: width - 2 * padding, height: top))
  }

  private func drawSplit(in context: NativeViewContext) {
    let split = CatalogScreen.splitDivider
    let height = screen.displaySize.height
    let start = screen.size.width
    let divider = CALayer()
    divider.frame = CGRect(x: start, y: 0, width: split, height: height)
    divider.backgroundColor = NativeColor.black.cgColor
    display.catalogLayer.addSublayer(divider)
    capsule(
      CGRect(x: start + split / 2 - 2, y: height / 2 - 22, width: 4, height: 44), in: display,
      color: .gray)
    let other = NativeStack(.horizontal, spacing: 6, alignment: .center)
    other.backdrop = ThemeBackdrop(.card(tint: .surface), in: context, radius: 0)
    other.appendSpace()
    other.append(contentIcon("square.grid.2x2"))
    other.append(contentLabel("Another app", font: context.font(.callout), color: .secondaryText))
    other.appendSpace()
    addDecoration(
      other,
      at: CGRect(
        x: start + split, y: 0, width: screen.displaySize.width - start - split, height: height))
  }

  private func addDecoration(_ view: NativeView, at rect: CGRect) {
    #if os(macOS)
      view.setAccessibilityElement(false)
      view.setAccessibilityChildren([])
    #else
      view.accessibilityElementsHidden = true
      view.isUserInteractionEnabled = false
    #endif
    display.addSubview(view)
    view.place(in: rect)
  }
}

extension CatalogCorners {
  func path(size: CGSize) -> CGPath {
    let path = CGMutablePath()
    let width = size.width
    let height = size.height
    path.move(to: CGPoint(x: topLeading, y: 0))
    path.addArc(
      tangent1End: CGPoint(x: width, y: 0), tangent2End: CGPoint(x: width, y: height),
      radius: topTrailing)
    path.addArc(
      tangent1End: CGPoint(x: width, y: height), tangent2End: CGPoint(x: 0, y: height),
      radius: bottomTrailing)
    path.addArc(tangent1End: CGPoint(x: 0, y: height), tangent2End: .zero, radius: bottomLeading)
    path.addArc(tangent1End: .zero, tangent2End: CGPoint(x: width, y: 0), radius: topLeading)
    path.closeSubpath()
    return path
  }
}

extension NativeView {
  func catalogNavigationBar(_ title: String, in context: NativeViewContext) -> NativeView {
    guard context.composerLayoutStyle == .touch else { return self }
    let compact = context.layoutWidth == .compact
    func circle(_ symbol: String) -> NativeView {
      let icon = NativeStack(.horizontal, alignment: .center)
      icon.backdrop = ThemeBackdrop(.glass(interactive: false), in: context, radius: 22)
      icon.appendSpace()
      icon.append(contentIcon(symbol, size: 17, color: .primaryText))
      icon.appendSpace()
      return SizedContent(icon, width: 44, height: 44)
    }
    let bar = NativeStack(
      .horizontal, spacing: Theme.Spacing.small,
      insets: .init(horizontal: Theme.Spacing.large, vertical: 0), alignment: .center)
    bar.append(circle(compact ? "chevron.backward" : "sidebar.left"))
    bar.appendSpace()
    bar.append(contentLabel(title, font: context.font(.headline), lines: 1))
    bar.appendSpace()
    if !compact { bar.append(circle("sidebar.right")) }
    bar.append(circle("ellipsis"))
    let stack = NativeStack()
    stack.append(bar, fixed: 52)
    stack.append(self, share: 1)
    return stack
  }
}
extension PlaygroundModel {
  /// The title a navigation bar shows for the model's destination.
  var navigationTitle: String {
    switch selection {
    case .session: conversation.header.title
    case .inbox: "Inbox"
    case .canvas: "Canvas"
    case .automations: "Automations"
    case .workflows: "Workflows"
    case .usage: "Usage"
    case .extensionPage: PreviewData.extensionPage.title
    case .grid: "Grid"
    case .project: PreviewData.boardProject.name
    case .newSession, .nestedSession, nil: ""
    }
  }
}

#if os(macOS)
  private final class CatalogDisplay: NSView {
    override var isFlipped: Bool { true }
  }
#else
  private typealias CatalogDisplay = UIView
#endif
