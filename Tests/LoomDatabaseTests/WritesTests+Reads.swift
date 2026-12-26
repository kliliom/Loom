import Foundation
@_spi(Testing) import LoomCore
import LoomTesting
import Testing

@testable import Loom

/// Deletes and reads by key (`04-writes.md` §6.8, §6.9, §11 `WritesTests`; `02-identifiers.md` §6.7).
extension WritesTests {
  // MARK: Delete (§6.8)

  /// `04` §6.8 rule 1: `deleteByIDSQL` returns `[1]` or `[]`; a missing row is `false`, never an error.
  @Test func deleteByIDReturnsBool() async throws {
    let db = try await WrSupport.memory()
    defer { db.close() }
    let user = try await db.insert(User.Draft(name: "ada"))

    let (results, recorded) = try await db.recordingExecutedSQL {
      [try await db.delete(User.self, id: user.id), try await db.delete(User.self, id: user.id)]
    }
    #expect(results == [true, false])
    #expect(recorded == [User.deleteByIDSQL, User.deleteByIDSQL])
    #expect(User.deleteByIDSQL == #"DELETE FROM "user" WHERE "user"."id" = ? RETURNING 1"#)
    #expect(try await Support.count("user", on: db) == 0)
  }

  /// `04` §6.8 rule 2: `delete(row)` compares the key and nothing else.
  @Test func deleteRowUsesKeyOnly() async throws {
    let db = try await WrSupport.memory()
    defer { db.close() }
    let seed = try await WrSupport.seed(db)
    let other = try await db.insert(File.Draft(path: "/b"))
    var row = try await db.insert(UserFile.Draft(userID: seed.user.id, fileID: seed.file.id, size: 1, count: 1))

    row.size = 999
    row.count = 999
    row.fileID = other.id
    let (deleted, recorded) = try await db.recordingExecutedSQL { try await db.delete(row) }
    #expect(deleted)
    #expect(recorded == [UserFile.deleteByIDSQL])
    #expect(try await db.exists(UserFile.self, id: row.id) == false)
    #expect(try await db.delete(row) == false)
    // The other row of the table is untouched.
    #expect(try await db.exists(UserFile.self, id: seed.userFile.id))
  }

  /// `04` §6.8 rule 4, `11` §6.1: a parent delete refused by `RESTRICT` children is `.foreignKeyViolation`,
  /// although SQLite reports it with another extended code than a dangling reference.
  @Test func deleteRestrictThrowsForeignKey() async throws {
    let db = try await WrSupport.memory()
    defer { db.close() }
    let seed = try await WrSupport.seed(db)

    let error = await Support.error { _ = try await db.delete(User.self, id: seed.user.id) }
    #expect(error as? LoomORMError == .foreignKeyViolation(message: "FOREIGN KEY constraint failed"))
    #expect(try await db.exists(User.self, id: seed.user.id))
    let rowError = await Support.error { _ = try await db.delete(seed.user) }
    #expect(rowError as? LoomORMError == .foreignKeyViolation(message: "FOREIGN KEY constraint failed"))
    let listError = await Support.error { _ = try await db.delete(User.self, ids: [seed.user.id]) }
    #expect(listError as? LoomORMError == .foreignKeyViolation(message: "FOREIGN KEY constraint failed"))
    #expect(try await Support.count("user", on: db) == 1)

    // The underlying errors: 1811 for the refused delete, 787 for a dangling `user_id`.
    let restricted = await Support.error {
      try await db.exec(raw: #"DELETE FROM "user" WHERE "user"."id" = ?"#, binding: seed.user.id)
    }
    #expect((restricted as? LoomError)?.sqlite == .constraint)
    #expect((restricted as? LoomError)?.sqliteExtended == .constraintTrigger)
    #expect((restricted as? LoomError)?.sqliteExtended?.rawValue == 1811)
    let dangling = await Support.error {
      try await db.exec(
        raw: #"INSERT INTO "user_file" ("id", "user_id", "file_id", "size", "count") VALUES (?, ?, ?, 1, 1)"#,
        binding: UserFile.ID(),
        999,
        seed.file.id
      )
    }
    #expect((dangling as? LoomError)?.sqliteExtended == .constraintForeignKey)
    #expect((dangling as? LoomError)?.sqliteExtended?.rawValue == 787)
    // Both map to the one error.
    for raw in [restricted, dangling] {
      let mapped = raw.flatMap { LoomORMError.constraintError(from: $0, table: "user") }
      #expect(mapped == .foreignKeyViolation(message: "FOREIGN KEY constraint failed"))
    }
    let insertError = await Support.error {
      _ = try await db.insert(UserFile.Draft(userID: 999, fileID: seed.file.id, size: 1, count: 1))
    }
    #expect(insertError as? LoomORMError == .foreignKeyViolation(message: "FOREIGN KEY constraint failed"))
  }

  /// `04` §6.8 rule 3, `02` §6.7, `02` §5.3: a composite key is a row value compared with a `VALUES` list.
  @Test func deleteIDsCompositeUsesValuesList() async throws {
    let db = try await WrSupport.memory()
    defer { db.close() }
    let user = try await db.insert(User.Draft(name: "ada"))
    var memberships: [Membership] = []
    for name in ["a", "b", "c"] {
      let group = try await db.insert(Group.Draft(name: name))
      memberships.append(try await db.insert(Membership(userID: user.id, groupID: group.id, role: "member")))
    }

    let (deleted, recorded) = try await db.recordingExecutedSQL {
      try await db.delete(Membership.self, ids: [memberships[0].id, memberships[1].id])
    }
    #expect(deleted == 2)
    #expect(
      recorded.map(normalizedSQL) == [
        #"DELETE FROM "membership" WHERE ("membership"."user_id", "membership"."group_id") "#
          + "IN (VALUES (?, ?), (?, ?)) RETURNING 1"
      ]
    )
    #expect(try await Support.count("membership", on: db) == 1)

    // The count is the rows removed, not the ids given: one of these two is gone already.
    #expect(try await db.delete(Membership.self, ids: [memberships[1].id, memberships[2].id]) == 1)
    #expect(try await Support.count("membership", on: db) == 0)
    // Empty `ids`: `0`, and the database is not touched.
    let (none, noneRecorded) = try await db.recordingExecutedSQL {
      try await db.delete(Membership.self, ids: [Membership.ID]())
    }
    #expect(none == 0)
    #expect(noneRecorded == [])
  }

  /// `04` §3.2 (`delete(_:ids:)`), `02` §3: `ids` crosses to `DatabaseActor`; every standard collection of ids
  /// is `Sendable` and accepted, from a caller that is not on the actor.
  @Test func deleteIDsAcceptsSendableCollections() async throws {
    let db = try await WrSupport.memory()
    defer { db.close() }
    _ = try await db.insert(contentsOf: (1...8).map { User.Draft(name: "u\($0)") })
    let deleter = WrDeleter(db: db)

    #expect(try await deleter.delete(array: [1, 2]) == 2)
    #expect(try await deleter.delete(set: [3]) == 1)
    #expect(try await deleter.delete(slice: [4, 5, 6][1...]) == 2)
    #expect(try await deleter.delete(keysOf: [7: "seven", 99: "missing"]) == 1)
    #expect(try await Support.strings(#"SELECT "name" FROM "user" ORDER BY "id""#, on: db) == ["u4", "u8"])
  }

  // MARK: Read by key (§6.9)

  /// `04` §6.9 rules 1 to 3: `find` loads relationships, `require` throws `.notFound`, `exists` is one statement.
  @Test func findRequireExists() async throws {
    let db = try await WrSupport.memory()
    defer { db.close() }
    let seed = try await WrSupport.seed(db)

    let found = try #require(try await db.find(UserFile.self, id: seed.userFile.id))
    #expect(found.id == seed.userFile.id)
    #expect(found.file == seed.file)
    #expect(found.attributes.map(\.key) == ["a", "b"])
    #expect(try await db.require(UserFile.self, id: seed.userFile.id) == found)

    let missing = UserFile.ID()
    #expect(try await db.find(UserFile.self, id: missing) == nil)
    let error = await Support.error { _ = try await db.require(UserFile.self, id: missing) }
    guard case .notFound(let entity, let id)? = error as? LoomORMError else {
      Issue.record("expected .notFound, got \(String(describing: error))")
      return
    }
    #expect(entity == "user_file")
    #expect(id.hasPrefix("UserFile#"))
    #expect(id == "UserFile#\(missing.rawValue)")
    #expect(id == String(describing: missing))

    let (exists, recorded) = try await db.recordingExecutedSQL {
      [try await db.exists(UserFile.self, id: seed.userFile.id), try await db.exists(UserFile.self, id: missing)]
    }
    #expect(exists == [true, false])
    #expect(recorded == [UserFile.existsByIDSQL, UserFile.existsByIDSQL])
    #expect(UserFile.existsByIDSQL == #"SELECT 1 FROM "user_file" WHERE "user_file"."id" = ?"#)
  }

  /// `04` §6.9 rule 1, §6.10: a loading `find` opens one deferred transaction when the task has none, uses the
  /// caller's as it is otherwise, and a type without relationships opens nothing.
  @Test func findTransactionRule() async throws {
    let db = try await WrSupport.memory()
    defer { db.close() }
    let seed = try await WrSupport.seed(db)
    let id = seed.userFile.id

    let (outside, recorded) = try await db.recordingExecutedSQL { try await db.find(UserFile.self, id: id) }
    #expect(outside?.attributes.count == 2)
    #expect(recorded.count == 5)
    #expect(recorded.first == "BEGIN DEFERRED TRANSACTION")
    #expect(recorded.last == "COMMIT TRANSACTION")
    let statements = Array(recorded.dropFirst().dropLast())
    #expect(statements.first == UserFile.selectByIDSQL)
    #expect(statements.allSatisfy { normalizedSQL($0).hasPrefix("SELECT ") })

    // Inside a scope of the caller: the three statements and nothing else, no savepoint.
    let (_, inRead) = try await db.read { db in
      try await db.recordingExecutedSQL { try await db.find(UserFile.self, id: id) }
    }
    let (_, inWrite) = try await db.write { db in
      try await db.recordingExecutedSQL { try await db.find(UserFile.self, id: id) }
    }
    for scoped in [inRead, inWrite] {
      #expect(scoped == statements)
      #expect(scoped.count == 3)
      #expect(!scoped.contains { $0.hasPrefix("BEGIN") || $0.hasPrefix("SAVEPOINT") })
    }
    // `require` follows the same rule.
    let (_, required) = try await db.recordingExecutedSQL { try await db.require(UserFile.self, id: id) }
    #expect(required == recorded)

    let (user, userRecorded) = try await db.recordingExecutedSQL { try await db.find(User.self, id: seed.user.id) }
    #expect(user == seed.user)
    #expect(userRecorded == [User.selectByIDSQL])
  }
}
