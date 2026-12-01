#if os(macOS)
  import AppKit
  import SwiftUI

  /// Controls that appear while checking session rows or editing one title.
  struct MacSidebarSessionEditing {
    private var check: NSImageView?
    private(set) var field: MacSidebarTitleField?
    private(set) var checked = false
    var isSelecting: Bool { check != nil }
    var showsControls: Bool { !isSelecting && field == nil }

    mutating func update(_ row: SessionRow, in face: MacSidebarSessionFace) {
      if isSelecting != row.isSelecting || checked != row.isChecked {
        checked = row.isChecked
        if row.isSelecting {
          let image = check ?? NSImageView()
          if check == nil {
            image.setAccessibilityElement(false)
            face.addSubview(image)
            check = image
          }
          image.image = NSImage(
            systemSymbolName: checked ? "checkmark.circle.fill" : "circle",
            accessibilityDescription: nil)
          image.contentTintColor = checked ? .controlAccentColor : .secondaryLabelColor
        } else {
          check?.removeFromSuperview()
          check = nil
        }
        face.needsLayout = true
      }
      if let rename = row.inlineRename, field?.sessionID == row.session.id {
        field?.update(rename)
      } else {
        if field != nil { closeField(in: face) }
        if let rename = row.inlineRename {
          let editor = MacSidebarTitleField(sessionID: row.session.id, rename: rename)
          field = editor
          face.addSubview(editor)
          face.labels.isEditingTitle = true
          face.needsLayout = true
        }
      }
    }

    mutating func closeField(in face: MacSidebarSessionFace) {
      field?.retire()
      field = nil
      face.labels.isEditingTitle = false
    }

    func placeCheck(at leading: CGFloat, middle: CGFloat) -> CGFloat {
      guard let check else { return leading }
      let size = SessionFamilyMetrics.markWidth
      check.frame = CGRect(x: leading, y: middle - size / 2, width: size, height: size)
      return leading + size + Theme.Spacing.small
    }

    func placeField(in frame: CGRect) {
      guard let field else { return }
      let height = max(field.intrinsicContentSize.height, MacSessionRowTextView.titleHeight)
      field.frame = CGRect(
        x: frame.minX, y: frame.minY + (MacSessionRowTextView.titleHeight - height) / 2,
        width: frame.width, height: height)
    }
  }
#endif
