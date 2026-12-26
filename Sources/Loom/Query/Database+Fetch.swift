import LoomCore

// Raw statements (`03-query-dsl.md` §3.7).
extension Database {
  /// Executes `statement` and decodes every row with `R.read`.
  ///
  /// The call opens no `cached {}` scope: outside one, the statement is prepared for this call
  /// and finalised after it. Wrap a hot statement in `db.cached { }`.
  public func fetch<R: RowDecodable>(_ statement: SQLStatement, as type: R.Type) async throws -> [R] {
    try await query(statement) { stmt, index, _ in
      try R.read(from: stmt, startingAt: &index)
    }
  }

  /// Executes `statement` and decodes every row as a tuple of bindables, in column order.
  /// Not cached unless the caller is inside `db.cached { }`, as above.
  public func fetch<each V: Bindable>(
    _ statement: SQLStatement,
    as type: (repeat each V).Type
  ) async throws -> [(repeat each V)] {
    try await query(statement) { stmt, index, _ in
      (repeat try (each V).column(of: stmt, at: &index))
    }
  }
}
