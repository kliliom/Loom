import LoomCore

extension Database {
  /// Returns the live object for `id`, creating it from a fresh fetch if none is registered.
  /// `nil` when no row with `id` exists.
  ///
  /// Called inside `read {}` or `write {}`, the fetch sees that transaction's uncommitted
  /// changes. The new object starts from them and is read again when the outermost scope has
  /// ended, so a rollback leaves it on the committed row, or deleted if there is none.
  ///
  /// Called outside a transaction for a key whose object another task created inside a
  /// transaction or seeded from a row, the call waits until that object has been read again
  /// and then returns it; this holds for every `live` form.
  @MainActor
  public func live<T: Identified>(_ type: T.Type, id: T.ID) async throws -> Live<T>? {
    try await live(T.self, ids: [id]).first
  }

  /// Returns the live object for `row.id`. If none is registered, a new one is seeded from `row`
  /// without waiting for a fetch and is verified against the database by the next refresh pass,
  /// which is scheduled at once. If one is registered it is returned unchanged.
  ///
  /// The verification costs one fetch per call. For a list use the collection form below,
  /// which verifies all of its rows with one.
  @MainActor
  public func live<T: Identified>(_ row: T) async throws -> Live<T> {
    let id = row.id
    let found = try await liveLookup(T.self, ids: [id], fetchingMissing: false)
    await ObservationTestGate.pass(.liveConstruction, self)
    if let registered = found.objects[id] {
      // The hop is made all the same: it is what finds a `close()` that overtook the call.
      _ = try await liveRegister([Live<T>](), fetchedAt: nil)
      return registered
    }
    let seeded = Live(value: row, database: self)
    return try await liveRegister([seeded], fetchedAt: nil)[id] ?? seeded
  }

  /// Live objects for `rows`, in input order: the registered object where one exists, otherwise
  /// a new one seeded from the row. All new objects are entered in one step and verified by one
  /// batched fetch. A key that occurs more than once yields the same object each time, seeded
  /// from its first row. An empty collection returns `[]` without touching the database.
  ///
  /// ```swift
  /// let files = try await db.live(try await db.from(UserFile.self).fetch())
  /// ```
  @MainActor
  public func live<T: Identified>(_ rows: some Collection<T> & Sendable) async throws -> [Live<T>] {
    guard !rows.isEmpty else {
      return []
    }
    var seeds: [T.ID: T] = [:]
    var ids: [T.ID] = []
    ids.reserveCapacity(rows.count)
    for row in rows {
      let id = row.id
      ids.append(id)
      if seeds[id] == nil {
        seeds[id] = row
      }
    }
    let keys = uniqueKeys(ids)
    let found = try await liveLookup(T.self, ids: keys, fetchingMissing: false)
    await ObservationTestGate.pass(.liveConstruction, self)
    var created: [Live<T>] = []
    for key in keys where found.objects[key] == nil {
      if let seed = seeds[key] {
        created.append(Live(value: seed, database: self))
      }
    }
    let entered = try await liveRegister(created, fetchedAt: nil)
    return ids.compactMap { found.objects[$0] ?? entered[$0] }
  }

  /// Live objects for every id, in input order, skipping missing rows. One fetch for the ids
  /// that are not registered yet. An empty collection returns `[]` without touching the
  /// database.
  @MainActor
  public func live<T: Identified>(
    _ type: T.Type,
    ids: some Collection<T.ID> & Sendable
  ) async throws -> [Live<T>] {
    guard !ids.isEmpty else {
      return []
    }
    let keys = uniqueKeys(ids)
    let found = try await liveLookup(T.self, ids: keys, fetchingMissing: true)
    await ObservationTestGate.pass(.liveConstruction, self)
    let created = found.rows.map { Live(value: $0, database: self) }
    let entered = try await liveRegister(created, fetchedAt: found.fetchedAt)
    return ids.compactMap { found.objects[$0] ?? entered[$0] }
  }
}

/// What the first hop of a `live(…)` call brings back to `MainActor`.
struct LiveLookup<T: Identified>: Sendable {
  /// The objects that were registered already.
  var objects: [T.ID: Live<T>]
  /// The rows fetched for the ids without an object; empty for the row forms.
  var rows: [T]
  /// The registry's change count before the fetch; `nil` when the fetch ran inside a
  /// transaction scope, and for the row forms.
  var fetchedAt: UInt64?
}

extension Database {
  /// The first hop of a `live(…)` call (`08-live-objects.md` §6.1 rules 1 and 4): looks every
  /// id up and, with `fetchingMissing`, fetches the rows of those without an object by one
  /// by-id fetch whose region is united into the type's.
  ///
  /// A caller outside every transaction scope first waits for the registered objects that are
  /// unverified, once for all of them (§6.10 rule 34). A caller inside one gets them as they
  /// are: the pass that would verify them waits for the caller's own scope.
  func liveLookup<T: Identified>(_ type: T.Type, ids: [T.ID], fetchingMissing: Bool) async throws -> LiveLookup<T> {
    let inTransaction = isInTransaction
    var registry = try LiveRegistry.resolve(on: self)
    var found = registry.lookup(T.self, ids: ids)
    while !inTransaction, !found.unverified.isEmpty {
      try await registry.waitUntilVerified(T.self, ids: found.unverified)
      registry = try LiveRegistry.resolve(on: self)
      found = registry.lookup(T.self, ids: ids)
    }
    let missing = ids.filter { found.objects[$0] == nil }
    guard fetchingMissing, !missing.isEmpty else {
      return LiveLookup(objects: found.objects, rows: [], fetchedAt: nil)
    }
    let changeCount = registry.changeCount
    let state = registry.state(T.self)
    let rows = try await read { db in
      try await db.cached {
        let (fetched, region) = try await db.recordingReadRegion {
          try await db.findRecordingRelationships(T.self, ids: missing)
        }
        // Still inside the transaction, outside the recording scope.
        try await state.unite(region, relationships: fetched.relationships, on: db)
        return fetched.rows
      }
    }
    return LiveLookup(objects: found.objects, rows: rows, fetchedAt: inTransaction ? nil : changeCount)
  }

  /// The last hop of a `live(…)` call: enters the objects the call constructed and returns the
  /// registered instance per id (§6.1 rule 2). Resolves the registry again, so a `close()`
  /// that ran since the first hop makes the call throw `LoomError.core(.databaseClosed)`.
  func liveRegister<T: Identified>(_ objects: [Live<T>], fetchedAt: UInt64?) async throws -> [T.ID: Live<T>] {
    let inTransaction = isInTransaction
    let registry = try LiveRegistry.resolve(on: self)
    let entered = registry.register(objects, fetchedAt: fetchedAt)
    if !inTransaction, !entered.unverified.isEmpty {
      // Another call's instance won the race and is unverified.
      try await registry.waitUntilVerified(T.self, ids: entered.unverified)
    }
    return entered.objects
  }
}
