import Foundation
@_spi(Testing) import LoomCore
import LoomTesting
import Testing

@testable import Loom

/// `04-writes.md` §11, `ConflictPolicyTests`: the method is the policy (§6.6).
@DatabaseActor
@Suite struct ConflictPolicyTests {
  static let schema = Schema(
    tables: [User.self, File.self, UserFile.self, Attributes.self, Tag.self, CfAccount.self, CfChild.self]
  )
  static let foreignKeyMessage = "FOREIGN KEY constraint failed"

  static func database() async throws -> Database {
    try await Support.memory(Migrator(migrations: [], schema: schema))
  }

  /// A user and a file for `UserFile` rows to point at.
  static func parents(on db: Database) async throws -> (user: User, file: File) {
    (try await db.insert(User.Draft(name: "ada")), try await db.insert(File.Draft(path: "/a")))
  }

  // MARK: `insert`: ABORT

  /// `04` §6.2 rule 2, §6.6: a `Draft` built once carries one UUID key; the second insert collides on it.
  @Test func insertDuplicateUUIDKey() async throws {
    let db = try await Self.database()
    defer { db.close() }
    let (user, file) = try await Self.parents(on: db)
    let draft = UserFile.Draft(userID: user.id, fileID: file.id, size: 1, count: 2)
    let first = try await db.insert(draft)

    let error = await Support.error { _ = try await db.insert(draft) }
    #expect(error as? LoomORMError == .uniqueViolation(table: "user_file", columns: ["id"]))
    #expect(try await Support.count("user_file", on: db) == 1)
    #expect(try await db.require(UserFile.self, id: first.id).size == 1)
  }

  /// `04` §6.2 rule 1: `insert(row)` binds the explicit rowid key, so a collision is a `PRIMARY KEY` failure.
  @Test func insertDuplicateRowidKey() async throws {
    let db = try await Self.database()
    defer { db.close() }
    let row = User(id: 1, name: "ada")
    #expect(try await db.insert(row) == row)

    let error = await Support.error { _ = try await db.insert(User(id: 1, name: "grace")) }
    #expect(error as? LoomORMError == .uniqueViolation(table: "user", columns: ["id"]))
    #expect(try await Support.count("user", on: db) == 1)
    #expect(try await db.require(User.self, id: 1).name == "ada")
  }

  // MARK: `insertIfAbsent`: ON CONFLICT DO NOTHING

  /// `04` §6.2 rule 7, §6.6: a key conflict is `nil`; the statement is `ON CONFLICT DO NOTHING`, never
  /// `INSERT OR IGNORE`.
  @Test func insertIfAbsentReturnsNilOnKeyConflict() async throws {
    let db = try await Self.database()
    defer { db.close() }
    let (user, file) = try await Self.parents(on: db)

    let ((first, second), statements) = try await db.recordingExecutedSQL {
      let first = try await db.insertIfAbsent(UserFile.Draft(userID: user.id, fileID: file.id, size: 1, count: 2))
      let id = try #require(first).id
      let second = try await db.insertIfAbsent(
        UserFile.Draft(id: id, userID: user.id, fileID: file.id, size: 99, count: 98)
      )
      return (first, second)
    }
    let stored = try #require(first)
    #expect(stored.size == 1)
    #expect(second == nil)
    // The first row is unchanged.
    #expect(try await Support.count("user_file", on: db) == 1)
    let found = try await db.require(UserFile.self, id: stored.id)
    #expect(found.size == 1)
    #expect(found.count == 2)

    #expect(statements == [UserFile.insertIfAbsentSQL, UserFile.insertIfAbsentSQL])
    #expect(statements.allSatisfy { $0.contains("ON CONFLICT DO NOTHING") })
    #expect(!statements.contains { $0.contains("OR IGNORE") })
  }

  /// `04` §6.2 rule 7: the clause has no conflict target, so a unique index (`#Unique<Tag>(\.ownerID, \.label)`)
  /// is covered as well; the key is fresh (`id == nil`).
  @Test func insertIfAbsentReturnsNilOnUniqueIndexConflict() async throws {
    let db = try await Self.database()
    defer { db.close() }
    let user = try await db.insert(User.Draft(name: "ada"))
    let at = Date(timeIntervalSince1970: 1_000)
    let first = try await db.insertIfAbsent(Tag.Draft(ownerID: user.id, label: "red", createdAt: at))
    #expect(first?.label == "red")

    let second = try await db.insertIfAbsent(
      Tag.Draft(ownerID: user.id, label: "red", createdAt: Date(timeIntervalSince1970: 2_000))
    )
    #expect(second == nil)
    #expect(try await Support.count("tag", on: db) == 1)
    #expect(try await db.require(Tag.self, id: try #require(first).id).createdAt == at)
    // Another label of the same owner is no conflict.
    #expect(try await db.insertIfAbsent(Tag.Draft(ownerID: user.id, label: "blue", createdAt: at)) != nil)
  }

  /// `04` §6.2 rule 7: a foreign-key failure is not a conflict in the sense of the clause.
  @Test func insertIfAbsentThrowsOnForeignKey() async throws {
    let db = try await Self.database()
    defer { db.close() }
    let error = await Support.error {
      _ = try await db.insertIfAbsent(Tag.Draft(ownerID: 999, label: "red", createdAt: Date()))
    }
    #expect(error as? LoomORMError == .foreignKeyViolation(message: Self.foreignKeyMessage))
    #expect(try await Support.count("tag", on: db) == 0)
  }

  /// `04` §6.2 rule 7: with a rowid key and `draft.id == nil` only a `UNIQUE` column or index can cause `nil`.
  @Test func insertIfAbsentReturnsNilOnUniqueColumn() async throws {
    let db = try await Self.database()
    defer { db.close() }
    let first = try await db.insertIfAbsent(CfAccount.Draft(email: "a@example.com", name: "ada"))
    #expect(first?.id == 1)

    let second = try await db.insertIfAbsent(CfAccount.Draft(email: "a@example.com", name: "grace"))
    #expect(second == nil)
    #expect(try await Support.count("cf_account", on: db) == 1)
    #expect(try await db.require(CfAccount.self, id: 1).name == "ada")
    // The same draft through `insert` is the error `insertIfAbsent` replaces with `nil` (§6.6).
    let error = await Support.error {
      _ = try await db.insert(CfAccount.Draft(email: "a@example.com", name: "grace"))
    }
    #expect(error as? LoomORMError == .uniqueViolation(table: "cf_account", columns: ["email"]))
  }

  /// `04` §6.6, the `insertIfAbsent` row: an unknown `userID` throws, it is not `nil`.
  @Test func insertIfAbsentStillThrowsForeignKey() async throws {
    let db = try await Self.database()
    defer { db.close() }
    let file = try await db.insert(File.Draft(path: "/a"))
    var result: UserFile?? = .none
    let error = await Support.error {
      result = try await db.insertIfAbsent(UserFile.Draft(userID: 999, fileID: file.id, size: 1, count: 1))
    }
    #expect(error as? LoomORMError == .foreignKeyViolation(message: Self.foreignKeyMessage))
    #expect(result == .none)
    #expect(try await Support.count("user_file", on: db) == 0)
  }

  // MARK: ABORT, and nothing else

  /// `04` §6.6: `ABORT` undoes the failing statement only; the enclosing transaction goes on and commits.
  @Test func abortLeavesEnclosingTransactionIntact() async throws {
    let db = try await Self.database()
    defer { db.close() }
    let a = User(id: 1, name: "a")
    let b = User(id: 2, name: "b")

    let (duplicate, statements) = try await db.recordingExecutedSQL {
      try await db.write { db in
        _ = try await db.insert(a)
        let duplicate = await Support.error { _ = try await db.insert(User(id: 1, name: "again")) }
        #expect(db.isInTransaction)
        _ = try await db.insert(b)
        return duplicate as? LoomORMError
      }
    }
    #expect(duplicate == .uniqueViolation(table: "user", columns: ["id"]))
    #expect(try await db.find(User.self, ids: [1, 2]).sorted { $0.name < $1.name } == [a, b])
    #expect(try await Support.count("user", on: db) == 2)
    #expect(
      statements == [
        "BEGIN IMMEDIATE TRANSACTION", User.insertSQL, User.insertSQL, User.insertSQL, "COMMIT TRANSACTION",
      ]
    )
  }

  /// The static statements of a table without a key (`TableRecord`).
  static func statements<T: TableRecord>(of type: T.Type) -> [String] {
    [T.insertSQL, T.insertIfAbsentSQL]
  }

  /// The seven static statements of a keyed table (§6.11 rule 2).
  static func keyedStatements<T: IdentifiedTableRecord>(of type: T.Type) -> [String] {
    [
      T.insertSQL, T.insertIfAbsentSQL, T.updateSQL, T.upsertSQL, T.deleteByIDSQL, T.selectByIDSQL, T.existsByIDSQL,
    ]
  }

  /// Every static statement of every table model of the target.
  static func everyStaticStatement() -> [String] {
    var all: [String] = []
    all += keyedStatements(of: User.self) + keyedStatements(of: File.self) + keyedStatements(of: UserFile.self)
    all += keyedStatements(of: Attributes.self) + keyedStatements(of: AuditEntry.self)
    all += keyedStatements(of: Group.self) + keyedStatements(of: Membership.self) + keyedStatements(of: Setting.self)
    all += keyedStatements(of: Counter.self) + statements(of: LogLine.self) + keyedStatements(of: UserProfile.self)
    all += keyedStatements(of: Favorite.self) + keyedStatements(of: Stamp.self) + keyedStatements(of: Coupon.self)
    all += keyedStatements(of: Ticket.self) + keyedStatements(of: Serial.self) + keyedStatements(of: Ledger.self)
    all += keyedStatements(of: Slot.self) + keyedStatements(of: Tag.self) + keyedStatements(of: Coverage.self)
    all += keyedStatements(of: Loose.self) + keyedStatements(of: Defaults.self)
    all += keyedStatements(of: Represented.self) + keyedStatements(of: EveryType.self)
    all += keyedStatements(of: InitialValues.self) + keyedStatements(of: Tally.self)
    all += keyedStatements(of: Hygiene.self) + keyedStatements(of: Marker.self)
    all += keyedStatements(of: CfAccount.self) + keyedStatements(of: CfChild.self)
    return all
  }

  /// `04` §6.6, §7: `OR REPLACE` is never generated. The static statements of every table model of the target
  /// are checked as text. "The recording of the whole suite" cannot be taken across tests that run in parallel
  /// on databases of their own, so this test records one pass through every write entry point (and the by-key
  /// reads) on one database, the statements rendered at run time included, and asserts on that.
  @Test func noOrReplaceAnywhere() async throws {
    let all = Self.everyStaticStatement()
    #expect(all.count == 29 * 7 + 2)
    for sql in all {
      #expect(!sql.uppercased().contains("OR REPLACE"), "\(sql)")
      #expect(!sql.uppercased().contains("OR IGNORE"), "\(sql)")
    }

    let db = try await Support.memory(
      Migrator(
        migrations: [],
        schema: Schema(
          tables: Self.schema.tables + [AuditEntry.self, Favorite.self, Stamp.self, Group.self, Membership.self]
        )
      )
    )
    defer { db.close() }
    let (_, statements) = try await db.recordingExecutedSQL {
      let user = try await db.insert(User.Draft(name: "ada"))
      _ = try await db.insert(User(id: 7, name: "grace"))
      _ = try await db.insert(contentsOf: [User.Draft(name: "b"), User.Draft(name: "c")])
      _ = try await db.insertIfAbsent(User.Draft(id: 7, name: "again"))
      let file = try await db.insert(File.Draft(path: "/a"))
      var row = try await db.insert(UserFile.Draft(userID: user.id, fileID: file.id, size: 1, count: 2))
      row.size = 2
      row = try await db.update(row)
      var patch = UserFile.Patch()
      patch.count = .set(3)
      row = try await db.update(row.id, patch)
      row = try await db.update(row.id) { $0.size = .set(4) }
      row = try await db.update(UserFile.self, id: row.id) { $0.size = .set(5) }
      row = try await db.upsert(row)
      row = try await db.save(row)
      var entry = try await db.insert(AuditEntry.Draft(payload: [:], actor: "x"))
      entry = try await db.update(entry)
      entry = try await db.update(entry.id, expectedVersion: entry.revision) { $0.payload = .set(["k": "v"]) }
      entry = try await db.upsert(entry)
      let favorite = try await db.upsert(Favorite(userID: user.id, fileID: file.id))
      _ = try await db.upsert(favorite)
      _ = try await db.update(favorite)
      let stamp = try await db.insert(Stamp.Draft())
      _ = try await db.upsert(stamp)
      let group = try await db.insert(Group.Draft(name: "g"))
      let membership = try await db.save(Membership(userID: user.id, groupID: group.id, role: "member"))
      _ = try await db.update(Membership.self, id: membership.id) { $0.role = .set("admin") }
      _ = try await db.find(UserFile.self, id: row.id)
      _ = try await db.require(User.self, id: user.id)
      _ = try await db.exists(User.self, id: user.id)
      _ = try await db.delete(favorite)
      _ = try await db.delete(Membership.self, ids: [membership.id])
      _ = try await db.delete(row)
      _ = try await db.delete(User.self, id: 7)
      _ = try await db.delete(AuditEntry.self, ids: [entry.id])
    }
    #expect(statements.count >= 34)
    #expect(statements.contains { $0.hasPrefix("UPDATE ") })
    #expect(statements.contains { $0.contains("DO UPDATE SET") })
    #expect(statements.contains { $0.hasPrefix("DELETE ") })
    for sql in statements {
      #expect(!sql.uppercased().contains("OR REPLACE"), "\(sql)")
      #expect(!sql.uppercased().contains("OR IGNORE"), "\(sql)")
      #expect(!sql.uppercased().hasPrefix("REPLACE"), "\(sql)")
    }
  }

  /// The rowid of the `user_file` row with `size`.
  static func rowid(ofSize size: Int, on db: Database) async throws -> Int {
    try await Support.scalar(Int.self, #"SELECT "rowid" FROM "user_file" WHERE "size" = \#(size)"#, on: db)
  }

  /// `04` §6.6: `ON CONFLICT … DO UPDATE` changes the row in place. `OR REPLACE` would delete it, which fires
  /// `ON DELETE CASCADE` on its children, and insert a new row with a new rowid. The children are `CfChild`
  /// rows (`onDelete: .cascade`): the running example's `Attributes` has the default `RESTRICT`. The raw
  /// `INSERT OR REPLACE` at the end shows that this fixture would see either effect.
  @Test func upsertDoesNotCascade() async throws {
    let db = try await Self.database()
    defer { db.close() }
    let (user, file) = try await Self.parents(on: db)
    var row = try await db.insert(UserFile.Draft(userID: user.id, fileID: file.id, size: 1, count: 2))
    // A second row, so that a re-inserted first row could not get its old rowid back.
    _ = try await db.insert(UserFile.Draft(userID: user.id, fileID: file.id, size: 7, count: 7))
    let children = try await db.insert(contentsOf: [
      CfChild.Draft(userFileID: row.id, key: "a"), CfChild.Draft(userFileID: row.id, key: "b"),
    ])
    let rowid = try await Self.rowid(ofSize: 1, on: db)
    #expect(rowid == 1)

    row.size = 4096
    let (upserted, statements) = try await db.recordingExecutedSQL { try await db.upsert(row) }
    #expect(statements == [UserFile.upsertSQL])
    #expect(upserted == row)
    #expect(try await Support.count("user_file", on: db) == 2)
    #expect(try await db.find(CfChild.self, ids: children.map(\.id)).count == 2)
    #expect(try await Support.count("cf_child", on: db) == 2)
    #expect(try await Self.rowid(ofSize: 4096, on: db) == rowid)

    // The control: what `OR REPLACE` does to the same row.
    try await db.exec(
      raw: """
        INSERT OR REPLACE INTO "user_file" ("id", "user_id", "file_id", "size", "count")
        SELECT "id", "user_id", "file_id", "size", "count" FROM "user_file" WHERE "size" = 4096
        """
    )
    #expect(try await Support.count("cf_child", on: db) == 0)
    #expect(try await Self.rowid(ofSize: 4096, on: db) == 3)
  }

  // MARK: Mapping

  /// `11` §6.1 rules 3 and 4: the table and the columns of a composite unique index, in SQLite's order.
  @Test func constraintErrorsCarryTableAndColumns() async throws {
    let db = try await Self.database()
    defer { db.close() }
    let user = try await db.insert(User.Draft(name: "ada"))
    _ = try await db.insert(Tag.Draft(ownerID: user.id, label: "red", createdAt: Date()))

    let error = await Support.error {
      _ = try await db.insert(Tag.Draft(ownerID: user.id, label: "red", createdAt: Date()))
    }
    #expect(error as? LoomORMError == .uniqueViolation(table: "tag", columns: ["owner_id", "label"]))
    #expect(try await Support.count("tag", on: db) == 1)
  }

  /// `04` §6.6 (the mapping), §8, `11` §6.1 rule 1: an error that is not a constraint failure is rethrown as it
  /// is. The file is in a rollback-journal mode: a WAL file cannot be opened read-only without its `-wal` file.
  @Test func nonConstraintErrorsPropagate() async throws {
    let url = Support.temporaryURL()
    defer { Support.removeDirectory(of: url) }
    var configuration = Support.configuration(Migrator(migrations: [], schema: Self.schema))
    configuration.journalMode = .delete
    let writable = try await Database.open(url: url, configuration: configuration)
    _ = try await writable.insert(User.Draft(name: "ada"))
    writable.close()

    configuration.readOnly = true
    let db = try await Database.open(url: url, configuration: configuration)
    defer { db.close() }
    #expect(try db.isReadOnly)

    let error = await Support.error { _ = try await db.insert(User.Draft(name: "grace")) }
    #expect(!(error is LoomORMError))
    #expect((error as? LoomError)?.sqlite == .readOnly)
    let absent = await Support.error { _ = try await db.insertIfAbsent(User.Draft(name: "grace")) }
    #expect((absent as? LoomError)?.sqlite == .readOnly)
    let batch = await Support.error { _ = try await db.insert(contentsOf: [User.Draft(name: "grace")]) }
    #expect(!(batch is LoomORMError))
    #expect((batch as? LoomError)?.sqlite == .readOnly)
    #expect(try await Support.count("user", on: db) == 1)
  }
}
