import OmnigentPlatform
import Testing

@testable import OmnigentUIComponents
@testable import OmnigentUITestSupport

#if os(macOS)
  import AppKit
  import OmnigentViewTesting
#else
  import UIKit
#endif

/// Text on the composer's tinted glass, over the bare canvas and over dense transcript text, for
/// every palette, light and dark, standard and Increase Contrast.
@Suite("Glass contrast")
struct GlassContrastTests {
  typealias Variant = ThemeContrastTests.Variant

  @Test("primary and muted text read on glass")
  func text() {
    for variant in ThemeContrastTests.variants {
      let primary: SRGB = variant.scheme == .dark ? .white : .black
      let muted = variant.resolve(.mutedText)
      for background in ThemeContrast.glass(variant.key) {
        // A mid-tone Custom canvas can't reach the minimum with any text.
        let strongest = SRGB.contrast(primary, background)
        let minimum = min(variant.textMinimum, strongest - 0.01)
        #expect(SRGB.contrast(primary, background) >= minimum, "\(variant) primary")
        let ratio = SRGB.contrast(muted, background)
        #expect(ratio >= minimum, "\(variant) muted on \(background): \(ratio)")
      }
    }
  }

  @Test("Live controls use system glass until transparency is reduced")
  @MainActor
  func nativeMaterial() throws {
    var context = NativeViewContext()
    let surface = ThemeBackdrop(.glass(), in: context, radius: 16)
    #if os(macOS)
      let effect = try #require(surface.subviews.first as? NSGlassEffectView)
      #expect(effect.tintColor == nil)
    #else
      let view = try #require(surface.subviews.first as? UIVisualEffectView)
      let effect = try #require(view.effect as? UIGlassEffect)
      #expect(effect.tintColor == nil)
    #endif
    context.accessibilityReduceTransparency = true
    surface.configure(.glass(), in: context, radius: 16)
    #expect(surface.subviews.isEmpty)
  }

  @Test("Increase Contrast tints the glass nearly opaque")
  func increasedTint() {
    #expect(GlassStyle.tintOpacity(increased: true) >= 0.8)
    #expect(GlassStyle.tintOpacity(increased: false) < GlassStyle.tintOpacity(increased: true))
  }
}

#if os(macOS)
  /// Glass under Reduce Transparency: the theme's opaque surface, whatever is beneath.
  @Suite("Glass surface")
  struct GlassSurfaceRenderTests {
    @Test("Reduce Transparency draws the opaque theme surface over dark content")
    func reduceTransparencyIsSolid() throws {
      for scheme in [InterfaceScheme.light, .dark] {
        var environment = NativeViewContext()
        environment.colorScheme = scheme
        let surface = ThemeColor.surface.resolve(in: environment).components
        let rendered = try RenderSupport.render(
          width: 160, height: 100, scheme: scheme, layout: .regular
        ) { context in
          let solid = context.setting(\.accessibilityReduceTransparency, true)
          let card = ThemeBackdrop(.glass(), in: solid, radius: 12)
          let page = NativeStack(insets: ContentInsets(20))
          page.wantsLayer = true
          page.layer?.backgroundColor = NSColor.black.cgColor
          page.append(card, share: 1)
          return page
        }
        try RenderSupport.write(rendered, name: "glass-reduce-transparency-\(scheme)")
        let center = rendered.image.colorAt(
          x: rendered.image.pixelsWide / 2, y: rendered.image.pixelsHigh / 2)?
          .usingColorSpace(.sRGB)
        let pixel = try #require(center)
        // Within display-conversion rounding of the surface; black would show through glass.
        #expect(abs(pixel.redComponent - CGFloat(surface.red)) < 0.05, "\(scheme)")
        #expect(abs(pixel.greenComponent - CGFloat(surface.green)) < 0.05, "\(scheme)")
        #expect(abs(pixel.blueComponent - CGFloat(surface.blue)) < 0.05, "\(scheme)")
      }
    }

    /// The ways a surface draws its outline over its content.
    enum Outline: String, CaseIterable {
      case flattened, reduceTransparency, increaseContrast
    }

    @Test(
      "The outline over a surface takes no clicks: a button under it answers on its edge",
      arguments: Outline.allCases)
    @MainActor
    func outlineTakesNoClicks(outline: Outline) throws {
      var clicks = 0
      var context = NativeViewContext()
      context.flattensGlass = outline == .flattened
      context.accessibilityReduceTransparency = outline == .reduceTransparency
      context.colorSchemeContrast = outline == .increaseContrast ? .increased : .standard
      let button = ContentAction("Select", in: context) { clicks += 1 }
      let layer = NativeLayoutView(frame: .zero)
      layer.addSubview(button)
      layer.addSubview(ThemeBackdrop(.glass(interactive: true), in: context, radius: 8))
      let page = NativeStack(insets: ContentInsets(20))
      page.append(layer, share: 1)
      let screen = OffscreenWindow(page, width: 160, height: 80)
      defer { screen.close() }
      let frame = try #require(screen.controlFrames.first)
      // Points on the outline's stroke, along the top and the leading side.
      let edges = [
        CGPoint(x: frame.midX, y: frame.minY + 0.25), CGPoint(x: frame.minX + 0.25, y: frame.midY),
      ]
      for point in edges { try screen.click(point) }
      #expect(clicks == edges.count, "\(outline): \(clicks) of \(edges.count) clicks landed")
    }
  }
#endif
