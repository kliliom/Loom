import Foundation
@_spi(Testing) import LoomCore
import LoomTesting
import Testing

@testable import Loom

/// Row writes on tables with raw-SQL triggers (`04-writes.md` §11; §6.1 rules 6 and 7).
@DatabaseActor
@Suite struct WriteTriggerTests {
  static let schema = Schema(tables: [TgItem.self, AuditEntry.self])

  static func open() async throws -> Database {
    try await Support.memory(Migrator(migrations: [], schema: schema))
  }

  static func storedN(_ id: TgItem.ID, on db: Database) async throws -> Int {
    try await Support.scalar(Int.self, #"SELECT "n" FROM "tg_item" WHERE "id" = \#(id.rawValue)"#, on: db)
  }

  static let insertSkipped = "insert into tg_item returned no row; a trigger skipped it with RAISE(IGNORE)"
  static let upsertSkipped = "upsert into tg_item returned no row; a trigger skipped it with RAISE(IGNORE)"

  /// `04` §6.1 rule 6: the returned row is the row as the statement wrote it, before any `AFTER` trigger.
  ///
  /// The `AFTER UPDATE` trigger is created after the insert clauses: the `UPDATE` of the `AFTER INSERT` trigger
  /// would fire it, and `find` after an insert would then report `142`.
  @Test func returnedRowPrecedesAfterTriggers() async throws {
    let db = try await Self.open()
    defer { db.close() }
    try await db.exec(
      raw: #"""
        CREATE TRIGGER "tg_item_ai" AFTER INSERT ON "tg_item"
        BEGIN UPDATE "tg_item" SET "n" = 42 WHERE "id" = NEW."id"; END
        """#
    )

    let inserted = try await db.insert(TgItem.Draft(n: 1, label: "a"))
    #expect(inserted.n == 1)
    #expect(try await db.find(TgItem.self, id: inserted.id)?.n == 42)

    // Inside one `write {}` the insert and the read agree with the trigger.
    let (returned, required) = try await db.write { db in
      let row = try await db.insert(TgItem.Draft(n: 2, label: "b"))
      return (row, try await db.require(TgItem.self, id: row.id))
    }
    #expect(returned.n == 2)
    #expect(required.n == 42)
    #expect(required.id == returned.id)

    try await db.exec(
      raw: #"""
        CREATE TRIGGER "tg_item_au" AFTER UPDATE ON "tg_item"
        BEGIN UPDATE "tg_item" SET "n" = 142 WHERE "id" = NEW."id"; END
        """#
    )

    var row = inserted
    row.n = 7
    let updated = try await db.update(row)
    #expect(updated.n == 7)
    #expect(try await db.find(TgItem.self, id: row.id)?.n == 142)

    let patched = try await db.update(row.id) { $0.n = .set(8) }
    #expect(patched.n == 8)
    #expect(try await db.find(TgItem.self, id: row.id)?.n == 142)

    // The conflict branch of an upsert.
    row.n = 9
    let upserted = try await db.upsert(row)
    #expect(upserted.n == 9)
    #expect(try await db.find(TgItem.self, id: row.id)?.n == 142)
    let saved = try await db.save(row)
    #expect(saved.n == 9)
    #expect(try await db.find(TgItem.self, id: row.id)?.n == 142)

    // With both triggers in place the insert trigger's `UPDATE` fires the update trigger: the returned row is
    // still the row as the `INSERT` wrote it.
    let last = try await db.insert(TgItem.Draft(n: 3, label: "c"))
    #expect(last.n == 3)
    #expect(try await db.find(TgItem.self, id: last.id)?.n == 142)
  }

  /// `04` §6.1 rule 7 and §6.7 rule 4: a `BEFORE INSERT` trigger with `RAISE(IGNORE)` leaves no row to return.
  @Test func triggerSkippedInsertThrowsUnsupported() async throws {
    let db = try await Self.open()
    defer { db.close() }
    try await db.exec(
      raw: #"""
        CREATE TRIGGER "tg_item_bi" BEFORE INSERT ON "tg_item" WHEN NEW."n" < 0
        BEGIN SELECT RAISE(IGNORE); END
        """#
    )
    let label = "bound-label-5d1c"

    // insert(draft) and insert(row): the text names the table and nothing of the row.
    let fromDraft = await Support.error { _ = try await db.insert(TgItem.Draft(n: -1, label: label)) }
    let fromRow = await Support.error { _ = try await db.insert(TgItem(id: 7731, n: -1, label: label)) }
    for error in [fromDraft, fromRow] {
      let unsupported = try #require(error as? LoomORMError)
      #expect(unsupported == .unsupported(Self.insertSkipped))
      for text in [
        unsupported.errorDescription ?? "", String(describing: unsupported), String(reflecting: unsupported),
      ] {
        #expect(text.contains("tg_item"))
        #expect(!text.contains(label))
        #expect(!text.contains("-1"))
        #expect(!text.contains("7731"))
      }
    }
    #expect(try await Support.count("tg_item", on: db) == 0)

    // insert(contentsOf:): the first skipped draft fails the batch.
    let batch = await Support.error {
      _ = try await db.insert(contentsOf: [
        TgItem.Draft(n: 1, label: "ok"), TgItem.Draft(n: -1, label: label), TgItem.Draft(n: 2, label: "ok"),
      ])
    }
    #expect(batch as? LoomORMError == .unsupported(Self.insertSkipped))
    #expect(try await Support.count("tg_item", on: db) == 0)

    // Inside `write {}` the error is catchable; the transaction stays open and unaffected.
    try await db.write { db in
      _ = try await db.insert(TgItem.Draft(id: 1, n: 1, label: "earlier"))
      let skipped = await Support.error { _ = try await db.insert(TgItem.Draft(n: -1, label: label)) }
      #expect(skipped as? LoomORMError == .unsupported(Self.insertSkipped))
      _ = try await db.insert(TgItem.Draft(id: 2, n: 2, label: "later"))
    }
    #expect(try await Support.strings(#"SELECT "label" FROM "tg_item" ORDER BY "id""#, on: db) == ["earlier", "later"])

    // insertIfAbsent cannot tell a skipped row from a conflict.
    #expect(try await db.insertIfAbsent(TgItem.Draft(n: -1, label: label)) == nil)
    #expect(try await Support.count("tg_item", on: db) == 2)

    // upsert of a `DO UPDATE` type: a new key and an existing one.
    #expect(TgItem.upsertUpdatesOnConflict)
    let newKey = await Support.error { _ = try await db.upsert(TgItem(id: 3, n: -1, label: label)) }
    #expect(newKey as? LoomORMError == .unsupported(Self.upsertSkipped))
    let (existingKey, statements) = await db.recordingExecutedSQL {
      await Support.error { _ = try await db.upsert(TgItem(id: 1, n: -1, label: label)) }
    }
    #expect(existingKey as? LoomORMError == .unsupported(Self.upsertSkipped))
    #expect(statements == [TgItem.upsertSQL])
    #expect(!statements.contains(TgItem.selectByIDSQL))
    let saved = await Support.error { _ = try await db.save(TgItem(id: 1, n: -1, label: label)) }
    #expect(saved as? LoomORMError == .unsupported(Self.upsertSkipped))
    #expect(try await db.find(TgItem.self, id: 1) == TgItem(id: 1, n: 1, label: "earlier"))
    #expect(try await Support.count("tg_item", on: db) == 2)
  }

  /// `04` §6.1 rule 7: a skipped update is classified by §6.4, a skipped delete is not counted, and an `AFTER`
  /// trigger with `RAISE(IGNORE)` skips nothing.
  @Test func triggerSkippedUpdateAndDelete() async throws {
    let db = try await Self.open()
    defer { db.close() }
    let item = try await db.insert(TgItem.Draft(n: 1, label: "a"))
    let entry = try await db.insert(AuditEntry.Draft(payload: [:], actor: "x"))
    try await db.exec(raw: #"CREATE TRIGGER "tg_item_bu" BEFORE UPDATE ON "tg_item" BEGIN SELECT RAISE(IGNORE); END"#)
    try await db.exec(
      raw: #"CREATE TRIGGER "audit_log_bu" BEFORE UPDATE ON "audit_log" BEGIN SELECT RAISE(IGNORE); END"#
    )

    // Unversioned: no version check, so `.notFound` although the row exists.
    var changed = item
    changed.n = 5
    let unversioned = await Support.error { _ = try await db.update(changed) }
    #expect(unversioned as? LoomORMError == .notFound(entity: "tg_item", id: "TgItem#\(item.id.rawValue)"))
    let patch = await Support.error { _ = try await db.update(item.id) { $0.n = .set(6) } }
    #expect(patch as? LoomORMError == .notFound(entity: "tg_item", id: "TgItem#\(item.id.rawValue)"))
    #expect(try await db.exists(TgItem.self, id: item.id))
    #expect(try await db.find(TgItem.self, id: item.id) == item)

    // Versioned: the probe finds the row, so `.staleEntity`.
    let versioned = await Support.error { _ = try await db.update(entry) }
    #expect(versioned as? LoomORMError == .staleEntity(entity: "audit_log", id: "AuditEntry#\(entry.id.rawValue)"))
    let checked = await Support.error {
      _ = try await db.update(entry.id, expectedVersion: 0) { $0.payload = .set(["k": "v"]) }
    }
    #expect(checked as? LoomORMError == .staleEntity(entity: "audit_log", id: "AuditEntry#\(entry.id.rawValue)"))
    let unchecked = await Support.error { _ = try await db.update(entry.id) { $0.payload = .set(["k": "v"]) } }
    #expect(unchecked as? LoomORMError == .notFound(entity: "audit_log", id: "AuditEntry#\(entry.id.rawValue)"))
    #expect(try await db.find(AuditEntry.self, id: entry.id)?.revision == 0)

    // A skipped delete: the row is not counted and is still there.
    try await db.exec(raw: #"CREATE TRIGGER "tg_item_bd" BEFORE DELETE ON "tg_item" BEGIN SELECT RAISE(IGNORE); END"#)
    #expect(try await db.delete(TgItem.self, id: item.id) == false)
    #expect(try await db.delete(item) == false)
    #expect(try await db.delete(TgItem.self, ids: [item.id]) == 0)
    #expect(try await db.exists(TgItem.self, id: item.id))
    #expect(try await Support.count("tg_item", on: db) == 1)

    // An `AFTER INSERT` trigger with `RAISE(IGNORE)`: the row is written and returned.
    try await db.exec(raw: #"CREATE TRIGGER "tg_item_ai" AFTER INSERT ON "tg_item" BEGIN SELECT RAISE(IGNORE); END"#)
    let kept = try await db.insert(TgItem.Draft(n: 3, label: "kept"))
    #expect(kept.n == 3)
    #expect(kept.label == "kept")
    #expect(try await db.find(TgItem.self, id: kept.id) == kept)
    #expect(try await Support.count("tg_item", on: db) == 2)
  }

  /// `04` §6.1 rule 7, `11` §6.1: `RAISE(ABORT, 'm')` fails the statement with `SQLITE_CONSTRAINT_TRIGGER`.
  @Test func triggerRaiseAbortIsConstraintViolation() async throws {
    let db = try await Self.open()
    defer { db.close() }
    try await db.exec(
      raw: #"CREATE TRIGGER "tg_item_bi" BEFORE INSERT ON "tg_item" BEGIN SELECT RAISE(ABORT, 'not allowed'); END"#
    )
    let draft = TgItem.Draft(n: 1, label: "a")

    let mapped = await Support.error { _ = try await db.insert(draft) }
    #expect(mapped as? LoomORMError == .constraintViolation(message: "not allowed"))
    let absent = await Support.error { _ = try await db.insertIfAbsent(draft) }
    #expect(absent as? LoomORMError == .constraintViolation(message: "not allowed"))
    let upserted = await Support.error { _ = try await db.upsert(TgItem(id: 1, n: 1, label: "a")) }
    #expect(upserted as? LoomORMError == .constraintViolation(message: "not allowed"))

    // The error of the same statement before the mapping.
    let raw = await Support.error {
      _ = try await db.decodedRows(TgItem.insertSQL, as: TgItem.self, binder: TgItem.insertBinder(draft))
    }
    let underlying = try #require(raw as? LoomError)
    #expect(underlying.sqlite == .constraint)
    #expect(underlying.sqliteExtended == .constraintTrigger)
    #expect(underlying.message == "not allowed")
    #expect(
      LoomORMError.constraintError(from: underlying, table: "tg_item") == .constraintViolation(message: "not allowed")
    )
    #expect(try await Support.count("tg_item", on: db) == 0)
  }
}
