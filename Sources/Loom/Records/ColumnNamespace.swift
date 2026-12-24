import LoomCore

/// A value whose stored properties are `LoomCore.ColumnExpression` instances, one per column of a
/// relation, all qualified by the same table name or alias.
///
/// `@Table` and `@View` generate a nested `Columns` type conforming to this protocol. Query
/// closures receive it as `$0`; `select` and `order` also take key paths into it.
public protocol ColumnNamespace: Sendable {
  /// Creates the namespace with every column qualified by `qualifier` (an unquoted table name
  /// or alias). The namespace quotes it when rendering.
  init(qualifier: String)
}
