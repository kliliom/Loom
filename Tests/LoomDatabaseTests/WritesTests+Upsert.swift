import Foundation
@_spi(Testing) import LoomCore
import LoomTesting
import Testing

@testable import Loom

/// `upsert` and `save` (`04-writes.md` §6.7, §11 `WritesTests`).
extension WritesTests {
  /// `04` §6.7 rule 3, §5.2: the conflict branch writes the bound value of a `.sql`-default column, `NULL`
  /// included, and not `excluded`'s `COALESCE`d one.
  @Test func upsertConflictWritesBoundValue() async throws {
    let db = try await WrSupport.memory()
    defer { db.close() }
    let nullCount = #"SELECT count(*) FROM "audit_log" WHERE "created_at" IS NULL"#

    let entry = try await db.insert(AuditEntry.Draft(payload: ["k": "old"], actor: "x"))
    #expect(entry.createdAt != nil)
    _ = try await db.update(entry.id) { $0.createdAt = .set(nil) }
    var fetched = try await db.require(AuditEntry.self, id: entry.id)
    #expect(fetched.createdAt == nil)
    #expect(try await Support.scalar(Int.self, nullCount, on: db) == 1)

    fetched.payload = ["k": "new"]
    let (upserted, recorded) = try await db.recordingExecutedSQL { try await db.upsert(fetched) }
    #expect(recorded == [AuditEntry.upsertSQL])
    #expect(upserted.createdAt == nil)
    #expect(upserted.payload == ["k": "new"])
    #expect(try await Support.scalar(Int.self, nullCount, on: db) == 1)
    let stored = try await db.require(AuditEntry.self, id: entry.id)
    #expect(stored.createdAt == nil)
    #expect(stored.payload == ["k": "new"])
    #expect(try await Support.count("audit_log", on: db) == 1)

    // The text: numbered placeholders, `?2` twice, four parameters.
    #expect(
      AuditEntry.upsertSQL
        == #"INSERT INTO "audit_log" ("id", "created_at", "payload", "actor", "revision") "#
        + #"VALUES (?1, COALESCE(?2, CURRENT_TIMESTAMP), ?3, ?4, 0) ON CONFLICT ("id") DO UPDATE SET "#
        + #""created_at" = ?2, "payload" = "excluded"."payload", "revision" = "audit_log"."revision" + 1 "#
        + #"RETURNING "audit_log"."id", "audit_log"."created_at", "audit_log"."payload", "audit_log"."actor", "#
        + #""audit_log"."revision""#
    )
    #expect(AuditEntry.upsertSQL.contains(#""created_at" = ?2"#))
    #expect(!AuditEntry.upsertSQL.contains("?5"))
    // The binder: four values, the second `NULL` for a `nil` property. A fifth would have no parameter.
    let binder = AuditEntry.insertBinder(fetched)
    #expect(try await WrSupport.boundTypes(binder, count: 4, on: db) == ["integer", "null", "text", "text"])
    let tooFew = await Support.error { _ = try await WrSupport.boundTypes(binder, count: 3, on: db) }
    #expect(tooFew is LoomError)
  }

  /// `04` §6.6 (`upsert`, PK conflict): the insert branch, then the conflict branch, on one row.
  @Test func upsertInsertsThenUpdates() async throws {
    let db = try await WrSupport.memory()
    defer { db.close() }
    let seed = try await WrSupport.seed(db)
    let rows = try await Support.count("user_file", on: db)

    var row = UserFile(id: UserFile.ID(), userID: seed.user.id, fileID: seed.file.id, size: 1, count: 1)
    let (first, recorded) = try await db.recordingExecutedSQL { try await db.upsert(row) }
    #expect(first == row)
    #expect(recorded == [UserFile.upsertSQL])
    #expect(try await Support.count("user_file", on: db) == rows + 1)

    row.size = 2
    let second = try await db.upsert(row)
    #expect(second.size == 2)
    #expect(second == row)
    #expect(try await Support.count("user_file", on: db) == rows + 1)
    #expect(try await db.find(UserFile.self, id: row.id)?.size == 2)

    // §6.7 rule 5: a rowid-keyed row is upserted with its explicit key.
    #expect(try await db.upsert(User(id: 40, name: "a")) == User(id: 40, name: "a"))
    #expect(try await db.upsert(User(id: 40, name: "b")) == User(id: 40, name: "b"))
    #expect(try await Support.strings(#"SELECT "name" FROM "user" WHERE "id" = 40"#, on: db) == ["b"])
  }

  /// `04` §6.7 rule 1: the conflict target is the key; a conflict on another `UNIQUE` column throws.
  @Test func upsertNonKeyUniqueThrows() async throws {
    let db = try await WrSupport.memory()
    defer { db.close() }

    let stored = try await db.insert(WrAccount.Draft(email: "a@example.com", name: "a"))
    let error = await Support.error {
      _ = try await db.upsert(WrAccount(id: 2, email: "a@example.com", name: "b"))
    }
    #expect(error as? LoomORMError == .uniqueViolation(table: "wr_account", columns: ["email"]))
    #expect(try await Support.count("wr_account", on: db) == 1)
    #expect(try await db.find(WrAccount.self, id: stored.id) == stored)
    // The same key with a new name is the conflict the target resolves.
    #expect(try await db.upsert(WrAccount(id: 1, email: "a@example.com", name: "c")).name == "c")
  }

  /// `04` §6.7 rule 4: an upsert with nothing to set on conflict is `DO NOTHING`, and the existing row is read
  /// with `selectByIDSQL`.
  @Test func upsertDoNothingFallsBackToSelect() async throws {
    let db = try await WrSupport.memory()
    defer { db.close() }

    #expect(
      WrBadge.upsertSQL
        == #"INSERT INTO "wr_badge" ("id", "label") VALUES (?, ?) ON CONFLICT ("id") DO NOTHING "#
        + #"RETURNING "wr_badge"."id", "wr_badge"."label""#
    )
    #expect(WrBadge.upsertSQL.contains("DO NOTHING"))
    #expect(WrBadge.upsertUpdatesOnConflict == false)

    // A new key: the insert returns its row and there is no second statement.
    let (inserted, insertRecorded) = try await db.recordingExecutedSQL {
      try await db.upsert(WrBadge(id: 1, label: "stored"))
    }
    #expect(inserted == WrBadge(id: 1, label: "stored"))
    #expect(insertRecorded == [WrBadge.upsertSQL])

    // An existing key: nothing changes and the stored row is returned.
    let (existing, recorded) = try await db.recordingExecutedSQL {
      try await db.upsert(WrBadge(id: 1, label: "argument"))
    }
    #expect(existing == inserted)
    #expect(recorded == [WrBadge.upsertSQL, WrBadge.selectByIDSQL])
    #expect(try await Support.strings(#"SELECT "label" FROM "wr_badge""#, on: db) == ["stored"])
  }

  /// `04` §6.7 rule 4, §6.1 rule 7: `upsertUpdatesOnConflict` records the form of `upsertSQL`, and it alone
  /// decides what a statement without a row means. The `DO UPDATE` side of the trigger clause belongs to
  /// `triggerSkippedInsertThrowsUnsupported`.
  @Test func upsertFormComesFromTheFlag() async throws {
    let db = try await WrSupport.memory()
    defer { db.close() }

    // Every fixture type: the constant equals what the text says.
    for type in WrSupport.identifiedTypes {
      let form = WrSupport.upsertForm(of: type)
      #expect(form.flag == form.text, "\(type)")
    }
    #expect(User.upsertUpdatesOnConflict)
    #expect(UserFile.upsertUpdatesOnConflict)
    #expect(AuditEntry.upsertUpdatesOnConflict)
    #expect(Membership.upsertUpdatesOnConflict)
    #expect(WrCounter.upsertUpdatesOnConflict)
    #expect(WrCounter.tableName == "counter")
    #expect(!Favorite.upsertUpdatesOnConflict)
    #expect(!Stamp.upsertUpdatesOnConflict)
    #expect(!WrBadge.upsertUpdatesOnConflict)
    #expect(!WrSeal.upsertUpdatesOnConflict)

    // A trigger that skips every insert into `stamp`: the `DO NOTHING` row of §6.1 rule 7.
    let stamp = try await db.insert(Stamp.Draft())
    try await db.exec(raw: #"CREATE TRIGGER "wr_stamp_skip" BEFORE INSERT ON "stamp" BEGIN SELECT RAISE(IGNORE); END"#)
    let (existing, existingRecorded) = try await db.recordingExecutedSQL {
      try await db.upsert(Stamp(id: stamp.id, tag: "changed"))
    }
    #expect(existing == stamp)
    #expect(existingRecorded == [Stamp.upsertSQL, Stamp.selectByIDSQL])
    let (missing, missingRecorded) = await db.recordingExecutedSQL {
      await Support.error { _ = try await db.upsert(Stamp(id: 2, tag: "new")) }
    }
    #expect(missing as? LoomORMError == .notFound(entity: "stamp", id: "Stamp#2"))
    #expect(missingRecorded == [Stamp.upsertSQL, Stamp.selectByIDSQL])
    #expect(try await Support.count("stamp", on: db) == 1)

    // Two hand-written conformances on `wr_flag`, alike in every text and unlike in the constant.
    #expect(WrFlagNothing.upsertSQL == WrFlagUpdates.upsertSQL)
    #expect(WrFlagNothing.upsertSQL.contains("DO NOTHING"))
    #expect(WrFlagNothing.updateSQL == WrFlagUpdates.updateSQL)
    #expect(WrFlagNothing.updateSQL.hasPrefix(#"UPDATE "wr_flag" SET "tag" = ?"#))
    #expect(WrFlagNothing.updateSQL != WrFlagNothing.selectByIDSQL)
    #expect(WrFlagNothing.selectByIDSQL == WrFlagUpdates.selectByIDSQL)
    #expect(!WrFlagNothing.upsertUpdatesOnConflict)
    #expect(WrFlagUpdates.upsertUpdatesOnConflict)

    let flag = try await db.insert(WrFlagNothing.Draft())
    let stored = try await db.update(WrFlagNothing(id: flag.id, tag: "stored"))
    #expect(stored.tag == "stored")

    let (returned, nothingRecorded) = try await db.recordingExecutedSQL {
      try await db.upsert(WrFlagNothing(id: flag.id, tag: "argument"))
    }
    #expect(returned == stored)
    #expect(nothingRecorded == [WrFlagNothing.upsertSQL, WrFlagNothing.selectByIDSQL])

    let (error, updatesRecorded) = await db.recordingExecutedSQL {
      await Support.error {
        _ = try await db.upsert(WrFlagUpdates(id: WrFlagUpdates.ID(flag.id.rawValue), tag: "argument"))
      }
    }
    #expect(
      error as? LoomORMError
        == .unsupported("upsert into wr_flag returned no row; a trigger skipped it with RAISE(IGNORE)")
    )
    #expect(updatesRecorded == [WrFlagUpdates.upsertSQL])
    #expect(!updatesRecorded.contains(WrFlagUpdates.selectByIDSQL))
    #expect(try await Support.strings(#"SELECT "tag" FROM "wr_flag""#, on: db) == ["stored"])
  }

  /// `04` §6.7 rule 6: `save` is `upsert`, in what it returns and in the statements it runs.
  @Test func saveIsUpsert() async throws {
    let db = try await WrSupport.memory()
    defer { db.close() }
    let seed = try await WrSupport.seed(db)

    // `DO UPDATE`: the insert branch and the conflict branch.
    var saved = UserFile(id: UserFile.ID(), userID: seed.user.id, fileID: seed.file.id, size: 1, count: 1)
    var upserted = UserFile(id: UserFile.ID(), userID: seed.user.id, fileID: seed.file.id, size: 1, count: 1)
    for size in [1, 2] {
      saved.size = size
      upserted.size = size
      let (saveResult, saveRecorded) = try await db.recordingExecutedSQL { try await db.save(saved) }
      let (upsertResult, upsertRecorded) = try await db.recordingExecutedSQL { try await db.upsert(upserted) }
      #expect(saveResult == saved)
      #expect(upsertResult == upserted)
      #expect(saveRecorded == upsertRecorded)
      #expect(saveRecorded == [UserFile.upsertSQL])
    }
    #expect(try await db.find(UserFile.self, id: saved.id)?.size == 2)
    #expect(try await db.find(UserFile.self, id: upserted.id)?.size == 2)

    // With a version column: `0` when inserted, incremented on conflict, by either name.
    let entry = AuditEntry(id: 1, payload: [:], actor: "x", revision: 5)
    #expect(try await db.save(entry).revision == 0)
    #expect(try await db.save(entry).revision == 1)
    #expect(try await db.upsert(entry).revision == 2)

    // `DO NOTHING`: the fallback select, for both.
    let favorite = try await db.insert(Favorite(userID: seed.user.id, fileID: seed.file.id))
    let (saveResult, saveRecorded) = try await db.recordingExecutedSQL { try await db.save(favorite) }
    let (upsertResult, upsertRecorded) = try await db.recordingExecutedSQL { try await db.upsert(favorite) }
    #expect(saveResult == favorite)
    #expect(upsertResult == favorite)
    #expect(saveRecorded == upsertRecorded)
    #expect(saveRecorded == [Favorite.upsertSQL, Favorite.selectByIDSQL])

    // And the same error.
    let saveError = await Support.error { _ = try await db.save(Favorite(userID: 999, fileID: seed.file.id)) }
    let upsertError = await Support.error { _ = try await db.upsert(Favorite(userID: 999, fileID: seed.file.id)) }
    #expect(saveError as? LoomORMError == .foreignKeyViolation(message: "FOREIGN KEY constraint failed"))
    #expect(saveError as? LoomORMError == upsertError as? LoomORMError)
  }

  /// `04` §6.7 rule 2: in `DO UPDATE SET`, `"excluded"` is SQLite's name for the proposed row. A column of that
  /// name is harmless; a table of that name captures it, which is why the macro refuses one (`01` §6.2).
  @Test func upsertWithColumnNamedExcluded() async throws {
    let db = try await WrSupport.memory()
    defer { db.close() }

    #expect(WrFlagged.upsertSQL.contains(#"DO UPDATE SET "excluded" = "excluded"."excluded""#))
    let stored = try await db.insert(WrFlagged.Draft(excluded: "old"))
    let upserted = try await db.upsert(WrFlagged(id: stored.id, excluded: "new"))
    #expect(upserted == WrFlagged(id: stored.id, excluded: "new"))
    #expect(try await Support.strings(#"SELECT "excluded" FROM "wr_flagged""#, on: db) == ["new"])

    // A hand-created table "excluded": the same text reads the stored row, returns it and changes nothing.
    try await db.exec(raw: #"CREATE TABLE "excluded" ("id" INTEGER PRIMARY KEY, "value" TEXT NOT NULL) STRICT"#)
    try await db.exec(raw: #"INSERT INTO "excluded" ("id", "value") VALUES (1, 'old')"#)
    let upsert =
      #"INSERT INTO "excluded" ("id", "value") VALUES (?, ?) ON CONFLICT ("id") DO UPDATE SET "#
      + #""value" = "excluded"."value" RETURNING "excluded"."value""#
    let returned = try await db.query(raw: upsert, binding: 1, "new") { stmt, index, _ in
      try String.column(of: stmt, at: &index)
    }
    #expect(returned == ["old"])
    #expect(try await Support.strings(#"SELECT "value" FROM "excluded""#, on: db) == ["old"])
  }
}
