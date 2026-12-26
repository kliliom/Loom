import LoomCore

/// A SELECT (or bulk UPDATE / DELETE) over one table or view.
///
/// `Row` is the element type `fetch()` returns: `From` until a `select` changes it, a column
/// value after `select(\.a)`, a tuple of column values after `select(\.a, \.b)`.
///
/// A query is a value. Every clause method returns a new query and never touches the database.
public struct Query<From: Record, Row: Sendable>: QueryProtocol {
  /// The clauses of the query. Opaque outside Loom; the clause methods read and write it.
  public var storage: QueryStorage<Self>

  init(storage: QueryStorage<Self>) {
    self.storage = storage
  }
}

// Clauses whose closure receives the column namespaces (`03-query-dsl.md` §3.2).
extension Query {
  /// Adds a predicate. Several `where` calls are folded with `AND` in call order and render
  /// what `&&` between the same predicates in one closure renders.
  ///
  /// The closure receives one `Columns` namespace per table in the query, in order:
  /// `From.Columns` first, then each join's. Here that is a single parameter, so `$0` is
  /// `From.Columns`. The closure runs once, inside this call.
  public func `where`<E: LoomCore.Expression>(
    _ build: (From.Columns) -> E
  ) -> Self where E.ExpressionValue == Bool {
    filtered(by: build(From.columns))
  }

  /// Orders by arbitrary expressions over all tables. Repeated calls append terms.
  public func order(
    _ build: (From.Columns) -> [Ordering]
  ) -> Self {
    ordered(by: build(From.columns))
  }

  /// `GROUP BY` the given expressions. Repeated calls append terms.
  public func group(
    by build: (From.Columns) -> [any LoomCore.Expression]
  ) -> Self {
    grouped(by: build(From.columns))
  }

  /// `HAVING`. Several calls are folded with `AND` in call order, as for `where`.
  public func having<E: LoomCore.Expression>(
    _ build: (From.Columns) -> E
  ) -> Self where E.ExpressionValue == Bool {
    filteredGroups(by: build(From.columns))
  }
}

// Projections (§3.3): the same query type with another `Row`.
extension Query {
  /// Selects one column of `From`. The row becomes the column's value type:
  /// `select(\.size)` is `Query<UserFile, Int>`.
  public func select<V: Bindable>(
    _ column: KeyPath<From.Columns, ColumnExpression<V>>
  ) -> Query<From, V> {
    Query<From, V>(storage: storage.projected(projection(From.columns[keyPath: column])))
  }

  /// Selects two or more columns of `From`. The row becomes a tuple of the column value types.
  public func select<V0: Bindable, V1: Bindable, each V: Bindable>(
    _ first: KeyPath<From.Columns, ColumnExpression<V0>>,
    _ second: KeyPath<From.Columns, ColumnExpression<V1>>,
    _ rest: repeat KeyPath<From.Columns, ColumnExpression<each V>>
  ) -> Query<From, (V0, V1, repeat each V)> {
    Query<From, (V0, V1, repeat each V)>(
      storage: storage.projected(projection(of: From.columns, first, second, repeat each rest))
    )
  }

  /// Selects one expression, which may be an aggregate. The row becomes its value type, which
  /// must be `Bindable` so it can be decoded.
  public func select<E: LoomCore.Expression>(
    _ build: (From.Columns) -> E
  ) -> Query<From, E.ExpressionValue> where E.ExpressionValue: Bindable {
    Query<From, E.ExpressionValue>(storage: storage.projected(projection(build(From.columns))))
  }

  /// Selects two or more expressions as a tuple. Every value type must be `Bindable`.
  public func select<E0: LoomCore.Expression, E1: LoomCore.Expression, each E: LoomCore.Expression>(
    _ build: (From.Columns) -> (E0, E1, repeat each E)
  ) -> Query<From, (E0.ExpressionValue, E1.ExpressionValue, repeat (each E).ExpressionValue)>
  where E0.ExpressionValue: Bindable, E1.ExpressionValue: Bindable, repeat (each E).ExpressionValue: Bindable {
    let columns = From.columns
    return Query<From, (E0.ExpressionValue, E1.ExpressionValue, repeat (each E).ExpressionValue)>(
      storage: storage.projected(projection { build(columns) })
    )
  }

  /// Unavailable on a query without a join, which already returns whole records. `selectAll()`
  /// returns one record per table, so it exists on the joined query types `Query2` to `Query5`.
  @available(
    *,
    unavailable,
    message: "selectAll() needs a join; an unjoined query already returns whole records"
  )
  public func selectAll() -> Self {
    self
  }
}

// Joins (§3.4).
extension Query {
  /// `JOIN other [AS alias] ON predicate`. The result has `Other.Columns` as the last closure
  /// parameter of every clause.
  ///
  /// The `on` closure takes the namespaces of every table already in the query, then the
  /// joined table's, as separate parameters: `$0`, `$1`, … or named.
  ///
  /// - Parameters:
  ///   - other: the record to join.
  ///   - alias: the name later clauses and the SQL qualify the joined table with; the table
  ///     name when `nil`. Required when the query already uses the table, as in a self-join.
  ///   - build: the `ON` predicate. It runs once, inside this call.
  /// - Precondition: no table of the query is already qualified with the alias, or with the
  ///   table name when there is no alias. Qualifiers compare without regard to ASCII case.
  public func join<Other: Record, E: LoomCore.Expression>(
    _ other: Other.Type,
    as alias: String? = nil,
    on build: (From.Columns, Other.Columns) -> E
  ) -> Query2<From, Other, Row> where E.ExpressionValue == Bool {
    let joined = Other.Columns(qualifier: storage.core.qualifier(forJoining: Other.tableName, as: alias))
    let predicate = build(From.columns, joined)
    return Query2(storage: storage.retyped(core: storage.core.joining(.inner, other, as: alias, on: predicate)))
  }

  /// `LEFT JOIN other [AS alias] ON predicate`. The joined record is `Optional` and, in later
  /// clauses, its columns are lifted to optional types. Inside this `on` closure they have
  /// their own types.
  ///
  /// - Parameters:
  ///   - other: the record to join.
  ///   - alias: the name later clauses and the SQL qualify the joined table with; the table
  ///     name when `nil`. Required when the query already uses the table, as in a self-join.
  ///   - build: the `ON` predicate. It runs once, inside this call.
  /// - Precondition: no table of the query is already qualified with the alias, or with the
  ///   table name when there is no alias. Qualifiers compare without regard to ASCII case.
  public func leftJoin<Other: Record, E: LoomCore.Expression>(
    _ other: Other.Type,
    as alias: String? = nil,
    on build: (From.Columns, Other.Columns) -> E
  ) -> Query2<From, Other?, Row> where E.ExpressionValue == Bool {
    let joined = Other.Columns(qualifier: storage.core.qualifier(forJoining: Other.tableName, as: alias))
    let predicate = build(From.columns, joined)
    return Query2(storage: storage.retyped(core: storage.core.joining(.left, other, as: alias, on: predicate)))
  }
}
