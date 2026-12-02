#if canImport(UIKit)
  import UIKit

  final class TaskHistoryEventElement: UIAccessibilityElement {
    private weak var document: MobileTaskHistoryDocument?
    private let originalIndex: Int
    let id: String

    init(index: Int, id: String, document: MobileTaskHistoryDocument) {
      originalIndex = index
      self.id = id
      self.document = document
      super.init(accessibilityContainer: document)
      isAccessibilityElement = true
      accessibilityTraits = .staticText
    }

    var indexInDocument: Int? {
      guard let lines = document?.content.lines else { return nil }
      if lines.indices.contains(originalIndex), lines[originalIndex].entry.id == id {
        return originalIndex
      }
      return lines.firstIndex { $0.entry.id == id }
    }

    override var accessibilityLabel: String? {
      get {
        guard let content = document?.content, let index = indexInDocument else { return nil }
        let line = content.lines[index]
        return (line.entry.restarted ? content.restart.string + ", " : "") + line.text.string + ", "
          + line.time.string
      }
      set { super.accessibilityLabel = newValue }
    }

    override var accessibilityFrameInContainerSpace: CGRect {
      get {
        guard let document, let index = indexInDocument else { return .zero }
        return document.content.geometry(width: document.bounds.width).frames[index]
      }
      set { super.accessibilityFrameInContainerSpace = newValue }
    }

    override func accessibilityElementDidBecomeFocused() {
      super.accessibilityElementDidBecomeFocused()
      document?.reveal(accessibilityFrameInContainerSpace)
    }
  }
#endif
