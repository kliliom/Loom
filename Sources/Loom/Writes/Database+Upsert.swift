import LoomCore

extension Database {
  /// Inserts `row`, or updates the existing row with the same key.
  ///
  /// Executes `T.upsertSQL` (`INSERT … ON CONFLICT (<pk>) DO UPDATE SET … RETURNING …`). Only a
  /// primary-key conflict is resolved; a conflict on another `UNIQUE` column throws
  /// `.uniqueViolation`. With a version column the inserted row starts at `0` and the updated row
  /// is incremented; `row`'s own version is neither bound nor checked. Columns marked
  /// `update: false` keep their stored value on conflict. A `nil` in a column with a `.sql`
  /// default means "use the default" when the row is inserted and `NULL` when it is updated.
  /// For a type whose `upsertUpdatesOnConflict` is `false` (no column is both inserted
  /// and updatable, and there is no version column) the statement ends in `DO NOTHING`; when it
  /// returns no row, the existing row is fetched with `selectByIDSQL`.
  ///
  /// - Throws: the constraint errors of `insert`; `.notFound` from the `DO NOTHING` fallback when
  ///   the row vanished in between; `.unsupported` when `upsertUpdatesOnConflict` is `true` and a
  ///   `BEFORE` trigger skipped the row with `RAISE(IGNORE)`. A decoding error of the returned
  ///   row is thrown after the row was written.
  public func upsert<T: IdentifiedTableRecord>(_ row: T) async throws -> T {
    try await mappingConstraintErrors(table: T.tableName) {
      try await cached {
        let rows = try await decodedRows(T.upsertSQL, as: T.self, binder: T.insertBinder(row))
        if let written = rows.first {
          return written
        }
        // The constant is the only source of this decision (§6.7 rule 4): with `DO UPDATE` a
        // statement without a row was skipped by a trigger.
        guard !T.upsertUpdatesOnConflict else {
          throw LoomORMError.unsupported(skippedByTriggerMessage("upsert", table: T.tableName))
        }
        let stored = try await decodedRows(T.selectByIDSQL, as: T.self, binder: keyBinder(row.id))
        guard let existing = stored.first else {
          throw LoomORMError.notFound(entity: T.tableName, id: String(describing: row.id))
        }
        return existing
      }
    }
  }

  /// Alias of ``upsert(_:)``; reads better at call sites that do not care whether the row exists.
  public func save<T: IdentifiedTableRecord>(_ row: T) async throws -> T {
    try await upsert(row)
  }
}
