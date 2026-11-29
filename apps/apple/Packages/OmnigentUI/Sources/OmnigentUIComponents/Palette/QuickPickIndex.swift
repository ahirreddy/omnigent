/// The folded search fields of recently used rows, scoped to the open palette.
nonisolated final class QuickPickIndex {
  private struct Key: Hashable {
    let source: QuickPickMatch.Source
    let entry: PaletteEntry
  }

  private var records = BoundedCache<Key, [QuickPickField]>(limit: 4_096)

  func fields(
    for entry: PaletteEntry, source: QuickPickMatch.Source,
    build: (PaletteEntry) -> [QuickPickField]
  ) -> [QuickPickField] {
    records.value(for: Key(source: source, entry: entry)) { build(entry) }
  }
}
