import LoomCore

/// What the write and by-key entry points share (`04-writes.md` §6.1, §6.4, §6.6, §6.11).
extension Database {
  /// Executes `sql` through `query` inside `cached {}` and decodes every row as `T`.
  ///
  /// The stepper never sets `stop`: a write statement is stepped until SQLite reports that it
  /// is done (§6.1 rule 3).
  func decodedRows<T: RowDecodable>(
    _ sql: String,
    as type: T.Type = T.self,
    binder: ManagedBinder
  ) async throws -> [T] {
    let rows = try await cached {
      try await query(raw: sql, binder: binder) { stmt, index, _ in
        try T.read(from: stmt, startingAt: &index)
      }
    }
    warnIfOpenedWithoutConfiguration()
    return rows
  }

  /// Executes a statement that yields one integer column per row (`SELECT 1`)
  /// and returns the number of rows.
  func rowCount(_ sql: String, binder: ManagedBinder) async throws -> Int {
    let count = try await cached {
      try await query(raw: sql, binder: binder) { stmt, index, _ in
        try Int.column(of: stmt, at: &index)
      }
    }.count
    warnIfOpenedWithoutConfiguration()
    return count
  }

  /// Executes a statement without `RETURNING` and returns the number of rows it changed
  /// (`sqlite3_changes64()`), read in the same synchronous stretch as the statement.
  func changeCount(_ sql: String, binder: @escaping ManagedBinder) async throws -> Int {
    let count = try await cached {
      try await execReturningChangeCount(SQLStatement(sql: sql, binders: [binder]))
    }
    warnIfOpenedWithoutConfiguration()
    return count
  }

  /// DEBUG: one warning per database once an ORM statement ran on a connection Loom did not
  /// configure (`10-database-and-configuration.md` §6.1, "Databases opened without Loom").
  ///
  /// The check is one `service(_:)` lookup. The warning registers `ConfigurationService` without
  /// a configuration, which is what makes it the only one for this database; `configuration`
  /// stays `nil`. It runs after the statement, so a closed database never gets here.
  func warnIfOpenedWithoutConfiguration() {
    #if DEBUG
    guard service(ConfigurationService.self) == nil else {
      return
    }
    _ = getService(ConfigurationService.self)
    LoomLog.warning(
      "database opened without DatabaseConfiguration: "
        + "foreign keys, journal mode and migrations are not managed by Loom"
    )
    #endif
  }

  /// Runs `body` and rethrows a constraint failure as the matching `LoomORMError`
  /// (`11-errors.md` §6.1); every other error propagates unchanged.
  func mappingConstraintErrors<R>(
    table: String,
    _ body: @DatabaseActor () async throws -> R
  ) async throws -> R {
    do {
      return try await body()
    } catch {
      if let mapped = LoomORMError.constraintError(from: error, table: table) {
        throw mapped
      }
      throw error
    }
  }

  /// The binder of a key: every key column, in `primaryKeyColumns` order.
  func keyBinder<ID: EntityIdentifier>(_ id: ID) -> ManagedBinder {
    { stmt, index in try id.bind(to: stmt, at: &index) }
  }

  /// The error for an update that returned no row (§6.4).
  ///
  /// Without a version check the row does not exist. With one, `existsByIDSQL` tells a row
  /// whose version differs from a row that is missing; outside a transaction scope that probe
  /// is a second autocommit statement and the answer is best-effort.
  func missingRowError<T: IdentifiedTableRecord>(
    _ type: T.Type,
    id: T.ID,
    versionChecked: Bool
  ) async throws -> LoomORMError {
    let description = String(describing: id)
    guard versionChecked else {
      return .notFound(entity: T.tableName, id: description)
    }
    let found = try await rowCount(T.existsByIDSQL, binder: keyBinder(id))
    return found > 0
      ? .staleEntity(entity: T.tableName, id: description)
      : .notFound(entity: T.tableName, id: description)
  }
}

/// The message of a row write that a `BEFORE` trigger skipped with `RAISE(IGNORE)` (§6.1
/// rule 7). It names the table and nothing of the row.
func skippedByTriggerMessage(_ verb: String, table: String) -> String {
  "\(verb) into \(table) returned no row; a trigger skipped it with RAISE(IGNORE)"
}

/// `ids` without duplicates, in the order of first occurrence (`02-identifiers.md` §6.7 rule 1).
func uniqueKeys<ID: Hashable>(_ ids: some Collection<ID>) -> [ID] {
  var seen = Set<ID>()
  var result: [ID] = []
  for id in ids where seen.insert(id).inserted {
    result.append(id)
  }
  return result
}
