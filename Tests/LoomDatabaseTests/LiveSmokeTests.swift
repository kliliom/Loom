import Foundation
@_spi(Testing) import LoomCore
import LoomTesting
import Testing

@testable import Loom

@Repository(User.self)
final class SmokeUserRepository: WritableIdentifiedRepository {
  func named(_ name: String) async throws -> [User] {
    try await all().where { $0.name == name }.fetch()
  }
}

@Repository(User.self)
struct SmokeUserReader {}

/// One pass over `06-repositories.md` and `08-live-objects.md` on the running example. The suites
/// named in `06` §11 and `08` §11 cover each part in depth.
@Suite struct LiveSmokeTests {
  @Test func repositoryRoundTrip() async throws {
    let db = try await ObsSupport.open()
    let users = SmokeUserRepository(database: db)
    let ada = try await users.insert(User.Draft(name: "ada"))
    #expect(try await users.find(ada.id) == ada)
    #expect(try await users.count() == 1)
    #expect(try await users.named("ada") == [ada])
    let renamed = try await users.update(ada.id) { $0.name = .set("lovelace") }
    #expect(renamed.name == "lovelace")
    #expect(try await SmokeUserReader(database: db).fetchAll() == [renamed])
    #expect(try await users.delete(ada.id))
    #expect(try await users.deleteAll() == 0)
    await db.close()
  }

  @MainActor
  @Test func liveObjectFollowsCommits() async throws {
    let db = try await ObsSupport.open()
    let ada = try await db.insert(User.Draft(name: "ada"))
    let bob = try await db.insert(User.Draft(name: "bob"))

    let live = try #require(try await db.live(User.self, id: ada.id))
    #expect(live.name == "ada")
    #expect(try await db.live(User.self, id: ada.id) === live)
    #expect(try await SmokeUserRepository(database: db).live(ada.id) === live)

    _ = try await db.update(User.self, id: ada.id) { $0.name = .set("lovelace") }
    await db.service(LiveRegistry.self)?.idle()
    #expect(live.name == "lovelace")

    // Another row of a rowid-keyed table runs no refresh.
    let iterations = await db.service(LiveRegistry.self)?.iterationCount
    _ = try await db.update(User.self, id: bob.id) { $0.name = .set("bobby") }
    await db.service(LiveRegistry.self)?.idle()
    #expect(await db.service(LiveRegistry.self)?.iterationCount == iterations)

    // A seeded object is verified; a stale seed is corrected.
    var stale = bob
    stale.name = "stale"
    let seeded = try await db.live(stale)
    await db.service(LiveRegistry.self)?.idle()
    #expect(seeded.name == "bobby")
    #expect(try await db.live([ada, bob]).map(\.id) == [ada.id, bob.id])

    _ = try await db.delete(User.self, id: ada.id)
    await db.service(LiveRegistry.self)?.idle()
    #expect(live.isDeleted)
    #expect(live.name == "lovelace")

    // Created inside a transaction that rolls back: read again afterwards.
    struct Failure: Error {}
    let box = Box()
    await #expect(throws: Failure.self) {
      try await db.write { db in
        let carol = try await db.insert(User.Draft(name: "carol"))
        await box.set(try await db.live(User.self, id: carol.id))
        throw Failure()
      }
    }
    await db.service(LiveRegistry.self)?.idle()
    #expect(box.object?.isDeleted == true)

    await db.close()
    await #expect(throws: LoomError.self) { _ = try await db.live(User.self, id: bob.id) }
    #expect(await db.service(LiveRegistry.self) == nil)
    #expect(seeded.name == "bobby")
  }
}

@MainActor
private final class Box {
  var object: User.Live?
  func set(_ object: User.Live?) { self.object = object }
}
