import Foundation
@_spi(Testing) import LoomCore
import LoomTesting
import Testing

@testable import Loom

/// Raw statements, `REPLACE` conflicts, empty commits, virtual tables and dropped tables
/// (`07-observation.md` §6.7, §6.13).
extension ObservationEmissionTests {
  // MARK: Truncate path

  /// Requirement 14: change tracking defeats the truncate optimisation.
  @Test func rawDeleteWithoutWhereEmitsAnEmptyList() async throws {
    let db = try await ObSupport.open()
    defer { db.close() }
    let rows = try await ObSupport.insertUserFile(on: db)
    _ = try await db.insert(UserFile.Draft(userID: rows.user.id, fileID: rows.file.id, size: 20, count: 2))
    let userFiles = Collector(db.from(UserFile.self).observe())
    #expect(try await userFiles.values(atLeast: 1).last?.count == 2)
    await ObsSupport.settle(db)

    let tracker = try #require(db.service(ChangeTracker.self))
    let recorded = tracker.recordedRowChanges
    let delta = try await ObSupport.delta(db) { try await db.exec(raw: "DELETE FROM user_file") }
    #expect(delta.yields == 1)
    // Row by row: both deletes were reported.
    #expect(tracker.recordedRowChanges == recorded + 2)
    #expect(try await userFiles.values(atLeast: 2).last == [])
  }

  // MARK: REPLACE conflicts (§6.7)

  /// SQLite does not report the row a `REPLACE` conflict removes: a table-level observer refetches because of the
  /// replacing row, a rowid-filtered observer of the removed row does not until `notifyChanges`.
  private static func replaceConflict<T: IdentifiedTableRecord>(
    _ type: T.Type,
    removing removed: T.ID,
    by statement: String,
    on db: Database
  ) async throws {
    let table = Collector(db.observe { db in try await db.from(T.self).fetch() })
    let row = Collector(db.observe(T.self, id: removed))
    #expect(try await table.values(atLeast: 1).last?.map(\.id).contains(removed) == true)
    #expect(try await row.values(atLeast: 1).last??.id == removed)
    await ObsSupport.settle(db)
    #expect(ObSupport.observers(db).compactMap(\.rowFilter) == [RowFilter(table: T.tableName, rowIDs: [1])])

    // The statement and the refetch of the table-level observer.
    let delta = try await ObSupport.delta(db) { try await db.exec(raw: statement) }
    #expect(delta == ObDelta(statements: 2, yields: 1))
    #expect(try await table.values(atLeast: 2).last?.map(\.id).contains(removed) == false)
    #expect(try await db.find(T.self, id: removed) == nil)
    #expect(row.count == 1)

    // Both refetch; the row observer delivers `nil`, the table-level one an equal value.
    let notified = await ObSupport.delta(db) { db.notifyChanges(tables: [T.tableName]) }
    #expect(notified == ObDelta(statements: 2, yields: 1))
    #expect(try await row.values(atLeast: 2).last == .some(nil))
  }

  @Test func rawReplaceIntoRemovesARowUnreported() async throws {
    let db = try await ObSupport.open()
    defer { db.close() }
    let first = try await db.insert(ObAccount.Draft(email: "a@x", name: "a"))
    _ = try await db.insert(ObAccount.Draft(email: "b@x", name: "b"))
    #expect(first.id == 1)

    // The conflict on `email` removes rowid 1; the replacement gets a new rowid.
    try await Self.replaceConflict(
      ObAccount.self,
      removing: first.id,
      by: #"REPLACE INTO "ob_account" ("email", "name") VALUES ('a@x', 'new')"#,
      on: db
    )
    #expect(try await db.from(ObAccount.self).order(\.id).fetch().map(\.id) == [2, 3])
  }

  @Test func rawUpdateOrReplaceRemovesARowUnreported() async throws {
    let db = try await ObSupport.open()
    defer { db.close() }
    let first = try await db.insert(ObAccount.Draft(email: "a@x", name: "a"))
    _ = try await db.insert(ObAccount.Draft(email: "b@x", name: "b"))

    try await Self.replaceConflict(
      ObAccount.self,
      removing: first.id,
      by: #"UPDATE OR REPLACE "ob_account" SET "email" = 'a@x' WHERE "id" = 2"#,
      on: db
    )
    #expect(try await db.from(ObAccount.self).fetch().map(\.id) == [2])
  }

  @Test func plainInsertIntoAnOnConflictReplaceTableRemovesARowUnreported() async throws {
    let db = try await ObSupport.open()
    defer { db.close() }
    try await db.exec(raw: ObSupport.plainAccountDDL)
    try await db.exec(raw: #"INSERT INTO "ob_plain_account" ("email", "name") VALUES ('a@x', 'a'), ('b@x', 'b')"#)

    try await Self.replaceConflict(
      ObPlainAccount.self,
      removing: 1,
      by: #"INSERT INTO "ob_plain_account" ("email", "name") VALUES ('a@x', 'new')"#,
      on: db
    )
    #expect(try await ObSupport.integers(#"SELECT "id" FROM "ob_plain_account" ORDER BY "id""#, on: db) == [2, 3])
  }

  // MARK: Empty commits

  @Test func emptyCommitsDeliverNothing() async throws {
    let db = try await ObSupport.open()
    defer { db.close() }
    let names = Collector(db.observe { db in try await db.from(User.self).fetch().map(\.name) })
    try await names.values(atLeast: 1)

    // SQLite calls no commit hook for a deferred transaction that never wrote.
    let read = try await ObSupport.delta(db) {
      _ = try await db.read { db in try await db.from(User.self).fetchCount() }
    }
    #expect(read == ObDelta(statements: 1, yields: 0))

    // It calls it for an immediate transaction that wrote nothing; the empty batch is dropped.
    let write = try await ObSupport.delta(db) {
      _ = try await db.write { db in try await db.from(User.self).fetchCount() }
    }
    #expect(write == ObDelta(statements: 1, yields: 0))
    #expect(names.values == [[]])
  }

  // MARK: Virtual tables (§6.13)

  @Test func fts5TableIsObservedThroughItsShadowTables() async throws {
    let db = try await ObSupport.openWithVirtualTables()
    defer { db.close() }
    let matches = Collector(db.observe { db in try await ObSupport.matches("ob_note_fts", "hello", on: db) })
    #expect(try await matches.values(atLeast: 1) == [[]])
    await ObsSupport.settle(db)
    let region = try #require(ObSupport.observers(db).first?.region)
    #expect(
      Set(region.tables.keys) == [
        "ob_note_fts", "ob_note_fts_config", "ob_note_fts_content", "ob_note_fts_data", "ob_note_fts_docsize",
        "ob_note_fts_idx",
      ]
    )

    let inserted = try await ObSupport.delta(db) {
      try await db.exec(raw: #"INSERT INTO "ob_note_fts" (body) VALUES ('hello world')"#)
    }
    #expect(inserted.yields == 1)
    #expect(try await matches.values(atLeast: 2).last == [1])

    let deleted = try await ObSupport.delta(db) {
      try await db.exec(raw: #"DELETE FROM "ob_note_fts" WHERE rowid = 1"#)
    }
    #expect(deleted.yields == 1)
    #expect(try await matches.values(atLeast: 3).last == [])
  }

  /// §6.13 rule 53: an external-content table is observed through the index its triggers write.
  @Test func externalContentFTS5TableIsObservedThroughItsIndex() async throws {
    let db = try await ObSupport.openWithVirtualTables()
    defer { db.close() }
    let matches = Collector(db.observe { db in try await ObSupport.matches("ob_ext", "hello", on: db) })
    #expect(try await matches.values(atLeast: 1) == [[]])

    let delta = try await ObSupport.delta(db) {
      try await db.exec(raw: #"INSERT INTO "ob_note" ("id", "body") VALUES (7, 'hello there')"#)
    }
    #expect(delta.yields == 1)
    #expect(try await matches.values(atLeast: 2).last == [7])
  }

  @Test func rtreeIsObservedThroughItsShadowTables() async throws {
    let db = try await ObSupport.openWithVirtualTables()
    defer { db.close() }
    let ids = Collector(db.observe { db in try await ObSupport.integers(#"SELECT "id" FROM "ob_rt""#, on: db) })
    #expect(try await ids.values(atLeast: 1) == [[]])
    await ObsSupport.settle(db)
    let region = try #require(ObSupport.observers(db).first?.region)
    #expect(Set(region.tables.keys) == ["ob_rt", "ob_rt_node", "ob_rt_parent", "ob_rt_rowid"])

    let delta = try await ObSupport.delta(db) {
      try await db.exec(raw: #"INSERT INTO "ob_rt" (id, min_x, max_x) VALUES (4, 0.0, 1.0)"#)
    }
    #expect(delta.yields == 1)
    #expect(try await ids.values(atLeast: 2).last == [4])
  }

  /// An ordinary table that only shares a virtual table's prefix is left alone.
  @Test func tableSharingAVirtualTablesPrefixIsNotItsShadow() async throws {
    let db = try await ObSupport.openWithVirtualTables()
    defer { db.close() }
    let lines = Collector(
      db.observe { db in try await ObSupport.integers(#"SELECT "id" FROM "ob_note_fts_log""#, on: db) }
    )
    #expect(try await lines.values(atLeast: 1) == [[]])
    await ObsSupport.settle(db)
    #expect(ObSupport.observers(db).first?.region?.tables.keys.sorted() == ["ob_note_fts_log"])

    // The write to the FTS5 table and nothing else.
    let other = try await ObSupport.delta(db) {
      try await db.exec(raw: #"INSERT INTO "ob_note_fts" (body) VALUES ('hello world')"#)
    }
    #expect(other == ObDelta(statements: 1, yields: 0))

    let own = try await ObSupport.delta(db) {
      try await db.exec(raw: #"INSERT INTO "ob_note_fts_log" ("line") VALUES ('x')"#)
    }
    #expect(own == ObDelta(statements: 2, yields: 1))
  }

  // MARK: Dropped tables (§6.7)

  /// `12` §6.2 rule 16: SQLite deletes the rows of a dropped table one by one when other tables reference it, and
  /// the foreign-key actions of those deletes are reported.
  @Test func droppedParentTableEmitsForAnObserverOfTheChild() async throws {
    let db = try await ObSupport.open()
    defer { db.close() }
    let parent = try await db.insert(ObParent.Draft(name: "p"))
    let child = try await db.insert(ObChild.Draft(parentID: parent.id, label: "c"))
    let children = Collector(db.from(ObChild.self).observe())
    #expect(try await children.values(atLeast: 1) == [[child]])
    #expect(try await Support.scalar(Int.self, "PRAGMA foreign_keys", on: db) == 1)

    let delta = try await ObSupport.delta(db) { try await db.exec(raw: #"DROP TABLE "ob_parent""#) }
    #expect(delta == ObDelta(statements: 2, yields: 1))
    #expect(try await children.values(atLeast: 2).last == [])
  }

  /// The observers of the dropped-child cases: one of the hand-written child, one of `user`, each counting the runs
  /// of its fetch.
  private struct DroppedChild {
    var db: Database
    var children: Collector<[Int]>
    var users: Collector<[String]>
    var childFetches = ObCounter()
    var userFetches = ObCounter()

    @DatabaseActor
    init() async throws {
      let db = try await ObSupport.open()
      try await db.exec(raw: ObSupport.deferredChildDDL)
      let user = try await db.insert(User.Draft(name: "ada"))
      try await db.exec(raw: #"INSERT INTO "ob_deferred_child" ("user_id") VALUES (?)"#, binding: user.id.rawValue)
      let childFetches = ObCounter()
      let userFetches = ObCounter()
      self.db = db
      self.childFetches = childFetches
      self.userFetches = userFetches
      children = Collector(
        db.observe { db in
          childFetches.increment()
          return try await ObSupport.integers(#"SELECT "id" FROM "ob_deferred_child""#, on: db)
        }
      )
      users = Collector(
        db.observe { db in
          userFetches.increment()
          return try await db.from(User.self).fetch().map(\.name)
        }
      )
      try await children.values(atLeast: 1)
      try await users.values(atLeast: 1)
      await ObsSupport.settle(db)
    }
  }

  @Test func droppedChildTableWithAPendingViolationEndsItsObserver() async throws {
    let fixture = try await DroppedChild()
    let db = fixture.db
    defer { db.close() }

    try await db.write { db in
      try await db.exec(raw: #"INSERT INTO "ob_deferred_child" ("user_id") VALUES (999)"#)
      try await db.exec(raw: #"DROP TABLE "ob_deferred_child""#)
    }
    // The commit succeeded: the violation went with the table.
    try await fixture.children.end()
    let error = try #require(fixture.children.error)
    #expect(String(describing: error).contains("no such table: ob_deferred_child"))
    await ObsSupport.settle(db)
    #expect(fixture.childFetches.value == 2)
    #expect(fixture.userFetches.value == 1)
    #expect(fixture.users.values == [["ada"]])
    #expect(ObSupport.observers(db).count == 1)
  }

  @Test func droppedChildTableWithoutAViolationMarksNobody() async throws {
    let fixture = try await DroppedChild()
    let db = fixture.db
    defer { db.close() }

    let delta = try await ObSupport.delta(db) {
      try await db.write { db in
        try await db.exec(raw: #"DROP TABLE "ob_deferred_child""#)
      }
    }
    #expect(delta == ObDelta(statements: 1, yields: 0))
    #expect(fixture.childFetches.value == 1)
    #expect(fixture.userFetches.value == 1)
    #expect(!fixture.children.isFinished)
    #expect(ObSupport.observers(db).count == 2)
  }
}
