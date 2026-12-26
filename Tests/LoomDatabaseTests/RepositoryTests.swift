import Foundation
@_spi(Testing) import LoomCore
import LoomTesting
import Testing

@testable import Loom

/// `06-repositories.md` §11, `RepositoryTests`: the capability extensions on the migrated running
/// example, in memory. The suite is nonisolated: a repository is usable from any actor (`06` §2
/// Requirement 6).
@Suite struct RepositoryTests {
  // MARK: UserFileRepository

  @Test func fetchAllLoadsRelationships() async throws {
    let db = try await RpSupport.open()
    let rows = try await RpSupport.seed(db)
    let repository = RpUserFileRepository(database: db)

    let all = try await repository.fetchAll().sorted { $0.size < $1.size }
    #expect(all == rows.userFiles.sorted { $0.size < $1.size })
    #expect(all.map(\.size) == [5, 10, 30])
    #expect(all.map(\.file) == [rows.files[1], rows.files[0], rows.files[0]])
    #expect(all.map { $0.attributes.map(\.key).sorted() } == [[], ["color", "tag"], []])
    // `fetchAll()` is `all().fetch()`.
    #expect(try await repository.all().fetch().sorted { $0.size < $1.size } == all)
    #expect(try await repository.large(minSize: 10).map(\.size) == [30, 10])
    await db.close()
  }

  @Test func findRequireAndExists() async throws {
    let db = try await RpSupport.open()
    let rows = try await RpSupport.seed(db)
    let repository = RpUserFileRepository(database: db)
    let known = rows.userFiles[0]
    let unknown = UserFile.ID()

    let found = try #require(try await repository.find(known.id))
    #expect(found == known)
    #expect(found.file == rows.files[0])
    #expect(found.attributes.count == 2)
    #expect(try await repository.find(unknown) == nil)

    #expect(try await repository.require(known.id) == known)
    await #expect(throws: LoomORMError.notFound(entity: "user_file", id: "\(unknown)")) {
      _ = try await repository.require(unknown)
    }

    #expect(try await repository.exists(known.id))
    #expect(try await repository.exists(unknown) == false)

    #expect(try await repository.find(ids: [rows.userFiles[2].id, unknown, known.id]) == [rows.userFiles[2], known])
    await db.close()
  }

  @Test func insertRoundTrips() async throws {
    let db = try await RpSupport.open()
    let rows = try await RpSupport.seed(db)
    let repository = RpUserFileRepository(database: db)
    let (ada, file) = (rows.ada, rows.files[1])

    // A draft.
    let fromDraft = try await repository.insert(UserFile.Draft(userID: ada.id, fileID: file.id, size: 7, count: 8))
    #expect((fromDraft.size, fromDraft.count) == (7, 8))
    #expect(try await db.find(UserFile.self, id: fromDraft.id)?.size == 7)

    // A full row keeps its key.
    let key = UserFile.ID()
    let row = UserFile(id: key, userID: ada.id, fileID: file.id, size: 2, count: 3, file: nil, attributes: [])
    #expect(try await repository.insert(row).id == key)
    #expect(try await repository.find(key)?.total == 6)
    await #expect(throws: LoomORMError.uniqueViolation(table: "user_file", columns: ["id"])) {
      _ = try await repository.insert(row)
    }

    // Many drafts.
    let many = try await repository.insert(contentsOf: [
      UserFile.Draft(userID: ada.id, fileID: file.id, size: 100, count: 1),
      UserFile.Draft(userID: ada.id, fileID: file.id, size: 200, count: 1),
    ])
    #expect(many.map(\.size) == [100, 200])
    #expect(try await repository.find(ids: many.map(\.id)).map(\.size) == [100, 200])

    // insertIfAbsent: `nil` for a taken key, the row otherwise.
    let taken = UserFile.Draft(id: key, userID: ada.id, fileID: file.id, size: 99, count: 99)
    #expect(try await repository.insertIfAbsent(taken) == nil)
    #expect(try await repository.find(key)?.size == 2)
    let absent = try #require(
      try await repository.insertIfAbsent(UserFile.Draft(userID: ada.id, fileID: file.id, size: 1, count: 1))
    )
    #expect(try await repository.exists(absent.id))

    #expect(try await repository.count() == 3 + 5)
    await db.close()
  }

  @Test func updateRoundTrips() async throws {
    let db = try await RpSupport.open()
    let rows = try await RpSupport.seed(db)
    let repository = RpUserFileRepository(database: db)
    let id = rows.userFiles[1].id

    // The full row.
    var changed = rows.userFiles[1]
    changed.size = 31
    changed.fileID = rows.files[1].id
    let updated = try await repository.update(changed)
    #expect((updated.size, updated.count, updated.fileID) == (31, 2, rows.files[1].id))
    #expect(try await db.find(UserFile.self, id: id)?.size == 31)

    // A patch value.
    var patch = UserFile.Patch()
    patch.count = .set(9)
    let patched = try await repository.update(id, patch)
    #expect((patched.size, patched.count) == (31, 9))

    // A patch built in place.
    let built = try await repository.update(id) { $0.size = .set(32) }
    #expect((built.size, built.count) == (32, 9))
    let stored = try #require(try await db.find(UserFile.self, id: id))
    #expect((stored.size, stored.count, stored.fileID) == (32, 9, rows.files[1].id))

    // A missing row.
    let unknown = UserFile.ID()
    await #expect(throws: LoomORMError.notFound(entity: "user_file", id: "\(unknown)")) {
      _ = try await repository.update(unknown) { $0.size = .set(1) }
    }
    var missing = rows.userFiles[1]
    missing.id = unknown
    await #expect(throws: LoomORMError.notFound(entity: "user_file", id: "\(unknown)")) {
      _ = try await repository.update(missing)
    }
    #expect(try await repository.count() == 3)
    await db.close()
  }

  @Test func upsertAndSaveRoundTrips() async throws {
    let db = try await RpSupport.open()
    let rows = try await RpSupport.seed(db)
    let repository = RpUserFileRepository(database: db)

    // An existing key is updated.
    var existing = rows.userFiles[2]
    existing.size = 6
    #expect(try await repository.upsert(existing).size == 6)
    #expect(try await repository.find(existing.id)?.size == 6)
    #expect(try await repository.count() == 3)

    // A new key is inserted.
    let key = UserFile.ID()
    let fresh = UserFile(
      id: key,
      userID: rows.ada.id,
      fileID: rows.files[0].id,
      size: 1,
      count: 1,
      file: nil,
      attributes: []
    )
    #expect(try await repository.upsert(fresh).id == key)
    #expect(try await repository.count() == 4)

    // `save` is `upsert`: the same two cases.
    existing.size = 7
    #expect(try await repository.save(existing).size == 7)
    #expect(try await repository.find(existing.id)?.size == 7)
    let saved = UserFile(
      id: UserFile.ID(),
      userID: rows.ada.id,
      fileID: rows.files[0].id,
      size: 2,
      count: 2,
      file: nil,
      attributes: []
    )
    #expect(try await repository.save(saved).id == saved.id)
    #expect(try await repository.find(saved.id)?.total == 4)
    #expect(try await repository.count() == 5)
    await db.close()
  }

  @Test func deleteRoundTrips() async throws {
    let db = try await RpSupport.open()
    let rows = try await RpSupport.seed(db)
    let repository = RpUserFileRepository(database: db)
    let extra = try await repository.insert(contentsOf: [
      UserFile.Draft(userID: rows.ada.id, fileID: rows.files[0].id, size: 1, count: 1),
      UserFile.Draft(userID: rows.ada.id, fileID: rows.files[0].id, size: 2, count: 1),
    ])

    // By key.
    #expect(try await repository.delete(rows.userFiles[1].id))
    #expect(try await repository.delete(rows.userFiles[1].id) == false)
    #expect(try await repository.find(rows.userFiles[1].id) == nil)

    // By row.
    #expect(try await repository.delete(rows.userFiles[2]))
    #expect(try await repository.delete(rows.userFiles[2]) == false)
    #expect(try await repository.exists(rows.userFiles[2].id) == false)

    // By keys: the count of the rows that existed.
    #expect(try await repository.delete(ids: [extra[0].id, UserFile.ID(), extra[1].id, rows.userFiles[1].id]) == 2)
    #expect(try await repository.fetchAll() == [rows.userFiles[0]])

    // A row that is referenced is not deleted: the delegate's error comes through.
    await #expect(throws: LoomORMError.foreignKeyViolation(message: "FOREIGN KEY constraint failed")) {
      _ = try await repository.delete(rows.userFiles[0].id)
    }
    #expect(try await repository.count() == 1)
    await db.close()
  }

  /// `06` §5: `count()` is the short form of `fetchCount()`, one statement and no transaction.
  @Test func countIsOneStatement() async throws {
    let db = try await RpSupport.open()
    _ = try await RpSupport.seed(db)
    let repository = RpUserFileRepository(database: db)

    let (count, statements) = try await db.recordingExecutedSQL { try await repository.count() }
    #expect(statements == [#"SELECT COUNT(*) FROM "user_file""#])
    #expect(count == 3)
    #expect(try await repository.fetchAll().count == count)
    #expect(try await repository.all().fetchCount() == count)

    // Empty and after an insert.
    let users = RpUserRepository(database: db)
    _ = try await users.insert(User.Draft(name: "carol"))
    #expect(try await users.count() == 3)
    #expect(try await users.fetchAll().count == 3)
    let memberships = RpMembershipRepository(database: db)
    #expect(try await memberships.count() == 0)
    #expect(try await memberships.fetchAll().isEmpty)
    await db.close()
  }

  /// `06` §5: `deleteAll()` renders `DELETE FROM "user_file"`.
  @Test func deleteAllDeletesEveryRow() async throws {
    let db = try await RpSupport.open()
    _ = try await RpSupport.seed(db)
    let repository = RpUserFileRepository(database: db)

    // `attributes` references `user_file`: the delegate's error comes through and nothing is deleted.
    await #expect(throws: LoomORMError.foreignKeyViolation(message: "FOREIGN KEY constraint failed")) {
      _ = try await repository.deleteAll()
    }
    #expect(try await repository.count() == 3)

    #expect(try await RpAttributesRepository(database: db).deleteAll() == 2)
    let (deleted, statements) = try await db.recordingExecutedSQL { try await repository.deleteAll() }
    #expect(deleted == 3)
    #expect(RpSupport.work(statements) == [#"DELETE FROM "user_file""#])
    #expect(try await repository.count() == 0)
    #expect(try await repository.fetchAll().isEmpty)
    #expect(try await repository.deleteAll() == 0)
    // The other tables are untouched.
    #expect(try await RpUserRepository(database: db).count() == 2)
    await db.close()
  }

  // MARK: Views

  /// A view without a key: `fetchAll`, `count` and `observeAll`.
  @Test func keylessViewRepository() async throws {
    let db = try await RpSupport.open()
    let rows = try await RpSupport.seed(db)
    let events = RpCustomerEventRepository(database: db)

    #expect(try await events.fetchAll().compactMap(\.name).sorted() == ["color", "tag"])
    #expect(try await events.count() == 2)
    #expect(try await events.all().where { $0.name == "tag" }.fetch() == [CustomerEvent(name: "tag")])

    let observed = Collector(events.observeAll())
    #expect(try await observed.values(atLeast: 1).first?.compactMap(\.name).sorted() == ["color", "tag"])
    _ = try await RpAttributesRepository(database: db).insert(
      Attributes.Draft(userFileID: rows.userFiles[1].id, key: "owner", value: "ada")
    )
    #expect(try await observed.values(atLeast: 2).last?.compactMap(\.name).sorted() == ["color", "owner", "tag"])
    #expect(try await events.count() == 3)
    observed.cancel()
    try await observed.end()
    await db.close()
  }

  /// A view with a key: `find`, `require`, `exists`, `find(ids:)` and `observe(id)`.
  @Test func keyedViewRepository() async throws {
    let db = try await RpSupport.open()
    let rows = try await RpSupport.seed(db)
    let usages = RpFileUsageRepository(database: db)
    let (a, b) = (rows.files[0].id, rows.files[1].id)
    let unused = try await db.insert(File.Draft(path: "/unused"))

    #expect(try await usages.find(a) == FileUsage(id: a, totalSize: 70))
    #expect(try await usages.find(unused.id) == nil)
    #expect(try await usages.require(b) == FileUsage(id: b, totalSize: 15))
    await #expect(throws: LoomORMError.notFound(entity: "v_file_usage", id: "\(unused.id)")) {
      _ = try await usages.require(unused.id)
    }
    #expect(try await usages.exists(a))
    #expect(try await usages.exists(unused.id) == false)
    #expect(try await usages.find(ids: [b, unused.id, a]).map(\.totalSize) == [15, 70])
    #expect(try await usages.count() == 2)
    #expect(try await usages.fetchAll().map(\.totalSize).sorted() == [15, 70])

    // `observe(id)`: `nil` while the view has no row for the key, then the row.
    let observed = Collector(usages.observe(unused.id))
    #expect(try await observed.values(atLeast: 1) == [nil])
    let files = RpUserFileRepository(database: db)
    let added = try await files.insert(UserFile.Draft(userID: rows.ada.id, fileID: unused.id, size: 3, count: 3))
    #expect(try await observed.values(atLeast: 2).last == FileUsage(id: unused.id, totalSize: 9))
    _ = try await files.delete(added.id)
    #expect(try await observed.values(atLeast: 3).last == .some(nil))
    observed.cancel()
    try await observed.end()
    await db.close()
  }

  /// A view with a key: `live(id)` and `live(ids:)`.
  @MainActor
  @Test func keyedViewRepositoryLiveObjects() async throws {
    let db = try await RpSupport.open()
    let rows = try await RpSupport.seed(db)
    let usages = RpFileUsageRepository(database: db)
    let (a, b) = (rows.files[0].id, rows.files[1].id)
    let unused = try await db.insert(File.Draft(path: "/unused"))

    let live = try #require(try await usages.live(a))
    #expect(live.id == a)
    #expect(live.totalSize == 70)
    #expect(try await usages.live(unused.id) == nil)
    // The identity map is the database's (`06` §6.3 rule 6).
    #expect(try await usages.live(a) === live)
    #expect(try await RpFileUsageRepository(database: db).live(a) === live)
    #expect(try await db.live(FileUsage.self, id: a) === live)
    let many = try await usages.live(ids: [b, unused.id, a])
    #expect(many.map(\.id) == [b, a])
    #expect(many.last === live)

    // A commit to the view's table refreshes the object.
    _ = try await RpUserFileRepository(database: db).update(rows.userFiles[0].id) { $0.size = .set(20) }
    await LiveSupport.idle(db)
    #expect(live.totalSize == 80)
    #expect(!live.isDeleted)

    // The view loses the row when its last `user_file` goes.
    let other = many[0]
    _ = try await db.delete(UserFile.self, id: rows.userFiles[2].id)
    await LiveSupport.idle(db)
    #expect(other.isDeleted)
    #expect(other.totalSize == 15)
    await db.close()
  }

  // MARK: Composite key

  @Test func compositeKeyRepository() async throws {
    let db = try await RpSupport.open()
    let rows = try await RpSupport.seed(db)
    let seeded = try await RpSupport.seedMemberships(db, user: rows.ada)
    let memberships = RpMembershipRepository(database: db)
    let keys = seeded.map(\.id)
    let unknown = Membership.ID(userID: rows.bob.id, groupID: seeded[0].groupID)

    #expect(try await memberships.find(keys[1]) == seeded[1])
    #expect(try await memberships.find(unknown) == nil)
    #expect(try await memberships.exists(keys[2]))

    // `find(ids:)`: input order, missing keys skipped; what `Database` returns for the same keys.
    let mixed = [keys[2], unknown, keys[0]]
    #expect(try await memberships.find(ids: mixed) == [seeded[2], seeded[0]])
    #expect(try await memberships.find(ids: mixed) == db.find(Membership.self, ids: mixed))
    #expect(try await memberships.find(ids: keys) == seeded)
    #expect(try await memberships.find(ids: [Membership.ID]()).isEmpty)

    // A composite-key row written through the repository.
    let promoted = try await memberships.update(keys[1]) { $0.role = .set("owner") }
    #expect(promoted.role == "owner")
    #expect(try await memberships.find(keys[1])?.role == "owner")

    // `delete(ids:)`: the count of the rows that existed.
    #expect(try await memberships.delete(ids: [Membership.ID]()) == 0)
    #expect(try await memberships.delete(ids: mixed) == 2)
    #expect(try await memberships.fetchAll() == [promoted])
    #expect(try await memberships.delete(ids: keys) == 1)
    #expect(try await memberships.count() == 0)
    await db.close()
  }
}
