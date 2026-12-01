import CoreGraphics

/// Logical graph coordinates stay the same while either native scroll view zooms.
nonisolated struct AgentGraphGeometry {
  struct Edge {
    let nodeIndex: Int
    let path: CGPath
    let bounds: CGRect
  }

  let size: CGSize
  let frames: [String: CGRect]
  let edges: [Edge]

  init(_ nodes: [AgentTreeNode]) {
    let layout = AgentTreeLayout.layout(nodes)
    let nodeSize = AgentTreeLayout.nodeSize
    let padding: CGFloat = 24
    size = CGSize(width: layout.size.width + 2 * padding, height: layout.size.height + 2 * padding)
    let frames = layout.centers.mapValues { center in
      CGRect(
        x: center.x + padding - nodeSize.width / 2, y: center.y + padding - nodeSize.height / 2,
        width: nodeSize.width, height: nodeSize.height)
    }
    self.frames = frames
    edges = nodes.enumerated().compactMap { index, node in
      guard let parent = node.parentID, let from = frames[parent], let to = frames[node.id] else {
        return nil
      }
      let start = CGPoint(x: from.midX, y: from.maxY)
      let end = CGPoint(x: to.midX, y: to.minY)
      let middle = (start.y + end.y) / 2
      let path = CGMutablePath()
      path.move(to: start)
      path.addCurve(
        to: end, control1: CGPoint(x: start.x, y: middle), control2: CGPoint(x: end.x, y: middle))
      return Edge(
        nodeIndex: index, path: path, bounds: path.boundingBoxOfPath.insetBy(dx: -1, dy: -1))
    }
  }

  static func sameTopology(_ first: [AgentTreeNode], _ second: [AgentTreeNode]) -> Bool {
    first.elementsEqual(second) { $0.id == $1.id && $0.parentID == $1.parentID }
  }

  func drawEdges(in context: CGContext, dirtyRect: CGRect, nodes: [AgentTreeNode], color: CGColor) {
    context.saveGState()
    context.setStrokeColor(color)
    context.setLineWidth(1.5)
    for edge in edges
    where nodes.indices.contains(edge.nodeIndex) && dirtyRect.intersects(edge.bounds) {
      context.setAlpha(nodes[edge.nodeIndex].activity == .working ? 0.6 : 0.3)
      context.addPath(edge.path)
      context.strokePath()
    }
    context.restoreGState()
  }

  enum Zoom {
    static let minimum: CGFloat = 0.4
    static let maximum: CGFloat = 2
    static func larger(_ scale: CGFloat) -> CGFloat { min(scale * 1.25, maximum) }
    static func smaller(_ scale: CGFloat) -> CGFloat { max(scale / 1.25, minimum) }
  }
}
