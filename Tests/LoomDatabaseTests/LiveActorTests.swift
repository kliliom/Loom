import Foundation
@_spi(Testing) import LoomCore
import LoomTesting
import Testing

@testable import Loom

/// An actor that is neither `MainActor` nor `DatabaseActor`.
actor LtReader {
  /// Off the main actor a live object is read through `value` (§6.7 rule 26). The dynamic member form,
  /// `await live.size`, is the compile-fail fixture of this suite.
  func size(of live: UserFile.Live) async -> Int {
    await live.value.size
  }

  func snapshot(of live: UserFile.Live) async -> (value: UserFile, isDeleted: Bool) {
    await (live.value, live.isDeleted)
  }

  /// `id` and `database` are `nonisolated`: no `await`.
  func key(of live: UserFile.Live) -> (UserFile.ID, Database) {
    (live.id, live.database)
  }

  func create(_ id: UserFile.ID, on db: Database) async throws -> UserFile.Live? {
    try await db.live(UserFile.self, id: id)
  }
}

/// `live(…)` called from `DatabaseActor`.
@DatabaseActor
func ltLiveOnDatabaseActor(_ db: Database, _ form: LtForm, _ row: User) async throws -> User.Live? {
  switch form {
  case .id: try await db.live(User.self, id: row.id)
  case .ids: try await db.live(User.self, ids: [row.id]).first
  case .row: try await db.live(row)
  case .rows: try await db.live([row]).first
  }
}

/// `08-live-objects.md` §11, `LiveActorTests` (§6.7): the runtime half. `await live.size` on another actor is
/// a compile-fail fixture.
@MainActor
@Suite struct LiveActorTests {
  // MARK: Creation

  @Test(arguments: LtForm.allCases)
  func creationFromDatabaseActor(form: LtForm) async throws {
    let db = try await ObsSupport.open()
    let ada = try await db.insert(User.Draft(name: "ada"))
    let live = try #require(try await ltLiveOnDatabaseActor(db, form, ada))
    await LiveSupport.idle(db)
    #expect(live.value == ada)
    #expect(live.id == ada.id)
    #expect(live.database === db)
    #expect(try await ltLiveOnDatabaseActor(db, .id, ada) === live)
    await db.close()
  }

  @Test(arguments: LtForm.allCases)
  func creationFromADetachedTask(form: LtForm) async throws {
    let db = try await ObsSupport.open()
    let ada = try await db.insert(User.Draft(name: "ada"))
    let live = try #require(try await Task.detached { try await ltLive(db, form, ada) }.value)
    await LiveSupport.idle(db)
    #expect(live.value == ada)
    // The object follows commits whatever created it.
    _ = try await Task.detached { try await db.update(User.self, id: ada.id) { $0.name = .set("lovelace") } }.value
    await LiveSupport.idle(db)
    #expect(live.name == "lovelace")
    await db.close()
  }

  @Test(arguments: LtForm.allCases)
  func creationFromMainActor(form: LtForm) async throws {
    MainActor.assertIsolated()
    let db = try await ObsSupport.open()
    let ada = try await db.insert(User.Draft(name: "ada"))
    let live = try #require(try await ltLive(db, form, ada))
    await LiveSupport.idle(db)
    #expect(live.value == ada)
    #expect(try await db.live(User.self, id: ada.id) === live)
    await db.close()
  }

  /// Inside `write {}` the creating fetch joins the transaction and sees the uncommitted row.
  @Test func creationInsideWriteSeesTheUncommittedRow() async throws {
    let db = try await ObsSupport.open()
    let ada = try await db.insert(User.Draft(name: "ada"))
    let (created, changed) = try await db.write { db in
      let carol = try await db.insert(User.Draft(name: "carol"))
      _ = try await db.update(User.self, id: ada.id) { $0.name = .set("lovelace") }
      let created = try #require(try await db.live(User.self, id: carol.id))
      let changed = try #require(try await db.live(User.self, id: ada.id))
      #expect(await created.value == carol)
      #expect(await changed.value.name == "lovelace")
      #expect(try await db.live(User.self, ids: [ada.id, carol.id]).map(\.id) == [ada.id, carol.id])
      return (created, changed)
    }
    await LiveSupport.idle(db)
    #expect(created.name == "carol")
    #expect(changed.name == "lovelace")
    #expect(!created.isDeleted)
    await db.close()
  }

  /// A row no transaction has committed is not there for a caller outside it.
  @Test func creationOutsideDoesNotSeeTheUncommittedRow() async throws {
    let db = try await ObsSupport.open()
    let ada = try await db.insert(User.Draft(name: "ada"))
    let live = try #require(try await db.live(User.self, id: ada.id))
    await #expect(throws: LtFailure.self) {
      try await db.write { db in
        _ = try await db.update(User.self, id: ada.id) { $0.name = .set("never") }
        throw LtFailure()
      }
    }
    await LiveSupport.idle(db)
    #expect(live.name == "ada")
    await db.close()
  }

  // MARK: Identity

  /// Identity holds across concurrent creation of the same key, from several actors and through every form.
  @Test func identityAcrossConcurrentCreation() async throws {
    let db = try await ObsSupport.open()
    for round in 0..<20 {
      let row = try await db.insert(User.Draft(name: "user \(round)"))
      let objects = try await withThrowingTaskGroup(of: User.Live?.self) { group in
        for index in 0..<16 {
          let form = LtForm.allCases[index % 4]
          switch index % 3 {
          case 0: group.addTask { try await ltLive(db, form, row) }
          case 1: group.addTask { try await ltLiveOnDatabaseActor(db, form, row) }
          default: group.addTask { try await Task.detached { try await ltLive(db, form, row) }.value }
          }
        }
        var objects: [User.Live] = []
        for try await object in group {
          objects.append(try #require(object))
        }
        return objects
      }
      #expect(objects.count == 16)
      let first = try #require(objects.first)
      #expect(objects.allSatisfy { $0 === first }, "round \(round)")
      await LiveSupport.idle(db)
      #expect(first.value == row)
      #expect(try await db.live(User.self, id: row.id) === first)
    }
    await db.close()
  }

  /// The same while a commit changes the row: every caller gets the one instance, and it ends on the stored row.
  @Test func identityAcrossConcurrentCreationAndCommits() async throws {
    let db = try await ObsSupport.open()
    for round in 0..<20 {
      let row = try await db.insert(User.Draft(name: "user \(round)"))
      let writer = Task.detached {
        try await db.update(User.self, id: row.id) { $0.name = .set("changed \(round)") }
      }
      let objects = try await withThrowingTaskGroup(of: User.Live?.self) { group in
        for index in 0..<8 {
          let form = LtForm.allCases[index % 4]
          group.addTask { try await Task.detached { try await ltLive(db, form, row) }.value }
        }
        var objects: [User.Live] = []
        for try await object in group {
          objects.append(try #require(object))
        }
        return objects
      }
      let stored = try await writer.value
      let first = try #require(objects.first)
      #expect(objects.allSatisfy { $0 === first }, "round \(round)")
      await LiveSupport.idle(db)
      #expect(first.value == stored, "round \(round)")
    }
    await db.close()
  }

  // MARK: Reads on another actor

  /// On another actor `await live.value.size` compiles and reads the current snapshot; `id` and `database`
  /// need no `await`.
  @Test func readsFromAnotherActorGoThroughValue() async throws {
    let db = try await ObsSupport.open()
    let user = try await db.insert(User.Draft(name: "ada"))
    let file = try await db.insert(File.Draft(path: "/a"))
    let stored = try await db.insert(UserFile.Draft(userID: user.id, fileID: file.id, size: 3, count: 2))
    let reader = LtReader()
    let live = try #require(try await reader.create(stored.id, on: db))
    #expect(await reader.size(of: live) == 3)
    let (id, database) = await reader.key(of: live)
    #expect(id == stored.id)
    #expect(database === db)

    _ = try await db.update(UserFile.self, id: stored.id) { $0.size = .set(5) }
    await LiveSupport.idle(db)
    #expect(await reader.size(of: live) == 5)
    #expect(live.size == 5)
    #expect(live.total == 10)

    // The value is a `Sendable` copy: it crosses actors, and the reference does too.
    let copy = await reader.snapshot(of: live)
    #expect(copy.value == live.value)
    #expect(!copy.isDeleted)
    let sendable: any Sendable = live
    _ = sendable

    #expect(try await db.delete(UserFile.self, id: stored.id))
    await LiveSupport.idle(db)
    #expect(await reader.snapshot(of: live).isDeleted)
    #expect(await reader.size(of: live) == 5)
    await db.close()
  }
}
