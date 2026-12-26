import Foundation
@_spi(Testing) import LoomCore
import LoomTesting
import Testing

@testable import Loom

/// What the `WritesTests` files share.
@DatabaseActor
enum WrSupport {
  /// The running example plus the types `04-writes.md` §11 names, and the models of `WritesModels.swift`.
  /// `WrFlagNothing` creates `wr_flag`; `WrFlagUpdates` is a second conformance on the same table.
  static let schema = Schema(
    tables: [
      User.self, File.self, UserFile.self, Attributes.self, AuditEntry.self, Group.self, Membership.self,
      LogLine.self, Tag.self, Favorite.self, Stamp.self, WrAccount.self, WrBadge.self, WrLabelled.self,
      WrSeal.self, WrCounter.self, WrFlagged.self, WrFlagNothing.self,
    ],
    views: [CustomerEvent.self]
  )

  /// Every macro-generated type of `schema` that has a key.
  static let identifiedTypes: [any IdentifiedTableRecord.Type] = [
    User.self, File.self, UserFile.self, Attributes.self, AuditEntry.self, Group.self, Membership.self, Tag.self,
    Favorite.self, Stamp.self, WrAccount.self, WrBadge.self, WrLabelled.self, WrSeal.self, WrCounter.self,
    WrFlagged.self,
  ]

  static func migrator() -> Migrator { Migrator(migrations: [], schema: schema) }

  static func memory() async throws -> Database { try await Support.memory(migrator()) }

  /// One user, one file and one `UserFile` joining them, with two `Attributes` rows.
  struct Seed {
    var user: User
    var file: File
    var userFile: UserFile
  }

  static func seed(_ db: Database) async throws -> Seed {
    let user = try await db.insert(User.Draft(name: "ada"))
    let file = try await db.insert(File.Draft(path: "/a"))
    let userFile = try await db.insert(UserFile.Draft(userID: user.id, fileID: file.id, size: 1, count: 2))
    _ = try await db.insert(contentsOf: [
      Attributes.Draft(userFileID: userFile.id, key: "a", value: "1"),
      Attributes.Draft(userFileID: userFile.id, key: "b", value: "2"),
    ])
    return Seed(user: user, file: file, userFile: userFile)
  }

  /// `typeof` of the first `count` values `binder` binds, read back through `SELECT typeof(?1), …`. A binder
  /// that binds more than `count` values throws: SQLite has no such parameter.
  static func boundTypes(
    _ binder: @escaping Database.ManagedBinder,
    count: Int,
    on db: Database
  ) async throws
    -> [String]
  {
    let list = (1...count).map { "typeof(?\($0))" }.joined(separator: ", ")
    let rows = try await db.query(raw: "SELECT \(list)", binder: binder) { stmt, index, _ in
      var types: [String] = []
      for _ in 0..<count {
        types.append(try String.column(of: stmt, at: &index))
      }
      return types
    }
    return try #require(rows.first)
  }

  /// `SELECT total_changes()`: the value of `sqlite3_total_changes` for the connection.
  static func totalChanges(_ db: Database) async throws -> Int {
    try await Support.scalar(Int.self, "SELECT total_changes()", on: db)
  }

  /// The seven static statements of a keyed table (§6.11 rule 2).
  static func statements<T: IdentifiedTableRecord>(of type: T.Type) -> [String] {
    [
      T.insertSQL, T.insertIfAbsentSQL, T.updateSQL, T.upsertSQL, T.selectByIDSQL, T.existsByIDSQL, T.deleteByIDSQL,
    ]
  }

  /// `upsertUpdatesOnConflict` beside what the text of `upsertSQL` says.
  static func upsertForm<T: IdentifiedTableRecord>(of type: T.Type) -> (flag: Bool, text: Bool) {
    (T.upsertUpdatesOnConflict, T.upsertSQL.contains("DO UPDATE SET"))
  }

  /// Whether a recorded statement is a row write.
  static func isWrite(_ sql: String) -> Bool {
    let text = normalizedSQL(sql)
    return ["INSERT", "UPDATE", "DELETE"].contains { text.hasPrefix($0) }
  }
}

/// Inserts, and the rules every write shares (`04-writes.md` §11 `WritesTests`; §6.1, §6.2, §6.6, §6.10, §6.11).
/// The trigger cases, the drifted-table case, the leak case and the two decode cases of the plan are in a suite
/// of their own.
@DatabaseActor
@Suite struct WritesTests {
  // MARK: Insert (§6.2)

  /// `04` §6.2 (`insert(draft)`), §6.12: the returned row is the draft's columns, relationships unloaded.
  @Test func insertDraftReturnsStoredRow() async throws {
    let db = try await WrSupport.memory()
    defer { db.close() }
    let seed = try await WrSupport.seed(db)

    let draft = UserFile.Draft(userID: seed.user.id, fileID: seed.file.id, size: 3, count: 4)
    let (row, recorded) = try await db.recordingExecutedSQL { try await db.insert(draft) }
    #expect(recorded == [UserFile.insertSQL])
    #expect(row.id == draft.id)
    #expect(row.userID == seed.user.id)
    #expect(row.fileID == seed.file.id)
    #expect(row.size == 3)
    #expect(row.count == 4)
    #expect(row.file == nil)
    #expect(row.attributes == [])
    // The stored row is the returned one, with its relationships loaded by `find`.
    let stored = try #require(try await db.find(UserFile.self, id: draft.id))
    #expect(stored.size == 3)
    #expect(stored.count == 4)
    #expect(stored.file == seed.file)
  }

  /// `04` §6.2 rule 1, §5.5: a `nil` rowid key binds `NULL` and SQLite assigns the key.
  @Test func insertRowidKeyAssignsID() async throws {
    let db = try await WrSupport.memory()
    defer { db.close() }

    let (rows, recorded) = try await db.recordingExecutedSQL {
      [try await db.insert(User.Draft(name: "a")), try await db.insert(User.Draft(name: "b"))]
    }
    #expect(rows.map(\.id) == [1, 2])
    #expect(rows.map(\.name) == ["a", "b"])
    #expect(recorded == [User.insertSQL, User.insertSQL])
    #expect(User.insertSQL == #"INSERT INTO "user" ("id", "name") VALUES (?, ?) RETURNING "user"."id", "user"."name""#)
    // What the statement was bound with: `NULL` for the key, then the name.
    #expect(
      try await WrSupport.boundTypes(User.insertBinder(User.Draft(name: "a")), count: 2, on: db) == ["null", "text"]
    )
    #expect(
      try await WrSupport.boundTypes(User.insertBinder(User.Draft(id: 7, name: "a")), count: 2, on: db)
        == ["integer", "text"]
    )
  }

  /// `04` §6.2 rule 1, §7: `insert(row)` binds the given key, so a second insert is an error and not a new row.
  @Test func insertRowKeepsExplicitID() async throws {
    let db = try await WrSupport.memory()
    defer { db.close() }

    let row = User(id: 10, name: "ada")
    #expect(try await db.insert(row) == row)
    #expect(try await WrSupport.boundTypes(User.insertBinder(row), count: 2, on: db) == ["integer", "text"])
    let error = await Support.error { _ = try await db.insert(row) }
    #expect(error as? LoomORMError == .uniqueViolation(table: "user", columns: ["id"]))
    #expect(try await Support.count("user", on: db) == 1)
    // A draft with the same explicit key collides the same way.
    let draftError = await Support.error { _ = try await db.insert(User.Draft(id: 10, name: "eve")) }
    #expect(draftError as? LoomORMError == .uniqueViolation(table: "user", columns: ["id"]))
    #expect(try await db.require(User.self, id: 10).name == "ada")
  }

  /// `04` §6.12: writes bind columns only; a populated relationship property writes nothing.
  @Test func insertRowIgnoresRelationships() async throws {
    let db = try await WrSupport.memory()
    defer { db.close() }
    let seed = try await WrSupport.seed(db)
    let attributes = try await Support.count("attributes", on: db)
    let files = try await Support.count("file", on: db)

    let id = UserFile.ID()
    let row = UserFile(
      id: id,
      userID: seed.user.id,
      fileID: seed.file.id,
      size: 5,
      count: 6,
      file: File(id: File.ID(), path: "/not-stored"),
      attributes: [
        Attributes(id: 101, userFileID: id, key: "a", value: "1"),
        Attributes(id: 102, userFileID: id, key: "b", value: "2"),
      ]
    )
    let (inserted, recorded) = try await db.recordingExecutedSQL { try await db.insert(row) }
    #expect(recorded == [UserFile.insertSQL])
    #expect(inserted.id == id)
    #expect(inserted.file == nil)
    #expect(inserted.attributes == [])
    #expect(try await Support.count("attributes", on: db) == attributes)
    #expect(try await Support.count("file", on: db) == files)
    // The loaded row has the stored relationships, not the argument's.
    let stored = try #require(try await db.find(UserFile.self, id: id))
    #expect(stored.file == seed.file)
    #expect(stored.attributes == [])
  }

  /// `04` §6.2 rule 3: the version column is the literal `0` of `insertSQL`, whatever the row holds.
  @Test func insertRowStoresVersionZero() async throws {
    let db = try await WrSupport.memory()
    defer { db.close() }

    let inserted = try await db.insert(AuditEntry(id: 3, payload: ["k": "v"], actor: "x", revision: 7))
    #expect(inserted.id == 3)
    #expect(inserted.revision == 0)
    #expect(try await Support.scalar(Int.self, #"SELECT "revision" FROM "audit_log" WHERE "id" = 3"#, on: db) == 0)
  }

  /// `04` §6.2 rule 4: `COALESCE(?, CURRENT_TIMESTAMP)` lets the default win for `nil` and the value otherwise.
  /// "Within 2 s of now" is asserted against the two instants around the insert, so that a slow machine cannot
  /// fail it: `CURRENT_TIMESTAMP` has second precision and is cut off, never rounded up.
  @Test func coalesceDefaultFillsTimestamp() async throws {
    let db = try await WrSupport.memory()
    defer { db.close() }

    let before = Date()
    let defaulted = try await db.insert(AuditEntry.Draft(createdAt: nil, payload: [:], actor: "x"))
    let after = Date()
    let created = try #require(defaulted.createdAt)
    #expect(created > before.addingTimeInterval(-1))
    #expect(created <= after)
    #expect(try await db.require(AuditEntry.self, id: defaulted.id).createdAt == created)

    // A date with whole seconds: what `TextDate` stores and reads back unchanged.
    let someDate = Date(timeIntervalSince1970: 1_700_000_000)
    let explicit = try await db.insert(AuditEntry.Draft(createdAt: someDate, payload: [:], actor: "x"))
    #expect(explicit.createdAt == someDate)
    #expect(try await db.require(AuditEntry.self, id: explicit.id).createdAt == someDate)
  }

  /// `04` §6.2 rule 5: an `insert: false` column is absent from the draft and from the column list, and the
  /// returned row shows the database default.
  @Test func insertFalseColumnUsesDatabaseDefault() async throws {
    let db = try await WrSupport.memory()
    defer { db.close() }

    let draft = WrLabelled.Draft(name: "n")
    #expect(Mirror(reflecting: draft).children.compactMap(\.label) == ["id", "name"])
    #expect(
      WrLabelled.insertSQL
        == #"INSERT INTO "wr_labelled" ("id", "name") VALUES (?, ?) RETURNING "wr_labelled"."id", "#
        + #""wr_labelled"."name", "wr_labelled"."tag""#
    )
    let row = try await db.insert(draft)
    #expect(row == WrLabelled(id: 1, name: "n", tag: "x"))
    #expect(try await db.find(WrLabelled.self, id: 1) == row)
    // `insert(row)` does not bind the column either: the argument's value is not stored.
    let second = try await db.insert(WrLabelled(id: 2, name: "m", tag: "ignored"))
    #expect(second.tag == "x")
  }

  /// `04` §6.2 rule 5, §5.7, §6.7 rule 4: a key-only insert list is valid, and its upsert is `DO NOTHING`.
  @Test func keyOnlyInsertList() async throws {
    let db = try await WrSupport.memory()
    defer { db.close() }

    // `stamp`: every non-key column is `insert: false` with a default.
    #expect(Stamp.insertSQL == #"INSERT INTO "stamp" ("id") VALUES (?) RETURNING "stamp"."id", "stamp"."tag""#)
    #expect(Stamp.upsertSQL.hasSuffix(#"ON CONFLICT ("id") DO NOTHING RETURNING "stamp"."id", "stamp"."tag""#))
    let stamp = try await db.insert(Stamp.Draft())
    #expect(stamp == Stamp(id: 1, tag: "x"))
    #expect(try await db.insertIfAbsent(Stamp.Draft(id: 1)) == nil)
    #expect(try await db.upsert(stamp) == stamp)
    #expect(try await Support.count("stamp", on: db) == 1)

    // With `tag` updatable (§5.7): a real `UPDATE` beside a `DO NOTHING` upsert.
    #expect(Stamp.upsertUpdatesOnConflict == false)
    #expect(
      Stamp.updateSQL == #"UPDATE "stamp" SET "tag" = ? WHERE "stamp"."id" = ? RETURNING "stamp"."id", "stamp"."tag""#
    )
    #expect(Stamp.updateSQL != Stamp.selectByIDSQL)
    let changed = Stamp(id: 1, tag: "changed")
    let changes = try await WrSupport.totalChanges(db)
    let (upserted, recorded) = try await db.recordingExecutedSQL { try await db.upsert(changed) }
    #expect(upserted == stamp)
    #expect(recorded == [Stamp.upsertSQL, Stamp.selectByIDSQL])
    #expect(try await WrSupport.totalChanges(db) == changes)
    #expect(try await Support.strings(#"SELECT "tag" FROM "stamp""#, on: db) == ["x"])
    #expect(try await db.update(changed) == changed)
    #expect(try await Support.strings(#"SELECT "tag" FROM "stamp""#, on: db) == ["changed"])

    // The same list on a table whose `insert: false` columns are not updatable either.
    #expect(
      WrSeal.insertSQL
        == #"INSERT INTO "wr_seal" ("id") VALUES (?) RETURNING "wr_seal"."id", "wr_seal"."tag", "wr_seal"."weight""#
    )
    #expect(WrSeal.upsertSQL.contains(#"ON CONFLICT ("id") DO NOTHING RETURNING "#))
    let seal = try await db.insert(WrSeal.Draft())
    #expect(seal == WrSeal(id: 1, tag: "x", weight: 3))
    #expect(try await db.insertIfAbsent(WrSeal.Draft(id: 1)) == nil)
    #expect(try await db.upsert(WrSeal(id: 1, tag: "other", weight: 9)) == seal)
    #expect(try await db.upsert(WrSeal(id: 2, tag: "other", weight: 9)) == WrSeal(id: 2, tag: "x", weight: 3))
  }

  /// `04` §6.2 rule 4: `nil` in a nullable column with a `.sql` default means "use the default" wherever a row is
  /// created, `insert(row)` and the insert branch of `upsert` included.
  @Test func nilSQLDefaultMeansDefaultOnCreate() async throws {
    let db = try await WrSupport.memory()
    defer { db.close() }
    let nullCount = #"SELECT count(*) FROM "audit_log" WHERE "created_at" IS NULL"#

    let inserted = try await db.insert(AuditEntry(id: 1, createdAt: nil, payload: [:], actor: "x", revision: 0))
    #expect(inserted.createdAt != nil)
    let upserted = try await db.upsert(AuditEntry(id: 2, createdAt: nil, payload: [:], actor: "x", revision: 0))
    #expect(upserted.createdAt != nil)
    #expect(upserted.revision == 0)
    #expect(try await Support.count("audit_log", on: db) == 2)
    #expect(try await Support.scalar(Int.self, nullCount, on: db) == 0)
    #expect(
      try await Support.strings(#"SELECT typeof("created_at") FROM "audit_log""#, on: db) == ["text", "text"]
    )
  }

  /// `04` §6.2 rule 8: a table without a primary key supports the inserts.
  @Test func noKeyTableInserts() async throws {
    let db = try await WrSupport.memory()
    defer { db.close() }

    let row = try await db.insert(LogLine.Draft(message: "started", at: 1.5))
    #expect(row == LogLine(message: "started", at: 1.5))
    #expect(try await db.insert(LogLine(message: "row", at: 2)) == LogLine(message: "row", at: 2))
    let batch = try await db.insert(contentsOf: [
      LogLine.Draft(message: "b1", at: 3), LogLine.Draft(message: "b2", at: 4),
    ])
    #expect(batch.map(\.message) == ["b1", "b2"])
    // Nothing is unique on the table, so `insertIfAbsent` always inserts.
    #expect(try await db.insertIfAbsent(LogLine.Draft(message: "started", at: 1.5)) == row)
    #expect(
      try await Support.strings(#"SELECT "message" FROM "log_line" ORDER BY "rowid""#, on: db)
        == ["started", "row", "b1", "b2", "started"]
    )
  }

  // MARK: Rules every write shares

  /// `04` §6.1 rules 1, 2 and 4: a row write is a `RETURNING` statement run through `query`. The plan asks for
  /// "the recording of the whole suite"; one recording cannot span tests that run in parallel on databases of
  /// their own, so this test makes one pass through every write entry point, successful and failing, inside one
  /// `recordingExecutedSQL` scope and asserts it for that recording.
  @Test func everyWriteUsesQueryWithReturning() async throws {
    let db = try await WrSupport.memory()
    defer { db.close() }

    let (_, recorded) = try await db.recordingExecutedSQL {
      // Inserts.
      let user = try await db.insert(User.Draft(name: "ada"))
      _ = try await db.insert(User(id: 50, name: "row"))
      let file = try await db.insert(File.Draft(path: "/a"))
      let other = try await db.insert(File.Draft(path: "/b"))
      let userFile = try await db.insert(UserFile.Draft(userID: user.id, fileID: file.id, size: 1, count: 2))
      _ = try await db.insert(contentsOf: [
        Attributes.Draft(userFileID: userFile.id, key: "a", value: "1"),
        Attributes.Draft(userFileID: userFile.id, key: "b", value: "2"),
      ])
      _ = try await db.insert(LogLine.Draft(message: "m", at: 0))
      #expect(try await db.insertIfAbsent(User.Draft(id: 60, name: "absent")) != nil)
      #expect(try await db.insertIfAbsent(User.Draft(id: 60, name: "present")) == nil)
      #expect(await Support.error { _ = try await db.insert(User(id: 50, name: "again")) } != nil)

      // Updates: full row with and without a version, the patch forms, an empty patch, a missing row.
      var changed = userFile
      changed.size = 9
      _ = try await db.update(changed)
      var entry = try await db.insert(AuditEntry.Draft(payload: [:], actor: "x"))
      entry = try await db.update(entry)
      var patch = UserFile.Patch()
      patch.count = .set(7)
      _ = try await db.update(userFile.id, patch)
      _ = try await db.update(userFile.id) { $0.size = .set(8) }
      _ = try await db.update(entry.id, expectedVersion: entry.revision) { $0.payload = .set(["k": "v"]) }
      _ = try await db.update(User.self, id: user.id) { $0.name = .set("eve") }
      _ = try await db.update(User.self, id: user.id) { _ in }
      #expect(await Support.error { _ = try await db.update(User(id: 999, name: "none")) } != nil)
      let favorite = try await db.insert(Favorite(userID: user.id, fileID: file.id))
      _ = try await db.update(favorite)

      // Upserts: the insert branch, the conflict branch, the `DO NOTHING` form, `save`.
      _ = try await db.upsert(User(id: 70, name: "new"))
      _ = try await db.upsert(User(id: 70, name: "newer"))
      _ = try await db.upsert(favorite)
      _ = try await db.upsert(Favorite(userID: user.id, fileID: other.id))
      _ = try await db.save(entry)
      _ = try await db.save(Stamp(id: 1, tag: "x"))

      // Deletes: by key, by row, by a list (one chunk, two chunks, a composite key), a refused one.
      #expect(await Support.error { _ = try await db.delete(User.self, id: user.id) } != nil)
      #expect(try await db.delete(favorite))
      #expect(try await db.delete(User.self, id: 70))
      #expect(try await db.delete(Attributes.self, ids: [1, 2]) == 2)
      #expect(try await db.delete(User.self, ids: (1000..<1501).map { User.ID($0) } + [60]) == 1)
      let group = try await db.insert(Group.Draft(name: "g"))
      let membership = try await db.insert(Membership(userID: user.id, groupID: group.id, role: "member"))
      #expect(try await db.delete(Membership.self, ids: [membership.id]) == 1)
    }

    let writes = recorded.filter(WrSupport.isWrite)
    for verb in ["INSERT", "UPDATE", "DELETE"] {
      #expect(writes.contains { normalizedSQL($0).hasPrefix(verb) })
    }
    #expect(writes.count > 30)
    // The by-key deletes are the row writes without `RETURNING`: they read the change count.
    let withoutReturning = writes.filter { !normalizedSQL($0).contains(" RETURNING ") }
    #expect(!withoutReturning.isEmpty)
    #expect(withoutReturning.allSatisfy { normalizedSQL($0).hasPrefix("DELETE FROM ") })
    #expect(!recorded.contains { normalizedSQL($0).contains("OR REPLACE") })
  }

  /// `04` §6.11 rules 1 and 2: the static statements are prepared once per database and served from the cache.
  @Test func writesRunInsideCached() async throws {
    let db = try await WrSupport.memory()
    defer { db.close() }

    _ = try await db.insert(User.Draft(name: "a"))
    let before = db.statementStatistics
    _ = try await db.insert(User.Draft(name: "b"))
    let after = db.statementStatistics
    #expect(after.prepares == before.prepares)
    #expect(after.cacheHits == before.cacheHits + 1)

    // The same for one statement of each other kind: the first call prepares, the second is a hit.
    let user = try await db.require(User.self, id: 1)
    let passes: [@DatabaseActor () async throws -> Void] = [
      { _ = try await db.update(user) },
      { _ = try await db.update(user.id) { $0.name = .set("c") } },
      { _ = try await db.upsert(user) },
      { _ = try await db.insertIfAbsent(User.Draft(id: 1, name: "d")) },
      { _ = try await db.delete(User.self, id: 99) },
      { _ = try await db.delete(User.self, ids: [98, 99]) },
      { _ = try await db.exists(User.self, id: 1) },
    ]
    for pass in passes {
      try await pass()
      let first = db.statementStatistics
      try await pass()
      let second = db.statementStatistics
      #expect(second.prepares == first.prepares)
      #expect(second.cacheHits == first.cacheHits + 1)
    }
  }

  /// `04` §8, §6.2 rule 7: a `CHECK` failure is `.checkViolation` from `insert` and from `insertIfAbsent` alike;
  /// `ON CONFLICT DO NOTHING` does not swallow it.
  @Test func checkViolationMapped() async throws {
    let db = try await WrSupport.memory()
    defer { db.close() }
    let user = try await db.insert(User.Draft(name: "ada"))
    let draft = Tag.Draft(ownerID: user.id, label: "", createdAt: Date(timeIntervalSince1970: 0))
    let expected = LoomORMError.checkViolation(message: #"length("label") > 0"#)

    let inserted = await Support.error { _ = try await db.insert(draft) }
    #expect(inserted as? LoomORMError == expected)
    let (ifAbsent, recorded) = await db.recordingExecutedSQL {
      await Support.error { _ = try await db.insertIfAbsent(draft) }
    }
    #expect(ifAbsent as? LoomORMError == expected)
    #expect(recorded == [Tag.insertIfAbsentSQL])
    #expect(try await Support.count("tag", on: db) == 0)
    // The same draft with a label passes both.
    var valid = draft
    valid.label = "ok"
    #expect(try await db.insertIfAbsent(valid)?.label == "ok")
  }

  /// `04` §6.2 rule 6, §6.10 rule 1: inside a caller's `write {}` the batch is a savepoint; its failure rolls
  /// back the batch alone.
  @Test func insideWriteBlockIsSavepoint() async throws {
    let db = try await WrSupport.memory()
    defer { db.close() }

    let (_, recorded) = try await db.recordingExecutedSQL {
      try await db.write { db in
        _ = try await db.insert(User.Draft(name: "first"))
        let error = await Support.error {
          _ = try await db.insert(contentsOf: [User.Draft(id: 5, name: "ok"), User.Draft(id: 5, name: "duplicate")])
        }
        #expect(error as? LoomORMError == .uniqueViolation(table: "user", columns: ["id"]))
      }
    }
    #expect(try await Support.strings(#"SELECT "name" FROM "user" ORDER BY "id""#, on: db) == ["first"])
    #expect(recorded.first == "BEGIN IMMEDIATE TRANSACTION")
    #expect(recorded.filter { $0.hasPrefix("SAVEPOINT ") }.count == 1)
    #expect(recorded.filter { $0.hasPrefix("ROLLBACK TO SAVEPOINT ") }.count == 1)
    #expect(recorded.filter { $0.hasPrefix("BEGIN") }.count == 1)
    #expect(!recorded.contains("ROLLBACK TRANSACTION"))
    #expect(recorded.last == "COMMIT TRANSACTION")
  }
}
