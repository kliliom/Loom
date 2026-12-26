import LoomCore

extension Database {
  /// Observes the result of `fetch`, delivering every refetch. The region is whatever `fetch`
  /// reads: any mix of `find`, `Query.fetch`, raw `db.query`, joins, aggregates and views.
  ///
  /// `fetch` runs inside a deferred transaction and must only read.
  public nonisolated func observe<V: Sendable>(
    _ fetch: @escaping @DatabaseActor @Sendable (Database) async throws -> V
  ) -> ValueObservation<V> {
    ValueObservation(database: self, fetch: { db in (try await fetch(db), nil) }, isDuplicate: nil)
  }

  /// Observes the result of `fetch`, suppressing values equal to the last one delivered.
  ///
  /// ```swift
  /// func watch(_ id: UserFile.ID, in db: Database) async throws {
  ///   for try await current in db.observe({ db in try await db.find(UserFile.self, id: id) }) {
  ///     print(current?.size ?? 0)
  ///   }
  /// }
  /// ```
  ///
  /// `fetch` runs inside a deferred transaction and must only read.
  public nonisolated func observe<V: Sendable & Equatable>(
    _ fetch: @escaping @DatabaseActor @Sendable (Database) async throws -> V
  ) -> ValueObservation<V> {
    ValueObservation(database: self, fetch: { db in (try await fetch(db), nil) }, isDuplicate: { $0 == $1 })
  }

  /// Observes an `Identified` row by primary key, relationships loaded; emits `nil` while no row
  /// has the key. Where the key is the table's rowid and no relationship of the type reads the
  /// type's own table, the observer refetches when that row or a table of its relationships
  /// changes, and not when another row of its table does. For every other key, for a type whose
  /// relationships read its own table (`Node.children: [Node]`) and for views it refetches
  /// when the table changes.
  public nonisolated func observe<T: Identified>(_ type: T.Type, id: T.ID) -> ValueObservation<T?> {
    var rowFilter: RowFilter?
    if T.primaryKeyIsRowID, let rowID = T.rowID(of: id) {
      rowFilter = RowFilter(table: T.tableName, rowIDs: [rowID])
    }
    return ValueObservation(
      database: self,
      fetch: { db in
        let found = try await db.findRecordingRelationships(T.self, ids: [id])
        return (found.rows.first, found.relationships)
      },
      isDuplicate: { $0 == $1 },
      rowFilter: rowFilter
    )
  }

  /// Treats `tables` as changed by a committed transaction. Use after writes Loom cannot see:
  /// another connection, another process, a `WITHOUT ROWID` table, a row removed by a
  /// `REPLACE` conflict, or a virtual table that keeps its data outside shadow tables. Names
  /// are matched without regard to ASCII case. No-op when nothing on this database is observed.
  ///
  /// The call takes effect immediately, also inside a transaction; the refetches then wait
  /// until that transaction has ended.
  public func notifyChanges(tables: [String]) {
    guard let tracker = service(ChangeTracker.self) else {
      return
    }
    var changes = CommittedChanges()
    for table in tables {
      changes.tables[tracker.canonicalName(table)] = .all
    }
    if !changes.isEmpty {
      tracker.report(changes)
    }
  }

  /// `notifyChanges(tables:)` with the table or view names of `types`.
  public func notifyChanges(in types: any Record.Type...) {
    notifyChanges(tables: types.map { $0.tableName })
  }
}

extension QueryProtocol {
  /// Observes `fetch(on:)`. Delivers after every relevant commit; rows are not compared.
  ///
  /// - Parameter database: overrides the bound database; an unbound query observed without
  ///   one fails with `LoomORMError.unboundQuery` on the first `next()`.
  public func observe(on database: Database? = nil) -> ValueObservation<[Row]> {
    let query = self
    return ValueObservation(
      database: database ?? storage.core.database,
      fetch: { db in (try await query.fetch(on: db), nil) },
      isDuplicate: nil
    )
  }
}

extension QueryProtocol where Row: Equatable {
  /// Observes `fetch(on:)`, suppressing emissions whose rows equal the last delivered rows.
  ///
  /// - Parameter database: overrides the bound database; an unbound query observed without
  ///   one fails with `LoomORMError.unboundQuery` on the first `next()`.
  public func observe(on database: Database? = nil) -> ValueObservation<[Row]> {
    let query = self
    return ValueObservation(
      database: database ?? storage.core.database,
      fetch: { db in (try await query.fetch(on: db), nil) },
      isDuplicate: { $0 == $1 }
    )
  }
}
