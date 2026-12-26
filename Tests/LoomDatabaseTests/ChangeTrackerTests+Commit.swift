import Foundation
@_spi(Testing) import LoomCore
import LoomTesting
import Testing

@testable import Loom

/// `07-observation.md` §11, `ChangeTrackerTests`: commits that fail, names and table kinds.
extension ChangeTrackerTests {
  // MARK: Commits that fail (§6.3 rule 19)

  /// A commit that fails after its hook. The failure itself cannot be produced in a test, so the two callbacks are
  /// called on the tracker in the order SQLite calls them, inside a `write {}` whose body then throws.
  ///
  /// The live-object part of the case (a live `UserFile` is fetched once and assigns nothing) is
  /// `ChangeTrackerLiveTests.commitHookFollowedByRollbackFetchesALiveObjectOnce`.
  @Test func commitHookFollowedByRollback() async throws {
    struct Failure: Error {}

    let db = try await ObsSupport.open()
    defer { db.close() }
    let user = try await db.insert(User.Draft(name: "ada"))
    let file = try await db.insert(File.Draft(path: "/a"))
    let draft = UserFile.Draft(userID: user.id, fileID: file.id, size: 1, count: 1)

    let deduplicating = Collector(db.observe { db in try await db.from(UserFile.self).fetch().map(\.size) })
    let including = Collector(
      db.observe { db in try await db.from(UserFile.self).fetch().map(\.size) }.includingDuplicates()
    )
    #expect(try await deduplicating.values(atLeast: 1) == [[]])
    #expect(try await including.values(atLeast: 1) == [[]])
    await ObsSupport.settle(db)
    let tracker = CtSupport.tracker(db)

    // What the insert costs when the transaction simply rolls back: no refetch (Requirement 3).
    var count = ObsSupport.statementCount(db)
    await #expect(throws: Failure.self) {
      try await db.write { db in
        _ = try await db.insert(draft)
        throw Failure()
      }
    }
    await ObsSupport.settle(db)
    let insertCost = ObsSupport.statementCount(db) - count
    #expect(insertCost > 0)

    count = ObsSupport.statementCount(db)
    let yields = ObsSupport.yieldCount(db)
    await #expect(throws: Failure.self) {
      try await db.write { db in
        _ = try await db.insert(draft)
        #expect(tracker.buffer.frames.first?["user_file"] != nil)
        tracker.connectionWillCommit()
        #expect(tracker.buffer.frames == [[:]])
        tracker.connectionDidRollback()
        #expect(tracker.buffer.frames == [[:]])
        throw Failure()
      }
    }
    #expect(tracker.buffer.frames == [[:]])
    await ObsSupport.settle(db)

    // The batch was delivered and cannot be taken back: one refetch per observer, which reads the old rows.
    #expect(ObsSupport.statementCount(db) == count + insertCost + 2)
    #expect(try await Support.count("user_file", on: db) == 0)
    // The deduplicating observer emits nothing; the other one emits the unchanged rows once.
    #expect(ObsSupport.yieldCount(db) == yields + 1)
    #expect(try await including.values(atLeast: 2) == [[], []])
    #expect(deduplicating.values == [[]])
  }

  /// A `COMMIT` that fails before the hook: a deferred foreign-key violation fires no commit hook, LoomCore's scope
  /// rolls back, and nothing is delivered. By direct calls: rows without a callback stay in the buffer, and the
  /// commit callback that comes later delivers them in one batch.
  @Test func commitThatFailsBeforeTheHook() async throws {
    let db = try await ObsSupport.open()
    defer { db.close() }
    try await db.exec(raw: #"CREATE TABLE "ct_parent" ("id" INTEGER PRIMARY KEY)"#)
    try await db.exec(
      raw: """
        CREATE TABLE "ct_child" ("id" INTEGER PRIMARY KEY, "parent_id" INTEGER NOT NULL \
        REFERENCES "ct_parent" ("id") DEFERRABLE INITIALLY DEFERRED)
        """
    )
    let recorder = CtSupport.recorder(on: db)
    let tracker = CtSupport.tracker(db)
    let children = Collector(db.observe { db in try await Support.count("ct_child", on: db) }.includingDuplicates())
    #expect(try await children.values(atLeast: 1) == [0])
    await ObsSupport.settle(db)

    let count = ObsSupport.statementCount(db)
    let yields = ObsSupport.yieldCount(db)
    let error = await Support.error {
      try await db.write { db in
        try await db.exec(raw: #"INSERT INTO "ct_child" ("parent_id") VALUES (99)"#)
        #expect(tracker.buffer.frames == [["ct_child": .rows([1])]])
      }
    }
    #expect((error as? LoomError)?.sqliteExtended == .constraintForeignKey)
    await ObsSupport.settle(db)
    #expect(recorder.batches.isEmpty)
    #expect(ObsSupport.statementCount(db) == count + 1)
    #expect(ObsSupport.yieldCount(db) == yields)
    // The scope's `ROLLBACK` reset the buffer.
    #expect(tracker.buffer.frames == [[:]])
    #expect(try await Support.count("ct_child", on: db) == 0)

    // A caller that commits again after removing the cause: everything recorded since `BEGIN` is one batch.
    tracker.rowDidChange(CtSupport.change("ct_child", 1))
    tracker.rowDidChange(CtSupport.change("ct_child", 2))
    tracker.rowDidChange(CtSupport.change("ct_parent", 99))
    #expect(recorder.batches.isEmpty)
    tracker.connectionWillCommit()
    #expect(recorder.tableBatches == [["ct_child": .rows([1, 2]), "ct_parent": .rows([99])]])
    #expect(tracker.buffer.frames == [[:]])
    // A commit that is retried after the callback ran has nothing to deliver.
    tracker.connectionWillCommit()
    #expect(recorder.batches.count == 1)
    #expect(try await children.values(atLeast: 2) == [0, 0])
  }

  // MARK: Names (§6.14 rule 54)

  /// On a table created by raw SQL as `"User_File"`.
  @Test func names() async throws {
    let db = try await Support.memory()
    defer { db.close() }
    try await db.exec(raw: #"CREATE TABLE "User_File" ("id" INTEGER PRIMARY KEY, "x" TEXT)"#)
    try await db.exec(raw: #"CREATE TABLE "Été" ("id" INTEGER PRIMARY KEY)"#)
    let tracker = CtSupport.tracker(db)

    // Before any region was completed nothing is classified: a name is used as given.
    #expect(tracker.canonicalName("user_file") == "user_file")
    let completed = try await tracker.complete(DatabaseRegion(tables: ["USER_FILE": []]), on: db)
    #expect(completed == DatabaseRegion(tables: ["User_File": []]))
    // Two spellings of one table become one entry, and "whole table" absorbs.
    let merged = try await tracker.complete(
      DatabaseRegion(tables: ["user_file": ["x"], "USER_FILE": [], "unknown_Table": ["a"]]),
      on: db
    )
    #expect(merged == DatabaseRegion(tables: ["User_File": [], "unknown_Table": ["a"]]))

    #expect(tracker.canonicalName("user_file") == "User_File")
    #expect(tracker.canonicalName("USER_FILE") == "User_File")
    // Only the letters A to Z fold: for SQLite "été" is another table than "Été".
    #expect(tracker.canonicalName("été") == "été")
    #expect(tracker.canonicalName("Été") == "Été")
    #expect(tracker.canonicalName("éTÉ") == "éTÉ")
    try await db.exec(raw: #"CREATE TABLE "été" ("id" INTEGER PRIMARY KEY)"#)

    // SQLite reports the whole-table read of `COUNT(*)` as the statement spells the table.
    let counts = Collector(
      db.observe { db in try await Support.scalar(Int.self, "SELECT COUNT(*) FROM USER_FILE", on: db) }
        .includingDuplicates()
    )
    #expect(try await counts.values(atLeast: 1) == [0])
    await ObsSupport.settle(db)
    let observer = try #require(db.service(ObservationService.self)?.registeredObservers.first)
    #expect(observer.region == DatabaseRegion(tables: ["User_File": []]))

    try await db.exec(raw: #"INSERT INTO user_file ("x") VALUES ('a')"#)
    #expect(try await counts.values(atLeast: 2).last == 1)

    await ObsSupport.settle(db)
    var count = ObsSupport.statementCount(db)
    db.notifyChanges(tables: ["user_FILE"])
    await ObsSupport.settle(db)
    #expect(ObsSupport.statementCount(db) == count + 1)
    #expect(try await counts.values(atLeast: 3).last == 1)

    // A name of another table does not reach it.
    count = ObsSupport.statementCount(db)
    db.notifyChanges(tables: ["été", "user_files"])
    await ObsSupport.settle(db)
    #expect(ObsSupport.statementCount(db) == count)
  }

  // MARK: Table kinds (§6.13 rule 53)

  @Test func tableKinds() async throws {
    let db = try await ObsSupport.open()
    defer { db.close() }
    try await CtSupport.createVirtualTables(on: db)
    let tracker = CtSupport.tracker(db)

    func completed(_ tables: [String: Set<String>]) async throws -> [String: Set<String>] {
      try await tracker.complete(DatabaseRegion(tables: tables), on: db).tables
    }

    #expect(
      try await completed(["note_fts": ["ROWID", "note_fts"]]) == [
        "note_fts": ["ROWID", "note_fts"], "note_fts_config": [], "note_fts_content": [], "note_fts_data": [],
        "note_fts_docsize": [], "note_fts_idx": [],
      ]
    )
    // The module's own reads, which the first execution of a query records, are absorbed.
    #expect(
      try await completed([
        "note_fts": [], "note_fts_idx": ["pgno", "segid", "term"], "note_fts_content": ["id", "c0"],
      ])
        == [
          "note_fts": [], "note_fts_config": [], "note_fts_content": [], "note_fts_data": [], "note_fts_docsize": [],
          "note_fts_idx": [],
        ]
    )
    #expect(try await completed(["rt": []]) == ["rt": [], "rt_node": [], "rt_parent": [], "rt_rowid": []])
    // An external-content table has no `_content` shadow table; it is observed through its index.
    #expect(
      try await completed(["ext": []])
        == ["ext": [], "ext_config": [], "ext_data": [], "ext_docsize": [], "ext_idx": []]
    )
    // An ordinary table that only shares the prefix, and ordinary tables, are left alone.
    #expect(try await completed(["note_fts_log": ["text"]]) == ["note_fts_log": ["text"]])
    #expect(try await completed(["user_file": ["size"]]) == ["user_file": ["size"]])
    #expect(try await completed(["note": []]) == ["note": []])
    // A shadow table named on its own brings nothing with it.
    #expect(try await completed(["rt_node": []]) == ["rt_node": []])
    // The virtual table's name is matched without regard to ASCII case as well.
    #expect(try await completed(["RT": []]) == ["rt": [], "rt_node": [], "rt_parent": [], "rt_rowid": []])
    #expect(try await completed([:]).isEmpty)
  }

  /// The table list is read when a region names a table that is not classified yet, and only then.
  @Test func tableKindReads() async throws {
    let db = try await ObsSupport.open()
    defer { db.close() }
    let tracker = CtSupport.tracker(db)

    /// Completes a region and returns the result with the number of statements that took.
    func cost(_ tables: [String: Set<String>]) async throws -> (region: [String: Set<String>], statements: Int) {
      let before = ObsSupport.statementCount(db)
      let completed = try await tracker.complete(DatabaseRegion(tables: tables), on: db)
      return (completed.tables, ObsSupport.statementCount(db) - before)
    }

    // An empty region names nothing unknown.
    #expect(try await cost([:]).statements == 0)
    // The first region costs one statement, and it is the table list.
    let (first, statements) = try await db.recordingExecutedSQL { try await cost(["user": ["name"]]) }
    #expect(first.statements == 1)
    #expect(statements.count == 1)
    #expect(statements.first?.contains("pragma_table_list") == true)
    // Later regions over known tables cost none, in any spelling.
    #expect(try await cost(["user": []]).statements == 0)
    #expect(try await cost(["user_file": ["id"], "file": [], "v_custom_data": []]).statements == 0)
    #expect(try await cost(["USER_FILE": []]).statements == 0)

    // A name the list does not hold costs one more read and is remembered.
    #expect(try await cost(["json_each": ["value"], "user": []]).statements == 1)
    #expect(try await cost(["json_each": ["value"]]).statements == 0)
    #expect(try await cost(["JSON_EACH": []]).region == ["json_each": []])

    // A virtual table created afterwards costs one when it first appears in a region.
    try await db.exec(raw: #"CREATE VIRTUAL TABLE "note_fts" USING fts5(body)"#)
    #expect(try await cost(["user": []]).statements == 0)
    let appeared = try await cost(["note_fts": []])
    #expect(appeared.statements == 1)
    #expect(
      appeared.region.keys.sorted() == [
        "note_fts", "note_fts_config", "note_fts_content", "note_fts_data", "note_fts_docsize", "note_fts_idx",
      ]
    )
    #expect(try await cost(["note_fts": []]).statements == 0)
    // The new reading replaced the classification as a whole: the earlier names are still known.
    #expect(try await cost(["user": [], "file": []]).statements == 0)

    // Through an observer: its first fetch on a database reads the list inside its transaction, later ones do not.
    let other = try await ObsSupport.open()
    defer { other.close() }
    let (_, recorded) = try await other.recordingExecutedSQL(allTasks: true) {
      let counts = Collector(other.observe { db in try await db.from(User.self).fetchCount() })
      try await counts.values(atLeast: 1)
      await ObsSupport.settle(other)
      _ = try await other.insert(User.Draft(name: "ada"))
      try await counts.values(atLeast: 2)
      await ObsSupport.settle(other)
    }
    #expect(recorded.count { $0.contains("pragma_table_list") } == 1)
    let list = try #require(recorded.firstIndex { $0.contains("pragma_table_list") })
    #expect(recorded.first == "BEGIN DEFERRED TRANSACTION")
    #expect(list == 2)
    #expect(recorded[3] == "COMMIT TRANSACTION")
  }
}
