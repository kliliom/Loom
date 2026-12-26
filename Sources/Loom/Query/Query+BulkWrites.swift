import LoomCore

/// Bulk writes are members of `Query` alone, for a table record and whole-record rows: a
/// query with a join is another type, and a projection has another `Row`.
extension Query where Row == From, From: TableRecord {
  /// `DELETE FROM "t" WHERE …`. Returns the number of deleted rows. Refuses to run without a
  /// predicate unless `allRows: true` is passed.
  @DatabaseActor
  public func delete(on database: Database? = nil, allRows: Bool = false) async throws -> Int {
    try checkBulkWrite("delete", allRows: allRows)
    return try await executeBulkWrite(storage.core.deleteStatement(), on: database)
  }

  /// `UPDATE "t" SET … WHERE …` with assignments collected from `build`. Returns the number of
  /// updated rows. Refuses to run without a predicate unless `allRows: true` is passed.
  ///
  /// `build` runs once, in the caller's isolation, before the method first suspends: it may
  /// read actor-isolated state and capture non-`Sendable` values. `isolation` is filled in by
  /// the compiler; callers do not pass it.
  public func update(
    on database: Database? = nil,
    allRows: Bool = false,
    isolation: isolated (any Actor)? = #isolation,
    _ build: (inout Updates<From>) -> Void
  ) async throws -> Int {
    var updates = Updates<From>()
    build(&updates)
    return try await update(updates, on: database, allRows: allRows)
  }

  /// Sets one column to a value for every matching row.
  @DatabaseActor
  public func update<V: Bindable>(
    _ column: KeyPath<From.Columns, ColumnExpression<V>>,
    to value: V,
    on database: Database? = nil,
    allRows: Bool = false
  ) async throws -> Int {
    var updates = Updates<From>()
    updates.set(column, to: value)
    return try await update(updates, on: database, allRows: allRows)
  }

  @DatabaseActor
  private func update(_ updates: Updates<From>, on database: Database?, allRows: Bool) async throws -> Int {
    try checkBulkWrite("update", allRows: allRows)
    let assignments = updates.assignments
    guard !assignments.isEmpty else {
      throw LoomORMError.unsupported("bulk update without an assignment")
    }
    let primaryKey = From.schema.primaryKey
    if let keyColumn = assignments.first(where: { primaryKey.contains($0.column) })?.column {
      throw LoomORMError.unsupported("bulk update assigns the primary-key column \(keyColumn)")
    }
    // The version column is bumped unless the caller assigned it (§6.4 rule 25).
    var versionColumn = (From.self as? any IdentifiedTableRecord.Type)?.versionColumn
    if let column = versionColumn, assignments.contains(where: { $0.column == column }) {
      versionColumn = nil
    }
    return try await executeBulkWrite(
      storage.core.updateStatement(assignments, bumping: versionColumn),
      on: database
    )
  }

  /// The checks both bulk writes share, in the order of §6.4 rule 21.
  private func checkBulkWrite(_ verb: String, allRows: Bool) throws {
    let core = storage.core
    let restricted =
      !core.groupBy.isEmpty || !core.having.isEmpty || core.isDistinct || !core.orderings.isEmpty
      || core.limit != nil || core.offset != nil
    if restricted {
      throw LoomORMError.unsupported(
        "bulk \(verb) on a query with GROUP BY, HAVING, DISTINCT, ORDER BY, LIMIT or OFFSET"
      )
    }
    if core.predicates.isEmpty, !allRows {
      throw LoomORMError.unsupported("bulk \(verb) without a predicate; pass allRows: true")
    }
  }

  /// One statement without `RETURNING`, cached, its constraint failures mapped (§6.4 rules 24
  /// and 27).
  @DatabaseActor
  private func executeBulkWrite(_ statement: SQLStatement, on database: Database?) async throws -> Int {
    let database = try boundDatabase(database)
    let count = try await database.mappingConstraintErrors(table: From.tableName) {
      try await database.cached {
        try await database.execReturningChangeCount(statement)
      }
    }
    database.warnIfOpenedWithoutConfiguration()
    return count
  }
}
