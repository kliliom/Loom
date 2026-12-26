import LoomCore

/// A left-joined record: `nil` when every column of the record is NULL in the row, which is
/// what a left join produces where it found no match.
extension Optional: RowDecodable where Wrapped: Record {
  /// Covers `Wrapped.columnNames.count` columns. They are probed in order with
  /// `StatementHandle.isNull(at:)`. If every one of them is NULL the result is `nil`
  /// and `index` moves past them. Otherwise `Wrapped.read` decodes them and throws what it
  /// throws for any row.
  public static func read(
    from stmt: borrowing StatementHandle,
    startingAt index: inout ManagedIndex
  ) throws -> Wrapped? {
    let count = Int32(Wrapped.columnNames.count)
    var offset: Int32 = 0
    while offset < count {
      if !stmt.isNull(at: index.value + offset) {
        return try Wrapped.read(from: stmt, startingAt: &index)
      }
      offset += 1
    }
    index.value += count
    return nil
  }
}

extension Optional: JoinedRecord where Wrapped: Record {
  /// The record's namespace with every column lifted to an optional value type.
  public typealias Columns = NullableColumns<Wrapped.Columns>
}

/// Wraps a column namespace so every column reads as optional.
@dynamicMemberLookup
public struct NullableColumns<Base: ColumnNamespace>: ColumnNamespace {
  let base: Base

  /// Creates the wrapped namespace with every column qualified by `qualifier`.
  public init(qualifier: String) {
    base = Base(qualifier: qualifier)
  }

  /// The column with an optional value type: a non-optional column becomes `ColumnExpression<V?>`,
  /// and an already-optional column keeps its type, so there is no `V??`.
  ///
  /// One declaration covers both through `Bindable.NonNull`. With one subscript for `V` and a
  /// second for `V?`, an optional column matches both, and a predicate of named comparisons over
  /// such columns is exponential for the type checker.
  public subscript<V: Bindable>(
    dynamicMember keyPath: KeyPath<Base, ColumnExpression<V>>
  ) -> ColumnExpression<V.NonNull?> {
    let column = base[keyPath: keyPath]
    if let tableName = column.tableName {
      return ColumnExpression(column.columnName, of: tableName)
    }
    return ColumnExpression(column.columnName)
  }
}
