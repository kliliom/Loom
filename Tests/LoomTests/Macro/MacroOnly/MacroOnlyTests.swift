import Foundation
import Loom
@_spi(Testing) import LoomCore
import Testing

/// Cases that need the real macros (`02-identifiers.md` §11, `01-models-and-macros.md` §6.4,
/// §6.8, §11): a second model of the same name, nesting, access levels, key spellings, names.
@DatabaseActor
@Suite struct MacroOnlyTests {
  private func rowID<T: Identified>(_ type: T.Type, of id: T.ID) -> Int64? { T.rowID(of: id) }
  private func isIdentifiable<T: Identifiable>(_ type: T.Type) -> Bool { true }

  // MARK: Nested models

  @Test func targetResolvedAtRuntime() async throws {
    #expect(Accounts.User.tableName == "accounts")
    #expect(User.tableName == "user")
    let ddl = try Accounts.Login.schema.createTableSQL()
    #expect(ddl.contains(#"FOREIGN KEY ("user_id") REFERENCES "accounts" ("id") ON DELETE RESTRICT ON UPDATE CASCADE"#))
    #expect(Accounts.Login.foreignKeys.map(\.targetTableName) == ["accounts"])
    #expect(Accounts.Login.schema.createIndexSQL() == [#"CREATE INDEX "idx_login_user_id" ON "login" ("user_id")"#])
    #expect(Accounts.Login.foreignKeys[0].keyPath as AnyKeyPath == \Accounts.Login.userID)
  }

  @Test func nestedModelsRoundTripAndLoadRelationships() async throws {
    let db = try await TestDatabase.open([Accounts.User.self, Accounts.Login.self])
    try await TestDatabase.createView(Accounts.LoginCount.self, on: db)
    let ada = try await TestDatabase.insert(Accounts.User.Draft(name: "ada"), on: db)
    let bob = try await TestDatabase.insert(Accounts.User.Draft(name: "bob"), on: db)
    for (user, at) in [(ada, 2.0), (bob, 1.0), (ada, 3.0)] {
      try await TestDatabase.insert(Accounts.Login.Draft(userID: user.id, at: at), on: db)
    }
    let users = try await TestDatabase.loadAll(Accounts.User.self, on: db)
    #expect(users.map { $0.logins.map(\.at) } == [[2, 3], [1]])
    let logins = try await TestDatabase.loadAll(Accounts.Login.self, on: db)
    #expect(logins.map(\.user?.name) == ["ada", "bob", "ada"])
    #expect(try await TestDatabase.find(Accounts.LoginCount.self, id: ada.id, on: db)?.logins == 2)
    #expect(try await TestDatabase.update(Accounts.User(id: bob.id, name: "rob"), on: db)?.name == "rob")
    #expect(Accounts.User.hasRelationships && Accounts.Login.hasRelationships)
    #expect(isIdentifiable(Accounts.LoginCount.self))
    #expect(try await Accounts.hiddenRoundTrip(on: db))
  }

  @Test func deeplyNestedModelWithSelf() async throws {
    typealias Leaf = Forest.Deep.Leaf
    #expect(Leaf.tableName == "leaf")
    #expect(Leaf.Draft(parentID: nil, label: "l").weight == 3)
    #expect(Leaf(id: 1, label: "l").weight == 3)
    #expect(Leaf.foreignKeys.map(\.column) == ["parent_id"])
    #expect(
      Leaf.schema.createIndexSQL() == [
        #"CREATE INDEX "idx_leaf_label" ON "leaf" ("label")"#,
        #"CREATE UNIQUE INDEX "uq_leaf" ON "leaf" ("label", "weight")"#,
        #"CREATE INDEX "idx_leaf_parent_id" ON "leaf" ("parent_id")"#,
      ]
    )
    let db = try await TestDatabase.open([Leaf.self])
    let root = try await TestDatabase.insert(Leaf.Draft(parentID: nil, label: "root"), on: db)
    try await TestDatabase.insert(Leaf.Draft(parentID: root.id, label: "b", weight: 1), on: db)
    try await TestDatabase.insert(Leaf.Draft(parentID: root.id, label: "a"), on: db)
    let leaves = try await TestDatabase.loadAll(Leaf.self, on: db)
    #expect(leaves[0].children.map(\.label) == ["b", "a"])
    #expect(leaves[1].children.isEmpty)
    var patch = Leaf.Patch()
    patch.parentID = .set(nil)
    #expect(patch.assignments.map(\.column) == [#""parent_id""#])
  }

  // MARK: Shared key

  @Test func sharedKeyIsAForeignKey() async throws {
    #expect(FileMeta.primaryKeyColumns == ["id"])
    #expect(FileMeta.foreignKeys.count == 1)
    #expect(ObjectIdentifier(FileMeta.foreignKeys[0].target) == ObjectIdentifier(File.self))
    #expect(FileMeta.foreignKeys[0].nullable == false)
    #expect(FileMeta.primaryKeyIsRowID == false)
    #expect(FileMeta.schema.createIndexSQL().isEmpty)
    // `sharedKeyToOne`: the to-one loads through the key itself.
    let db = try await TestDatabase.open([File.self, FileMeta.self])
    let file = try await TestDatabase.insert(File.Draft(path: "/a"), on: db)
    try await TestDatabase.insert(FileMeta.Draft(id: file.id, note: "n"), on: db)
    let loaded = try await TestDatabase.loadAll(FileMeta.self, on: db)
    #expect(loaded.map(\.file) == [file])
  }

  // MARK: Access levels

  @Test func publicModelWithEveryKindOfMember() async throws {
    let db = try await TestDatabase.open([AuditEntry.self, PublicNote.self])
    let entry = try await TestDatabase.insert(AuditEntry.Draft(payload: [:], actor: "a"), on: db)
    let moment = Date(timeIntervalSince1970: 1.5)
    let note = try await TestDatabase.insert(PublicNote.Draft(entryID: entry.id, slot: 1, editedAt: moment), on: db)
    #expect(note.id == PublicNote.ID(entryID: entry.id, slot: 1))
    #expect(note.text == "" && note.revision == 0 && note.editedAt == moment && note.isDirty == false)
    var changed = note
    changed.text = "t"
    changed.editedAt = nil
    #expect(try await TestDatabase.update(changed, on: db)?.revision == 1)
    #expect(try await TestDatabase.update(changed, on: db) == nil)
    #expect(PublicNote.versionColumn == "revision")
    #expect(try PublicNote.schema.createTableSQL().contains(#""text" TEXT NOT NULL DEFAULT ''"#))

    try await TestDatabase.createView(PublicNoteView.self, on: db)
    #expect(try await TestDatabase.find(PublicNoteView.self, id: 1, on: db) == PublicNoteView(id: 1, text: "t"))
  }

  @Test func packageModelWithRelationship() async throws {
    let db = try await TestDatabase.open([AuditEntry.self, PackageNote.self])
    let entry = try await TestDatabase.insert(AuditEntry.Draft(payload: ["k": "v"], actor: "a"), on: db)
    try await TestDatabase.insert(PackageNote.Draft(text: "x", entryID: entry.id), on: db)
    try await TestDatabase.insert(PackageNote.Draft(text: "y", entryID: nil), on: db)
    let notes = try await TestDatabase.loadAll(PackageNote.self, on: db)
    #expect(notes.map(\.entry?.id) == [entry.id, nil])
    #expect(notes[0].entry?.payload == ["k": "v"])
  }

  @Test func privateAndFilePrivateModels() async throws {
    let db = try Database.openInMemory()
    #expect(try await HiddenNotes.roundTrip(on: db))
  }

  // MARK: Key spellings

  @Test func integerKeySpellings() {
    #expect(KeyInt64.primaryKeyIsRowID)
    #expect(KeyInt64.Draft(note: "n").id == nil)
    #expect(rowID(KeyInt64.self, of: KeyInt64.ID(rawValue: 5)) == 5)
    #expect(KeyInt32Column.primaryKeyIsRowID)
    #expect(KeyInt32Column.Draft(note: "n").code == nil)
    #expect(rowID(KeyInt32Column.self, of: 6) == 6)
    #expect(KeyInt32Column(code: 6, note: "n").id == 6)

    // An alias of `Int` is not recognised as an integer key, and a foreign key is explicit.
    #expect(KeyAliasRaw.primaryKeyIsRowID == false)
    #expect(rowID(KeyAliasRaw.self, of: 1) == nil)
    #expect(KeyAliasRaw.Draft(id: 1, note: "n").id == 1)
    #expect(KeyAliasBare.primaryKeyIsRowID == false)
    #expect(rowID(KeyAliasBare.self, of: 1) == nil)
    #expect(KeyAliasBare.Draft(id: 1, note: "n").id == 1)
    #expect(KeyForeignColumn.primaryKeyIsRowID == false)
    #expect(rowID(KeyForeignColumn.self, of: 1) == nil)
    #expect(KeyForeignColumn.Draft(userID: 1, note: "n").userID == 1)
    #expect(KeyForeignColumn.foreignKeys.map(\.column) == ["user_id"])
  }

  @Test func uuidKeyDefaultFollowsSpelling() async throws {
    // `RawID = Foundation.UUID` gets a fresh key; the other spellings require one.
    #expect(KeyQualifiedUUID.Draft(note: "a").id != KeyQualifiedUUID.Draft(note: "a").id)
    let db = try await TestDatabase.open([
      KeyQualifiedUUID.self, KeyAliasedUUID.self, KeyBareUUID.self, KeyUUIDColumn.self,
    ])
    let qualified = try await TestDatabase.insert(KeyQualifiedUUID.Draft(note: "a"), on: db)
    #expect(try await TestDatabase.find(KeyQualifiedUUID.self, id: qualified.id, on: db) == qualified)
    let aliased = try await TestDatabase.insert(KeyAliasedUUID.Draft(id: KeyAliasedUUID.ID(UUID()), note: "b"), on: db)
    #expect(try await TestDatabase.exists(KeyAliasedUUID.self, id: aliased.id, on: db))
    let bare = try await TestDatabase.insert(KeyBareUUID.Draft(id: UUID(), note: "c"), on: db)
    #expect(try await TestDatabase.exists(KeyBareUUID.self, id: bare.id, on: db))
    let column = try await TestDatabase.insert(KeyUUIDColumn.Draft(token: UUID(), note: "d"), on: db)
    #expect(column.id == column.token)
    #expect(try await TestDatabase.delete(KeyUUIDColumn.self, id: column.token, on: db))
  }

  @Test func rawIDWithRedundantPrimaryKeyOnID() async throws {
    #expect(KeyRenamed.columnNames == ["pk", "note"])
    #expect(KeyRenamed.primaryKeyColumns == ["pk"])
    #expect(KeyRenamed.primaryKeyPredicate == #""key_renamed"."pk" = ?"#)
    #expect(KeyRenamed.primaryKeyIsRowID)
    let db = try await TestDatabase.open([KeyRenamed.self])
    #expect(try await TestDatabase.insert(KeyRenamed.Draft(note: "n"), on: db) == KeyRenamed(id: 1, note: "n"))
  }

  // MARK: Names

  @Test func columnsNamedLikeGeneratedCode() async throws {
    let db = try await TestDatabase.open([WideNames.self])
    let draft = WideNames.Draft(
      result: 1,
      qualifier: 2,
      index: 3,
      stmt: 4,
      value: 5,
      row: 6,
      draft: 7,
      rows: 8,
      database: 9,
      binder: 10,
      column: 11,
      patch: 12,
      isEmpty: 13,
      description: 14,
      tableName: 15,
      schema: 16,
      columns: 17,
      columnNames: 18,
      selectList: 19,
      foreignKeys: 20,
      read: 21,
      rowID: 22,
      hasRelationships: 23,
      loadRelationships: 24,
      insertSQL: 25,
      upsertSQL: 26,
      insertBinder: 27,
      updateBinder: 28,
      versionColumn: 29,
      primaryKeyColumns: 30,
      primaryKeyPredicate: 31,
      primaryKeyIsRowID: 32
    )
    let row = try await TestDatabase.insert(draft, on: db)
    let stored = try await db.query(raw: #"SELECT * FROM "wide_names""#) { stmt, _, _ in
      try (0..<33).map { try Int.column(of: stmt, at: Int32($0)) }
    }
    #expect(stored == [Array(1...33).map { $0 == 1 ? 1 : $0 - 1 }])
    #expect(row.result == 1 && row.index == 3 && row.schema == 16 && row.primaryKeyIsRowID == 32)
    var changed = row
    changed.result = 100
    changed.draft = 700
    #expect(try await TestDatabase.update(changed, on: db) == changed)
    #expect(try await TestDatabase.upsert(row, on: db) == row)
    var patch = WideNames.Patch()
    patch.result = .set(1)
    patch.patch = .set(2)
    patch.isEmpty = .set(3)
    #expect(patch.assignments.map(\.column) == [#""result""#, #""patch""#, #""is_empty""#])
    #expect(WideNames.tableName == "wide_names" && WideNames.columnNames.count == 33)
  }

  @Test func escapedPropertyNames() async throws {
    #expect(Escaped.columnNames == ["id", "default", "class", "in"])
    let db = try await TestDatabase.open([Escaped.self])
    let row = try await TestDatabase.insert(Escaped.Draft(default: 1, class: "c", in: nil), on: db)
    #expect(row == Escaped(id: 1, default: 1, class: "c"))
    #expect(row.`default` == 1 && row.`class` == "c" && row.`in` == nil)
    var patch = Escaped.Patch()
    patch.`default` = .set(2)
    patch.`in` = .set("x")
    #expect(patch.assignments.map(\.column) == [#""default""#, #""in""#])
    #expect(Escaped.columns.`default`.columnName == "default")
    try await TestDatabase.createView(EscapedView.self, on: db)
    #expect(try await TestDatabase.loadAll(EscapedView.self, orderBy: "1", on: db) == [EscapedView(default: 1)])
  }

  // MARK: SwiftUI

  @Test func viewMacroNextToSwiftUI() {
    #expect((CoexistingRow.self as Any.Type) is any ViewRecord.Type)
    #expect(CoexistingRow.tableName == "v_coexisting")
    #expect(CoexistingRow.selectList == #""v_coexisting"."name""#)
  }
}
