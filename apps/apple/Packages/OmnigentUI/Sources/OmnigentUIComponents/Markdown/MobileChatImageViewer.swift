#if os(iOS)
  import UIKit

  /// UIKit owns the pinch, pan, and zoomed content offset of the full-resolution image.
  final class MobileChatImageViewer: UIViewController, UIScrollViewDelegate {
    private let natural: CGSize
    private let document: ChatImageExport?
    let scroll = UIScrollView()
    let imageView: UIImageView
    private var viewport: CGSize = .zero
    private var establishingViewport = false

    init(image: UIImage, natural: CGSize, title: String, document: ChatImageExport?) {
      imageView = UIImageView(image: image)
      self.natural = natural
      self.document = document
      super.init(nibName: nil, bundle: nil)
      self.title = title
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func viewDidLoad() {
      super.viewDidLoad()
      view.backgroundColor = .systemBackground
      view.accessibilityViewIsModal = true
      imageView.contentMode = .scaleAspectFit
      imageView.isAccessibilityElement = true
      imageView.accessibilityLabel = title
      imageView.accessibilityTraits = .image
      scroll.delegate = self
      scroll.minimumZoomScale = ChatImageZoom.minimum
      scroll.maximumZoomScale = ChatImageZoom.maximum
      scroll.contentInsetAdjustmentBehavior = .never
      scroll.accessibilityIdentifier = "chat-image-viewport"
      scroll.addSubview(imageView)
      view.addSubview(scroll)
      let done = UIBarButtonItem(
        systemItem: .done, primaryAction: UIAction { [weak self] _ in self?.close() })
      done.accessibilityIdentifier = "chat-image-done"
      navigationItem.rightBarButtonItem = done
      var items: [UIBarButtonItem] = []
      if document != nil {
        items.append(
          item("Save Image…", "square.and.arrow.down", "chat-image-save", #selector(save)))
        items.append(.flexibleSpace())
      }
      items.append(
        item("Zoom Out", "minus.magnifyingglass", "chat-image-zoom-out", #selector(zoomOut)))
      items.append(.flexibleSpace())
      items.append(
        item(
          "Fit to Window", "arrow.down.right.and.arrow.up.left", "chat-image-fit", #selector(fit)))
      items.append(.flexibleSpace())
      items.append(item("Zoom In", "plus.magnifyingglass", "chat-image-zoom-in", #selector(zoomIn)))
      toolbarItems = items
      navigationController?.setToolbarHidden(false, animated: false)
    }

    private func item(
      _ title: String, _ symbol: String, _ id: String, _ action: Selector
    ) -> UIBarButtonItem {
      let item = UIBarButtonItem(
        image: UIImage(systemName: symbol), style: .plain, target: self, action: action)
      item.accessibilityLabel = title
      item.accessibilityIdentifier = id
      return item
    }

    override func viewDidLayoutSubviews() {
      super.viewDidLayoutSubviews()
      let frame = view.safeAreaLayoutGuide.layoutFrame
      guard frame.width > 0, frame.height > 0 else { return }
      let size = frame.size
      guard size != viewport else {
        scroll.frame = frame
        return
      }
      let old = imageView.bounds.size
      let center = scroll.convert(
        CGPoint(x: scroll.bounds.midX, y: scroll.bounds.midY), to: imageView)
      let relative = CGPoint(
        x: old.width > 0 ? center.x / old.width : 0.5,
        y: old.height > 0 ? center.y / old.height : 0.5)
      let scale = scroll.zoomScale
      establishingViewport = true
      scroll.frame = frame
      scroll.setZoomScale(1, animated: false)
      let fitted = ChatImageZoom.fitted(natural, in: size)
      imageView.frame = CGRect(origin: .zero, size: fitted)
      scroll.contentSize = fitted
      viewport = size
      scroll.setZoomScale(scale, animated: false)
      establishingViewport = false
      centerImage()
      let inset = scroll.contentInset
      let content = scroll.contentSize
      let offsetX = max(
        -inset.left,
        min(relative.x * content.width - size.width / 2, content.width - size.width + inset.right))
      let offsetY = max(
        -inset.top,
        min(
          relative.y * content.height - size.height / 2, content.height - size.height + inset.bottom
        ))
      scroll.setContentOffset(CGPoint(x: offsetX, y: offsetY), animated: false)
    }

    func viewForZooming(in scrollView: UIScrollView) -> UIView? { imageView }

    func scrollViewDidZoom(_ scrollView: UIScrollView) {
      if !establishingViewport { centerImage() }
    }

    private func centerImage() {
      let horizontal = max(0, (scroll.bounds.width - scroll.contentSize.width) / 2)
      let vertical = max(0, (scroll.bounds.height - scroll.contentSize.height) / 2)
      scroll.contentInset = UIEdgeInsets(
        top: vertical, left: horizontal, bottom: vertical, right: horizontal)
      imageView.accessibilityValue = Double(scroll.zoomScale).formatted(
        .percent.precision(.fractionLength(0)))
    }

    override var keyCommands: [UIKeyCommand] {
      [
        UIKeyCommand(input: "-", modifierFlags: .command, action: #selector(zoomOut)),
        UIKeyCommand(input: "=", modifierFlags: .command, action: #selector(zoomIn)),
        UIKeyCommand(input: "0", modifierFlags: .command, action: #selector(fit)),
        UIKeyCommand(input: UIKeyCommand.inputEscape, modifierFlags: [], action: #selector(close)),
      ]
    }

    @objc private func save() { if let document { view.presentImageExport(document) } }

    @objc private func zoomIn() {
      scroll.setZoomScale(ChatImageZoom.clamped(scroll.zoomScale * 1.5), animated: false)
    }
    @objc private func zoomOut() {
      scroll.setZoomScale(ChatImageZoom.clamped(scroll.zoomScale / 1.5), animated: false)
    }
    @objc private func fit() { scroll.setZoomScale(1, animated: false) }
    @objc private func close() { dismiss(animated: true) }
  }
#endif
