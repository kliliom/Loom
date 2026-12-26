import LoomCore

extension Database {
  /// Writes every updatable column of `row` back to the row with the same key.
  ///
  /// Executes `T.updateSQL` with `T.updateBinder(row)`. With `@Column(version: true)` the
  /// statement also requires the stored version to equal `row`'s and increments it; the returned
  /// row carries the new version, and only that returned value can be updated again without a
  /// `.staleEntity`. Without a version column the last write wins.
  ///
  /// A type with nothing to update (every column is a key column or `update: false`, and there
  /// is no version column) executes a `SELECT` instead: the stored row is returned and nothing
  /// is written.
  ///
  /// - Throws: `LoomORMError.notFound` when no row has `row.id`; `.staleEntity` when the row
  ///   exists but its version differs; constraint errors as for `insert`. A decoding error of
  ///   the returned row is thrown after the row was written: it is the one error after which
  ///   the write may be in place.
  public func update<T: IdentifiedTableRecord>(_ row: T) async throws -> T {
    try await mappingConstraintErrors(table: T.tableName) {
      try await cached {
        let rows = try await decodedRows(T.updateSQL, as: T.self, binder: T.updateBinder(row))
        if let updated = rows.first {
          return updated
        }
        throw try await missingRowError(T.self, id: row.id, versionChecked: T.versionColumn != nil)
      }
    }
  }

  /// Applies `patch` to the row with key `id` and returns the updated row.
  ///
  /// Renders `UPDATE "t" SET <assignments> [, "v" = "t"."v" + 1] WHERE <pk> [AND "t"."v" = ?] RETURNING …`
  /// from `patch.assignments`. An empty patch writes nothing and returns the current row.
  ///
  /// - Parameters:
  ///   - id: The key of the row to update.
  ///   - patch: The columns to write; a field left `.unset` keeps its stored value.
  ///   - expectedVersion: For types with a version column, the version the caller last
  ///     saw. `nil` (the default) skips the check but still increments the column, so full-row
  ///     updaters holding an older snapshot notice the change. Non-nil on a type without a version
  ///     column throws `.unsupported`.
  /// - Throws: `.notFound`; `.staleEntity` when `expectedVersion` is given and does not match;
  ///   constraint errors as for `insert`. A decoding error of the returned row is thrown after
  ///   the row was written.
  public func update<P: PatchProtocol>(
    _ id: P.OwningRecord.ID,
    _ patch: P,
    expectedVersion: Int? = nil
  ) async throws -> P.OwningRecord where P.OwningRecord: IdentifiedTableRecord {
    typealias T = P.OwningRecord
    let table = quotedSQLIdentifier(T.tableName)
    let version = T.versionColumn.map { quotedSQLIdentifier($0) }
    if expectedVersion != nil, version == nil {
      throw LoomORMError.unsupported("\(T.tableName) has no version column")
    }
    let versionPredicate = version.map { " AND \(table).\($0) = ?" } ?? ""
    let assignments = patch.assignments

    // Nothing is set: no `UPDATE` and no bump. The current row is read, with the version
    // predicate when the caller gave one (§6.5).
    var sql: String
    if assignments.isEmpty {
      sql = T.selectByIDSQL
      if expectedVersion != nil {
        sql += versionPredicate
      }
    } else {
      sql = "UPDATE \(table) SET " + assignments.map { "\($0.column) = ?" }.joined(separator: ", ")
      if let version {
        sql += ", \(version) = \(table).\(version) + 1"
      }
      sql += " WHERE \(T.primaryKeyPredicate)"
      if expectedVersion != nil {
        sql += versionPredicate
      }
      sql += " RETURNING \(T.selectList)"
    }

    let binder: ManagedBinder = { stmt, index in
      for assignment in assignments {
        try assignment.binder(stmt, &index)
      }
      try id.bind(to: stmt, at: &index)
      if let expectedVersion {
        try expectedVersion.bind(to: stmt, at: &index)
      }
    }
    return try await mappingConstraintErrors(table: T.tableName) {
      try await cached {
        let rows = try await decodedRows(sql, as: T.self, binder: binder)
        if let updated = rows.first {
          return updated
        }
        throw try await missingRowError(T.self, id: id, versionChecked: expectedVersion != nil)
      }
    }
  }

  /// Builds a patch in `build` and applies it to the row with key `id`.
  ///
  /// `build` runs synchronously, in the caller's isolation, before any database work. The
  /// `isolation` parameter is what makes that true: it makes this method run on the caller's
  /// actor instead of `DatabaseActor`, so the closure is never sent anywhere and may read
  /// actor-isolated or non-`Sendable` state. The finished patch, a `Sendable` value, is then
  /// passed to ``update(_:_:expectedVersion:)``. Callers never write `isolation:`.
  ///
  /// This overload infers the entity from an `EntityID` key:
  ///
  /// ```swift
  /// func resize(_ id: UserFile.ID, in db: Database) async throws -> UserFile {
  ///   try await db.update(id) { $0.size = .set(4096) }
  /// }
  ///
  /// // The closure may read main-actor state: it runs where the call is written.
  /// @MainActor
  /// final class FileEditor {
  ///   var editedSize = 0
  ///
  ///   func save(_ id: UserFile.ID, to db: Database) async throws {
  ///     _ = try await db.update(id) { $0.size = .set(self.editedSize) }
  ///   }
  /// }
  /// ```
  ///
  /// The entity is the one the key's *type* names: an `EntityID<File, UUID>` addresses `File`,
  /// whichever property it was read from. A table that uses another record's id as its own key
  /// (`struct FileNote { var id: File.ID … }`) has `FileNote.ID == File.ID`, so
  /// `db.update(note.id) { … }` builds a `File.Patch` and updates the `file` table.
  /// For such a table write `db.update(FileNote.self, id: note.id) { … }`.
  ///
  /// Semantics and errors are those of ``update(_:_:expectedVersion:)``.
  ///
  /// - Parameters:
  ///   - id: The key of the row to update; its type names the entity.
  ///   - expectedVersion: The version the caller last saw, or `nil` to skip the check.
  ///   - isolation: The caller's isolation, filled in by the compiler.
  ///   - build: Sets the fields to write on an empty patch. Called once, before any database work.
  public func update<T: IdentifiedTableRecord, Raw: Bindable & Hashable>(
    _ id: EntityID<T, Raw>,
    expectedVersion: Int? = nil,
    isolation: isolated (any Actor)? = #isolation,
    _ build: (inout T.Patch) -> Void
  ) async throws -> T where T.ID == EntityID<T, Raw> {
    var patch = T.Patch()
    build(&patch)
    return try await update(id, patch, expectedVersion: expectedVersion)
  }

  /// Builds a patch in `build` and applies it to the row of `type` with key `id`.
  ///
  /// The explicit-type form: for bare (`Int`, `String`) and composite keys, where the key type
  /// does not name the entity, and for a table whose key is another record's id, where the key
  /// type names that other record. `build` runs synchronously in the caller's isolation, before
  /// any database work, as in the form that takes an `EntityID`. Semantics and errors are those of
  /// ``update(_:_:expectedVersion:)``.
  ///
  /// - Parameters:
  ///   - type: The table record to update.
  ///   - id: The key of the row to update.
  ///   - expectedVersion: The version the caller last saw, or `nil` to skip the check.
  ///   - isolation: The caller's isolation, filled in by the compiler.
  ///   - build: Sets the fields to write on an empty patch. Called once, before any database work.
  public func update<T: IdentifiedTableRecord>(
    _ type: T.Type,
    id: T.ID,
    expectedVersion: Int? = nil,
    isolation: isolated (any Actor)? = #isolation,
    _ build: (inout T.Patch) -> Void
  ) async throws -> T {
    var patch = T.Patch()
    build(&patch)
    return try await update(id, patch, expectedVersion: expectedVersion)
  }
}
