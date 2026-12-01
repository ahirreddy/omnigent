#if os(iOS)
  import SwiftUI
  import UIKit

  /// Measures the hosted details of an open disclosure. Closed rows keep no content view.
  @MainActor
  final class TranscriptCollectionDisclosureContent {
    private var view: (any UIView & UIContentView)?
    private var revision = 0
    private(set) var height: CGFloat = 0

    func show<Content: View>(
      _ content: Content, in parent: UIView, width: CGFloat, resized: @escaping () -> Void
    ) {
      revision += 1
      let revision = self.revision
      let configuration = UIHostingConfiguration {
        content.onGeometryChange(for: CGFloat.self) {
          $0.size.height
        } action: { [weak self] value in
          guard let self, self.revision == revision, value.isFinite else { return }
          let measured = ceil(value)
          if measured != self.height {
            self.height = measured
            resized()
          }
        }
        .frame(maxHeight: .infinity, alignment: .top)
      }
      .margins(.all, 0).minSize(width: 0, height: 0)
      let host: any UIView & UIContentView
      if let view {
        host = view
        host.configuration = configuration
      } else {
        host = configuration.makeContentView()
        view = host
        host.backgroundColor = .clear
        parent.addSubview(host)
      }
      height = ceil(
        host.systemLayoutSizeFitting(
          CGSize(width: width, height: 0),
          withHorizontalFittingPriority: .required, verticalFittingPriority: .fittingSizeLevel
        ).height)
    }

    func place(at origin: CGPoint, width: CGFloat) {
      view?.frame = CGRect(origin: origin, size: CGSize(width: width, height: height))
    }

    func close() {
      revision += 1
      view?.removeFromSuperview()
      view = nil
      height = 0
    }
  }
#endif
