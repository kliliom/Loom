import Foundation
@_spi(Testing) import LoomCore
import LoomTesting
import Testing

@testable import Loom

/// The cases of `05-relationships.md` §11 marked **[find]** (`13-roadmap.md` §2): relationships through `find`,
/// `require` and `find(ids:)`, and the write methods next to relationship properties. The database is opened with
/// `Database.openInMemory(configuration:)`, as the plan says for a marked case.
@DatabaseActor
@Suite struct RelationshipFindTests {
  static let userFileSelect =
    #"SELECT "user_file"."id", "user_file"."user_id", "user_file"."file_id", "user_file"."size", "user_file"."count" "#
    + #"FROM "user_file" WHERE "#
  static let fileSelect = #"SELECT "file"."id", "file"."path" FROM "file" WHERE "#
  static let attributesSelect =
    #"SELECT "attributes"."id", "attributes"."user_file_id", "attributes"."key", "attributes"."value" "#
    + #"FROM "attributes" WHERE "#
  static let attributesOrder = #" ORDER BY "attributes"."id""#

  /// `05` §5.2, §11 `findLoads`: `find(UserFile.self, id:)` records the three statements of §5.2 between
  /// `BEGIN DEFERRED TRANSACTION` and `COMMIT TRANSACTION`, character for character.
  @Test func findLoads() async throws {
    let db = try await SpSupport.open()
    defer { db.close() }
    let rows = try await SpSupport.insertRunningRows(on: db)

    let (found, recording) = try await db.recordingExecutedSQL {
      try await db.find(UserFile.self, id: rows.userFiles[0].id)
    }
    let userFile = try #require(found)
    #expect(userFile.file == rows.files[0])
    #expect(userFile.attributes == Array(rows.attributes[0...1]))
    #expect(userFile.size == 10 && userFile.total == 20)
    #expect(
      recording == [
        "BEGIN DEFERRED TRANSACTION",
        Self.userFileSelect + #""user_file"."id" = ?"#,
        Self.fileSelect + #""file"."id" IN (?)"#,
        Self.attributesSelect + #""attributes"."user_file_id" IN (?)"# + Self.attributesOrder,
        "COMMIT TRANSACTION",
      ]
    )
    #expect(recording[1] == UserFile.selectByIDSQL)

    // A parent without children gets `[]`.
    #expect(try await db.find(UserFile.self, id: rows.userFiles[1].id)?.attributes.isEmpty == true)

    // §5.2: when the row is absent the parent list is empty and the two child statements are not issued.
    let (absent, short) = try await db.recordingExecutedSQL { try await db.find(UserFile.self, id: UserFile.ID()) }
    #expect(absent == nil)
    #expect(short == ["BEGIN DEFERRED TRANSACTION", UserFile.selectByIDSQL, "COMMIT TRANSACTION"])
  }

  /// `05` §11 **[find]**: `require` is `find` plus the `.notFound` error, with the same statements.
  @Test func requireLoads() async throws {
    let db = try await SpSupport.open()
    defer { db.close() }
    let rows = try await SpSupport.insertRunningRows(on: db)
    let (userFile, recording) = try await db.recordingExecutedSQL {
      try await db.require(UserFile.self, id: rows.userFiles[2].id)
    }
    #expect(userFile.file == rows.files[0])
    #expect(userFile.attributes == [rows.attributes[2]])
    #expect(recording.count == 5)
    #expect(SpSupport.transactionStatements(recording) == ["BEGIN DEFERRED TRANSACTION", "COMMIT TRANSACTION"])

    let unknown = UserFile.ID()
    let (error, short) = await db.recordingExecutedSQL {
      await Support.error { _ = try await db.require(UserFile.self, id: unknown) }
    }
    #expect(error as? LoomORMError == .notFound(entity: "user_file", id: "\(unknown)"))
    // The transaction of the read is over when the error is thrown: it committed.
    #expect(short == ["BEGIN DEFERRED TRANSACTION", UserFile.selectByIDSQL, "COMMIT TRANSACTION"])
    #expect(db.isInTransaction == false)
  }

  /// `05` §5.1, §11 `findIdsLoads`: three rows that reference two files. Keys: `fileID` bucket 2, `id` bucket 4.
  @Test func findIdsLoads() async throws {
    let db = try await SpSupport.open()
    defer { db.close() }
    let rows = try await SpSupport.insertRunningRows(on: db)
    let ids = [rows.userFiles[2].id, rows.userFiles[0].id, rows.userFiles[1].id]

    let (found, recording) = try await db.recordingExecutedSQL { try await db.find(UserFile.self, ids: ids) }
    #expect(found.map(\.id) == ids)
    #expect(found.map(\.file) == [rows.files[0], rows.files[0], rows.files[1]])
    #expect(found.map(\.attributes) == [[rows.attributes[2]], Array(rows.attributes[0...1]), []])
    #expect(
      recording == [
        "BEGIN DEFERRED TRANSACTION",
        Self.userFileSelect + #""user_file"."id" IN (?, ?, ?, ?)"#,
        Self.fileSelect + #""file"."id" IN (?, ?)"#,
        Self.attributesSelect + #""attributes"."user_file_id" IN (?, ?, ?, ?)"# + Self.attributesOrder,
        "COMMIT TRANSACTION",
      ]
    )

    // No row found: no child statement.
    let (none, short) = try await db.recordingExecutedSQL {
      try await db.find(UserFile.self, ids: [UserFile.ID(), UserFile.ID()])
    }
    #expect(none.isEmpty)
    #expect(
      short == [
        "BEGIN DEFERRED TRANSACTION", Self.userFileSelect + #""user_file"."id" IN (?, ?)"#, "COMMIT TRANSACTION",
      ]
    )
  }

  /// `05` §11 `childStatementTexts` **[find]** (`02` §6.7 rule 6): after a relationship load issued the `file` text
  /// for two keys, `find(File.self, ids:)` with two ids records the same text and prepares nothing.
  @Test func childStatementTexts() async throws {
    let db = try await SpSupport.open()
    defer { db.close() }
    let rows = try await SpSupport.insertRunningRows(on: db)
    let fileText = Self.fileSelect + #""file"."id" IN (?, ?)"#

    let (_, load) = try await db.recordingExecutedSQL {
      try await db.find(UserFile.self, ids: rows.userFiles.map(\.id))
    }
    // The two child texts of §5.1, with no parentheses around the `IN` predicate.
    #expect(
      Array(load[2...3]) == [
        fileText, Self.attributesSelect + #""attributes"."user_file_id" IN (?, ?, ?, ?)"# + Self.attributesOrder,
      ]
    )

    let before = db.statementStatistics
    let (files, recording) = try await db.recordingExecutedSQL {
      try await db.find(File.self, ids: [rows.files[1].id, rows.files[0].id])
    }
    #expect(files == rows.files.reversed())
    #expect(recording == [fileText])
    #expect(db.statementStatistics.prepares == before.prepares)
    #expect(db.statementStatistics.cacheHits == before.cacheHits + 1)
  }

  /// `05` §6, §11 `writesIgnoreRelationships`: a write never touches a relationship property's rows, and the row a
  /// write returns has `nil` / `[]`.
  @Test func writesIgnoreRelationships() async throws {
    let db = try await SpSupport.open()
    defer { db.close() }
    let user = try await db.insert(User.Draft(name: "ada"))
    let stored = try await db.insert(File.Draft(path: "/stored"))
    // A file that is not in the database, and two attributes that are not either.
    let someFile = File(id: File.ID(), path: "/elsewhere")
    let id = UserFile.ID()
    let a = Attributes(id: 1, userFileID: id, key: "a", value: "1")
    let b = Attributes(id: 2, userFileID: id, key: "b", value: "2")
    let row = UserFile(
      id: id,
      userID: user.id,
      fileID: stored.id,
      size: 1,
      count: 1,
      file: someFile,
      attributes: [a, b]
    )

    let (inserted, insertion) = try await db.recordingExecutedSQL { try await db.insert(row) }
    #expect(insertion == [UserFile.insertSQL])
    #expect(inserted.file == nil)
    #expect(inserted.attributes.isEmpty)
    #expect(inserted.id == id)
    #expect(try await Support.count("attributes", on: db) == 0)
    #expect(try await Support.count("file", on: db) == 1)

    var changed = row
    changed.size = 2
    changed.attributes.append(Attributes(id: 3, userFileID: id, key: "c", value: "3"))
    let (updated, update) = try await db.recordingExecutedSQL { try await db.update(changed) }
    #expect(update == [UserFile.updateSQL])
    #expect(updated.size == 2)
    #expect(updated.file == nil)
    #expect(updated.attributes.isEmpty)
    let patched = try await db.update(id) { $0.count = .set(5) }
    #expect(patched.file == nil && patched.attributes.isEmpty)
    let upserted = try await db.upsert(changed)
    #expect(upserted.file == nil && upserted.attributes.isEmpty)
    #expect(try await Support.count("attributes", on: db) == 0)
    #expect(try await Support.count("file", on: db) == 1)

    // What the database holds is what `find` loads: the stored file, no attribute.
    let found = try #require(try await db.find(UserFile.self, id: id))
    #expect(found.file == stored)
    #expect(found.attributes.isEmpty)

    // Deleting a row that carries loaded relationships deletes that row alone.
    #expect(try await db.delete(found))
    #expect(try await Support.count("file", on: db) == 1)
  }

  /// `05` §11 `cascadeFromSchema`: a child declared `onDelete: .cascade` is removed by SQLite when its parent is
  /// deleted; the default, `.restrict`, throws `.foreignKeyViolation`.
  @Test func cascadeFromSchema() async throws {
    let db = try await SpSupport.open()
    defer { db.close() }
    let owners = try await db.insert(contentsOf: [SpNames.Owner.Draft(name: "ada"), SpNames.Owner.Draft(name: "bob")])
    let pets = try await db.insert(contentsOf: [
      SpNames.Pet.Draft(ownerID: owners[0].id, mood: Mood(level: 1)),
      SpNames.Pet.Draft(ownerID: owners[0].id, mood: Mood(level: 2)),
      SpNames.Pet.Draft(ownerID: owners[1].id, mood: Mood(level: 3)),
    ])
    #expect(try await db.find(SpNames.Owner.self, id: owners[0].id)?.pets == Array(pets[0...1]))

    let (deleted, recording) = try await db.recordingExecutedSQL { try await db.delete(owners[0]) }
    #expect(deleted)
    // One statement: the cascade is SQLite's, not a statement of Loom.
    #expect(recording == [SpNames.Owner.deleteByIDSQL])
    #expect(try await db.find(SpNames.Pet.self, ids: pets.map(\.id)).map(\.id) == [pets[2].id])
    #expect(try await db.delete(SpNames.Owner.self, ids: [owners[1].id]) == 1)
    #expect(try await Support.count("sp_pet", on: db) == 0)

    // The default action.
    let rows = try await SpSupport.insertRunningRows(on: db)
    let restricted = LoomORMError.foreignKeyViolation(message: "FOREIGN KEY constraint failed")
    let parent = await Support.error { _ = try await db.delete(rows.files[1]) }
    #expect(parent as? LoomORMError == restricted)
    let middle = await Support.error { _ = try await db.delete(rows.userFiles[0]) }
    #expect(middle as? LoomORMError == restricted)
    #expect(try await Support.count("user_file", on: db) == 3)
    #expect(try await Support.count("attributes", on: db) == 3)
    // Children first, then the parent.
    #expect(try await db.delete(Attributes.self, ids: rows.attributes.map(\.id)) == 3)
    #expect(try await db.delete(rows.userFiles[0]))
  }

  /// `05` §6.6, §11 **[find]**: a type without relationships is one statement and opens no transaction.
  @Test func findWithoutRelationshipsIsOneStatement() async throws {
    let db = try await SpSupport.open()
    defer { db.close() }
    let rows = try await SpSupport.insertRunningRows(on: db)
    let (user, recording) = try await db.recordingExecutedSQL { try await db.find(User.self, id: rows.users[1].id) }
    #expect(user == rows.users[1])
    #expect(recording == [User.selectByIDSQL])
    let (_, required) = try await db.recordingExecutedSQL { try await db.require(File.self, id: rows.files[0].id) }
    #expect(required == [File.selectByIDSQL])
    let (exists, probe) = try await db.recordingExecutedSQL {
      try await db.exists(UserFile.self, id: rows.userFiles[0].id)
    }
    // `exists` loads nothing, also for a type with relationships.
    #expect(exists)
    #expect(probe == [UserFile.existsByIDSQL])
  }

  /// `05` §11 `selfReferencingToMany` and `depthOne`, through `find` and `find(ids:)`: a node's `children` holds its
  /// direct children in key order, and each child's own `children` is `[]`.
  @Test func selfReferencingToManyThroughFind() async throws {
    let db = try await SpSupport.open()
    defer { db.close() }
    let root = try await db.insert(SpNode.Draft(parentID: nil, name: "root"))
    let branches = try await db.insert(contentsOf: [
      SpNode.Draft(parentID: root.id, name: "left"), SpNode.Draft(parentID: root.id, name: "right"),
    ])
    let leaf = try await db.insert(SpNode.Draft(parentID: branches[0].id, name: "leaf"))

    let (found, recording) = try await db.recordingExecutedSQL { try await db.find(SpNode.self, id: root.id) }
    #expect(found?.children == branches)
    #expect(found?.children.allSatisfy { $0.children.isEmpty } == true)
    #expect(recording.count == 4)
    #expect(
      recording[2]
        == #"SELECT "sp_node"."id", "sp_node"."parent_id", "sp_node"."name" FROM "sp_node" "#
        + #"WHERE "sp_node"."parent_id" IN (?) ORDER BY "sp_node"."id""#
    )

    let all = try await db.find(SpNode.self, ids: [leaf.id, branches[1].id, branches[0].id, root.id])
    #expect(all.map { $0.children.map(\.name) } == [[], [], ["leaf"], ["left", "right"]])
    // Depth one, on the running example: the loaded `file` is a plain row.
    let userFiles = try await SpSupport.insertRunningRows(on: db).userFiles
    #expect(try await db.find(UserFile.self, id: userFiles[0].id)?.attributes.count == 2)
  }
}
