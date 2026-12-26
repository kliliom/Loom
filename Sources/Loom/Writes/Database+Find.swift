import LoomCore

extension Database {
  /// Returns the row of `type` with key `id`, relationships loaded, or `nil`.
  ///
  /// Executes `T.selectByIDSQL`, then `T.loadRelationships(into:on:)`. For a type with
  /// relationships both run in one deferred transaction so they see one snapshot; a transaction
  /// the calling task is already in is used as it is, without a savepoint; a type without
  /// relationships is one statement and opens nothing.
  /// `T` may be a table or a view with a key.
  public func find<T: Identified>(_ type: T.Type, id: T.ID) async throws -> T? {
    try await cached {
      if T.hasRelationships, !isInTransaction {
        return try await transaction(kind: .deferred) { db in try await db.loadedRow(T.self, id: id) }
      }
      return try await loadedRow(T.self, id: id)
    }
  }

  /// Like ``find(_:id:)`` but throws `LoomORMError.notFound(entity: T.tableName, id: "\(id)")`
  /// when there is no row.
  public func require<T: Identified>(_ type: T.Type, id: T.ID) async throws -> T {
    guard let row = try await find(T.self, id: id) else {
      throw LoomORMError.notFound(entity: T.tableName, id: String(describing: id))
    }
    return row
  }

  /// `true` when a row of `type` has key `id`. One statement (`T.existsByIDSQL`), no transaction,
  /// no decoding beyond the row count.
  public func exists<T: Identified>(_ type: T.Type, id: T.ID) async throws -> Bool {
    try await rowCount(T.existsByIDSQL, binder: keyBinder(id)) > 0
  }

  /// Fetches the rows whose keys are in `ids`, relationships loaded.
  ///
  /// Results are in the order of `ids` (first occurrence), without duplicates; ids with no
  /// row are omitted. Empty `ids` returns `[]` without touching the database. Chunked at
  /// 500 ids per statement. All chunks and the relationship batches run in one deferred
  /// transaction; inside a transaction of the caller they simply run in it.
  ///
  /// `ids` crosses to `DatabaseActor`, so the collection must be `Sendable`. Every standard
  /// collection of ids is: `[T.ID]`, `Set<T.ID>`, `ArraySlice<T.ID>`, a dictionary's `keys`.
  public func find<T: Identified>(_ type: T.Type, ids: some Collection<T.ID> & Sendable) async throws -> [T] {
    let keys = uniqueKeys(ids)
    let chunks = InListSQL.chunks(keys)
    guard !chunks.isEmpty else {
      return []
    }
    return try await cached {
      // One chunk of a type without relationships is a single statement and opens nothing.
      if chunks.count > 1 || T.hasRelationships, !isInTransaction {
        return try await transaction(kind: .deferred) { db in
          try await db.loadedRows(T.self, keys: keys, chunks: chunks)
        }
      }
      return try await loadedRows(T.self, keys: keys, chunks: chunks)
    }
  }

  /// `selectByIDSQL`, then the relationships of the row it found.
  private func loadedRow<T: Identified>(_ type: T.Type, id: T.ID) async throws -> T? {
    var rows = try await decodedRows(T.selectByIDSQL, as: T.self, binder: keyBinder(id))
    if rows.count > 1 {
      // A view's key is a declaration SQLite does not enforce (`02` §6.13 rule 2): the first
      // row SQLite produced is the result.
      ViewKeyFault.report(T.self)
      rows.removeSubrange(1...)
    }
    try await T.loadRelationships(into: &rows, on: self)
    return rows.first
  }

  /// `find(_:ids:)` with one difference: `T.loadRelationships(into:on:)` runs inside a nested
  /// `recordingReadRegion`, and the region of that scope is returned with the rows. The region
  /// is empty when no row was found and when `T` has no relationships. `observe(_:id:)` and
  /// `LiveRegistry` fetch by id through it (`07-observation.md` §6.9 rule 34). Needs change
  /// tracking installed.
  func findRecordingRelationships<T: Identified>(
    _ type: T.Type,
    ids: some Collection<T.ID> & Sendable
  ) async throws -> (rows: [T], relationships: DatabaseRegion) {
    let keys = uniqueKeys(ids)
    let chunks = InListSQL.chunks(keys)
    guard !chunks.isEmpty else {
      return ([], DatabaseRegion())
    }
    return try await cached {
      if chunks.count > 1 || T.hasRelationships, !isInTransaction {
        return try await transaction(kind: .deferred) { db in
          try await db.loadedRowsRecordingRelationships(T.self, keys: keys, chunks: chunks)
        }
      }
      return try await loadedRowsRecordingRelationships(T.self, keys: keys, chunks: chunks)
    }
  }

  /// Every chunk, then one relationship load over the union, in the order of `keys`.
  private func loadedRows<T: Identified>(_ type: T.Type, keys: [T.ID], chunks: [[T.ID]]) async throws -> [T] {
    var ordered = try await keyedRows(T.self, keys: keys, chunks: chunks)
    try await T.loadRelationships(into: &ordered, on: self)
    return ordered
  }

  /// `loadedRows` with the relationship load in a recording scope of its own.
  private func loadedRowsRecordingRelationships<T: Identified>(
    _ type: T.Type,
    keys: [T.ID],
    chunks: [[T.ID]]
  ) async throws -> (rows: [T], relationships: DatabaseRegion) {
    var ordered = try await keyedRows(T.self, keys: keys, chunks: chunks)
    guard T.hasRelationships, !ordered.isEmpty else {
      return (ordered, DatabaseRegion())
    }
    let (_, region) = try await recordingReadRegion {
      try await T.loadRelationships(into: &ordered, on: self)
    }
    return (ordered, region)
  }

  /// The rows of every chunk, in the order of `keys`, relationships not loaded.
  private func keyedRows<T: Identified>(_ type: T.Type, keys: [T.ID], chunks: [[T.ID]]) async throws -> [T] {
    var found: [T.ID: T] = [:]
    found.reserveCapacity(keys.count)
    for chunk in chunks {
      let sql = InListSQL.select(T.self, columns: T.primaryKeyColumns, count: chunk.count)
      let rows = try await decodedRows(sql, as: T.self) { stmt, index in
        for key in chunk {
          try key.bind(to: stmt, at: &index)
        }
      }
      for row in rows where found[row.id] == nil {
        // A view may yield several rows per key; the first one SQLite produced is kept.
        found[row.id] = row
      }
    }
    return keys.compactMap { found[$0] }
  }
}

/// The DEBUG fault for a view whose declared key matched several rows, logged once per type.
/// It names the view and its key columns and never the key value, which is stored data.
@DatabaseActor
private enum ViewKeyFault {
  private static var reported: Set<ObjectIdentifier> = []

  static func report<T: Identified>(_ type: T.Type) {
    guard reported.insert(ObjectIdentifier(T.self)).inserted else {
      return
    }
    LoomLog.warning(
      "\(T.tableName): several rows share one value of the declared key "
        + "(\(T.primaryKeyColumns.joined(separator: ", "))); find returns the first"
    )
  }
}
