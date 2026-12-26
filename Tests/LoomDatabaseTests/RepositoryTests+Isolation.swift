import Foundation
@_spi(Testing) import LoomCore
import LoomTesting
import Testing

@testable import Loom

// `06-repositories.md` §11: the parts of `RepositoryTests` whose point is that they compile under
// Swift 6 mode from a given isolation, and then do what the `Database` methods do.

// MARK: Collections of keys (`06` §6.6 rule 14)

/// What `find(ids:)` returns for an `Array`, an `ArraySlice` and a `Set`, called from no actor.
private nonisolated func rpFindNonisolated(
  _ repository: RpUserFileRepository,
  array: [UserFile.ID],
  slice: ArraySlice<UserFile.ID>,
  set: Set<UserFile.ID>
) async throws -> [[UserFile]] {
  [
    try await repository.find(ids: array),
    try await repository.find(ids: slice),
    try await repository.find(ids: set),
  ]
}

/// The same from the main actor.
@MainActor
private func rpFindOnMainActor(
  _ repository: RpUserFileRepository,
  array: [UserFile.ID],
  slice: ArraySlice<UserFile.ID>,
  set: Set<UserFile.ID>
) async throws -> [[UserFile]] {
  MainActor.assertIsolated()
  return [
    try await repository.find(ids: array),
    try await repository.find(ids: slice),
    try await repository.find(ids: set),
  ]
}

/// What `Database.find(_:ids:)` returns for the same three collections.
@DatabaseActor
private func rpFindOnDatabase(
  _ db: Database,
  array: [UserFile.ID],
  slice: ArraySlice<UserFile.ID>,
  set: Set<UserFile.ID>
) async throws -> [[UserFile]] {
  [
    try await db.find(UserFile.self, ids: array),
    try await db.find(UserFile.self, ids: slice),
    try await db.find(UserFile.self, ids: set),
  ]
}

/// What `delete(ids:)` returns for an `Array`, an `ArraySlice` and a `Set`, called from no actor.
private nonisolated func rpDeleteNonisolated(
  _ repository: RpUserFileRepository,
  array: [UserFile.ID],
  slice: ArraySlice<UserFile.ID>,
  set: Set<UserFile.ID>
) async throws -> [Int] {
  [
    try await repository.delete(ids: array),
    try await repository.delete(ids: slice),
    try await repository.delete(ids: set),
  ]
}

/// The same from the main actor.
@MainActor
private func rpDeleteOnMainActor(
  _ repository: RpUserFileRepository,
  array: [UserFile.ID],
  slice: ArraySlice<UserFile.ID>,
  set: Set<UserFile.ID>
) async throws -> [Int] {
  MainActor.assertIsolated()
  return [
    try await repository.delete(ids: array),
    try await repository.delete(ids: slice),
    try await repository.delete(ids: set),
  ]
}

// MARK: Named protocols as types (`06` §3.6)

/// Depends on the capability, not on the repository type.
private func rpInsertUpdateFind(
  _ repository: some WritableIdentifiedRepository<UserFile>,
  _ draft: UserFile.Draft
) async throws -> (inserted: UserFile, updated: UserFile, found: UserFile?) {
  let inserted = try await repository.insert(draft)
  let updated = try await repository.update(inserted.id) { $0.size = .set(inserted.size * 2) }
  return (inserted, updated, try await repository.find(inserted.id))
}

/// Holds a repository as an existential.
private struct RpUserDirectory: Sendable {
  let users: any IdentifiedRepository<User>

  func name(of id: User.ID) async throws -> String? {
    try await users.find(id)?.name
  }
}

private func rpObserveAll<R: ObservableRepository<UserFile>>(_ repository: R) -> ValueObservation<[UserFile]> {
  repository.observeAll()
}

// MARK: The closure-form `update` (`06` §2 Requirement 6)

/// Main-actor state read inside the closure.
@MainActor
private final class RpSizeModel {
  var size = 7
  var builds = 0
  let repository: RpUserFileRepository

  init(repository: RpUserFileRepository) {
    self.repository = repository
  }

  func apply(to id: UserFile.ID) async throws -> UserFile {
    try await repository.update(id) {
      MainActor.assertIsolated()
      self.builds += 1
      $0.size = .set(self.size)
    }
  }
}

/// Not `Sendable`.
private final class RpCounterBox {
  var value = 3
}

/// A non-`Sendable` local captured by the closure, from no actor.
private nonisolated func rpUpdateCount(
  _ repository: some WritableIdentifiedRepository<UserFile>,
  _ id: UserFile.ID
) async throws -> (row: UserFile, builds: Int) {
  let box = RpCounterBox()
  box.value = 41
  let row = try await repository.update(id) {
    $0.count = .set(box.value)
    box.value += 1
  }
  return (row, box.value - 41)
}

extension RepositoryTests {
  @Test func findWithArraySliceAndSet() async throws {
    let db = try await RpSupport.open()
    let rows = try await RpSupport.seed(db)
    let repository = RpUserFileRepository(database: db)
    let ids = rows.userFiles.map(\.id)
    // An unknown key in each; the slice leaves the first element out.
    let array = [ids[2], UserFile.ID(), ids[0]]
    let slice = (ids + [UserFile.ID()])[1...]
    let set = Set(ids + [UserFile.ID()])

    let expected = try await rpFindOnDatabase(db, array: array, slice: slice, set: set)
    #expect(expected[0] == [rows.userFiles[2], rows.userFiles[0]])
    #expect(expected[1] == [rows.userFiles[1], rows.userFiles[2]])
    #expect(expected[2].count == 3)

    #expect(try await rpFindNonisolated(repository, array: array, slice: slice, set: set) == expected)
    #expect(try await rpFindOnMainActor(repository, array: array, slice: slice, set: set) == expected)
    await db.close()
  }

  @Test func deleteWithArraySliceAndSet() async throws {
    let db = try await RpSupport.open()
    let rows = try await RpSupport.seed(db)
    let repository = RpUserFileRepository(database: db)

    for onMainActor in [false, true] {
      let inserted = try await repository.insert(
        contentsOf: (1...7).map { UserFile.Draft(userID: rows.ada.id, fileID: rows.files[0].id, size: $0, count: 1) }
      )
      let ids = inserted.map(\.id)
      // Disjoint, an unknown key in each: two, three and two rows.
      let array = [ids[0], UserFile.ID(), ids[1]]
      let slice = (ids[1...4] + [UserFile.ID()])[1...]
      let set = Set([ids[5], ids[6], UserFile.ID()])

      // What the `Database` methods return for the same keys, in a transaction that is rolled back.
      let expected = try await RpSupport.rolledBack(on: db) { db in
        [
          try await db.delete(UserFile.self, ids: array),
          try await db.delete(UserFile.self, ids: slice),
          try await db.delete(UserFile.self, ids: set),
        ]
      }
      #expect(expected == [2, 3, 2])
      #expect(try await repository.count() == 3 + 7)

      let deleted =
        if onMainActor {
          try await rpDeleteOnMainActor(repository, array: array, slice: slice, set: set)
        } else {
          try await rpDeleteNonisolated(repository, array: array, slice: slice, set: set)
        }
      #expect(deleted == expected)
      #expect(try await repository.count() == 3)
    }
    #expect(try await repository.find(ids: rows.userFiles.map(\.id)) == rows.userFiles)
    await db.close()
  }

  @Test func namedProtocolsAsTypes() async throws {
    let db = try await RpSupport.open()
    let rows = try await RpSupport.seed(db)
    let repository = RpUserFileRepository(database: db)

    // `some WritableIdentifiedRepository<UserFile>`: insert, update and find.
    let draft = UserFile.Draft(userID: rows.ada.id, fileID: rows.files[1].id, size: 21, count: 1)
    let result = try await rpInsertUpdateFind(repository, draft)
    #expect(result.inserted.size == 21)
    #expect(result.updated.size == 42)
    // A write returns the row without its relationships (`04-writes.md` Requirement 13); `find` loads them.
    #expect(result.updated.file == nil)
    #expect(result.found?.size == 42)
    #expect(result.found?.file == rows.files[1])
    #expect(try await db.find(UserFile.self, id: result.inserted.id) == result.found)

    // `any IdentifiedRepository<User>`: find.
    let directory = RpUserDirectory(users: RpUserRepository(database: db))
    #expect(try await directory.name(of: rows.bob.id) == "bob")
    #expect(try await directory.name(of: 999) == nil)

    // Generic over `R: ObservableRepository<UserFile>`: observeAll.
    let observed = Collector(rpObserveAll(repository))
    #expect(try await observed.values(atLeast: 1).first?.count == 4)
    _ = try await repository.delete(result.inserted.id)
    #expect(try await observed.values(atLeast: 2).last?.count == 3)
    observed.cancel()
    try await observed.end()
    await db.close()
  }

  @MainActor
  @Test func closureUpdateReadsMainActorState() async throws {
    let db = try await RpSupport.open()
    let rows = try await RpSupport.seed(db)
    let model = RpSizeModel(repository: RpUserFileRepository(database: db))
    let id = rows.userFiles[0].id

    #expect(try await model.apply(to: id).size == 7)
    model.size = 8
    let updated = try await model.apply(to: id)
    #expect((updated.size, updated.count) == (8, 1))
    #expect(model.builds == 2)
    #expect(try await db.find(UserFile.self, id: id)?.size == 8)
    await db.close()
  }

  @Test func closureUpdateCapturesNonSendableLocal() async throws {
    let db = try await RpSupport.open()
    let rows = try await RpSupport.seed(db)
    let repository = RpUserFileRepository(database: db)
    let id = rows.userFiles[0].id

    let result = try await rpUpdateCount(repository, id)
    #expect((result.row.size, result.row.count) == (10, 41))
    // The closure ran once.
    #expect(result.builds == 1)
    #expect(try await db.find(UserFile.self, id: id)?.count == 41)
    await db.close()
  }
}
