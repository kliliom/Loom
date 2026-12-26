import LoomCore

extension Database {
  /// Deletes the row of `type` with key `id`. Returns `true` when a row was deleted.
  ///
  /// Executes `T.deleteByIDSQL` and reads SQLite's change count, which counts the row the
  /// statement deleted and not rows removed by triggers or foreign-key actions. Never throws for
  /// a missing row. `ON DELETE RESTRICT` children surface as `LoomORMError.foreignKeyViolation`.
  public func delete<T: IdentifiedTableRecord>(_ type: T.Type, id: T.ID) async throws -> Bool {
    try await mappingConstraintErrors(table: T.tableName) {
      try await changeCount(T.deleteByIDSQL, binder: keyBinder(id)) > 0
    }
  }

  /// Deletes the row with `row.id`. Equivalent to `delete(T.self, id: row.id)`; no column other
  /// than the key is compared, and the version column is not checked.
  public func delete<T: IdentifiedTableRecord>(_ row: T) async throws -> Bool {
    try await delete(T.self, id: row.id)
  }

  /// Deletes every row whose key is in `ids` and returns the number of rows deleted.
  ///
  /// Duplicate keys are removed, and the rest is split into chunks of at most 500 keys. The count
  /// is the sum of SQLite's change counts, which leave out rows removed by triggers and
  /// foreign-key actions. Each chunk is one `DELETE … WHERE <pk> IN (…)`, its list padded to one of ten fixed sizes by
  /// repeating the last key, so the statement cache holds few texts. More than one chunk runs
  /// inside `write {}`; a single chunk is one autocommit statement. Empty `ids` returns `0`
  /// without touching the database. `ids` crosses to `DatabaseActor` and must be `Sendable`, as
  /// for `find(_:ids:)`.
  ///
  /// - Throws: `LoomORMError.foreignKeyViolation` when a child row with `ON DELETE RESTRICT`
  ///   references one of the rows; no row is deleted then.
  public func delete<T: IdentifiedTableRecord>(
    _ type: T.Type,
    ids: some Collection<T.ID> & Sendable
  ) async throws -> Int {
    let chunks = InListSQL.chunks(uniqueKeys(ids))
    guard !chunks.isEmpty else {
      return 0
    }
    return try await mappingConstraintErrors(table: T.tableName) {
      try await cached {
        if chunks.count == 1 {
          return try await deleteChunk(T.self, keys: chunks[0])
        }
        return try await write { db in
          var deleted = 0
          for chunk in chunks {
            deleted += try await db.deleteChunk(T.self, keys: chunk)
          }
          return deleted
        }
      }
    }
  }

  /// One padded `IN` list; the result is SQLite's change count, so a repeated key counts once.
  private func deleteChunk<T: IdentifiedTableRecord>(_ type: T.Type, keys: [T.ID]) async throws -> Int {
    let sql = InListSQL.delete(T.self, columns: T.primaryKeyColumns, count: keys.count)
    return try await changeCount(sql) { stmt, index in
      for key in keys {
        try key.bind(to: stmt, at: &index)
      }
    }
  }
}
