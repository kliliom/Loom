import Foundation
@_spi(Testing) import LoomCore
import Testing

@testable import Loom

/// `EntityIDTests` (`02-identifiers.md` §11).
@DatabaseActor
@Suite struct EntityIDTests {
  private struct DTO: Codable, Equatable {
    var user: User.ID
    var file: File.ID
  }

  @Test func rawRepresentableRoundTrip() {
    #expect(User.ID(rawValue: 7).rawValue == 7)
    #expect(User.ID(7) == User.ID(rawValue: 7))
  }

  @Test func hashableAndSendable() async {
    #expect(User.ID(1).hashValue != User.ID(2).hashValue)
    let set: Set<User.ID> = [1, 2, 2, 3]
    #expect(set.count == 3)
    let names: [UserFile.ID: String] = [UserFile.ID(): "a", UserFile.ID(): "b"]
    #expect(names.count == 2)
    let id = User.ID(5)
    let echoed = await Task.detached { id }.value
    #expect(echoed == id)
  }

  @Test func storageTypeMatchesRaw() {
    #expect(User.ID.defaultSQLStorageType == "INTEGER")
    #expect(UserFile.ID.defaultSQLStorageType == "BLOB")
    #expect(EntityID<Setting, String>.defaultSQLStorageType == "TEXT")
    #expect(User.ID.columnCount == 1)
  }

  @Test func bindsAndReadsThroughLoomCore() async throws {
    let db = try Database.openInMemory()
    try await db.exec(raw: #"CREATE TABLE "t" ("id" BLOB NOT NULL) STRICT"#)
    let id = UserFile.ID()
    try await db.exec(
      raw: #"INSERT INTO "t" ("id") VALUES (?)"#,
      binder: { stmt, index in try id.bind(to: stmt, at: &index) }
    )
    let read = try await db.query(raw: #"SELECT "id" FROM "t""#) { stmt, index, _ in
      try UserFile.ID.column(of: stmt, at: &index)
    }
    #expect(read == [id])
    let again = try await db.query(raw: #"SELECT "id" FROM "t""#) { stmt, index, _ in
      try UserFile.ID.read(from: stmt, at: &index)
    }
    #expect(again == [id])
    let shape = try await TestDatabase.strings(#"SELECT typeof("id") || ':' || length("id") FROM "t""#, on: db)
    #expect(shape == ["blob:16"])
    #expect(try id.asSQLLiteral() == id.rawValue.asSQLLiteral())
  }

  @Test func codableIsSingleValue() throws {
    let encoder = JSONEncoder()
    let uuid = UUID(uuidString: "00112233-4455-6677-8899-AABBCCDDEEFF")!
    #expect(String(decoding: try encoder.encode(User.ID(42)), as: UTF8.self) == "42")
    #expect(
      String(decoding: try encoder.encode(UserFile.ID(uuid)), as: UTF8.self)
        == #""00112233-4455-6677-8899-AABBCCDDEEFF""#
    )
    #expect(try JSONDecoder().decode(User.ID.self, from: Data("42".utf8)) == 42)
    #expect(
      try JSONDecoder().decode(UserFile.ID.self, from: Data(#""00112233-4455-6677-8899-AABBCCDDEEFF""#.utf8))
        == UserFile.ID(uuid)
    )
    let dto = DTO(user: 7, file: File.ID(uuid))
    let data = try encoder.encode(dto)
    #expect(!String(decoding: data, as: UTF8.self).contains("rawValue"))
    #expect(try JSONDecoder().decode(DTO.self, from: data) == dto)
  }

  @Test func dictionaryKeys() throws {
    let byUser: [User.ID: String] = [7: "a"]
    let userData = try JSONEncoder().encode(byUser)
    #expect(String(decoding: userData, as: UTF8.self) == #"{"7":"a"}"#)
    #expect(try JSONDecoder().decode([User.ID: String].self, from: userData) == byUser)

    let uuid = UUID(uuidString: "00112233-4455-6677-8899-AABBCCDDEEFF")!
    let byUserFile: [UserFile.ID: Int] = [UserFile.ID(uuid): 1]
    let userFileData = try JSONEncoder().encode(byUserFile)
    #expect(String(decoding: userFileData, as: UTF8.self) == #"["00112233-4455-6677-8899-AABBCCDDEEFF",1]"#)
    #expect(userFileData == (try JSONEncoder().encode([uuid: 1])))
    #expect(try JSONDecoder().decode([UserFile.ID: Int].self, from: userFileData) == byUserFile)
  }

  @Test func comparableOrdersByRaw() {
    let ids: [User.ID] = [3, 1, 2]
    #expect(ids.sorted() == [1, 2, 3])
    #expect(User.ID(1) < User.ID(2))
  }

  @Test func integerLiteral() {
    let id: User.ID = 42
    #expect(id.rawValue == 42)
    // `let id: UserFile.ID = 42` does not compile: the literal form needs an integer raw type.
  }

  @Test func descriptionFormat() {
    let uuid = UUID()
    #expect(User.ID(42).description == "User#42")
    #expect(UserFile.ID(uuid).description == "UserFile#\(uuid)")
    #expect("\(Attributes.ID(3))" == "Attributes#3")
  }

  @Test func freshUUIDInitializer() {
    #expect(UserFile.ID() != UserFile.ID())
    #expect(
      UserFile.Draft(userID: 1, fileID: File.ID(), size: 0, count: 0).id
        != UserFile.Draft(userID: 1, fileID: File.ID(), size: 0, count: 0).id
    )
  }

  @Test func typedComparisonTypeChecks() async throws {
    // Without `Query` (Phase 4): the typed column compares with the typed id and binds its raw value.
    let user = User(id: 7, name: "ada")
    let predicate = UserFile.columns.userID == user.id
    let statement: SQLStatement = "SELECT COUNT(*) FROM \"user_file\" WHERE \(predicate)"
    #expect(statement.sql.contains(#""user_file"."user_id" = ?"#))
    // `UserFile.columns.userID == file.id` does not compile: the ids are different types.

    let db = try await TestDatabase.open(TestDatabase.runningTables)
    _ = try await RunningRows.insert(on: db)
    let counts = try await db.query(statement) { stmt, index, _ in try Int.column(of: stmt, at: &index) }
    #expect(counts == [0])
  }
}

/// Key forms of `02-identifiers.md` §4 and the runtime half of `IdentifierMacroTests`.
@DatabaseActor
@Suite struct KeyFormTests {
  private func rowID<T: Identified>(_ type: T.Type, of id: T.ID) -> Int64? {
    T.rowID(of: id)
  }

  @Test func rowIDAccessor() {
    #expect(rowID(User.self, of: 7) == 7)
    #expect(rowID(Counter.self, of: 9) == 9)
    #expect(rowID(UserFile.self, of: UserFile.ID()) == nil)
    #expect(rowID(Membership.self, of: Membership.ID(userID: 1, groupID: 2)) == nil)
    #expect(rowID(FileUsage.self, of: File.ID()) == nil)
  }

  @Test func integerKeySpellings() {
    #expect(User.primaryKeyIsRowID)
    #expect(Counter.primaryKeyIsRowID)
    #expect(Counter.Draft(hits: 1).id == nil)
    #expect(User.Draft(name: "a").id == nil)
    // A key typed with another record's id is explicit.
    #expect(UserProfile.primaryKeyIsRowID == false)
    #expect(rowID(UserProfile.self, of: 3) == nil)
    #expect(UserProfile.Draft(id: 3, bio: "b").id == 3)
    #expect(Ledger.primaryKeyIsRowID == false)
    #expect(Ledger.Draft(id: 1, note: "n").id == 1)
    #expect(UserFile.primaryKeyIsRowID == false)
    #expect(Membership.primaryKeyIsRowID == false)
    #expect(Setting.primaryKeyIsRowID == false)
    #expect(Ticket.primaryKeyIsRowID == false)
    #expect(FileUsage.primaryKeyIsRowID == false)
  }

  @Test func primaryKeyColumns() {
    #expect(User.primaryKeyColumns == ["id"])
    #expect(Membership.primaryKeyColumns == ["user_id", "group_id"])
    #expect(Coupon.primaryKeyColumns == ["code"])
    #expect(FileUsage.primaryKeyColumns == ["id"])
    #expect(Slot.primaryKeyColumns == ["index", "stmt", "result"])
    #expect(Slot.ID.columnCount == 3)
    #expect(Slot.primaryKeyPredicate == #""slot"."index" = ? AND "slot"."stmt" = ? AND "slot"."result" = ?"#)
  }

  @Test func bareAndStringKeysRoundTrip() async throws {
    let db = try await TestDatabase.open([
      Setting.self, Counter.self, Coupon.self, Ticket.self, Serial.self, Ledger.self,
    ])
    let setting = try await TestDatabase.insert(Setting.Draft(id: "theme", value: "dark"), on: db)
    #expect(try await TestDatabase.find(Setting.self, id: "theme", on: db) == setting)
    #expect(try await TestDatabase.update(Setting(id: "theme", value: "light"), on: db)?.value == "light")

    let counter = try await TestDatabase.insert(Counter.Draft(hits: 3), on: db)
    #expect(counter == Counter(id: 1, hits: 3))

    // A key column not named `id`: `id` reads it.
    let coupon = try await TestDatabase.insert(Coupon.Draft(code: "X1", discount: 5), on: db)
    #expect(coupon.id == "X1")
    #expect(try await TestDatabase.find(Coupon.self, id: "X1", on: db) == coupon)
    #expect(try await TestDatabase.delete(Coupon.self, id: "X1", on: db))

    let ticket = try await TestDatabase.insert(Ticket.Draft(id: Ticket.ID("T-1"), title: "t"), on: db)
    #expect(ticket.id == Ticket.ID("T-1"))
    #expect(try await TestDatabase.exists(Ticket.self, id: Ticket.ID("T-1"), on: db))

    // AUTOINCREMENT never reuses a key.
    let first = try await TestDatabase.insert(Serial.Draft(label: "a"), on: db)
    #expect(try await TestDatabase.delete(Serial.self, id: first.id, on: db))
    #expect(try await TestDatabase.insert(Serial.Draft(label: "b"), on: db).id == 2)
    #expect(Serial.schema.autoincrement)

    let ledger = try await TestDatabase.insert(Ledger.Draft(id: 4, note: "n"), on: db)
    #expect(try await TestDatabase.find(Ledger.self, id: 4, on: db) == ledger)
  }

  @Test func keylessTableIsNotIdentified() {
    // `LogLine` has no `ID`, no `Identified` and no `IdentifiedTableRecord` conformance.
    #expect((LogLine.self as Any.Type) is any TableRecord.Type)
    #expect(!((LogLine.self as Any.Type) is any Identified.Type))
    #expect(!((LogLine.self as Any.Type) is any Identifiable.Type))
    #expect(LogLine.schema.primaryKey.isEmpty)
    // A keyed view is `Identified` and not writable.
    #expect((FileUsage.self as Any.Type) is any Identified.Type)
    #expect(!((FileUsage.self as Any.Type) is any TableRecord.Type))
  }
}

/// `CompositeIDTests` (`02-identifiers.md` §11) as far as the generated statements go;
/// `find(ids:)` and `delete(ids:)` are in `IdentifierWriteTests` (`Tests/LoomDatabaseTests`).
@DatabaseActor
@Suite struct CompositeIDTests {
  @Test func insertFindUpdateDeleteByCompositeID() async throws {
    let db = try await TestDatabase.open([User.self, Group.self, Membership.self])
    let user = try await TestDatabase.insert(User.Draft(name: "ada"), on: db)
    let group = try await TestDatabase.insert(Group.Draft(name: "admins"), on: db)
    let other = try await TestDatabase.insert(Group.Draft(name: "users"), on: db)

    let membership = try await TestDatabase.insert(
      Membership.Draft(userID: user.id, groupID: group.id, role: "owner"),
      on: db
    )
    try await TestDatabase.insert(Membership.Draft(userID: user.id, groupID: other.id, role: "member"), on: db)
    #expect(membership.id == Membership.ID(userID: user.id, groupID: group.id))
    #expect(try await TestDatabase.find(Membership.self, id: membership.id, on: db) == membership)
    #expect(try await TestDatabase.exists(Membership.self, id: membership.id, on: db))
    #expect(
      try await TestDatabase.find(Membership.self, id: Membership.ID(userID: 99, groupID: group.id), on: db) == nil
    )

    var changed = membership
    changed.role = "admin"
    #expect(try await TestDatabase.update(changed, on: db) == changed)
    #expect(
      try await TestDatabase.strings(#"SELECT "role" FROM "membership" ORDER BY "group_id""#, on: db) == [
        "admin", "member",
      ]
    )
    changed.role = "guest"
    #expect(try await TestDatabase.upsert(changed, on: db)?.role == "guest")

    #expect(try await TestDatabase.delete(Membership.self, id: membership.id, on: db))
    #expect(try await TestDatabase.delete(Membership.self, id: membership.id, on: db) == false)
    #expect(try await TestDatabase.scalar(Int.self, #"SELECT COUNT(*) FROM "membership""#, on: db) == 1)
  }

  @Test func idIsHashable() {
    let ids: Set<Membership.ID> = [
      Membership.ID(userID: 1, groupID: 2), Membership.ID(userID: 1, groupID: 2), Membership.ID(userID: 2, groupID: 1),
    ]
    #expect(ids.count == 2)
    #expect(Membership.ID.columnCount == 2)
  }

  @Test func keyColumnsAbsentFromPatchAndUpdateSet() {
    var patch = Membership.Patch()
    patch.role = .set("x")
    #expect(patch.assignments.map(\.column) == [#""role""#])
    #expect(
      Membership.updateSQL
        == #"UPDATE "membership" SET "role" = ? WHERE "membership"."user_id" = ? AND "membership"."group_id" = ? RETURNING "membership"."user_id", "membership"."group_id", "membership"."role""#
    )
  }

  @Test func rowValueStatementTexts() {
    // The one renderer of key lists (`02` §5.3, §6.7): single column and row values.
    #expect(
      InListSQL.select(Membership.self, columns: Membership.primaryKeyColumns, count: 2)
        == #"SELECT "membership"."user_id", "membership"."group_id", "membership"."role" FROM "membership" WHERE ("membership"."user_id", "membership"."group_id") IN (VALUES (?, ?), (?, ?))"#
    )
    #expect(
      InListSQL.select(User.self, columns: ["id"], count: 4)
        == #"SELECT "user"."id", "user"."name" FROM "user" WHERE "user"."id" IN (?, ?, ?, ?)"#
    )
    #expect(
      InListSQL.delete(Membership.self, columns: Membership.primaryKeyColumns, count: 2)
        == #"DELETE FROM "membership" WHERE ("membership"."user_id", "membership"."group_id") IN (VALUES (?, ?), (?, ?)) RETURNING 1"#
    )
    #expect(
      InListSQL.delete(User.self, columns: ["id"], count: 1)
        == #"DELETE FROM "user" WHERE "user"."id" IN (?) RETURNING 1"#
    )
  }

  @Test func chunksPadToBuckets() {
    #expect(InListSQL.chunks([Int]()).isEmpty)
    #expect(InListSQL.chunks([1, 2, 3]) == [[1, 2, 3, 3]])
    #expect(InListSQL.chunks(Array(1...500)).map(\.count) == [500])
    #expect(InListSQL.chunks(Array(1...501)).map(\.count) == [500, 1])
    #expect(InListSQL.chunks(Array(1...1001)).map(\.count) == [500, 500, 1])
    let padded = InListSQL.chunks(Array(1...1200))
    #expect(padded.map(\.count) == [500, 500, 256])
    #expect(padded[2].suffix(57).allSatisfy { $0 == 1200 })
    for count in 1...500 {
      let size = InListSQL.chunks(Array(0..<count))[0].count
      #expect(InListSQL.buckets.contains(size) && size >= count)
    }
  }
}

/// `ForeignKeyInferenceTests` (`02-identifiers.md` §11): the runtime half.
@DatabaseActor
@Suite struct ForeignKeyInferenceTests {
  private func targets(_ type: any TableRecord.Type) -> [String] {
    type.foreignKeys.map { "\($0.column)>\($0.targetTableName):\($0.nullable)" }
  }

  @Test func userIDInfersForeignKey() throws {
    #expect(UserFile.foreignKeys.count == 2)
    #expect(ObjectIdentifier(UserFile.foreignKeys[0].target) == ObjectIdentifier(User.self))
    #expect(ObjectIdentifier(UserFile.foreignKeys[1].target) == ObjectIdentifier(File.self))
    #expect(UserFile.foreignKeys.allSatisfy { $0.nullable == false })
    #expect(UserFile.foreignKeys.map(\.columns) == [["user_id"], ["file_id"]])
    #expect(UserFile.foreignKeys[0].keyPath as AnyKeyPath == \UserFile.userID)
    #expect(try UserFile.foreignKeys[0].resolvedTargetColumns() == ["id"])
    #expect(UserFile.foreignKeys[1].targetTableName == "file")
  }

  @Test func ownKeyIsNotAForeignKey() throws {
    // `var id: Node.ID`, `var id: ID` and `var id: Self.ID`.
    #expect(targets(Node.self) == ["parent_id>node:true"])
    #expect(Node.schema.foreignKeys.count == 1)
    #expect(try Node.schema.createTableSQL().components(separatedBy: "FOREIGN KEY").count == 2)
    #expect(targets(Twig.self) == ["parent_id>twig:true", "root_id>twig:true"])
    #expect(Tally.foreignKeys.isEmpty)
    #expect(Tally.columns.id.tableName == "tally" && Tally.columns.id.columnName == "id")
  }

  @Test func selfReferenceSpellings() async throws {
    // `Node.ID?` in `Node`; `ID?` and `Self.ID?` in `Twig`.
    #expect(try Node.schema.createTableSQL().contains(#"FOREIGN KEY ("parent_id") REFERENCES "node" ("id")"#))
    #expect(try Twig.schema.createTableSQL().contains(#"FOREIGN KEY ("parent_id") REFERENCES "twig" ("id")"#))
    #expect(try Twig.schema.createTableSQL().contains(#"FOREIGN KEY ("root_id") REFERENCES "twig" ("id")"#))
    #expect(Twig.foreignKeys.allSatisfy { ObjectIdentifier($0.target) == ObjectIdentifier(Twig.self) && $0.nullable })

    let db = try await TestDatabase.open([Node.self])
    let root = try await TestDatabase.insert(Node.Draft(parentID: nil, name: "root"), on: db)
    try await TestDatabase.insert(Node.Draft(parentID: root.id, name: "child"), on: db)
    // Deleting a node that has children is refused (the raw error; the mapped one is in `IdentifierWriteTests`).
    let error = await TestDatabase.error { _ = try await TestDatabase.delete(Node.self, id: root.id, on: db) }
    #expect((error as? LoomError)?.sqlite == .constraint)
  }

  @Test func sharedIntegerKeyIsExplicit() async throws {
    #expect(targets(UserProfile.self) == ["id>user:false"])
    #expect(UserProfile.primaryKeyColumns == ["id"])
    let db = try await TestDatabase.open([User.self, UserProfile.self])
    let user = try await TestDatabase.insert(User.Draft(id: 40, name: "ada"), on: db)
    let profile = try await TestDatabase.insert(UserProfile.Draft(id: user.id, bio: "hello"), on: db)
    #expect(profile.id == user.id)
    #expect(try await TestDatabase.find(UserProfile.self, id: 40, on: db)?.bio == "hello")
    // The primary key serves the foreign key: no derived index.
    #expect(UserProfile.schema.createIndexSQL().isEmpty)
  }

  @Test func optionalUserIDIsNullable() async throws {
    #expect(targets(Attachment.self) == ["owner_id>user:true"])
    #expect(Attachment.schema.columns[1].nullable)
    #expect(try Attachment.schema.createTableSQL().contains("\"owner_id\" INTEGER,\n"))
  }

  @Test func referencesNoneSuppresses() {
    #expect(SoftLink.foreignKeys.isEmpty)
    #expect(SoftLink.schema.foreignKeys.isEmpty)
    #expect(SoftLink.schema.createIndexSQL().isEmpty)
    #expect(EveryType.foreignKeys.isEmpty)
  }

  @Test func referencesTableEmitsSchemaOnly() throws {
    let explicit = try #require(Coverage.schema.foreignKeys.last)
    #expect(explicit.target == nil)
    #expect(explicit.targetTable == "legacy_user")
    #expect(explicit.targetColumns == ["pk"])
    #expect(targets(Coverage.self) == ["owner_id>user:true", "file_id>file:false"])
  }

  @Test func keylessTargetThrowsUnsupported() async throws {
    let message = #"Foreign key "keyless_child"."keyless_id" references "keyless", which has no primary key"#
    #expect(throws: LoomORMError.unsupported(message)) { try KeylessChild.schema.createTableSQL() }
    #expect(throws: LoomORMError.unsupported(message)) {
      try Schema(tables: [Keyless.self, KeylessChild.self]).renderDDL()
    }
    #expect(throws: LoomORMError.unsupported(message)) { try KeylessChild.foreignKeys[0].resolvedTargetColumns() }

    // The loader reads the descriptor's own columns, not the target's key.
    let db = try await TestDatabase.open([Keyless.self], foreignKeys: false)
    try await db.exec(
      raw:
        #"CREATE TABLE "keyless_child" ("id" INTEGER PRIMARY KEY, "keyless_id" INTEGER NOT NULL, "text" TEXT NOT NULL) STRICT"#
    )
    try await TestDatabase.insert(Keyless.Draft(id: 5, name: "k"), on: db)
    try await TestDatabase.insert(KeylessChild.Draft(keylessID: 5, text: "a"), on: db)
    try await TestDatabase.insert(KeylessChild.Draft(keylessID: 6, text: "b"), on: db)
    let loaded = try await TestDatabase.loadAll(Keyless.self, on: db)
    #expect(loaded.map { $0.children.map(\.text) } == [["a"]])
  }

  @Test func foreignKeyIndexDefault() async throws {
    let db = try await TestDatabase.open(TestDatabase.runningTables + [Group.self, Membership.self, Coverage.self])
    let names = try await TestDatabase.strings(
      #"SELECT "name" FROM "sqlite_schema" WHERE "type" = 'index' AND "name" LIKE 'idx_%' ORDER BY "name""#,
      on: db
    )
    #expect(names.contains("idx_user_file_user_id"))
    #expect(names.contains("idx_user_file_file_id"))
    #expect(names.contains("idx_membership_group_id"))
    #expect(!names.contains("idx_membership_user_id"))
    // `index: false` removes one.
    #expect(!names.contains("idx_coverage_item_owner_id"))
    #expect(names.contains("idx_coverage_item_file_id"))
  }

  @Test func restrictBlocksParentDelete() async throws {
    let db = try await TestDatabase.open(TestDatabase.runningTables)
    let rows = try await RunningRows.insert(on: db)
    let error = await TestDatabase.error {
      _ = try await TestDatabase.delete(File.self, id: rows.files[0].id, on: db)
    }
    // The raw LoomCore error; `IdentifierWriteTests.restrictBlocksParentDelete` has `.foreignKeyViolation`.
    #expect((error as? LoomError)?.sqlite == .constraint)
    #expect((error as? LoomError)?.sqliteExtended == .constraintTrigger)
    #expect(try await TestDatabase.delete(User.self, id: rows.users[1].id, on: db))
  }

  @Test func rowidKeyAssignedOnInsert() async throws {
    let db = try await TestDatabase.open([User.self])
    #expect(try await TestDatabase.insert(User.Draft(name: "a"), on: db).id == 1)
    #expect(try await TestDatabase.insert(User.Draft(name: "b"), on: db).id == 2)
    #expect(try await TestDatabase.insert(row: User(id: 10, name: "c"), on: db).id == 10)
  }
}

/// `IdentifiedViewTests` (`02-identifiers.md` §11) through the generated statements.
@DatabaseActor
@Suite struct IdentifiedViewTests {
  @Test func findOnView() async throws {
    let db = try await TestDatabase.open(TestDatabase.runningTables)
    try await TestDatabase.createView(FileUsage.self, on: db)
    let rows = try await RunningRows.insert(on: db)
    #expect(
      FileUsage.selectByIDSQL
        == #"SELECT "v_file_usage"."id", "v_file_usage"."total_size" FROM "v_file_usage" WHERE "v_file_usage"."id" = ?"#
    )
    #expect(FileUsage.existsByIDSQL == #"SELECT 1 FROM "v_file_usage" WHERE "v_file_usage"."id" = ?"#)
    let usage = try await TestDatabase.find(FileUsage.self, id: rows.files[0].id, on: db)
    #expect(usage == FileUsage(id: rows.files[0].id, totalSize: 80))
    #expect(try await TestDatabase.find(FileUsage.self, id: rows.files[1].id, on: db)?.totalSize == 40)
    #expect(try await TestDatabase.exists(FileUsage.self, id: rows.files[1].id, on: db))
    #expect(try await TestDatabase.find(FileUsage.self, id: File.ID(), on: db) == nil)
    #expect(try await TestDatabase.exists(FileUsage.self, id: File.ID(), on: db) == false)
  }
}
