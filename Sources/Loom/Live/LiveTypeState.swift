import LoomCore

extension LiveRegistry {
  /// Per-entity-type state, type-erased (`08-live-objects.md` §3.1). `TypeState<T>` is the only
  /// subclass. Nested types do not inherit the enclosing type's actor, so the attribute is
  /// written on both.
  @DatabaseActor
  class AnyTypeState {
    /// `ObjectIdentifier(T.self)`.
    let typeID: ObjectIdentifier
    /// `T.tableName`, in the schema's spelling once a region was united (`07` §6.14 rule 54).
    var table: String
    /// Union of the regions of every by-id fetch the registry ran for this type, each completed
    /// by `ChangeTracker.complete`. `nil` until the first one; `nil` matches every change.
    var region: DatabaseRegion?
    /// `true` once the relationship loads of a by-id fetch for this type read `table`
    /// (§6.8 rule 32). Never reset.
    var relationshipsReadOwnTable = false
    /// What the type's last fetch threw; `nil` after one that succeeded (§6.3 rule 16).
    var failure: (any Error)?

    init(typeID: ObjectIdentifier, table: String) {
      self.typeID = typeID
      self.table = table
    }

    /// Removes dead entries, then reports whether a live one is left.
    var hasLiveEntries: Bool { false }
    /// `true` while something waits for the next refresh pass. A fixed amount of work.
    var hasDirty: Bool { false }
    /// Marks entries per §6.3 rule 11.
    func mark(for changes: CommittedChanges) {}
    /// Takes what is dirty, fetches those ids with `findRecordingRelationships` under
    /// `recordingReadRegion`, unites the region, and returns the closure that applies the
    /// snapshots on `MainActor`.
    func refresh(on database: Database) async throws -> @MainActor @Sendable () -> Void { {} }
    /// After the `MainActor` hop: marks the entries the hop applied a snapshot to as verified.
    func didApply() {}
    /// After a failure: puts back what `refresh` took.
    func restore() {}

    /// Completes both regions, unites `region` into the type's region, and sets
    /// `relationshipsReadOwnTable` when `relationships` names the type's table. Called inside
    /// the fetch's transaction.
    func unite(_ region: DatabaseRegion, relationships: DatabaseRegion, on database: Database) async throws {
      guard let tracker = database.service(ChangeTracker.self) else {
        throw LoomError.core(.databaseClosed, message: "Database connection closed.")
      }
      let completed = try await tracker.complete(region, on: database)
      let completedRelationships = try await tracker.complete(relationships, on: database)
      // One synchronous step from here on.
      table = tracker.canonicalName(table)
      if self.region == nil {
        self.region = completed
      } else {
        // The region is a union and never shrinks (§6.3 rule 15).
        self.region?.formUnion(completed)
      }
      if completedRelationships.tables[table] != nil {
        relationshipsReadOwnTable = true
      }
    }
  }

  @DatabaseActor
  final class TypeState<T: Identified>: AnyTypeState {
    struct Entry {
      weak var object: Live<T>?
      /// `false` from a registration with `fetchedAt: nil` until a pass has applied a row it
      /// read outside every transaction scope (§6.1 rule 2, §6.10 rule 34).
      var isVerified: Bool
    }

    var entries: [T.ID: Entry] = [:]
    /// rowid → id, maintained when `T.primaryKeyIsRowID`.
    var idsByRowID: [Int64: T.ID] = [:]
    /// Ids waiting for the next refresh pass.
    var dirty: Set<T.ID> = []
    /// Every entry waits for the next refresh pass. Set in place of filling `dirty` when a
    /// batch marks the whole type (§6.3 rule 11).
    var allDirty = false

    /// What the running iteration took and has not applied or given back yet.
    private var taken: (ids: [T.ID], all: Bool)?
    /// The ids whose objects the iteration's apply closure holds a snapshot for.
    private var applied: [T.ID] = []
    /// The entry count after the last purge (§6.2 rule 7).
    private var entryCountAtLastPurge = 0

    init() {
      super.init(typeID: ObjectIdentifier(T.self), table: T.tableName)
    }

    // MARK: Entries

    /// The registered objects among `ids`, and which of them are unverified. A dead entry that
    /// the lookup hits is removed.
    func lookup(_ ids: [T.ID]) -> (objects: [T.ID: Live<T>], unverified: Set<T.ID>) {
      var objects: [T.ID: Live<T>] = [:]
      var unverified: Set<T.ID> = []
      for id in ids {
        guard let entry = entries[id] else {
          continue
        }
        guard let object = entry.object else {
          remove(id)
          continue
        }
        objects[id] = object
        if !entry.isVerified {
          unverified.insert(id)
        }
      }
      return (objects, unverified)
    }

    /// Enters `objects`; see `LiveRegistry.register`.
    func register(
      _ objects: [Live<T>],
      fetchedAt: UInt64?,
      changeCount: UInt64
    ) -> (objects: [T.ID: Live<T>], unverified: Set<T.ID>) {
      var registered: [T.ID: Live<T>] = [:]
      var unverified: Set<T.ID> = []
      for object in objects {
        let id = object.id
        if let entry = entries[id], let existing = entry.object {
          // Another task registered the key first: its instance wins (§6.1 rule 2).
          registered[id] = existing
          if existing !== object, !entry.isVerified {
            unverified.insert(id)
          }
          continue
        }
        entries[id] = Entry(object: object, isVerified: fetchedAt != nil)
        if T.primaryKeyIsRowID, let rowID = T.rowID(of: id) {
          idsByRowID[rowID] = id
        }
        if fetchedAt != changeCount {
          // Seeded, fetched inside a transaction scope, or overtaken by a commit.
          dirty.insert(id)
        }
        registered[id] = object
      }
      if entries.count >= max(16, 2 * entryCountAtLastPurge) {
        purge()
      }
      return (registered, unverified)
    }

    /// The ids among `ids` whose entry has a live object and is unverified.
    func unverified(among ids: Set<T.ID>) -> Set<T.ID> {
      ids.filter { id in
        guard let entry = entries[id], entry.object != nil else {
          return false
        }
        return !entry.isVerified
      }
    }

    private func remove(_ id: T.ID) {
      entries[id] = nil
      dirty.remove(id)
      if T.primaryKeyIsRowID, let rowID = T.rowID(of: id) {
        idsByRowID[rowID] = nil
      }
    }

    /// Removes every entry whose object is gone.
    func purge() {
      for (id, entry) in entries where entry.object == nil {
        remove(id)
      }
      entryCountAtLastPurge = entries.count
    }

    override var hasLiveEntries: Bool {
      purge()
      return !entries.isEmpty
    }

    // MARK: Marking

    override var hasDirty: Bool {
      !entries.isEmpty && (allDirty || !dirty.isEmpty)
    }

    override func mark(for changes: CommittedChanges) {
      guard !entries.isEmpty, !allDirty else {
        return
      }
      guard let region, !changes.everything else {
        allDirty = true
        return
      }
      for (changed, rows) in changes.tables {
        if changed == table {
          guard case .rows(let rowIDs) = rows, T.primaryKeyIsRowID, !relationshipsReadOwnTable else {
            allDirty = true
            return
          }
          for rowID in rowIDs {
            if let id = idsByRowID[rowID] {
              dirty.insert(id)
            }
          }
        } else if region.tables[changed] != nil {
          // A relationship table, or a base table of a view.
          allDirty = true
          return
        }
      }
    }

    // MARK: Refresh

    override func refresh(on database: Database) async throws -> @MainActor @Sendable () -> Void {
      var ids: [T.ID] = []
      if allDirty {
        purge()
        ids = Array(entries.keys)
      } else {
        for id in dirty {
          if entries[id]?.object != nil {
            ids.append(id)
          } else {
            remove(id)
          }
        }
      }
      taken = (ids, allDirty)
      allDirty = false
      dirty = []
      applied = []
      guard !ids.isEmpty else {
        return {}
      }
      let wanted = ids
      let (found, region) = try await database.recordingReadRegion {
        try await database.findRecordingRelationships(T.self, ids: wanted)
      }
      try await unite(region, relationships: found.relationships, on: database)
      var rows: [T.ID: T] = [:]
      rows.reserveCapacity(found.rows.count)
      for row in found.rows {
        rows[row.id] = row
      }
      var updates: [(object: Live<T>, snapshot: T?)] = []
      updates.reserveCapacity(ids.count)
      for id in ids {
        if let object = entries[id]?.object {
          updates.append((object, rows[id]))
          applied.append(id)
        }
      }
      let snapshots = updates
      return {
        for update in snapshots {
          update.object.apply(update.snapshot)
        }
      }
    }

    override func didApply() {
      for id in applied {
        entries[id]?.isVerified = true
      }
      applied = []
      taken = nil
    }

    override func restore() {
      applied = []
      guard let taken else {
        return
      }
      self.taken = nil
      if taken.all {
        allDirty = true
      } else {
        for id in taken.ids where entries[id] != nil {
          dirty.insert(id)
        }
      }
    }
  }
}
