import Foundation
@_spi(Testing) import LoomCore
import LoomTesting
import Testing

@testable import Loom

/// The Phase 4 part of `11-errors.md` §11 (`13-roadmap.md` §2): `.unboundQuery`, the messages of the bulk-write
/// refusals (§6.8), the mapping of constraint failures from bulk `Query.update` and `Query.delete` (§6.1), and
/// the bulk `Query.update` clause of "No column values in texts". The `observe()` half of §6.6 is in `ErrorObservationTests`.
@DatabaseActor
@Suite struct QueryErrorTests {
  /// The `.unsupported` message `body` is refused with, and the statements that ran meanwhile.
  private static func refusal(
    on db: Database,
    _ body: @DatabaseActor () async throws -> Void
  ) async -> (error: LoomORMError?, recording: [String]) {
    let (error, recording) = await db.recordingExecutedSQL { await Support.error(of: body) }
    return (error as? LoomORMError, recording)
  }

  // MARK: .unboundQuery (§6.6)

  /// `T.all().fetch()` → `.unboundQuery`; `T.all().fetch(on: db)` succeeds.
  @Test func unboundQueryThrowsWithoutADatabase() async throws {
    let db = try await SpSupport.open()
    defer { db.close() }
    let rows = try await SpSupport.insertRunningRows(on: db)

    let error = await ErSupport.ormError { _ = try await User.all().fetch() }
    #expect(error == .unboundQuery)
    #expect(error?.errorDescription == "Query has no database; use db.from(T.self) or fetch(on:).")
    #expect(try await User.all().order(\.id).fetch(on: db) == rows.users)

    // Every execution method, on every shape of query; nothing reaches the database.
    let users = User.all().where { $0.name == "ada" }
    let joined = UserFile.all().join(File.self) { $0.fileID == $1.id }.select { ($0.size, $1.path) }
    let (errors, recording) = await db.recordingExecutedSQL {
      [
        await Support.error { _ = try await users.fetch() },
        await Support.error { _ = try await users.fetchOne() },
        await Support.error { _ = try await users.fetchCount() },
        await Support.error { _ = try await users.select(\.name).fetch() },
        await Support.error { _ = try await joined.fetch() },
        await Support.error { _ = try await joined.fetchOne() },
        await Support.error { _ = try await joined.fetchCount() },
        await Support.error { _ = try await users.update(\.name, to: "x") },
        await Support.error { _ = try await users.update { $0.set(\.name, to: "x") } },
        await Support.error { _ = try await users.delete() },
      ].map { $0 as? LoomORMError }
    }
    #expect(errors == [LoomORMError?](repeating: .unboundQuery, count: 10))
    #expect(recording.isEmpty)

    #expect(try await users.fetch(on: db) == [rows.users[0]])
    #expect(try await users.fetchOne(on: db) == rows.users[0])
    #expect(try await users.fetchCount(on: db) == 1)
    #expect(try await joined.fetchCount(on: db) == 3)
    #expect(try await joined.order { size, _ in [size.size.asc()] }.fetch(on: db).map(\.1) == ["/b", "/a", "/a"])
    #expect(try await users.update(\.name, to: "x", on: db) == 1)
    #expect(try await User.all().where { $0.name == "edsger" }.delete(on: db) == 1)
  }

  // MARK: Bulk-write messages (§6.8)

  /// For `update` and for `delete`: each of the six clauses, no predicate, no assignment, an assignment to `id`;
  /// `ORDER BY` with no predicate reports the first of the two checks.
  @Test func bulkWriteMessages() async throws {
    let db = try await SpSupport.open()
    defer { db.close() }
    _ = try await SpSupport.insertRunningRows(on: db)
    let base = db.from(UserFile.self).where { $0.size > 0 }
    let all = db.from(UserFile.self)
    let clauses: [(String, Query<UserFile, UserFile>)] = [
      ("GROUP BY", base.group { [$0.userID] }),
      ("HAVING", base.having { $0.size.sum() > 1 }),
      ("DISTINCT", base.distinct()),
      ("ORDER BY", base.order(\.size)),
      ("LIMIT", base.limit(1)),
      ("OFFSET", base.offset(1)),
    ]

    var cases: [(expected: String, outcome: (error: LoomORMError?, recording: [String]))] = []
    for (_, query) in clauses {
      cases.append(
        (
          "bulk update on a query with GROUP BY, HAVING, DISTINCT, ORDER BY, LIMIT or OFFSET",
          await Self.refusal(on: db) { _ = try await query.update(\.size, to: 1) }
        )
      )
      cases.append(
        (
          "bulk delete on a query with GROUP BY, HAVING, DISTINCT, ORDER BY, LIMIT or OFFSET",
          await Self.refusal(on: db) { _ = try await query.delete() }
        )
      )
    }
    cases.append(
      (
        "bulk update without a predicate; pass allRows: true",
        await Self.refusal(on: db) { _ = try await all.update(\.size, to: 1) }
      )
    )
    cases.append(
      ("bulk delete without a predicate; pass allRows: true", await Self.refusal(on: db) { _ = try await all.delete() })
    )
    cases.append(
      ("bulk update without an assignment", await Self.refusal(on: db) { _ = try await base.update { _ in } })
    )
    cases.append(
      (
        "bulk update assigns the primary-key column id",
        await Self.refusal(on: db) { _ = try await base.update(\.id, to: UserFile.ID()) }
      )
    )
    // Both an `ORDER BY` and no predicate: the clause is reported, which pins the order of the checks.
    cases.append(
      (
        "bulk update on a query with GROUP BY, HAVING, DISTINCT, ORDER BY, LIMIT or OFFSET",
        await Self.refusal(on: db) { _ = try await all.order(\.size).update(\.size, to: 1) }
      )
    )
    cases.append(
      (
        "bulk delete on a query with GROUP BY, HAVING, DISTINCT, ORDER BY, LIMIT or OFFSET",
        await Self.refusal(on: db) { _ = try await all.order(\.size).delete() }
      )
    )

    #expect(cases.count == 18)
    for (index, (expected, outcome)) in cases.enumerated() {
      #expect(outcome.error == .unsupported(expected), "case \(index)")
      // The text of the case is the message (`11` §3).
      #expect(outcome.error?.errorDescription == expected, "case \(index)")
      #expect(outcome.error.map { String(describing: $0) } == "unsupported: \(expected)", "case \(index)")
      #expect(outcome.recording.isEmpty, "case \(index)")
    }
    #expect(try await Support.count("user_file", on: db) == 3)
  }

  // MARK: Constraint mapping (§6.1, requirement 2)

  /// `UNIQUE` on one column and on two, from both forms of the bulk `update`; the failed statement wrote nothing.
  @Test func bulkUpdateMapsUniqueViolations() async throws {
    let db = try await ErSupport.migrated(ErUser.self, ErPair.self)
    defer { db.close() }
    let ada = try await db.insert(ErUser.Draft(email: "ada@example.com"))
    let bob = try await db.insert(ErUser.Draft(email: "bob@example.com"))
    let expected = LoomORMError.uniqueViolation(table: "user", columns: ["email"])

    let value = await ErSupport.ormError {
      _ = try await db.from(ErUser.self).where { $0.id == bob.id }.update(\.email, to: ada.email)
    }
    #expect(value == expected)
    #expect(value?.errorDescription == "Unique constraint violated on user(email).")
    let closure = await ErSupport.ormError {
      _ = try await db.from(ErUser.self).where { $0.id == bob.id }.update { $0.set(\.email, to: ada.email) }
    }
    #expect(closure == expected)
    // Every row to one value: the second row fails and the first is taken back with the statement.
    let allRows = await ErSupport.ormError {
      _ = try await db.from(ErUser.self).update(\.email, to: "same@example.com", allRows: true)
    }
    #expect(allRows == expected)
    #expect(
      try await Support.strings(#"SELECT "email" FROM "user" ORDER BY "id""#, on: db)
        == ["ada@example.com", "bob@example.com"]
    )
    // Inside a transaction the error is the same and the scope stays usable.
    try await db.write { db in
      let scoped = await ErSupport.ormError {
        _ = try await db.from(ErUser.self).where { $0.id == bob.id }.update(\.email, to: ada.email)
      }
      #expect(scoped == expected)
      let updated = try await db.from(ErUser.self).where { $0.id == bob.id }.update(\.email, to: "b@example.com")
      #expect(updated == 1)
    }
    #expect(try await db.require(ErUser.self, id: bob.id).email == "b@example.com")

    _ = try await db.insert(ErPair.Draft(a: 1, b: 1))
    _ = try await db.insert(ErPair.Draft(a: 1, b: 2))
    let pair = await ErSupport.ormError {
      _ = try await db.from(ErPair.self).where { $0.b == 2 }.update { $0.set(\.b, to: $0.b - 1) }
    }
    #expect(pair == .uniqueViolation(table: "er_pair", columns: ["a", "b"]))
    #expect(try await db.from(ErPair.self).select(\.b).order(\.id).fetch() == [1, 2])
  }

  /// `NOT NULL`, reached through an optional property over a non-null column.
  @Test func bulkUpdateMapsNotNullViolations() async throws {
    let db = try await ErSupport.raw(ErSupport.note)
    defer { db.close() }
    let row = try await db.insert(ErNote.Draft(body: "text", tag: "x"))
    let expected = LoomORMError.notNullViolation(table: "er_note", column: "body")

    let value = await ErSupport.ormError {
      _ = try await db.from(ErNote.self).where { $0.tag == "x" }.update(\.body, to: nil)
    }
    #expect(value == expected)
    let closure = await ErSupport.ormError {
      _ = try await db.from(ErNote.self).update(allRows: true) { $0.set(\.body, to: String?.none) }
    }
    #expect(closure == expected)
    #expect(try await db.require(ErNote.self, id: row.id) == row)
  }

  /// Foreign keys: a child pointed at a missing parent by a bulk `update`, and a parent removed by a bulk
  /// `delete` under `RESTRICT` (the trigger code with the foreign-key text) and under `NO ACTION`.
  @Test func bulkWritesMapForeignKeyViolations() async throws {
    let db = try await ErSupport.migrated(ErParent.self, ErRestricted.self, ErNoAction.self)
    defer { db.close() }
    let restricting = try await db.insert(ErParent.Draft(name: "restrict"))
    let plain = try await db.insert(ErParent.Draft(name: "no action"))
    let free = try await db.insert(ErParent.Draft(name: "free"))
    let child = try await db.insert(ErRestricted.Draft(parentID: restricting.id))
    _ = try await db.insert(ErNoAction.Draft(parentID: plain.id))
    let expected = LoomORMError.foreignKeyViolation(message: ErSupport.foreignKeyMessage)

    let update = await ErSupport.ormError {
      _ = try await db.from(ErRestricted.self).where { $0.id == child.id }.update(\.parentID, to: 99)
    }
    #expect(update == expected)
    #expect(update?.errorDescription != nil)
    #expect(try await db.require(ErRestricted.self, id: child.id) == child)

    let restricted = await ErSupport.ormError {
      _ = try await db.from(ErParent.self).where { $0.id == restricting.id }.delete()
    }
    #expect(restricted == expected)
    let noAction = await ErSupport.ormError {
      _ = try await db.from(ErParent.self).where { $0.id == plain.id }.delete()
    }
    #expect(noAction == expected)
    // All rows: the one row that may go stays as well, because the statement failed.
    #expect(await ErSupport.ormError { _ = try await db.from(ErParent.self).delete(allRows: true) } == expected)
    #expect(try await Support.count("er_parent", on: db) == 3)

    // What is not referenced is deleted and counted.
    #expect(try await db.from(ErParent.self).where { $0.id == free.id }.delete() == 1)
    #expect(try await db.from(ErRestricted.self).where { $0.id == child.id }.update(\.parentID, to: plain.id) == 1)
    #expect(try await db.from(ErParent.self).where { $0.id == restricting.id }.delete() == 1)
  }

  /// `11` §6.2: outside a scope a deferred foreign key fails the autocommit statement of a bulk write, which is
  /// mapped; inside `write {}` the statement succeeds and LoomCore's `COMMIT` fails, unmapped.
  @Test func bulkWritesAndADeferredForeignKey() async throws {
    let db = try await ErSupport.migrated(ErParent.self)
    defer { db.close() }
    try await db.exec(raw: ErSupport.deferred)
    let parent = try await db.insert(ErParent.Draft(name: "p"))
    let child = try await db.insert(ErDeferred.Draft(parentID: parent.id))
    let expected = LoomORMError.foreignKeyViolation(message: ErSupport.foreignKeyMessage)

    let update = await ErSupport.ormError {
      _ = try await db.from(ErDeferred.self).where { $0.id == child.id }.update(\.parentID, to: 99)
    }
    #expect(update == expected)
    let delete = await ErSupport.ormError { _ = try await db.from(ErParent.self).delete(allRows: true) }
    #expect(delete == expected)

    let scoped = await Support.error {
      try await db.write { db in
        let deleted = try await db.from(ErParent.self).delete(allRows: true)
        #expect(deleted == 1)
      }
    }
    #expect(!(scoped is LoomORMError))
    let loom = try #require(scoped as? LoomError)
    #expect(loom.sqliteExtended == .constraintForeignKey)
    #expect(loom.message == ErSupport.foreignKeyMessage)
    #expect(db.isInTransaction == false)
    #expect(try await Support.count("er_parent", on: db) == 1)
    #expect(try await db.require(ErDeferred.self, id: child.id) == child)
  }

  /// `11` §6.1 rule 7, the half `ErrorMappingTests.check` left to this phase: each `CHECK` violated by a bulk
  /// `Query.update`, with the case and message its insert has.
  @Test func bulkUpdateMapsCheckViolations() async throws {
    // A named check reports its name.
    let raw = try await ErSupport.raw(ErSupport.sized)
    defer { raw.close() }
    let named = LoomORMError.checkViolation(message: "size_max")
    #expect(await ErSupport.ormError { _ = try await raw.insert(ErSized.Draft(size: 1000)) } == named)
    let sized = try await raw.insert(ErSized.Draft(size: 1))
    #expect(
      await ErSupport.ormError {
        _ = try await raw.from(ErSized.self).where { $0.id == sized.id }.update(\.size, to: 1000)
      } == named
    )
    #expect(
      await ErSupport.ormError {
        _ = try await raw.from(ErSized.self).update(allRows: true) { $0.set(\.size, to: $0.size + 999) }
      } == named
    )
    #expect(try await raw.require(ErSized.self, id: sized.id) == sized)

    let db = try await ErSupport.migrated(ErLabelled.self, ErBox.self, ErRange.self)
    defer { db.close() }

    // An entry that starts with a function reports the expression as written.
    let function = LoomORMError.checkViolation(message: #"length("label") > 0"#)
    #expect(await ErSupport.ormError { _ = try await db.insert(ErLabelled.Draft(label: "")) } == function)
    let labelled = try await db.insert(ErLabelled.Draft(label: "x"))
    #expect(
      await ErSupport.ormError {
        _ = try await db.from(ErLabelled.self).where { $0.label == "x" }.update(\.label, to: "")
      } == function
    )
    #expect(try await db.require(ErLabelled.self, id: labelled.id) == labelled)

    // An entry that starts with a quoted column reports that identifier alone.
    let identifier = LoomORMError.checkViolation(message: "size")
    #expect(await ErSupport.ormError { _ = try await db.insert(ErBox.Draft(size: -1)) } == identifier)
    let box = try await db.insert(ErBox.Draft(size: 1))
    #expect(
      await ErSupport.ormError {
        _ = try await db.from(ErBox.self).where { $0.size > 0 }.update { $0.set(\.size, to: $0.size - 2) }
      } == identifier
    )
    #expect(try await db.require(ErBox.self, id: box.id) == box)

    // Two entries that start with the same column give the same message, whichever fails.
    let range = try await db.insert(ErRange.Draft(size: 1))
    for size in [-1, 1000] {
      #expect(await ErSupport.ormError { _ = try await db.insert(ErRange.Draft(size: size)) } == identifier)
      #expect(
        await ErSupport.ormError {
          _ = try await db.from(ErRange.self).where { $0.id == range.id }.update(\.size, to: size)
        } == identifier
      )
    }
    #expect(try await db.require(ErRange.self, id: range.id).size == 1)
  }

  /// The general case: a `STRICT` datatype failure and a `RAISE` in a trigger, with SQLite's message; the
  /// message that SQLite uses for `RESTRICT` maps to the foreign-key case.
  @Test func bulkWritesMapOtherConstraintFailures() async throws {
    let strict = try await ErSupport.raw(ErSupport.strict)
    defer { strict.close() }
    try await strict.exec(raw: #"INSERT INTO "er_strict" ("amount") VALUES (1)"#)
    let datatype = await ErSupport.ormError {
      _ = try await strict.from(ErStrict.self).update(\.amount, to: "abc", allRows: true)
    }
    #expect(datatype == .constraintViolation(message: "cannot store TEXT value in INTEGER column er_strict.amount"))
    #expect(try await Support.scalar(Int.self, #"SELECT "amount" FROM "er_strict""#, on: strict) == 1)

    let db = try await ErSupport.raw(
      ErSupport.guarded,
      ErSupport.guardTrigger("BEFORE UPDATE", name: "abort", "SELECT RAISE(ABORT, 'msg')"),
      ErSupport.guardTrigger("BEFORE UPDATE", name: "fk", "SELECT RAISE(ABORT, 'FOREIGN KEY constraint failed')"),
      #"CREATE TRIGGER "er_guard_delete" BEFORE DELETE ON "er_guarded" BEGIN SELECT RAISE(ABORT, 'kept'); END"#
    )
    defer { db.close() }
    let row = try await db.insert(ErGuarded.Draft(name: "plain"))
    let rows = db.from(ErGuarded.self).where { $0.id == row.id }
    #expect(
      await ErSupport.ormError { _ = try await rows.update(\.name, to: "abort") }
        == .constraintViolation(message: "msg")
    )
    #expect(
      await ErSupport.ormError { _ = try await rows.update(\.name, to: "fk") }
        == .foreignKeyViolation(message: ErSupport.foreignKeyMessage)
    )
    #expect(await ErSupport.ormError { _ = try await rows.delete() } == .constraintViolation(message: "kept"))
    #expect(try await db.require(ErGuarded.self, id: row.id) == row)
  }

  /// An error that is no constraint failure propagates as LoomCore's.
  @Test func otherErrorsOfABulkWriteAreNotMapped() async throws {
    let db = try await Support.memory()
    defer { db.close() }

    let delete = await Support.error { _ = try await db.from(ErNamed.self).where { $0.name == "x" }.delete() }
    #expect(!(delete is LoomORMError))
    #expect((delete as? LoomError)?.sqlite == .error)
    #expect((delete as? LoomError)?.message.hasPrefix("no such table") == true)
    let update = await Support.error { _ = try await db.from(ErNamed.self).update(\.name, to: "x", allRows: true) }
    #expect(!(update is LoomORMError))
    #expect((update as? LoomError)?.sqlite == .error)
  }

  // MARK: Texts

  /// `11` §2 requirement 7, §11 "No column values in texts", the bulk `Query.update` clause: no text of the
  /// error repeats a value the statement bound.
  @Test func noColumnValuesInTextsOfABulkUpdate() async throws {
    let sentinel = ErSupport.sentinel
    let db = try await ErSupport.raw(ErSupport.secret)
    defer { db.close() }
    _ = try await db.insert(ErSecret.Draft(token: sentinel, code: "ok", memo: sentinel))
    let second = try await db.insert(ErSecret.Draft(token: "plain", code: "ok", memo: "m"))
    let target = db.from(ErSecret.self).where { $0.id == second.id }
    let unique = LoomORMError.uniqueViolation(table: "er_secret", columns: ["token"])
    let check = LoomORMError.checkViolation(message: #"length("code") < 5"#)
    let notNull = LoomORMError.notNullViolation(table: "er_secret", column: "memo")

    var failures: [(LoomORMError, any Error)?] = []
    func record(_ expected: LoomORMError, _ body: () async throws -> Void) async {
      failures.append(await Support.error(of: body).map { (expected, $0) })
    }
    await record(unique) { _ = try await target.update(\.token, to: sentinel) }
    await record(check) { _ = try await target.update(\.code, to: sentinel) }
    await record(notNull) {
      _ = try await target.update {
        $0.set(\.token, to: sentinel + "-3")
        $0.set(\.memo, to: String?.none)
      }
    }
    // The sentinel in the predicate as well as in the assignment.
    await record(check) {
      _ = try await db.from(ErSecret.self).where { $0.memo == sentinel }.update { $0.set(\.code, to: sentinel) }
    }
    // A refusal names a column and no value.
    await record(.unsupported("bulk update assigns the primary-key column id")) {
      _ = try await db.from(ErSecret.self).where { $0.memo == sentinel }.update {
        $0.set(\.token, to: sentinel)
        $0.set(\.id, to: 9)
      }
    }

    #expect(failures.count == 5)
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
}
