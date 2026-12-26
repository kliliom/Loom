import Foundation
@_spi(Testing) import LoomCore
import LoomTesting
import Testing

@testable import Loom

/// `08-live-objects.md` §11 `LiveRegistryTests`: the end of a pass (§6.3 rule 14). A registration that arrives
/// while a pass is ending is served by that pass or starts a new one; nothing stays dirty without a pass.
extension LiveRegistryTests {
  /// In each of 400 rounds a commit starts a pass and `live(row)` seeds another key while that pass runs or ends:
  /// the seed call follows the commit after a varying number of yields. In every other round the order is turned
  /// round, so that the commit's mark is what arrives while the seed's pass ends. After `LiveRegistry.idle()` every
  /// seed is verified and holds the stored row without a further batch, and nothing is dirty while no pass runs.
  ///
  /// Measured: about 170 of the 400 rounds are served by one pass and the others by two. With a pass that suspends
  /// once between its last test and the clearing of its task, 105 to 117 of the 400 rounds left a seed stale and
  /// unverified with no pass running (three runs).
  @Test func registrationWhileAPassIsEndingIsNeverStranded() async throws {
    let rounds = 400
    let db = try await ObsSupport.open()
    let users = try await LrSupport.insertUsers(rounds + 1, on: db)
    let anchor = try #require(try await db.live(User.self, id: users[0].id))

    var samePass = 0
    var newPass = 0
    for round in 1...rounds {
      var stale = users[round]
      stale.name = "stale"
      let result = try await LrSupport.commitThenSeed(
        anchor: users[0].id,
        name: "a\(round)",
        seed: stale,
        seedFirst: round % 2 == 0,
        yields: (round / 2) % 12,
        on: db
      )
      let seed = result.seed

      // No further batch: only `idle` lies between the seed call and these assertions.
      #expect(seed.value == users[round], "round \(round)")
      #expect(!seed.isDeleted, "round \(round)")
      #expect(anchor.name == "a\(round)", "round \(round)")
      #expect(result.isVerified == true, "round \(round)")
      #expect(!result.isDirty, "round \(round)")
      #expect(!result.hasStrandedWork, "round \(round)")
      #expect(!result.isRefreshing, "round \(round)")
      // One pass served the commit and the seed, or the seed started its own.
      #expect((1...2).contains(result.passes), "round \(round): \(result.passes) passes")
      if result.passes == 1 { samePass += 1 } else { newPass += 1 }
    }
    #expect(samePass + newPass == rounds)
    await db.close()
  }

  /// The same with seeds of a type refreshed at table level and with the collection form, which registers several
  /// ids in the step that may find the pass ending.
  @Test func collectionRegistrationWhileAPassIsEndingIsNeverStranded() async throws {
    let rounds = 100
    let db = try await ObsSupport.open()
    let users = try await LrSupport.insertUsers(1, on: db)
    let rows = try await LrSupport.insertUserFiles(rounds * 2, files: 2, on: db)
    let anchor = try #require(try await db.live(User.self, id: users[0].id))

    for round in 0..<rounds {
      let stored = Array(rows.userFiles[(round * 2)..<(round * 2 + 2)])
      let seeds = stored.map { row -> UserFile in
        var seed = row
        seed.size = -1
        seed.file = nil
        return seed
      }
      let result = try await LrSupport.commitThenSeed(
        anchor: users[0].id,
        name: "a\(round)",
        seeds: seeds,
        yields: round % 12,
        on: db
      )
      #expect(result.seeds.map(\.value) == stored, "round \(round)")
      #expect(anchor.name == "a\(round)", "round \(round)")
      #expect(result.allVerified, "round \(round)")
      #expect(!result.hasStrandedWork && !result.isRefreshing, "round \(round)")
    }
    await db.close()
  }

  /// A pass is held before its `MainActor` hop while a seed registers: the seed finds a pass running and starts
  /// none, and that same pass verifies it in a further iteration.
  @Test func seedRegisteredDuringAPassIsVerifiedByAFurtherIteration() async throws {
    let db = try await ObsSupport.open()
    let users = try await LrSupport.insertUsers(2, on: db)
    let anchor = try #require(try await db.live(User.self, id: users[0].id))
    let passes = await LiveSupport.passCount(db)
    let iterations = await LiveSupport.iterationCount(db)

    let gate = ObservationTestGate.install(.liveApply, on: db)
    _ = try await db.update(User.self, id: users[0].id) { $0.name = .set("ada") }
    await gate.arrived()
    // The pass has fetched and holds the snapshot; nothing is applied yet.
    #expect(anchor.name == "u0")
    #expect(await LiveSupport.passCount(db) - passes == 1)
    #expect(await LiveSupport.iterationCount(db) - iterations == 1)

    var stale = users[1]
    stale.name = "stale"
    let seed = try await db.live(stale)
    #expect(seed.name == "stale")
    #expect(await LrSupport.isVerified(User.self, id: stale.id, on: db) == false)
    #expect(await LrSupport.isDirty(User.self, id: stale.id, on: db))
    // The registration started no pass of its own.
    #expect(await LiveSupport.passCount(db) - passes == 1)
    #expect(await LiveSupport.iterationCount(db) - iterations == 1)

    let recording = try await LiveSupport.recordingAllTasks(on: db) {
      gate.open()
    }
    #expect(anchor.name == "ada")
    #expect(seed.name == "u1")
    #expect(await LrSupport.isVerified(User.self, id: stale.id, on: db) == true)
    // The same pass, one more iteration, which fetched the seed's id alone.
    #expect(await LiveSupport.passCount(db) - passes == 1)
    #expect(await LiveSupport.iterationCount(db) - iterations == 2)
    #expect(recording == ["BEGIN DEFERRED TRANSACTION", SpSupport.userSelect(1), "COMMIT TRANSACTION"])
    #expect(await LrSupport.hasStrandedWork(db) == false)
    #expect(await LrSupport.isRefreshing(db) == false)
    await db.close()
  }

  /// A commit that arrives while an iteration is held is served by the next iteration of the same pass, and
  /// intermediate states may be skipped (§6.3 rule 14).
  @Test func marksDuringAnIterationAreServedByTheSamePass() async throws {
    let db = try await ObsSupport.open()
    let users = try await LrSupport.insertUsers(1, on: db)
    let live = try #require(try await db.live(User.self, id: users[0].id))
    let passes = await LiveSupport.passCount(db)
    let iterations = await LiveSupport.iterationCount(db)

    let gate = ObservationTestGate.install(.liveApply, on: db)
    _ = try await db.update(User.self, id: users[0].id) { $0.name = .set("first") }
    await gate.arrived()
    _ = try await db.update(User.self, id: users[0].id) { $0.name = .set("second") }
    _ = try await db.update(User.self, id: users[0].id) { $0.name = .set("third") }
    #expect(live.name == "u0")
    gate.open()
    await LiveSupport.idle(db)
    #expect(live.name == "third")
    #expect(await LiveSupport.passCount(db) - passes == 1)
    #expect(await LiveSupport.iterationCount(db) - iterations == 2)
    #expect(await LrSupport.hasStrandedWork(db) == false)
    await db.close()
  }
}

/// What one round of the pass-end cases found, read in one step on `DatabaseActor` after `idle`.
struct LrRound: Sendable {
  var seeds: [UserFile.Live] = []
  var allVerified = false
  var hasStrandedWork: Bool
  var isRefreshing: Bool
  var passes: Int
}

struct LrUserRound: Sendable {
  var seed: User.Live
  var isVerified: Bool?
  var isDirty: Bool
  var hasStrandedWork: Bool
  var isRefreshing: Bool
  var passes: Int
}

extension LrSupport {
  /// One round: a commit that starts a pass for the anchor, `yields` yields, a seed for another key, `idle`.
  static func commitThenSeed(
    anchor: User.ID,
    name: String,
    seed: User,
    seedFirst: Bool,
    yields: Int,
    on db: Database
  ) async throws -> LrUserRound {
    let registry = try #require(db.service(LiveRegistry.self))
    let passes = registry.passCount
    let live: User.Live
    if seedFirst {
      async let pending = db.live(seed)
      for _ in 0..<yields {
        await Task.yield()
      }
      _ = try await db.update(User.self, id: anchor) { $0.name = .set(name) }
      live = try await pending
    } else {
      _ = try await db.update(User.self, id: anchor) { $0.name = .set(name) }
      for _ in 0..<yields {
        await Task.yield()
      }
      live = try await db.live(seed)
    }
    await registry.idle()
    return LrUserRound(
      seed: live,
      isVerified: isVerified(User.self, id: seed.id, on: db),
      isDirty: isDirty(User.self, id: seed.id, on: db),
      hasStrandedWork: registry.hasStrandedWork,
      isRefreshing: registry.isRefreshing,
      passes: registry.passCount - passes
    )
  }

  /// The same with the collection form and `UserFile` seeds.
  static func commitThenSeed(
    anchor: User.ID,
    name: String,
    seeds: [UserFile],
    yields: Int,
    on db: Database
  ) async throws -> LrRound {
    let registry = try #require(db.service(LiveRegistry.self))
    let passes = registry.passCount
    _ = try await db.update(User.self, id: anchor) { $0.name = .set(name) }
    for _ in 0..<yields {
      await Task.yield()
    }
    let lives = try await db.live(seeds)
    await registry.idle()
    return LrRound(
      seeds: lives,
      allVerified: seeds.allSatisfy { isVerified(UserFile.self, id: $0.id, on: db) == true },
      hasStrandedWork: registry.hasStrandedWork,
      isRefreshing: registry.isRefreshing,
      passes: registry.passCount - passes
    )
  }
}
