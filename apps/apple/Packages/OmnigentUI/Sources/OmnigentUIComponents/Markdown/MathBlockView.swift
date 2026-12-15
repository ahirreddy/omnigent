import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

struct MathBlockView {
  let tex: String

  func makeView(in context: NativeViewContext) -> NativeView {
    let request = RichBlockRequest(
      kind: .math(display: true, size: context.typeRamp.body), source: tex)
    let result = RichBlockContent(frame: .zero)
    result.show(request, in: context) { typeset, failure in
      let equation = EquationView(tex: tex, image: typeset, failure: failure, context: context)
      return NativeScrollPane(content: equation, axis: .horizontal, centersShortContent: true)
    }
    return result
  }
}

/// Displays source while streaming and cancels a pending render when the row is recycled.
final class RichBlockContent: NativeSlot {
  private var pending: Task<Void, Never>?
  isolated deinit { pending?.cancel() }

  func show(
    _ request: RichBlockRequest, in context: NativeViewContext,
    onRender: @escaping @MainActor () -> Void = {},
    build: @escaping @MainActor (RenderedRichBlock?, String?) -> NativeView
  ) {
    pending?.cancel()
    if context.markdownBlockIsOpen {
      content = build(nil, nil)
    } else if let image = RichBlockRenderer.shared.cached(request) {
      content = build(image, nil)
    } else {
      content = build(nil, nil)
      pending = Task { [weak self] in
        do {
          let result = try await RichBlockRenderer.shared.render(request)
          guard let self, !Task.isCancelled else { return }
          content = build(result, nil)
          onRender()
        } catch {
          guard !Task.isCancelled else { return }
          self?.content = build(nil, error.localizedDescription)
        }
      }
    }
  }
}

private final class EquationView: NativeLayoutView {
  private let tex: String
  private let equation: NativeView
  private let size: CGSize

  init(tex: String, image: RenderedRichBlock?, failure: String?, context: NativeViewContext) {
    self.tex = tex
    if let image {
      size = image.size
      #if os(macOS)
        let pixels = NSImage(cgImage: image.image, size: image.size)
        pixels.isTemplate = true
        let view = NSImageView(image: pixels)
        view.contentTintColor = .labelColor
      #else
        let pixels = UIImage(cgImage: image.image, scale: image.scale, orientation: .up)
        let view = UIImageView(image: pixels.withRenderingMode(.alwaysTemplate))
        view.tintColor = .label
      #endif
      equation = view
    } else {
      let text = contentLabel(
        MathText.unicode(tex), font: .systemFont(ofSize: context.typeRamp.body * 1.1),
        lines: 1, selectable: true)
      size = text.contentSizeThatFits()
      equation = text
    }
    super.init(frame: .zero)
    addSubview(equation)
    #if os(macOS)
      toolTip = failure.map { tex + "\n\n" + $0 } ?? tex
      setAccessibilityElement(true)
      setAccessibilityRole(.staticText)
      setAccessibilityLabel("Math")
      setAccessibilityValue(tex)
      let actions = NSMenu()
      let copy = actions.addItem(
        withTitle: "Copy TeX", action: #selector(copyTeX), keyEquivalent: "")
      copy.target = self
      menu = actions
      equation.menu = actions
    #else
      isAccessibilityElement = true
      accessibilityLabel = "Math"
      accessibilityValue = tex
      accessibilityHint = failure
      accessibilityCustomActions = [
        UIAccessibilityCustomAction(name: "Copy TeX") { _ in
          Pasteboard.copy(tex)
          return true
        }
      ]
      addInteraction(UIContextMenuInteraction(delegate: self))
    #endif
  }

  @objc func copyTeX() { Pasteboard.copy(tex) }

  override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    CGSize(width: size.width, height: size.height + 2 * Theme.Spacing.small)
  }

  override func arrange(in rect: CGRect) {
    equation.place(in: rect.insetBy(dx: 0, dy: Theme.Spacing.small))
  }
}

#if os(iOS)
  extension EquationView: UIContextMenuInteractionDelegate {
    func contextMenuInteraction(
      _ interaction: UIContextMenuInteraction, configurationForMenuAtLocation location: CGPoint
    ) -> UIContextMenuConfiguration? {
      UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { [weak self] _ in
        UIMenu(children: [
          UIAction(title: "Copy TeX", image: UIImage(systemName: "doc.on.doc")) { _ in
            self?.copyTeX()
          }
        ])
      }
    }
  }
#endif
