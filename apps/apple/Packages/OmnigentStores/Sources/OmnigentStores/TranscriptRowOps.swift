public import OmnigentCoreFFI

/// Why a row operation did not fit the rows it was applied to.
public struct RowOpMismatch: Error, Equatable, Sendable {
  /// What did not fit.
  public let detail: String
}

/// Applies `ops` to `rows` in order, with the core's reference semantics (`apply_row_ops`):
/// indexes are positions after every earlier op of the set.
/// - Parameters:
///   - ops: The operations.
///   - rows: The rows to patch in place. On failure they keep the ops applied before it.
/// - Throws: ``RowOpMismatch`` for an op that does not fit.
public func applyRowOps(_ ops: [RowOp], to rows: inout [Row]) throws(RowOpMismatch) {
  try applyRowOps(ops, to: &rows, id: \.id, project: { $0 })
}

/// Applies the same ordered operations to a view's mirror, converting only inserted or updated rows.
public func applyRowOps<Value>(
  _ ops: [RowOp], to rows: inout [Value], id: KeyPath<Value, String>, project: (Row) -> Value
) throws(RowOpMismatch) {
  let inserted = prependHistory(ops, to: &rows, project: project)
  for operation in ops.dropFirst(inserted) {
    switch operation {
    case .insert(let index, let row):
      let position = Int(index)
      guard position <= rows.count else {
        throw RowOpMismatch(detail: "insert at \(index) is past \(rows.count) rows")
      }
      rows.insert(project(row), at: position)
    case .update(let index, let row):
      let position = Int(index)
      guard position < rows.count else {
        throw RowOpMismatch(detail: "update at \(index) is past \(rows.count) rows")
      }
      guard rows[position][keyPath: id] == row.id else {
        throw RowOpMismatch(
          detail: "update at \(index) targets \(rows[position][keyPath: id]), not \(row.id)")
      }
      rows[position] = project(row)
    case .remove(let removed):
      guard let position = rows.firstIndex(where: { $0[keyPath: id] == removed }) else {
        throw RowOpMismatch(detail: "no row \(removed) to remove")
      }
      rows.remove(at: position)
    }
  }
}

private func prependHistory<Value>(
  _ ops: [RowOp], to rows: inout [Value], project: (Row) -> Value
) -> Int {
  // A history page arrives as adjacent inserts at the start. Move the retained suffix once.
  var prefix: [Value] = []
  for operation in ops {
    guard case .insert(let index, let row) = operation, Int(index) == prefix.count else { break }
    prefix.append(project(row))
  }
  if !prefix.isEmpty { rows.insert(contentsOf: prefix, at: 0) }
  return prefix.count
}
