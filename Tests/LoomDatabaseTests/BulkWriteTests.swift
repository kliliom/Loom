import Foundation
@_spi(Testing) import LoomCore
import LoomTesting
import Testing

@testable import Loom

// MARK: - Models

/// A table without a key: it has no version column and no column a bulk update refuses.
@Table("bw_note")
struct BwNote {
  var label: String
  var hits: Int
}

// MARK: - Helpers

/// A value that is not `Sendable`, captured by the closures of the isolation cases.
final class BwBox {
  var value = 3
  var calls = 0
}

private struct BwRollback: Error {}

/// What a refused bulk write left behind: the message of `.unsupported` and the statements that ran.
private struct BwRefusal: Sendable {
  var message: String?
  var recording: [String]
}

@DatabaseActor
private enum BwSupport {
  static let clauseMessage = "on a query with GROUP BY, HAVING, DISTINCT, ORDER BY, LIMIT or OFFSET"

  /// A query with each clause a bulk write refuses, on top of `base`. `order` has two forms.
  static func restricted(_ base: Query<UserFile, UserFile>) -> [(clause: String, query: Query<UserFile, UserFile>)] {
    [
      ("order", base.order(\.size)),
      ("order {}", base.order { [$0.size.desc()] }),
      ("limit", base.limit(1)),
      ("offset", base.offset(1)),
      ("group", base.group { [$0.userID] }),
      ("having", base.having { $0.size.sum() > 1 }),
      ("distinct", base.distinct()),
    ]
  }

  /// Runs `body`, which must be refused, inside the recording.
  static func refusal(on db: Database, _ body: @DatabaseActor () async throws -> Void) async -> BwRefusal {
    let (error, recording) = await db.recordingExecutedSQL { await Support.error(of: body) }
    return BwRefusal(message: (error as? LoomORMError)?.unsupportedMessage, recording: recording)
  }

  /// `"size"|"count"` of every user file, in the order of `rows`.
  static func sizesAndCounts(of rows: SpRows, on db: Database) async throws -> [String] {
    var result: [String] = []
    for userFile in rows.userFiles {
      let row = try await db.require(UserFile.self, id: userFile.id)
      result.append("\(row.size)|\(row.count)")
    }
    return result
  }

  static func revisions(on db: Database) async throws -> [Int] {
    try await db.query(raw: #"SELECT "revision" FROM "audit_log" ORDER BY "id""#) { stmt, index, _ in
      try Int.column(of: stmt, at: &index)
    }
  }

  static func noteDatabase() async throws -> Database {
    let db = try await Support.memory(Migrator(migrations: [], schema: Schema(tables: [BwNote.self])))
    try await db.exec(raw: #"INSERT INTO "bw_note" ("label", "hits") VALUES ('a', 1), ('b', 2), ('c', 3)"#)
    return db
  }
}

// MARK: The isolation cases (`03` §6.8 rule 40): they are compile-time first, this file builds in Swift 6 mode.

/// A `@MainActor` class whose method calls the closure form of `update`. The closure reads a property of the
/// class and a non-`Sendable` local.
@MainActor
private final class BwScreen {
  var bonus = 7
  let db: Database

  init(db: Database) { self.db = db }

  func resize(filesOf userID: User.ID) async throws -> (updated: Int, calls: Int) {
    let box = BwBox()
    let updated = try await db.from(UserFile.self).where { $0.userID == userID }.update {
      MainActor.assertIsolated()
      box.calls += 1
      $0.set(\.size, to: self.bonus + box.value)
    }
    return (updated, box.calls)
  }
}

/// The same call from a function on `DatabaseActor`.
@DatabaseActor
private func bwResizeOnTheDatabaseActor(_ db: Database, filesOf userID: User.ID) async throws -> (Int, Int) {
  let box = BwBox()
  box.value = 20
  let updated = try await db.from(UserFile.self).where { $0.userID == userID }.update {
    box.calls += 1
    $0.set(\.size, to: $0.size + box.value)
  }
  return (updated, box.calls)
}

/// The same call from a nonisolated `async` function.
nonisolated private func bwResizeFromNoActor(_ db: Database, filesOf userID: User.ID) async throws -> (Int, Int) {
  let box = BwBox()
  box.value = 100
  let updated = try await db.from(UserFile.self).where { $0.userID == userID }.update {
    box.calls += 1
    $0.set(\.size, to: box.value)
    $0.set(\.count, to: $0.count + box.calls)
  }
  return (updated, box.calls)
}

// MARK: - Suite

/// `03-query-dsl.md` §11 `BulkWriteTests`: the bulk `update` and `delete` of §3.5 and §6.4.
@DatabaseActor
@Suite struct BulkWriteTests {
  // MARK: Refusals (§6.4 rule 21)

  /// A query with any of the six clauses is refused, with one text per verb, before any statement runs.
  @Test func refusesAQueryWithARestrictingClause() async throws {
    let db = try await SpSupport.open()
    defer { db.close() }
    let rows = try await SpSupport.insertRunningRows(on: db)
    let before = try await BwSupport.sizesAndCounts(of: rows, on: db)

    let restricted = BwSupport.restricted(db.from(UserFile.self).where { $0.size > 0 })
    #expect(restricted.count == 7)
    for (clause, query) in restricted {
      let deleted = await BwSupport.refusal(on: db) { _ = try await query.delete() }
      #expect(
        deleted.message == "bulk delete on a query with GROUP BY, HAVING, DISTINCT, ORDER BY, LIMIT or OFFSET",
        "\(clause)"
      )
      #expect(deleted.recording.isEmpty, "\(clause)")

      let expected = "bulk update on a query with GROUP BY, HAVING, DISTINCT, ORDER BY, LIMIT or OFFSET"
      let closure = await BwSupport.refusal(on: db) { _ = try await query.update { $0.set(\.size, to: 1) } }
      #expect(closure.message == expected, "\(clause)")
      #expect(closure.recording.isEmpty, "\(clause)")
      let value = await BwSupport.refusal(on: db) { _ = try await query.update(\.size, to: 1) }
      #expect(value.message == expected, "\(clause)")
      #expect(value.recording.isEmpty, "\(clause)")

      // `allRows: true` lifts the predicate check and no other.
      let allRows = await BwSupport.refusal(on: db) { _ = try await query.delete(allRows: true) }
      #expect(allRows.message == "bulk delete \(BwSupport.clauseMessage)", "\(clause)")
      #expect(allRows.recording.isEmpty, "\(clause)")
    }

    #expect(try await BwSupport.sizesAndCounts(of: rows, on: db) == before)
    #expect(try await Support.count("user_file", on: db) == 3)
  }

  /// No predicate and no `allRows: true`.
  @Test func refusesAWriteWithoutAPredicate() async throws {
    let db = try await SpSupport.open()
    defer { db.close() }
    let rows = try await SpSupport.insertRunningRows(on: db)
    let before = try await BwSupport.sizesAndCounts(of: rows, on: db)
    let all = db.from(UserFile.self)

    let deleted = await BwSupport.refusal(on: db) { _ = try await all.delete() }
    #expect(deleted.message == "bulk delete without a predicate; pass allRows: true")
    #expect(deleted.recording.isEmpty)
    let explicit = await BwSupport.refusal(on: db) { _ = try await all.delete(allRows: false) }
    #expect(explicit.message == "bulk delete without a predicate; pass allRows: true")
    #expect(explicit.recording.isEmpty)

    let closure = await BwSupport.refusal(on: db) { _ = try await all.update { $0.set(\.size, to: 1) } }
    #expect(closure.message == "bulk update without a predicate; pass allRows: true")
    #expect(closure.recording.isEmpty)
    let value = await BwSupport.refusal(on: db) { _ = try await all.update(\.size, to: 1) }
    #expect(value.message == "bulk update without a predicate; pass allRows: true")
    #expect(value.recording.isEmpty)

    #expect(try await BwSupport.sizesAndCounts(of: rows, on: db) == before)
  }

  /// An update whose closure assigns nothing.
  @Test func refusesAnUpdateWithoutAnAssignment() async throws {
    let db = try await SpSupport.open()
    defer { db.close() }
    _ = try await SpSupport.insertRunningRows(on: db)

    let filtered = await BwSupport.refusal(on: db) {
      _ = try await db.from(UserFile.self).where { $0.size > 0 }.update { _ in }
    }
    #expect(filtered.message == "bulk update without an assignment")
    #expect(filtered.recording.isEmpty)
    let allRows = await BwSupport.refusal(on: db) {
      _ = try await db.from(UserFile.self).update(allRows: true) { _ in }
    }
    #expect(allRows.message == "bulk update without an assignment")
    #expect(allRows.recording.isEmpty)
    // A version column is no assignment of the caller's: nothing is bumped on its own.
    _ = try await db.insert(AuditEntry.Draft(payload: [:], actor: "ada"))
    let versioned = await BwSupport.refusal(on: db) {
      _ = try await db.from(AuditEntry.self).update(allRows: true) { _ in }
    }
    #expect(versioned.message == "bulk update without an assignment")
    #expect(versioned.recording.isEmpty)
    #expect(try await BwSupport.revisions(on: db) == [0])
  }

  /// An assignment to a column of the primary key; the message has the SQL name of the column, unquoted.
  @Test func refusesAnAssignmentToAPrimaryKeyColumn() async throws {
    let db = try await SpSupport.open()
    defer { db.close() }
    let rows = try await SpSupport.insertRunningRows(on: db)
    let memberships = try await SpSupport.insertMemberships(2, on: db)
    let userFiles = db.from(UserFile.self).where { $0.size > 0 }

    let value = await BwSupport.refusal(on: db) { _ = try await userFiles.update(\.id, to: UserFile.ID()) }
    #expect(value.message == "bulk update assigns the primary-key column id")
    #expect(value.recording.isEmpty)
    let closure = await BwSupport.refusal(on: db) {
      _ = try await userFiles.update { $0.set(\.id, to: UserFile.ID()) }
    }
    #expect(closure.message == "bulk update assigns the primary-key column id")
    #expect(closure.recording.isEmpty)
    // After an assignment that is allowed, and with `allRows: true`.
    let second = await BwSupport.refusal(on: db) {
      _ = try await db.from(UserFile.self).update(allRows: true) {
        $0.set(\.size, to: 1)
        $0.set(\.id, to: UserFile.ID())
      }
    }
    #expect(second.message == "bulk update assigns the primary-key column id")
    #expect(second.recording.isEmpty)
    // An expression is refused as a value is.
    let users = await BwSupport.refusal(on: db) {
      _ = try await db.from(Counter.self).where { $0.hits > 0 }.update { $0.set(\.id, to: $0.id + 1) }
    }
    #expect(users.message == "bulk update assigns the primary-key column id")
    #expect(users.recording.isEmpty)

    // A composite key: each of its columns, and the first in assignment order when there are several.
    let members = db.from(Membership.self).where { $0.role.like("r%") }
    let userID = await BwSupport.refusal(on: db) { _ = try await members.update(\.userID, to: rows.users[1].id) }
    #expect(userID.message == "bulk update assigns the primary-key column user_id")
    #expect(userID.recording.isEmpty)
    let groupID = await BwSupport.refusal(on: db) {
      _ = try await members.update { $0.set(\.groupID, to: memberships[0].groupID) }
    }
    #expect(groupID.message == "bulk update assigns the primary-key column group_id")
    #expect(groupID.recording.isEmpty)
    let both = await BwSupport.refusal(on: db) {
      _ = try await members.update {
        $0.set(\.role, to: "x")
        $0.set(\.groupID, to: memberships[0].groupID)
        $0.set(\.userID, to: rows.users[1].id)
      }
    }
    #expect(both.message == "bulk update assigns the primary-key column group_id")
    #expect(both.recording.isEmpty)

    #expect(try await db.from(Membership.self).select(\.role).order(\.role).fetch() == memberships.map(\.role))
    #expect(try await db.require(UserFile.self, id: rows.userFiles[0].id).size == 10)
  }

  /// The checks run in the order of §6.4 rule 21: clauses, predicate, assignment, primary key.
  @Test func checksRunInOrder() async throws {
    let db = try await SpSupport.open()
    defer { db.close() }
    _ = try await SpSupport.insertRunningRows(on: db)
    let all = db.from(UserFile.self)
    let clause = "bulk update \(BwSupport.clauseMessage)"
    let predicate = "bulk update without a predicate; pass allRows: true"

    // A query with `limit` and no predicate reports the clause, the first check.
    var refusals: [(String, BwRefusal)] = []
    refusals.append(
      (
        "bulk delete \(BwSupport.clauseMessage)",
        await BwSupport.refusal(on: db) { _ = try await all.limit(1).delete() }
      )
    )
    refusals.append((clause, await BwSupport.refusal(on: db) { _ = try await all.limit(1).update(\.size, to: 1) }))
    // So does a query with `order` and no predicate (`11` §11).
    refusals.append(
      (
        "bulk delete \(BwSupport.clauseMessage)",
        await BwSupport.refusal(on: db) { _ = try await all.order(\.size).delete() }
      )
    )
    refusals.append((clause, await BwSupport.refusal(on: db) { _ = try await all.order(\.size).update(\.size, to: 1) }))
    // The clause comes before a missing assignment and before a key assignment.
    refusals.append((clause, await BwSupport.refusal(on: db) { _ = try await all.limit(1).update { _ in } }))
    refusals.append(
      (clause, await BwSupport.refusal(on: db) { _ = try await all.distinct().update(\.id, to: UserFile.ID()) })
    )
    // The predicate comes before a missing assignment and before a key assignment.
    refusals.append((predicate, await BwSupport.refusal(on: db) { _ = try await all.update { _ in } }))
    refusals.append((predicate, await BwSupport.refusal(on: db) { _ = try await all.update(\.id, to: UserFile.ID()) }))

    #expect(refusals.count == 8)
    for (index, (expected, refusal)) in refusals.enumerated() {
      #expect(refusal.message == expected, "case \(index)")
      #expect(refusal.recording.isEmpty, "case \(index)")
    }
    #expect(try await Support.count("user_file", on: db) == 3)
  }

  // MARK: allRows and the statements (§5 rows 8, 9, 17 and 19)

  /// `allRows: true` writes every row with a statement that has no `WHERE`.
  @Test func allRowsWritesEveryRow() async throws {
    let db = try await SpSupport.open()
    defer { db.close() }
    let rows = try await SpSupport.insertRunningRows(on: db)

    let (updated, updateRecording) = try await db.recordingExecutedSQL {
      try await db.from(UserFile.self).update(\.count, to: 9, allRows: true)
    }
    #expect(updated == 3)
    #expect(updateRecording.map(normalizedSQL) == [#"UPDATE "user_file" SET "count" = ?"#])
    #expect(try await BwSupport.sizesAndCounts(of: rows, on: db) == ["10|9", "5|9", "30|9"])

    let (closure, closureRecording) = try await db.recordingExecutedSQL {
      try await db.from(UserFile.self).update(allRows: true) { $0.set(\.size, to: $0.size * 2) }
    }
    #expect(closure == 3)
    #expect(closureRecording.map(normalizedSQL) == [#"UPDATE "user_file" SET "size" = ("user_file"."size" * ?)"#])
    #expect(try await BwSupport.sizesAndCounts(of: rows, on: db) == ["20|9", "10|9", "60|9"])

    let (deleted, deleteRecording) = try await db.recordingExecutedSQL {
      try await db.from(Attributes.self).delete(allRows: true)
    }
    #expect(deleted == 3)
    #expect(deleteRecording.map(normalizedSQL) == [#"DELETE FROM "attributes""#])
    #expect(try await Support.count("attributes", on: db) == 0)

    // With a predicate `allRows: true` changes nothing: the predicate still restricts the write.
    #expect(try await db.from(UserFile.self).where { $0.size > 15 }.delete(allRows: true) == 2)
    #expect(try await Support.count("user_file", on: db) == 1)
  }

  /// §5 row 8: `update` with an expression and with a value; the count is the number of rows written.
  @Test func updateWithExpressionAndValue() async throws {
    let db = try await SpSupport.open()
    defer { db.close() }
    let rows = try await SpSupport.insertRunningRows(on: db)
    let user = rows.users[0]

    let (updated, recording) = try await db.recordingExecutedSQL {
      try await db.from(UserFile.self).where { $0.userID == user.id }.update {
        $0.set(\.count, to: $0.count + 1)
        $0.set(\.size, to: 0)
      }
    }
    #expect(updated == 2)
    #expect(
      recording.map(normalizedSQL)
        == [
          #"UPDATE "user_file" SET "count" = ("user_file"."count" + ?), "size" = ? "#
            + #"WHERE ("user_file"."user_id" = ?)"#
        ]
    )
    #expect(try await BwSupport.sizesAndCounts(of: rows, on: db) == ["0|3", "0|5", "30|1"])

    // The form that takes one column and a value.
    let (valued, valueRecording) = try await db.recordingExecutedSQL {
      try await db.from(UserFile.self).where { $0.userID == user.id }.update(\.size, to: 77)
    }
    #expect(valued == 2)
    #expect(
      valueRecording.map(normalizedSQL) == [#"UPDATE "user_file" SET "size" = ? WHERE ("user_file"."user_id" = ?)"#]
    )
    #expect(try await BwSupport.sizesAndCounts(of: rows, on: db) == ["77|3", "77|5", "30|1"])

    // An expression over another column, and a foreign-key column with a typed id.
    let moved = try await db.from(UserFile.self).where { $0.size == 30 }.update {
      $0.set(\.size, to: $0.size + $0.count)
      $0.set(\.userID, to: rows.users[2].id)
    }
    #expect(moved == 1)
    let third = try await db.require(UserFile.self, id: rows.userFiles[2].id)
    #expect(third.size == 31 && third.userID == rows.users[2].id)

    // Several `where` calls fold as they do in a SELECT (§6.2 rule 8).
    let (folded, foldedRecording) = try await db.recordingExecutedSQL {
      try await db.from(UserFile.self).where { $0.size > 50 }.where { $0.count > 3 }.update(\.count, to: 0)
    }
    #expect(folded == 1)
    #expect(
      foldedRecording.map(normalizedSQL)
        == [
          #"UPDATE "user_file" SET "count" = ? WHERE (("user_file"."size" > ?) AND ("user_file"."count" > ?))"#
        ]
    )
    #expect(try await BwSupport.sizesAndCounts(of: rows, on: db) == ["77|3", "77|0", "31|1"])
  }

  /// Counts: the rows the statement wrote, `0` when the predicate matches none.
  @Test func returnsTheNumberOfRowsWritten() async throws {
    let db = try await SpSupport.open()
    defer { db.close() }
    _ = try await SpSupport.insertRunningRows(on: db)

    #expect(try await db.from(UserFile.self).where { $0.size > 1000 }.update(\.count, to: 0) == 0)
    #expect(try await db.from(UserFile.self).where { $0.size > 1000 }.update { $0.set(\.count, to: 0) } == 0)
    #expect(try await db.from(UserFile.self).where { $0.size > 1000 }.delete() == 0)
    // A row that already holds the value is written and counted.
    #expect(try await db.from(UserFile.self).where { $0.size >= 10 }.update(\.count, to: 2) == 2)
    #expect(try await db.from(UserFile.self).where { $0.size >= 5 }.update(\.count, to: 2) == 3)
    #expect(try await db.from(Attributes.self).where { $0.key == "color" }.delete() == 2)
    #expect(try await db.from(Attributes.self).where { $0.key == "color" }.delete() == 0)
    #expect(try await Support.count("attributes", on: db) == 1)
  }

  /// §5 row 9, and §6.4 rule 24: outside a transaction a bulk write is its one statement, without `RETURNING`
  /// and without a transaction statement around it; inside one it joins the caller's transaction.
  @Test func runsAsOneStatement() async throws {
    let db = try await SpSupport.open()
    defer { db.close() }
    let rows = try await SpSupport.insertRunningRows(on: db)
    let deleteSQL = #"DELETE FROM "attributes" WHERE ("attributes"."key" LIKE ?)"#
    let updateSQL = #"UPDATE "user_file" SET "size" = ? WHERE ("user_file"."size" > ?)"#

    // Inside `write {}`: the statement alone, no savepoint, and the rollback takes it back.
    let rolledBack = await Support.error {
      try await db.write { db in
        let (deleted, deleteRecording) = try await db.recordingExecutedSQL {
          try await db.from(Attributes.self).where { $0.key.like("col%") }.delete()
        }
        #expect(deleted == 2)
        #expect(deleteRecording.map(normalizedSQL) == [deleteSQL])
        let (updated, updateRecording) = try await db.recordingExecutedSQL {
          try await db.from(UserFile.self).where { $0.size > 5 }.update(\.size, to: 1)
        }
        #expect(updated == 2)
        #expect(updateRecording.map(normalizedSQL) == [updateSQL])
        #expect(db.isInTransaction)
        throw BwRollback()
      }
    }
    #expect(rolledBack is BwRollback)
    #expect(try await Support.count("attributes", on: db) == 3)
    #expect(try await BwSupport.sizesAndCounts(of: rows, on: db) == ["10|2", "5|4", "30|1"])

    // Outside a transaction.
    #expect(db.isInTransaction == false)
    let (deleted, deleteRecording) = try await db.recordingExecutedSQL {
      try await db.from(Attributes.self).where { $0.key.like("col%") }.delete()
    }
    #expect(deleted == 2)
    #expect(deleteRecording.map(normalizedSQL) == [deleteSQL])
    #expect(SpSupport.transactionStatements(deleteRecording).isEmpty)
    #expect(!deleteRecording.contains { $0.contains("RETURNING") })
    #expect(try await Support.strings(#"SELECT "key" FROM "attributes""#, on: db) == ["shape"])

    let (updated, updateRecording) = try await db.recordingExecutedSQL {
      try await db.from(UserFile.self).where { $0.size > 5 }.update(\.size, to: 1)
    }
    #expect(updated == 2)
    #expect(updateRecording.map(normalizedSQL) == [updateSQL])
    #expect(SpSupport.transactionStatements(updateRecording).isEmpty)
    #expect(!updateRecording.contains { $0.contains("RETURNING") })
    #expect(db.isInTransaction == false)
    #expect(try await BwSupport.sizesAndCounts(of: rows, on: db) == ["1|2", "5|4", "1|1"])
  }

  /// §5 row 19: a condition on another table is a subquery predicate.
  @Test func deleteRestrictedThroughASubquery() async throws {
    let db = try await SpSupport.open()
    defer { db.close() }
    let rows = try await SpSupport.insertRunningRows(on: db)

    let (deleted, recording) = try await db.recordingExecutedSQL {
      try await db.from(UserFile.self).where {
        $0.fileID.in(db.from(File.self).where { $0.path.like("/b%") }.select(\.id).subquery)
      }.delete()
    }
    #expect(deleted == 1)
    #expect(
      recording.map(normalizedSQL)
        == [
          #"DELETE FROM "user_file" WHERE ("user_file"."file_id" IN "#
            + #"(SELECT "file"."id" FROM "file" WHERE ("file"."path" LIKE ?)))"#
        ]
    )
    let left = try await db.from(UserFile.self).select(\.id).fetch()
    #expect(Set(left) == [rows.userFiles[0].id, rows.userFiles[2].id])
    #expect(try await Support.count("file", on: db) == 2)

    // The same restriction on an update, with a value bound on each side of the subquery.
    let (updated, updateRecording) = try await db.recordingExecutedSQL {
      try await db.from(UserFile.self).where {
        $0.userID.in(db.from(User.self).select(\.id).where { $0.name == "grace" }.subquery)
      }.update(\.count, to: 50)
    }
    #expect(updated == 1)
    #expect(
      updateRecording.map(normalizedSQL)
        == [
          #"UPDATE "user_file" SET "count" = ? WHERE ("user_file"."user_id" IN "#
            + #"(SELECT "user"."id" FROM "user" WHERE ("user"."name" = ?)))"#
        ]
    )
    #expect(try await db.require(UserFile.self, id: rows.userFiles[2].id).count == 50)
    #expect(try await db.require(UserFile.self, id: rows.userFiles[0].id).count == 2)
  }

  // MARK: Assignments (§6.4 rules 22, 23 and 25)

  /// §5 row 17, §6.4 rule 25: the version column is bumped after the caller's assignments, with a literal `1`;
  /// the column assigned is one declared `update: false` (rule 22).
  @Test func bumpsTheVersionColumn() async throws {
    let db = try await SpSupport.open()
    defer { db.close() }
    let first = try await db.insert(AuditEntry.Draft(payload: ["k": "v"], actor: "ada"))
    let second = try await db.insert(AuditEntry.Draft(payload: [:], actor: "grace"))
    #expect(first.revision == 0 && second.revision == 0)
    #expect(AuditEntry.versionColumn == "revision")

    let (updated, recording) = try await db.recordingExecutedSQL {
      try await db.from(AuditEntry.self).where { $0.revision > -1 }.update(\.actor, to: "system")
    }
    #expect(updated == 2)
    #expect(
      recording.map(normalizedSQL)
        == [
          #"UPDATE "audit_log" SET "actor" = ?, "revision" = ("audit_log"."revision" + 1) "#
            + #"WHERE ("audit_log"."revision" > ?)"#
        ]
    )
    // One parameter for the value and one for the predicate: the `1` is a literal.
    #expect(SpSupport.placeholders(recording[0]) == 2)
    #expect(try await BwSupport.revisions(on: db) == [1, 1])
    #expect(try await db.from(AuditEntry.self).select(\.actor).fetch() == ["system", "system"])

    // The closure form bumps as well, once, after every assignment of the caller.
    let (again, closureRecording) = try await db.recordingExecutedSQL {
      try await db.from(AuditEntry.self).where { $0.id == first.id }.update {
        $0.set(\.actor, to: "root")
        $0.set(\.payload, to: JSON(["a": "b"]))
      }
    }
    #expect(again == 1)
    #expect(
      closureRecording.map(normalizedSQL)
        == [
          #"UPDATE "audit_log" SET "actor" = ?, "payload" = ?, "revision" = ("audit_log"."revision" + 1) "#
            + #"WHERE ("audit_log"."id" = ?)"#
        ]
    )
    #expect(try await BwSupport.revisions(on: db) == [2, 1])

    // The holder of an older snapshot is stale, exactly as after a single-row write (`04` §6.5).
    var snapshot = second
    snapshot.payload = ["late": "write"]
    let stale = await Support.error { _ = try await db.update(snapshot) }
    #expect(stale as? LoomORMError == .staleEntity(entity: "audit_log", id: "AuditEntry#\(second.id.rawValue)"))
    // A fresh read writes.
    var fresh = try await db.require(AuditEntry.self, id: second.id)
    #expect(fresh.revision == 1 && fresh.actor == "system")
    fresh.payload = ["fresh": "write"]
    #expect(try await db.update(fresh).revision == 2)
  }

  /// §6.4 rule 25: a caller that assigns the version column gets that assignment and no bump.
  @Test func leavesAnAssignedVersionColumnAlone() async throws {
    let db = try await SpSupport.open()
    defer { db.close() }
    _ = try await db.insert(AuditEntry.Draft(payload: [:], actor: "ada"))
    _ = try await db.insert(AuditEntry.Draft(payload: [:], actor: "grace"))
    let entries = db.from(AuditEntry.self).where { $0.actor.like("%a%") }
    let predicate = #" WHERE ("audit_log"."actor" LIKE ?)"#

    // A value, through the one-column form.
    let (valued, valueRecording) = try await db.recordingExecutedSQL { try await entries.update(\.revision, to: 40) }
    #expect(valued == 2)
    #expect(valueRecording.map(normalizedSQL) == [#"UPDATE "audit_log" SET "revision" = ?"# + predicate])
    #expect(try await BwSupport.revisions(on: db) == [40, 40])

    // An expression: the caller's step, not Loom's.
    let (stepped, stepRecording) = try await db.recordingExecutedSQL {
      try await entries.update { $0.set(\.revision, to: $0.revision + 10) }
    }
    #expect(stepped == 2)
    #expect(
      stepRecording.map(normalizedSQL)
        == [#"UPDATE "audit_log" SET "revision" = ("audit_log"."revision" + ?)"# + predicate]
    )
    #expect(try await BwSupport.revisions(on: db) == [50, 50])

    // Among other assignments, in the place the caller gave it.
    let (mixed, mixedRecording) = try await db.recordingExecutedSQL {
      try await entries.update {
        $0.set(\.revision, to: 7)
        $0.set(\.actor, to: "ada")
      }
    }
    #expect(mixed == 2)
    #expect(
      mixedRecording.map(normalizedSQL) == [#"UPDATE "audit_log" SET "revision" = ?, "actor" = ?"# + predicate]
    )
    #expect(try await BwSupport.revisions(on: db) == [7, 7])
  }

  /// §6.4 rule 25: a table without a key has no version column; rule 21: it has no column an update refuses.
  @Test func tableWithoutAKeyHasNothingToBump() async throws {
    let db = try await BwSupport.noteDatabase()
    defer { db.close() }

    let (updated, recording) = try await db.recordingExecutedSQL {
      try await db.from(BwNote.self).where { $0.hits > 1 }.update {
        $0.set(\.hits, to: $0.hits + 10)
        $0.set(\.label, to: "x")
      }
    }
    #expect(updated == 2)
    #expect(
      recording.map(normalizedSQL)
        == [#"UPDATE "bw_note" SET "hits" = ("bw_note"."hits" + ?), "label" = ? WHERE ("bw_note"."hits" > ?)"#]
    )
    #expect(
      try await Support.strings(#"SELECT "label" || "hits" FROM "bw_note" ORDER BY "rowid""#, on: db)
        == ["a1", "x12", "x13"]
    )
    #expect(try await db.from(BwNote.self).where { $0.label == "x" }.delete() == 2)
    #expect(try await db.from(BwNote.self).delete(allRows: true) == 1)
  }

  /// §6.4 rule 23: a column assigned twice keeps the last assignment and is written once.
  @Test func columnAssignedTwiceKeepsTheLastAssignment() async throws {
    let db = try await SpSupport.open()
    defer { db.close() }
    let rows = try await SpSupport.insertRunningRows(on: db)

    // A value replaced by a value.
    let (updated, recording) = try await db.recordingExecutedSQL {
      try await db.from(UserFile.self).where { $0.size == 10 }.update {
        $0.set(\.size, to: 1)
        $0.set(\.count, to: 8)
        $0.set(\.size, to: 2)
      }
    }
    #expect(updated == 1)
    #expect(recording.count == 1)
    let text = normalizedSQL(recording.first ?? "")
    #expect(text.hasPrefix(#"UPDATE "user_file" SET "#) && text.hasSuffix(#" WHERE ("user_file"."size" = ?)"#))
    // The assignments alone: each column once. The place of a repeated column is not specified.
    let assignments = String(
      text.dropFirst(#"UPDATE "user_file" SET "#.count).dropLast(#" WHERE ("user_file"."size" = ?)"#.count)
    )
    #expect(Set(assignments.components(separatedBy: ", ")) == [#""size" = ?"#, #""count" = ?"#])
    #expect(assignments.components(separatedBy: ", ").count == 2)
    // Two assignments and the predicate: the first value of `size` is not bound.
    #expect(SpSupport.placeholders(text) == 3)
    #expect(try await BwSupport.sizesAndCounts(of: rows, on: db) == ["2|8", "5|4", "30|1"])

    // A value replaced by an expression, and an expression by a value.
    let again = try await db.from(UserFile.self).where { $0.size == 2 }.update {
      $0.set(\.size, to: 500)
      $0.set(\.count, to: $0.count * 100)
      $0.set(\.size, to: $0.size + 40)
      $0.set(\.count, to: 6)
    }
    #expect(again == 1)
    #expect(try await BwSupport.sizesAndCounts(of: rows, on: db) == ["42|6", "5|4", "30|1"])

    // A key column assigned and then assigned again is still refused: the column is in the statement.
    let refused = await BwSupport.refusal(on: db) {
      _ = try await db.from(UserFile.self).where { $0.size == 42 }.update {
        $0.set(\.id, to: UserFile.ID())
        $0.set(\.id, to: rows.userFiles[0].id)
      }
    }
    #expect(refused.message == "bulk update assigns the primary-key column id")
    #expect(refused.recording.isEmpty)

    // The version column assigned twice: the last one, and no bump.
    _ = try await db.insert(AuditEntry.Draft(payload: [:], actor: "ada"))
    let versioned = try await db.from(AuditEntry.self).where { $0.actor == "ada" }.update {
      $0.set(\.revision, to: 100)
      $0.set(\.revision, to: 5)
    }
    #expect(versioned == 1)
    #expect(try await BwSupport.revisions(on: db) == [5])
  }

  // MARK: Unbound queries (§6.7)

  /// `T.all()…delete()` and `…update` throw `.unboundQuery` without `on:`, and run with it.
  @Test func unboundQueryNeedsADatabase() async throws {
    let db = try await SpSupport.open()
    defer { db.close() }
    let rows = try await SpSupport.insertRunningRows(on: db)
    let colors = Attributes.all().where { $0.key == "color" }
    let large = UserFile.all().where { $0.size > 5 }
    #expect(colors.database == nil)

    let (errors, recording) = await db.recordingExecutedSQL {
      [
        await Support.error { _ = try await colors.delete() },
        await Support.error { _ = try await Attributes.all().delete(allRows: true) },
        await Support.error { _ = try await large.update(\.count, to: 0) },
        await Support.error { _ = try await large.update { $0.set(\.count, to: 0) } },
      ].map { $0 as? LoomORMError }
    }
    #expect(errors == [.unboundQuery, .unboundQuery, .unboundQuery, .unboundQuery])
    #expect(recording.isEmpty)
    #expect(try await Support.count("attributes", on: db) == 3)

    #expect(try await large.update(\.count, to: 0, on: db) == 2)
    #expect(try await large.update(on: db) { $0.set(\.size, to: $0.size + 1) } == 2)
    #expect(try await BwSupport.sizesAndCounts(of: rows, on: db) == ["11|0", "5|4", "31|0"])
    let (deleted, deleteRecording) = try await db.recordingExecutedSQL { try await colors.delete(on: db) }
    #expect(deleted == 2)
    #expect(
      deleteRecording.map(normalizedSQL) == [#"DELETE FROM "attributes" WHERE ("attributes"."key" = ?)"#]
    )
    #expect(try await Attributes.all().delete(on: db, allRows: true) == 1)
    // The refusals do not need a database either.
    let refused = await Support.error { _ = try await Attributes.all().delete(on: db) }
    #expect((refused as? LoomORMError)?.unsupportedMessage == "bulk delete without a predicate; pass allRows: true")
  }

  /// §6.7 rule 37: a bound query executed with `on:` uses the argument.
  @Test func onArgumentOverridesTheBoundDatabase() async throws {
    let bound = try await SpSupport.open()
    defer { bound.close() }
    let other = try await SpSupport.open()
    defer { other.close() }
    _ = try await SpSupport.insertUsers(2, on: bound)
    _ = try await SpSupport.insertUsers(3, on: other)

    let users = bound.from(User.self).where { $0.name.like("u%") }
    #expect(try await users.update(\.name, to: "x", on: other) == 3)
    #expect(try await Support.strings(#"SELECT DISTINCT "name" FROM "user""#, on: other) == ["x"])
    #expect(try await Support.strings(#"SELECT "name" FROM "user" ORDER BY "id""#, on: bound) == ["u0", "u1"])
    #expect(try await bound.from(User.self).delete(on: other, allRows: true) == 3)
    #expect(try await Support.count("user", on: bound) == 2)
    #expect(try await users.delete() == 2)
  }

  // MARK: Isolation of the closure form (§6.8 rule 40)

  /// From a `@MainActor` method: the closure runs there, once, and reads a property of the class and a
  /// non-`Sendable` local.
  @MainActor @Test func closureRunsOnTheMainActor() async throws {
    let db = try await SpSupport.open()
    let rows = try await SpSupport.insertRunningRows(on: db)
    let screen = BwScreen(db: db)

    let first = try await screen.resize(filesOf: rows.users[0].id)
    #expect(first.updated == 2 && first.calls == 1)
    screen.bonus = 40
    let second = try await screen.resize(filesOf: rows.users[1].id)
    #expect(second.updated == 1 && second.calls == 1)
    #expect(try await BwSupport.sizesAndCounts(of: rows, on: db) == ["10|2", "10|4", "43|1"])
    await db.close()
  }

  /// From a `@DatabaseActor` function.
  @Test func closureRunsOnTheDatabaseActor() async throws {
    let db = try await SpSupport.open()
    defer { db.close() }
    let rows = try await SpSupport.insertRunningRows(on: db)

    let (updated, calls) = try await bwResizeOnTheDatabaseActor(db, filesOf: rows.users[0].id)
    #expect(updated == 2 && calls == 1)
    #expect(try await BwSupport.sizesAndCounts(of: rows, on: db) == ["30|2", "25|4", "30|1"])
  }

  /// From a nonisolated `async` function.
  @Test nonisolated func closureRunsWithoutAnActor() async throws {
    let db = try await SpSupport.open()
    let rows = try await SpSupport.insertRunningRows(on: db)

    let (updated, calls) = try await bwResizeFromNoActor(db, filesOf: rows.users[0].id)
    #expect(updated == 2 && calls == 1)
    #expect(try await BwSupport.sizesAndCounts(of: rows, on: db) == ["100|3", "100|5", "30|1"])
    await db.close()
  }
}
