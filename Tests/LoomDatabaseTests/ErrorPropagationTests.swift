import Foundation
@_spi(Testing) import LoomCore
import LoomTesting
import Testing

@testable import Loom

/// What the row writes and the by-key reads throw besides constraint errors (`11-errors.md` §6.3, §6.4, §6.8,
/// §6.9; §11 `ErrorPropagationTests`, the cases of Phase 3). The cases about `Query`, observation, live objects
/// and the migrator are in the suites of their phases.
@DatabaseActor
@Suite struct ErrorPropagationTests {
  // MARK: .notFound and .staleEntity

  /// `11` §6.4 rules 3, 4 and 7; `04` §6.4.
  @Test func updateOfAMissingRowAndOfAStaleRow() async throws {
    let db = try await ErSupport.migrated(User.self, AuditEntry.self)
    defer { db.close() }

    let missing = await ErSupport.ormError { _ = try await db.update(User(id: 99, name: "x")) }
    #expect(missing == .notFound(entity: "user", id: "User#99"))
    #expect(missing?.errorDescription == "user with id User#99 was not found.")

    let entry = try await db.insert(AuditEntry.Draft(payload: [:], actor: "x"))
    // Another writer changes the row first.
    try await db.exec(raw: #"UPDATE "audit_log" SET "revision" = "revision" + 1"#)
    let stale = await ErSupport.ormError { _ = try await db.update(entry) }
    #expect(stale == .staleEntity(entity: "audit_log", id: "AuditEntry#1"))
    #expect(
      stale?.errorDescription == "audit_log with id AuditEntry#1 was modified by another writer; reload and retry."
    )
    let stalePatch = await ErSupport.ormError {
      _ = try await db.update(entry.id, expectedVersion: entry.revision) { $0.payload = .set(["k": "v"]) }
    }
    #expect(stalePatch == stale)
    // Neither wrote: the revision is the other writer's.
    let stored = try await db.require(AuditEntry.self, id: entry.id)
    #expect(stored.revision == 1)
    #expect(stored.payload == [:])
    // The value that was read again can be updated.
    #expect(try await db.update(stored).revision == 2)

    // A versioned row that is gone is missing, not stale.
    #expect(try await db.delete(stored))
    let gone = await ErSupport.ormError { _ = try await db.update(entry) }
    #expect(gone == .notFound(entity: "audit_log", id: "AuditEntry#1"))
  }

  /// `11` §2 requirement 5, §6.4 rules 3 to 5: the probe runs only after a version check. The calls are outside a
  /// transaction scope, so the recordings hold none of LoomCore's transaction statements.
  @Test func probeRule() async throws {
    let db = try await ErSupport.migrated(User.self, AuditEntry.self)
    defer { db.close() }
    let entry = try await db.insert(AuditEntry.Draft(payload: [:], actor: "x"))
    try await db.exec(raw: #"UPDATE "audit_log" SET "revision" = "revision" + 1"#)
    let patchSQL = #"UPDATE "audit_log" SET "payload" = ?, "revision" = "audit_log"."revision" + 1"#
    let returning = " RETURNING \(AuditEntry.selectList)"
    let key = #" WHERE "audit_log"."id" = ?"#
    let version = #" AND "audit_log"."revision" = ?"#

    // A type without a version column: the `UPDATE` and nothing else.
    let (unversioned, unversionedSQL) = await db.recordingExecutedSQL {
      await ErSupport.ormError { _ = try await db.update(User(id: 99, name: "x")) }
    }
    #expect(unversioned == .notFound(entity: "user", id: "User#99"))
    #expect(unversionedSQL == [User.updateSQL])
    let (unversionedPatch, unversionedPatchSQL) = await db.recordingExecutedSQL {
      await ErSupport.ormError { _ = try await db.update(User.ID(99)) { $0.name = .set("x") } }
    }
    #expect(unversionedPatch == .notFound(entity: "user", id: "User#99"))
    #expect(unversionedPatchSQL.count == 1)
    #expect(unversionedPatchSQL.first?.hasPrefix(#"UPDATE "user" SET "name" = ?"#) == true)

    // A patch without `expectedVersion` on a versioned type: no check, so no probe.
    let (unchecked, uncheckedSQL) = await db.recordingExecutedSQL {
      await ErSupport.ormError { _ = try await db.update(AuditEntry.ID(99)) { $0.payload = .set(["k": "v"]) } }
    }
    #expect(unchecked == .notFound(entity: "audit_log", id: "AuditEntry#99"))
    #expect(uncheckedSQL.map(normalizedSQL) == [normalizedSQL(patchSQL + key + returning)])

    // With a version check: the `UPDATE`, then `existsByIDSQL`.
    let (stale, staleSQL) = await db.recordingExecutedSQL {
      await ErSupport.ormError { _ = try await db.update(entry) }
    }
    #expect(stale == .staleEntity(entity: "audit_log", id: "AuditEntry#1"))
    #expect(staleSQL == [AuditEntry.updateSQL, AuditEntry.existsByIDSQL])
    #expect(AuditEntry.existsByIDSQL == #"SELECT 1 FROM "audit_log" WHERE "audit_log"."id" = ?"#)

    let (stalePatch, stalePatchSQL) = await db.recordingExecutedSQL {
      await ErSupport.ormError {
        _ = try await db.update(entry.id, expectedVersion: 0) { $0.payload = .set(["k": "v"]) }
      }
    }
    #expect(stalePatch == .staleEntity(entity: "audit_log", id: "AuditEntry#1"))
    #expect(
      stalePatchSQL.map(normalizedSQL)
        == [normalizedSQL(patchSQL + key + version + returning), AuditEntry.existsByIDSQL]
    )

    let (missing, missingSQL) = await db.recordingExecutedSQL {
      await ErSupport.ormError {
        _ = try await db.update(AuditEntry.ID(99), expectedVersion: 0) { $0.payload = .set(["k": "v"]) }
      }
    }
    #expect(missing == .notFound(entity: "audit_log", id: "AuditEntry#99"))
    #expect(missingSQL.count == 2)
    #expect(missingSQL.last == AuditEntry.existsByIDSQL)

    // Inside `write {}` the two statements share the scope, and the error rolls it back.
    let (scoped, scopedSQL) = await db.recordingExecutedSQL {
      await ErSupport.ormError {
        try await db.write { db in _ = try await db.update(entry) }
      }
    }
    #expect(scoped == .staleEntity(entity: "audit_log", id: "AuditEntry#1"))
    #expect(
      scopedSQL == [
        "BEGIN IMMEDIATE TRANSACTION", AuditEntry.updateSQL, AuditEntry.existsByIDSQL, "ROLLBACK TRANSACTION",
      ]
    )
  }

  /// `11` §6.4 rules 6 and 7, §2 requirement 9: `require` names the table or view and describes the key.
  @Test func requireThrowsNotFound() async throws {
    let db = try await ErSupport.migrated(
      User.self,
      File.self,
      UserFile.self,
      Group.self,
      Membership.self,
      Counter.self,
      views: [FileUsage.self]
    )
    defer { db.close() }
    let uuid = try #require(UUID(uuidString: "3B2C1A00-0000-4000-8000-000000000001"))

    // An `Int` key, as an `EntityID` and bare.
    let user = await ErSupport.ormError { _ = try await db.require(User.self, id: 42) }
    #expect(user == .notFound(entity: "user", id: "User#42"))
    let counter = await ErSupport.ormError { _ = try await db.require(Counter.self, id: 42) }
    #expect(counter == .notFound(entity: "counter", id: "42"))
    // A `UUID` key.
    let file = await ErSupport.ormError { _ = try await db.require(File.self, id: File.ID(uuid)) }
    #expect(file == .notFound(entity: "file", id: "File#3B2C1A00-0000-4000-8000-000000000001"))
    // A composite key: the generated struct's description.
    let key = Membership.ID(userID: 1, groupID: 2)
    let membership = await ErSupport.ormError { _ = try await db.require(Membership.self, id: key) }
    #expect(membership == .notFound(entity: "membership", id: String(describing: key)))
    // A keyed view.
    let usage = await ErSupport.ormError { _ = try await db.require(FileUsage.self, id: File.ID(uuid)) }
    #expect(usage == .notFound(entity: "v_file_usage", id: "File#3B2C1A00-0000-4000-8000-000000000001"))

    #expect(User.tableName == "user")
    #expect(Membership.tableName == "membership")
    #expect(FileUsage.tableName == "v_file_usage")
    #expect(usage?.errorDescription == "v_file_usage with id File#3B2C1A00-0000-4000-8000-000000000001 was not found.")
    // `find` reports the same absence without an error.
    #expect(try await db.find(Membership.self, id: key) == nil)
    #expect(try await db.find(FileUsage.self, id: File.ID(uuid)) == nil)
  }

  // MARK: A decoding failure after a write

  /// `11` §6.3 "A decoding failure after a write", `04` §6.1 rule 8: the error of the returned row propagates
  /// unchanged and the write stays, committed outside a scope and rolled back with one. The clause about an
  /// observation of the table is in `ErrorObservationTests`.
  @Test func decodingFailureAfterAWrite() async throws {
    let url = Support.temporaryURL()
    defer { Support.removeDirectory(of: url) }
    let db = try await Database.open(url: url, configuration: Support.configuration(ErSupport.migrator([ErDoc.self])))
    defer { db.close() }
    let other = try Database.open(url: url)
    defer { other.close() }
    // Row 1 holds a raw value `Status` does not have; row 2 holds JSON of another shape.
    try await db.exec(
      raw: """
        INSERT INTO "er_doc" ("id", "title", "status", "samples")
        VALUES (1, 'old', 'archived', '[]'), (2, 'old', 'draft', '{"a": 1}')
        """
    )
    func title(_ id: Int) async throws -> String {
      try await Support.scalar(String.self, #"SELECT "title" FROM "er_doc" WHERE "id" = \#(id)"#, on: other)
    }

    // The enum column, outside a transaction scope: the patch is committed.
    let enumError = await Support.error { _ = try await db.update(ErDoc.ID(1)) { $0.title = .set("new") } }
    #expect(!(enumError is LoomORMError))
    #expect((enumError as? LoomError)?.core == .typeMappingFailed)
    #expect(try await title(1) == "new")
    #expect(db.isInTransaction == false)

    // Inside `write {}` the error leaves the scope and the patch is rolled back.
    let scopedEnumError = await Support.error {
      try await db.write { db in _ = try await db.update(ErDoc.ID(1)) { $0.title = .set("newer") } }
    }
    #expect((scopedEnumError as? LoomError)?.core == .typeMappingFailed)
    #expect(try await title(1) == "new")

    // The JSON-valued column: `DecodingError`, with the same two outcomes.
    let jsonError = await Support.error { _ = try await db.update(ErDoc.ID(2)) { $0.title = .set("new") } }
    #expect(jsonError is DecodingError)
    #expect(try await title(2) == "new")
    let scopedJSONError = await Support.error {
      try await db.write { db in _ = try await db.update(ErDoc.ID(2)) { $0.title = .set("newer") } }
    }
    #expect(scopedJSONError is DecodingError)
    #expect(try await title(2) == "new")

    // The connection is usable afterwards.
    #expect(try await db.insert(ErDoc.Draft(title: "t", status: .draft, samples: [1.5])).samples == [1.5])
  }

  // MARK: Busy

  /// `11` §7: an error of the application's call is thrown to that call; Loom does not run the call again.
  @Test func noRetryOfAnApplicationsCall() async throws {
    let url = Support.temporaryURL()
    defer { Support.removeDirectory(of: url) }
    var configuration = Support.configuration(ErSupport.migrator([User.self]))
    configuration.busyTimeout = .milliseconds(1)
    let db = try await Database.open(url: url, configuration: configuration)
    defer { db.close() }
    let other = try Database.open(url: url)
    defer { other.close() }
    try await other.exec(raw: "BEGIN IMMEDIATE")

    let (error, statements) = await db.recordingExecutedSQL {
      await Support.error { _ = try await db.insert(User.Draft(name: "ada")) }
    }
    #expect(!(error is LoomORMError))
    let loom = try #require(error as? LoomError)
    #expect(loom.sqlite == .busy)
    #expect(LoomORMError.isBusy(loom))
    #expect(LoomORMError.constraintError(from: loom, table: "user") == nil)
    #expect(statements.filter { $0 == User.insertSQL }.count <= 1)
    #expect(statements.filter { $0 != User.insertSQL } == [])

    try await other.exec(raw: "ROLLBACK")
    #expect(try await Support.count("user", on: db) == 0)
    // The caller retries itself.
    #expect(try await db.insert(User.Draft(name: "ada")).id == 1)
  }

  /// `11` §6.3 "Extended codes": the extended code is read from the connection, whose flag stays off, so the
  /// primary code is unchanged on the same error.
  @Test func extendedCodeWithoutTheConnectionFlag() async throws {
    let db = try await ErSupport.migrated(ErUser.self)
    defer { db.close() }
    _ = try await db.insert(ErUser.Draft(email: "ada@example.com"))

    let error = try #require(
      await ErSupport.rawError(#"INSERT INTO "user" ("email") VALUES ('ada@example.com')"#, on: db)
    )
    #expect(error.sqlite == .constraint)
    #expect(error.sqlite?.rawValue == 19)
    #expect(error.sqliteExtended == .constraintUnique)
    #expect(error.sqliteExtended?.rawValue == 2067)
  }

  // MARK: .unsupported

  /// `11` §6.8, `04` §6.5: `expectedVersion` on a type without a version column is refused before any statement.
  @Test func expectedVersionWithoutAVersionColumn() async throws {
    let db = try await ErSupport.migrated(User.self, File.self, UserFile.self, Attributes.self)
    defer { db.close() }
    let user = try await db.insert(User.Draft(name: "ada"))
    let file = try await db.insert(File.Draft(path: "/a"))
    let created = try await db.insert(UserFile.Draft(userID: user.id, fileID: file.id, size: 1, count: 2))

    let (closure, closureSQL) = await db.recordingExecutedSQL {
      await ErSupport.ormError { _ = try await db.update(created.id, expectedVersion: 0) { $0.size = .set(2) } }
    }
    #expect(closure == .unsupported("user_file has no version column"))
    #expect(closure?.errorDescription == "user_file has no version column")
    #expect(closureSQL == [])

    // The patch form, with an empty patch and for a row that does not exist: the refusal comes first.
    let (empty, emptySQL) = await db.recordingExecutedSQL {
      await ErSupport.ormError { _ = try await db.update(UserFile.ID(), UserFile.Patch(), expectedVersion: 3) }
    }
    #expect(empty == .unsupported("user_file has no version column"))
    #expect(emptySQL == [])
    let (typed, typedSQL) = await db.recordingExecutedSQL {
      await ErSupport.ormError {
        _ = try await db.update(UserFile.self, id: created.id, expectedVersion: 0) { $0.size = .set(2) }
      }
    }
    #expect(typed == .unsupported("user_file has no version column"))
    #expect(typedSQL == [])

    #expect(try await db.require(UserFile.self, id: created.id).size == 1)
  }

  /// `11` §6.8, `04` §6.1 rule 7: an insert or an upsert that a `BEFORE` trigger skipped with `RAISE(IGNORE)` has
  /// no row to return. The statement ran, so the test asserts the message and that the table holds no new row.
  @Test func insertAndUpsertSkippedByATrigger() async throws {
    let db = try await ErSupport.migrated(User.self)
    defer { db.close() }
    let ada = try await db.insert(User.Draft(name: "ada"))
    try await db.exec(
      raw: """
        CREATE TRIGGER "er_skip_insert" BEFORE INSERT ON "user" WHEN NEW."name" = 'skip' \
        BEGIN SELECT RAISE(IGNORE); END
        """
    )
    try await db.exec(
      raw: """
        CREATE TRIGGER "er_skip_update" BEFORE UPDATE ON "user" WHEN NEW."name" = 'skip-update' \
        BEGIN SELECT RAISE(IGNORE); END
        """
    )
    let insert = LoomORMError.unsupported("insert into user returned no row; a trigger skipped it with RAISE(IGNORE)")
    let upsert = LoomORMError.unsupported("upsert into user returned no row; a trigger skipped it with RAISE(IGNORE)")

    #expect(await ErSupport.ormError { _ = try await db.insert(User.Draft(name: "skip")) } == insert)
    #expect(await ErSupport.ormError { _ = try await db.insert(User(id: 7, name: "skip")) } == insert)
    // The batch is rolled back with the row that was written before the skipped one.
    let batch = [User.Draft(name: "kept?"), User.Draft(name: "skip")]
    #expect(await ErSupport.ormError { _ = try await db.insert(contentsOf: batch) } == insert)

    // Both branches of the upsert: the insert that was skipped, and the update of an existing row.
    #expect(await ErSupport.ormError { _ = try await db.upsert(User(id: 7, name: "skip")) } == upsert)
    #expect(await ErSupport.ormError { _ = try await db.save(User(id: 7, name: "skip")) } == upsert)
    #expect(await ErSupport.ormError { _ = try await db.upsert(User(id: ada.id, name: "skip-update")) } == upsert)
    #expect(insert.errorDescription == "insert into user returned no row; a trigger skipped it with RAISE(IGNORE)")

    #expect(try await Support.strings(#"SELECT "name" FROM "user" ORDER BY "id""#, on: db) == ["ada"])
    #expect(db.isInTransaction == false)
    // A row the triggers let through is written as usual.
    #expect(try await db.insert(User.Draft(name: "bob")).name == "bob")
  }

  // MARK: Texts

  /// `11` §2 requirement 7, §6.9: no text of a failing row write repeats a value bound to a column that is not
  /// the key. The clauses about bulk `Query.update`, the decode sites, observation and live objects are in the
  /// suites of their phases.
  @Test func noColumnValuesInTexts() async throws {
    let sentinel = ErSupport.sentinel
    let db = try await ErSupport.raw(ErSupport.secret)
    defer { db.close() }
    _ = try await db.insert(ErSecret.Draft(token: sentinel, code: "ok", memo: sentinel))
    let second = try await db.insert(ErSecret.Draft(token: "plain", code: "ok", memo: "m"))
    let unique = LoomORMError.uniqueViolation(table: "er_secret", columns: ["token"])
    let check = LoomORMError.checkViolation(message: #"length("code") < 5"#)
    let notNull = LoomORMError.notNullViolation(table: "er_secret", column: "memo")

    var failures: [(LoomORMError, any Error)?] = []
    func record(_ expected: LoomORMError, _ body: () async throws -> Void) async {
      failures.append(await Support.error(of: body).map { (expected, $0) })
    }
    // A failing insert: unique, check and not-null.
    await record(unique) { _ = try await db.insert(ErSecret.Draft(token: sentinel, code: "ok", memo: sentinel)) }
    await record(check) { _ = try await db.insert(ErSecret.Draft(token: "t", code: sentinel, memo: sentinel)) }
    await record(notNull) { _ = try await db.insert(ErSecret.Draft(token: sentinel + "-2", code: "ok", memo: nil)) }
    // A failing patch update of the second row, in the same three ways.
    await record(unique) { _ = try await db.update(second.id) { $0.token = .set(sentinel) } }
    await record(check) { _ = try await db.update(second.id) { $0.code = .set(sentinel) } }
    await record(notNull) {
      _ = try await db.update(second.id) {
        $0.token = .set(sentinel + "-3")
        $0.memo = .set(nil)
      }
    }

    #expect(failures.count == 6)
    for failure in failures {
      let (expected, error) = try #require(failure)
      #expect(error as? LoomORMError == expected)
      for text in ErSupport.texts(of: error) {
        #expect(!text.isEmpty)
        #expect(!text.contains("S3NTINEL"), "\(expected)")
      }
    }
    #expect(try await Support.count("er_secret", on: db) == 2)
    #expect(try await db.require(ErSecret.self, id: second.id) == second)
  }

  /// `11` §2 requirement 7: the documented exception. A primary-key value identifies the row an error is about,
  /// so a text key appears in `.notFound`.
  @Test func textPrimaryKeyAppearsInNotFound() async throws {
    let sentinel = ErSupport.sentinel
    let db = try await ErSupport.migrated(Setting.self)
    defer { db.close() }

    let error = try #require(await ErSupport.ormError { _ = try await db.require(Setting.self, id: sentinel) })
    #expect(error == .notFound(entity: "setting", id: sentinel))
    #expect(error.errorDescription == "setting with id S3NTINEL-7f3a was not found.")
    #expect(String(describing: error) == "notFound: setting with id S3NTINEL-7f3a was not found.")
    #expect(error.localizedDescription.contains(sentinel))

    let updated = await ErSupport.ormError { _ = try await db.update(Setting(id: sentinel, value: "v")) }
    #expect(updated == .notFound(entity: "setting", id: sentinel))
  }

  // MARK: JSON

  /// `11` §2 requirement 3, §6.3: the coding errors of a JSON-valued column are Swift's and are not wrapped. The
  /// clauses about `fetch`, an observation and a live refresh are in the suites of their phases.
  @Test func jsonCodingErrorsPropagate() async throws {
    let db = try await ErSupport.migrated(ErDoc.self)
    defer { db.close() }
    try await db.exec(
      raw: #"INSERT INTO "er_doc" ("id", "title", "status", "samples") VALUES (1, 't', 'draft', '{"a": 1}')"#
    )

    let found = await Support.error { _ = try await db.find(ErDoc.self, id: 1) }
    #expect(found is DecodingError)
    #expect(!(found is LoomError))
    let required = await Support.error { _ = try await db.require(ErDoc.self, id: 1) }
    #expect(required is DecodingError)
    let several = await Support.error { _ = try await db.find(ErDoc.self, ids: [1]) }
    #expect(several is DecodingError)
    // `exists` decodes no row.
    #expect(try await db.exists(ErDoc.self, id: 1))

    let draft = ErDoc.Draft(title: "nan", status: .draft, samples: [1, .nan])
    let inserted = await Support.error { _ = try await db.insert(draft) }
    #expect(inserted is EncodingError)
    #expect(!(inserted is LoomError))
    let absent = await Support.error { _ = try await db.insertIfAbsent(draft) }
    #expect(absent is EncodingError)
    let batch = await Support.error {
      _ = try await db.insert(contentsOf: [ErDoc.Draft(title: "ok", status: .draft, samples: []), draft])
    }
    #expect(batch is EncodingError)
    #expect(try await Support.count("er_doc", on: db) == 1)
    #expect(db.isInTransaction == false)
  }
}
