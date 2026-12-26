import LoomCore

extension Database {
  /// Inserts one row and returns it.
  ///
  /// Executes `OwningRecord.insertSQL` with `OwningRecord.insertBinder(draft)` and decodes the
  /// single `RETURNING` row. For integer rowid keys `draft.id == nil` binds `NULL` and the
  /// returned row carries the key SQLite assigned. `.sql` column defaults (`COALESCE(?, …)`) and
  /// the version column (`0`) are filled by the statement and visible in the result.
  ///
  /// The result is the row as the `INSERT` wrote it. If the table has an `AFTER INSERT` trigger
  /// that changes the new row, the result does not show that change; read the row again with
  /// `find`.
  ///
  /// Runs as one autocommit statement; inside `write {}` it joins the caller's transaction.
  /// Relationship properties of the result are `nil` / `[]`: a write loads no relationships.
  ///
  /// - Throws: `LoomORMError.uniqueViolation`, `.foreignKeyViolation`, `.notNullViolation`,
  ///   `.checkViolation`, `.constraintViolation`; `.unsupported` when a `BEFORE INSERT` trigger
  ///   skipped the row with `RAISE(IGNORE)`, so that there is no row to return; any other
  ///   `LoomError` unchanged. A decoding error of the returned row is thrown after the row was
  ///   written: it is the one error after which the write may be in place.
  public func insert<D: DraftProtocol>(_ draft: D) async throws -> D.OwningRecord {
    try await insertedRow(D.OwningRecord.self, binder: D.OwningRecord.insertBinder(draft))
  }

  /// Inserts a full row, binding every insertable column of `row` as given — including its key.
  ///
  /// Use it to re-create a row that was fetched or built elsewhere. An integer rowid key is
  /// bound as its value, never as `NULL`, so inserting a row whose key exists throws
  /// `.uniqueViolation(table:columns: ["id"])`. A version column is stored as `0` regardless of
  /// `row`'s value; relationship properties are ignored. The result and the errors are those of
  /// `insert(_ draft:)`.
  public func insert<T: TableRecord>(_ row: T) async throws -> T {
    try await insertedRow(T.self, binder: T.insertBinder(row))
  }

  /// Inserts several drafts atomically and returns the inserted rows in input order.
  ///
  /// Opens `write {}` (an immediate transaction, or a savepoint when already in one) and runs
  /// `OwningRecord.insertSQL` once per draft through the statement cache. Any failure rolls the
  /// whole batch back and rethrows; no row is kept. An empty array returns `[]` without touching
  /// the database. There is no chunking: one draft is one statement. Errors are those of
  /// `insert(_ draft:)`.
  public func insert<D: DraftProtocol>(contentsOf drafts: [D]) async throws -> [D.OwningRecord] {
    typealias T = D.OwningRecord
    guard !drafts.isEmpty else {
      return []
    }
    // The scope rolls back first; the error is mapped once it has left `write {}` (§6.6).
    return try await mappingConstraintErrors(table: T.tableName) {
      try await cached {
        try await write { db in
          var inserted: [T] = []
          inserted.reserveCapacity(drafts.count)
          for draft in drafts {
            let rows = try await db.decodedRows(T.insertSQL, as: T.self, binder: T.insertBinder(draft))
            guard let row = rows.first else {
              throw LoomORMError.unsupported(skippedByTriggerMessage("insert", table: T.tableName))
            }
            inserted.append(row)
          }
          return inserted
        }
      }
    }
  }

  /// Inserts `draft` unless a `UNIQUE` or `PRIMARY KEY` constraint rejects it.
  ///
  /// Executes `OwningRecord.insertIfAbsentSQL` (`INSERT … ON CONFLICT DO NOTHING RETURNING`).
  /// Returns the inserted row, or `nil` when a uniqueness conflict skipped the insert. `NOT NULL`,
  /// `CHECK` and foreign-key failures throw as they do for `insert`. The existing conflicting row
  /// is not fetched; use `find` or `upsert` when you need it. On a table with a `BEFORE INSERT`
  /// trigger that skips rows with `RAISE(IGNORE)`, `nil` is also the result for a skipped row.
  /// A decoding error of the returned row is thrown after the row was written.
  public func insertIfAbsent<D: DraftProtocol>(_ draft: D) async throws -> D.OwningRecord? {
    typealias T = D.OwningRecord
    return try await mappingConstraintErrors(table: T.tableName) {
      try await decodedRows(T.insertIfAbsentSQL, as: T.self, binder: T.insertBinder(draft)).first
    }
  }

  /// `insertSQL` with `binder`; no row is `.unsupported` (§6.1 rule 7).
  private func insertedRow<T: TableRecord>(_ type: T.Type, binder: ManagedBinder) async throws -> T {
    try await mappingConstraintErrors(table: T.tableName) {
      let rows = try await decodedRows(T.insertSQL, as: T.self, binder: binder)
      guard let row = rows.first else {
        throw LoomORMError.unsupported(skippedByTriggerMessage("insert", table: T.tableName))
      }
      return row
    }
  }
}
