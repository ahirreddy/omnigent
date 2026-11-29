import SwiftUI

extension View {
  /// Adds a context menu over the cited glyphs while the underlying text retains clicks and selection.
  @ViewBuilder func fileCitationMenu(_ spans: [LinkGeometry.FileCitation]) -> some View {
    if spans.isEmpty { self } else { modifier(CitationTextMenu(spans: spans)) }
  }
}

private struct CitationTextMenu: ViewModifier {
  let spans: [LinkGeometry.FileCitation]
  @Environment(\.copyFileCitation) private var copy
  @State private var geometry = LinkTextLayouts()

  func body(content: Content) -> some View {
    content.overlayPreferenceValue(Text.LayoutKey.self) { anchored in
      geometry.keep(anchored)
      return CitationTextSurface(spans: spans, geometry: geometry, copy: copy)
    }
  }
}

extension LinkTextLayouts {
  fileprivate func path(at point: CGPoint, spans: [LinkGeometry.FileCitation]) -> String? {
    spans.first { citation in
      layouts.contains { layout in
        LinkGeometry.rects(of: [citation.span], in: layout).contains { $0.contains(point) }
      }
    }?.path
  }
}

private struct CitationTextSurface {
  let spans: [LinkGeometry.FileCitation]
  let geometry: LinkTextLayouts
  let copy: @MainActor (String) -> Void

  func action(at point: CGPoint) -> (@MainActor () -> Void)? {
    guard let path = geometry.path(at: point, spans: spans) else { return nil }
    return { copy(path) }
  }
}

#if os(macOS)
  import AppKit
  extension CitationTextSurface: NSViewRepresentable {
    func makeNSView(context: Context) -> Surface { Surface() }
    func updateNSView(_ view: Surface, context: Context) { view.source = self }

    final class Surface: NSView {
      fileprivate var source: CitationTextSurface?
      override var isFlipped: Bool { true }

      override func hitTest(_ point: NSPoint) -> NSView? {
        guard let event = NSApp.currentEvent,
          event.type == .rightMouseDown || event.type == .rightMouseUp
            || (event.type == .leftMouseDown && event.modifierFlags.contains(.control)),
          source?.action(at: convert(event.locationInWindow, from: nil)) != nil
        else { return nil }
        return self
      }

      override func menu(for event: NSEvent) -> NSMenu? {
        source?.action(at: convert(event.locationInWindow, from: nil)).map(FileCitationMenu.menu)
      }
    }
  }
#else
  import UIKit
  extension CitationTextSurface: UIViewRepresentable {
    func makeUIView(context: Context) -> Surface { Surface() }
    func updateUIView(_ view: Surface, context: Context) { view.source = self }
    static func dismantleUIView(_ view: Surface, coordinator: ()) { view.detach() }

    /// One context interaction per window; the text itself still owns every normal touch.
    final class Surface: UIView {
      fileprivate var source: CitationTextSurface?
      private var registry: Registry?

      override func didMoveToWindow() {
        super.didMoveToWindow()
        isUserInteractionEnabled = false
        detach()
        guard let window else { return }
        let existing = window.interactions.compactMap {
          ($0 as? UIContextMenuInteraction)?.delegate as? Registry
        }.first
        let registry = existing ?? Registry()
        if existing == nil { window.addInteraction(registry.interaction) }
        registry.surfaces.add(self)
        self.registry = registry
      }

      func detach() {
        if let registry {
          registry.surfaces.remove(self)
          if registry.surfaces.allObjects.isEmpty {
            registry.interaction.view?.removeInteraction(registry.interaction)
          }
        }
        registry = nil
      }
    }

    private final class Registry: NSObject, UIContextMenuInteractionDelegate {
      let surfaces = NSHashTable<Surface>.weakObjects()
      lazy var interaction = UIContextMenuInteraction(delegate: self)

      func contextMenuInteraction(
        _ interaction: UIContextMenuInteraction,
        configurationForMenuAtLocation point: CGPoint
      ) -> UIContextMenuConfiguration? {
        guard let window = interaction.view, let hit = window.hitTest(point, with: nil) else {
          return nil
        }
        for surface in surfaces.allObjects where surface.window === window {
          let local = surface.convert(point, from: window)
          guard surface.bounds.contains(local), let owner = surface.superview,
            surface.isDescendant(of: hit) || hit.isDescendant(of: owner),
            let copy = surface.source?.action(at: local)
          else { continue }
          var ancestor: UIView? = surface
          while let view = ancestor, !view.isHidden, view.alpha > 0,
            !view.clipsToBounds || view.bounds.contains(view.convert(point, from: window))
          {
            if view === window { break }
            ancestor = view.superview
          }
          guard ancestor === window else { continue }
          return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { _ in
            UIMenu(children: [FileCitationMenu.action(copy)])
          }
        }
        return nil
      }
    }
  }
#endif
