import CoreGraphics

/// Keep the tools visible and move a long server name below the brand.
nonisolated struct SidebarHeaderFrames {
  let size: CGSize
  let brand: CGRect
  let server: CGRect?
  let tools: CGRect

  init(
    width proposed: CGFloat?, brand: CGSize, server: CGSize?, tools: CGSize,
    spacing: CGFloat, rightToLeft: Bool = false
  ) {
    let toolsGap = tools.width > 0 ? spacing : 0
    let ideal = brand.width + (server.map { $0.width + spacing } ?? 0) + toolsGap + tools.width
    let width = proposed.flatMap { $0.isFinite ? max(0, $0) : nil } ?? ideal
    let wrapped = server != nil && width < ideal
    let firstRow = max(brand.height, tools.height, wrapped ? 0 : server?.height ?? 0)
    let toolsStart = max(0, width - tools.width)
    let available = max(0, toolsStart - toolsGap)
    func frame(_ size: CGSize, leading: CGFloat, top: CGFloat? = nil) -> CGRect {
      CGRect(
        x: rightToLeft ? width - leading - size.width : leading,
        y: top ?? (firstRow - size.height) / 2, width: size.width, height: size.height)
    }
    self.brand = frame(CGSize(width: min(available, brand.width), height: brand.height), leading: 0)
    self.tools = frame(tools, leading: toolsStart)
    self.server = server.map { name in
      wrapped
        ? frame(
          CGSize(width: min(width, name.width), height: name.height), leading: 0,
          top: firstRow + spacing)
        : frame(name, leading: available - name.width)
    }
    size = CGSize(width: width, height: max(firstRow, self.server?.maxY ?? 0))
  }
}
