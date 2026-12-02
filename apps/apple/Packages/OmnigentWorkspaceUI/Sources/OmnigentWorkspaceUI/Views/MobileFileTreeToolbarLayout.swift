#if os(iOS)
  import UIKit

  extension MobileFileTreeControls {
    private var fieldHeight: CGFloat {
      ceil(search.sizeThatFits(CGSize(width: 240, height: 200)).height)
    }
    private var rootHeight: CGFloat { ceil(rootLabel.font.lineHeight) }
    private func separateButtons(width: CGFloat, count: Int) -> Bool {
      let minimumQuery = max(76, (search.font?.pointSize ?? 17) * 5)
      return width - 16 < minimumQuery + CGFloat(count) * 26
    }

    func height(width: CGFloat, root: Bool, folder: Bool, filters: Bool, folderMenu: Bool)
      -> CGFloat
    {
      let fields = 1 + (folder ? 1 : 0) + (filters ? 2 : 0)
      let rows = fields + (separateButtons(width: width, count: folderMenu ? 5 : 4) ? 1 : 0)
      return 12 + CGFloat(rows) * fieldHeight + CGFloat(rows - 1) * 4 + (root ? rootHeight + 4 : 0)
    }

    override func layoutSubviews() {
      super.layoutSubviews()
      let width = max(0, bounds.width - 16)
      let line = fieldHeight
      let rtl = effectiveUserInterfaceLayoutDirection == .rightToLeft
      var top: CGFloat = 6
      func place(_ view: UIView, _ leading: CGFloat, _ size: CGFloat, _ height: CGFloat) {
        view.frame = CGRect(
          x: rtl ? bounds.width - 8 - leading - size : 8 + leading, y: top, width: max(0, size),
          height: height)
      }
      if !rootLabel.isHidden {
        place(rootLabel, 0, width, rootHeight)
        top += rootHeight + 4
      }
      let buttons = [filters, order, hiddenFiles, refresh, folder].filter { !$0.isHidden }
      let stacked = separateButtons(width: bounds.width, count: buttons.count)
      let inlineWidth = UIFontMetrics(forTextStyle: .body).scaledValue(
        for: 23, compatibleWith: traitCollection)
      let buttonWidth = min(
        stacked ? max(44, line) : inlineWidth, width / CGFloat(max(1, buttons.count)))
      let trailing = CGFloat(buttons.count) * buttonWidth
      let queryWidth = stacked ? width : max(0, width - trailing - 4)
      place(search, 0, queryWidth, line)
      if stacked { top += line + 4 }
      var leading = stacked ? 0 : width - trailing
      for button in buttons {
        place(button, leading, buttonWidth, line)
        leading += buttonWidth
      }
      top += line + 4
      if !path.isHidden {
        let cancelWidth = min(ceil(cancel.intrinsicContentSize.width) + 6, width / 3)
        let openWidth = min(ceil(open.intrinsicContentSize.width) + 6, width / 3)
        let pathWidth = max(0, width - cancelWidth - openWidth - 8)
        place(path, 0, pathWidth, line)
        place(open, pathWidth + 4, openWidth, line)
        place(cancel, width - cancelWidth, cancelWidth, line)
        top += line + 4
      }
      for field in [include, exclude] where !field.isHidden {
        place(field, 0, width, line)
        top += line + 4
      }
    }
  }
#endif
