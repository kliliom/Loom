import Foundation
@_spi(Testing) import LoomCore
import LoomTesting
import Testing

@testable import Loom

/// `08-live-objects.md` §11 `LiveRegistryTests`: refresh on commit (§6.3), deletion and revival (§6.4), and what
/// marks an object (§6.8).
extension LiveRegistryTests {
  // MARK: Update, delete, revival

  @Test func refreshAfterUpdate() async throws {
    let db = try await ObsSupport.open()
    let users = try await LrSupport.insertUsers(2, on: db)
    let live = try #require(try await db.live(User.self, id: users[0].id))
    let other = try #require(try await db.live(User.self, id: users[1].id))

    let recording = try await LiveSupport.recordingAllTasks(on: db) {
      _ = try await db.update(User.self, id: users[0].id) { $0.name = .set("lovelace") }
    }
    #expect(live.name == "lovelace")
    #expect(live.value == User(id: users[0].id, name: "lovelace"))
    #expect(!live.isDeleted)
    #expect(other.value == users[1])
    // One iteration, which asks for the changed row alone.
    #expect(
      LrSupport.deferredTransactions(in: recording) == [
        ["BEGIN DEFERRED TRANSACTION", SpSupport.userSelect(1), "COMMIT TRANSACTION"]
      ]
    )

    // A full-row update arrives the same way.
    _ = try await db.update(User(id: users[1].id, name: "hopper"))
    await LiveSupport.idle(db)
    #expect(other.name == "hopper")
    #expect(live.name == "lovelace")
    await db.close()
  }

  @Test func deletedRowSetsIsDeletedAndKeepsTheLastValue() async throws {
    let db = try await ObsSupport.open()
    let users = try await LrSupport.insertUsers(2, on: db)
    let live = try #require(try await db.live(User.self, id: users[0].id))
    let other = try #require(try await db.live(User.self, id: users[1].id))

    #expect(try await db.delete(User.self, id: users[0].id))
    await LiveSupport.idle(db)
    #expect(live.isDeleted)
    #expect(live.value == users[0])
    #expect(!other.isDeleted)
    // §6.4 rule 19: deletion removes nothing from the registry, and the same object is handed out.
    #expect(await LrSupport.entryCount(User.self, on: db) == 2)
    #expect(try await db.live(User.self, id: users[0].id) === live)
    await db.close()
  }

  @Test func reinsertedRowRevivesTheObject() async throws {
    let db = try await ObsSupport.open()
    let users = try await LrSupport.insertUsers(1, on: db)
    let rows = try await LrSupport.insertUserFiles(1, files: 1, on: db)
    let user = try #require(try await db.live(User.self, id: users[0].id))
    let userFile = try #require(try await db.live(UserFile.self, id: rows.userFiles[0].id))

    // A rowid key: the new row has the rowid of the old one.
    #expect(try await db.delete(User.self, id: users[0].id))
    await LiveSupport.idle(db)
    #expect(user.isDeleted)
    _ = try await db.insert(User(id: users[0].id, name: "again"))
    await LiveSupport.idle(db)
    #expect(!user.isDeleted)
    #expect(user.name == "again")
    #expect(try await db.live(User.self, id: users[0].id) === user)

    // A `UUID` key, refreshed at table level.
    #expect(try await db.delete(UserFile.self, id: rows.userFiles[0].id))
    await LiveSupport.idle(db)
    #expect(userFile.isDeleted)
    #expect(userFile.size == 1)
    var again = rows.userFiles[0]
    again.size = 77
    _ = try await db.insert(again)
    await LiveSupport.idle(db)
    #expect(!userFile.isDeleted)
    #expect(userFile.size == 77)
    #expect(userFile.file == rows.files[0])
    await db.close()
  }

  // MARK: Rowid precision (§6.3 rule 11, §6.8)

  /// Updating another `User` row runs no refresh: no pass starts and no statement follows the write.
  @Test func changeOfAnotherRowIDRunsNoRefresh() async throws {
    let db = try await ObsSupport.open()
    let users = try await LrSupport.insertUsers(3, on: db)
    let live = try #require(try await db.live(User.self, id: users[0].id))

    let untouched = try await LrSupport.refreshCost(
      of: {
        _ = try await db.update(User.self, id: users[1].id) { $0.name = .set("bobby") }
        _ = try await db.insert(User.Draft(name: "new"))
        _ = try await db.delete(User.self, id: users[2].id)
      },
      on: db
    )
    #expect(untouched.statements == 0)
    #expect(untouched.iterations == 0)
    #expect(untouched.passes == 0)
    #expect(live.value == users[0])
    #expect(await LrSupport.hasStrandedWork(db) == false)

    // The same measurement sees the refresh of the live row: one statement in one iteration.
    let touched = try await LrSupport.refreshCost(
      of: { _ = try await db.update(User.self, id: users[0].id) { $0.name = .set("ada") } },
      on: db
    )
    #expect(touched.statements == 1)
    #expect(touched.iterations == 1)
    #expect(touched.passes == 1)
    #expect(live.name == "ada")
    await db.close()
  }

  /// A transaction that changes more than `ChangeBuffer.rowLimit` rows reports the table as a whole: every live
  /// user is refreshed, once. At the limit the rowids are still reported one by one.
  @Test func moreThanRowLimitChangedRowsRefreshEveryLiveObjectOnce() async throws {
    #expect(ChangeBuffer.rowLimit == 1000)
    let db = try await ObsSupport.open()
    let users = try await LrSupport.insertUsers(ChangeBuffer.rowLimit + 3, on: db)
    let lives = try await db.live(User.self, ids: users.prefix(3).map(\.id))
    #expect(lives.count == 3)

    // Exactly `rowLimit` rows, none of them live: nothing is refreshed.
    let atLimit = try await LrSupport.refreshCost(
      of: { try await db.exec(raw: #"UPDATE "user" SET "name" = "name" || '!' WHERE "id" > 3"#) },
      on: db
    )
    #expect(atLimit.statements == 0 && atLimit.iterations == 0)

    // One row more, still none of them live: the three live users are fetched in one statement.
    _ = try await db.insert(User.Draft(name: "one more"))
    await LiveSupport.idle(db)
    let update = #"UPDATE "user" SET "name" = "name" || '?' WHERE "id" > 3"#
    let recording = try await LiveSupport.recordingAllTasks(on: db) {
      try await db.exec(raw: update)
    }
    #expect(recording == [update, "BEGIN DEFERRED TRANSACTION", SpSupport.userSelect(4), "COMMIT TRANSACTION"])
    #expect(lives.map(\.value) == Array(users.prefix(3)))

    // One transaction that changes every row, the live ones among them.
    let cost = try await LrSupport.refreshCost(
      of: {
        try await db.write { db in
          try await db.exec(raw: #"UPDATE "user" SET "name" = 'x' WHERE "id" > 1"#)
          try await db.exec(raw: #"UPDATE "user" SET "name" = 'y' WHERE "id" = 1"#)
        }
      },
      on: db
    )
    #expect(cost.statements == 1 && cost.iterations == 1 && cost.passes == 1)
    #expect(lives.map(\.name) == ["y", "x", "x"])
    await db.close()
  }

  // MARK: Relationships and the region (§6.3 rules 11 and 15)

  @Test func relationshipChangeRefreshesTheParent() async throws {
    let db = try await ObsSupport.open()
    let rows = try await LrSupport.insertUserFiles(2, files: 2, on: db)
    let first = try #require(try await db.live(UserFile.self, id: rows.userFiles[0].id))
    let second = try #require(try await db.live(UserFile.self, id: rows.userFiles[1].id))
    #expect(first.attributes.isEmpty)
    #expect(await LrSupport.regionTables(UserFile.self, on: db) == ["user_file", "file", "attributes"])

    let attribute = try await db.insert(Attributes.Draft(userFileID: first.id, key: "color", value: "red"))
    await LiveSupport.idle(db)
    #expect(first.attributes == [attribute])
    #expect(second.attributes.isEmpty)

    // The to-one side: a change of the `file` row.
    _ = try await db.update(File.self, id: rows.files[1].id) { $0.path = .set("/moved") }
    await LiveSupport.idle(db)
    #expect(second.file?.path == "/moved")
    #expect(first.file == rows.files[0])

    #expect(try await db.delete(Attributes.self, id: attribute.id))
    await LiveSupport.idle(db)
    #expect(first.attributes.isEmpty)

    // A table outside the region refreshes nothing.
    let unrelated = try await LrSupport.refreshCost(
      of: { _ = try await db.insert(User.Draft(name: "nobody")) },
      on: db
    )
    #expect(unrelated.statements == 0 && unrelated.iterations == 0)
    await db.close()
  }

  /// §6.3 rule 15: the type's region is a union. Object A has a file. Object B is refreshed alone by a fetch that
  /// runs no relationship statement and therefore reads `user_file` only; a region replaced by that fetch's would
  /// lose `file`, and A would miss the update of its file row.
  ///
  /// `UserFile.fileID` is not optional, so "B without a file" is a B whose row is gone: the batch for `file` is
  /// skipped when the row statement returns no parent.
  @Test func regionIsAUnionOfEveryFetch() async throws {
    let db = try await ObsSupport.open()
    let rows = try await LrSupport.insertUserFiles(2, files: 1, on: db)
    let a = try #require(try await db.live(UserFile.self, id: rows.userFiles[0].id))
    #expect(a.file == rows.files[0])
    #expect(await LrSupport.regionTables(UserFile.self, on: db) == ["user_file", "file", "attributes"])

    // B's row is deleted while no object of it exists; A is refreshed by that commit.
    let seed = rows.userFiles[1]
    #expect(try await db.delete(UserFile.self, id: seed.id))
    await LiveSupport.idle(db)

    // B alone: the verification of a seed fetches its id and nothing else.
    let seeded = LrBox<UserFile.Live>()
    let recording = try await LiveSupport.recordingAllTasks(on: db) {
      seeded.set(try await db.live(seed))
    }
    let b = try #require(seeded.value)
    #expect(
      recording == ["BEGIN DEFERRED TRANSACTION", LrSupport.userFileSelect + LrSupport.list(1), "COMMIT TRANSACTION"]
    )
    #expect(b.isDeleted)
    #expect(await LrSupport.regionTables(UserFile.self, on: db) == ["user_file", "file", "attributes"])

    // The update of A's file still reaches A.
    _ = try await db.update(File.self, id: rows.files[0].id) { $0.path = .set("/renamed") }
    await LiveSupport.idle(db)
    #expect(a.file?.path == "/renamed")
    #expect(b.isDeleted)
    await db.close()
  }

  // MARK: One fetch per type, one transaction (Requirement 4, §5)

  /// With four live `UserFile` objects over two files, a commit that touches them all is followed by exactly the
  /// five statements of §5.
  @Test func manyObjectsInOneCommitAreOneFetchInOneTransaction() async throws {
    let db = try await ObsSupport.open()
    let rows = try await LrSupport.insertUserFiles(4, files: 2, on: db)
    let lives = try await db.live(UserFile.self, ids: rows.userFiles.map(\.id))
    #expect(lives.count == 4)

    let update = #"UPDATE "user_file" SET "size" = "size" + 100"#
    let recording = try await LiveSupport.recordingAllTasks(on: db) {
      try await db.exec(raw: update)
    }
    #expect(recording == [update] + LrSupport.userFilePass(userFiles: 4, files: 2))
    #expect(lives.map(\.size) == [101, 102, 103, 104])
    #expect(lives.map(\.file) == [rows.files[0], rows.files[1], rows.files[0], rows.files[1]])
    await db.close()
  }

  /// Two entity types changed by one transaction: one deferred transaction with one row statement per type.
  @Test func twoTypesInOneCommitShareOneTransaction() async throws {
    let db = try await ObsSupport.open()
    let rows = try await LrSupport.insertUserFiles(4, files: 2, on: db)
    let users = try await LrSupport.insertUsers(3, on: db)
    let liveFiles = try await db.live(UserFile.self, ids: rows.userFiles.map(\.id))
    let liveUsers = try await db.live(User.self, ids: users.map(\.id))
    let iterations = await LiveSupport.iterationCount(db)

    let recording = try await LiveSupport.recordingAllTasks(on: db) {
      try await db.write { db in
        for user in users {
          _ = try await db.update(User.self, id: user.id) { $0.name = .set("renamed") }
        }
        for row in rows.userFiles {
          _ = try await db.update(UserFile.self, id: row.id) { $0.count = .set(9) }
        }
      }
    }
    let passes = LrSupport.deferredTransactions(in: recording)
    #expect(passes.count == 1)
    let pass = passes.first ?? []
    // The types are fetched in the order in which they were first made live.
    #expect(
      pass
        == Array(LrSupport.userFilePass(userFiles: 4, files: 2).dropLast()) + [
          SpSupport.userSelect(4), "COMMIT TRANSACTION",
        ]
    )
    #expect(await LiveSupport.iterationCount(db) - iterations == 1)
    #expect(liveUsers.map(\.name) == ["renamed", "renamed", "renamed"])
    #expect(liveFiles.map(\.count) == [9, 9, 9, 9])
    await db.close()
  }

  // MARK: notifyChanges (§6.3 rule 10)

  @Test func notifyChangesTriggersARefresh() async throws {
    let db = try await ObsSupport.open()
    let users = try await LrSupport.insertUsers(2, on: db)
    let rows = try await LrSupport.insertUserFiles(1, files: 1, on: db)
    let lives = try await db.live(User.self, ids: users.map(\.id))
    let userFile = try #require(try await db.live(UserFile.self, id: rows.userFiles[0].id))

    // The batch names the table without rows, so every live user is fetched, and no other type.
    let recording = try await LiveSupport.recordingAllTasks(on: db) {
      db.notifyChanges(in: User.self)
    }
    #expect(recording == ["BEGIN DEFERRED TRANSACTION", SpSupport.userSelect(2), "COMMIT TRANSACTION"])
    #expect(lives.map(\.value) == users)

    // A relationship table of another type marks that type.
    let byRelationship = try await LiveSupport.recordingAllTasks(on: db) {
      db.notifyChanges(tables: ["attributes"])
    }
    #expect(byRelationship == LrSupport.userFilePass(userFiles: 1, files: 1))
    #expect(userFile.value == rows.userFiles[0])

    // A table nobody reads runs nothing.
    let unrelated = try await LrSupport.refreshCost(of: { db.notifyChanges(tables: ["audit_log"]) }, on: db)
    #expect(unrelated.statements == 0 && unrelated.iterations == 0)
    await db.close()
  }

  /// A change the update hook cannot report reaches the object through `notifyChanges`: a row written by a second
  /// connection to the same file.
  @Test func notifyChangesBringsARowAnotherConnectionWrote() async throws {
    let url = Support.temporaryURL()
    defer { Support.removeDirectory(of: url) }
    let db = try await LrSupport.openFile(url)
    let other = try await LrSupport.openFile(url)
    let users = try await LrSupport.insertUsers(1, on: db)
    let live = try #require(try await db.live(User.self, id: users[0].id))

    _ = try await other.update(User.self, id: users[0].id) { $0.name = .set("elsewhere") }
    await LiveSupport.idle(db)
    #expect(live.name == "u0")

    await db.notifyChanges(in: User.self)
    await LiveSupport.idle(db)
    #expect(live.name == "elsewhere")
    await other.close()
    await db.close()
  }
}
