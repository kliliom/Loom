import Foundation
@_spi(Testing) import LoomCore
import LoomTesting
import Testing

@testable import Loom

/// `08-live-objects.md` §11 `LiveRegistryTests`: a commit between the hops of a `live(…)` call (§6.1 rule 2),
/// `close()` between them (rule 5), and what `close()` and a `shutdown()` do to existing objects (§6.2 rule 9).
extension LiveRegistryTests {
  /// The four entry points, for the cases that hold for each of them.
  enum LrForm: String, CaseIterable, Sendable {
    case id, ids, row, rows

    @MainActor
    func live(_ user: User, on db: Database) async throws -> [User.Live] {
      switch self {
      case .id: try await [db.live(User.self, id: user.id)].compactMap { $0 }
      case .ids: try await db.live(User.self, ids: [user.id])
      case .row: [try await db.live(user)]
      case .rows: try await db.live([user])
      }
    }
  }

  // MARK: A commit between the creating fetch and `register`

  /// The call is held on `MainActor` after its fetch; a commit changes the row; `register` notices that the change
  /// count moved, and the pass it schedules leaves the object current.
  @Test(arguments: [LrForm.id, .ids])
  func commitBetweenFetchAndRegisterLeavesTheObjectCurrent(_ form: LrForm) async throws {
    let db = try await ObsSupport.open()
    let users = try await LrSupport.insertUsers(2, on: db)
    let anchor = try #require(try await db.live(User.self, id: users[1].id))
    let iterations = await LiveSupport.iterationCount(db)

    let gate = ObservationTestGate.install(.liveConstruction, on: db)
    let call = Task { @MainActor in try await form.live(users[0], on: db) }
    await gate.arrived()
    // The fetch has read "u0"; no object exists yet, so this commit marks nothing and starts no pass.
    _ = try await db.update(User.self, id: users[0].id) { $0.name = .set("overtaken") }
    await LiveSupport.idle(db)
    #expect(await LiveSupport.iterationCount(db) == iterations)
    #expect(await LrSupport.entryCount(User.self, on: db) == 1)

    gate.open()
    let live = try #require(try await call.value.first)
    await LiveSupport.idle(db)
    #expect(live.name == "overtaken")
    #expect(!live.isDeleted)
    #expect(await LiveSupport.iterationCount(db) - iterations == 1)
    // Fetched outside a transaction: verified from the start, and not dirty any more.
    #expect(await LrSupport.isVerified(User.self, id: users[0].id, on: db) == true)
    #expect(await LrSupport.isDirty(User.self, id: users[0].id, on: db) == false)
    #expect(await LrSupport.hasStrandedWork(db) == false)
    #expect(anchor.value == users[1])
    await db.close()
  }

  /// The same gap with a delete: the object is created from the fetched row and marked deleted by the pass.
  @Test func deleteBetweenFetchAndRegisterMarksTheObjectDeleted() async throws {
    let db = try await ObsSupport.open()
    let users = try await LrSupport.insertUsers(1, on: db)

    let gate = ObservationTestGate.install(.liveConstruction, on: db)
    let call = Task { @MainActor in try await db.live(User.self, id: users[0].id) }
    await gate.arrived()
    #expect(try await db.delete(User.self, id: users[0].id))
    gate.open()
    let live = try #require(try await call.value)
    await LiveSupport.idle(db)
    #expect(live.isDeleted)
    #expect(live.value == users[0])
    await db.close()
  }

  /// Without a commit in the gap nothing is dirty and no pass runs.
  @Test func noCommitBetweenFetchAndRegisterRunsNoPass() async throws {
    let db = try await ObsSupport.open()
    let users = try await LrSupport.insertUsers(1, on: db)
    let gate = ObservationTestGate.install(.liveConstruction, on: db)
    let call = Task { @MainActor in try await db.live(User.self, id: users[0].id) }
    await gate.arrived()
    gate.open()
    let live = try #require(try await call.value)
    await LiveSupport.idle(db)
    #expect(await LiveSupport.passCount(db) == 0)
    #expect(live.value == users[0])
    await db.close()
  }

  /// Two calls for one key, both past their fetch before either registers: the second gets the first's instance
  /// (§6.1 rule 2).
  @Test func concurrentCreationOfOneKeyYieldsOneInstance() async throws {
    let db = try await ObsSupport.open()
    let users = try await LrSupport.insertUsers(1, on: db)
    let gate = ObservationTestGate.install(.liveConstruction, on: db)
    let first = Task { @MainActor in try await db.live(User.self, id: users[0].id) }
    let second = Task { @MainActor in try await db.live(User.self, id: users[0].id) }
    await gate.arrived(2)
    #expect(await LrSupport.entryCount(User.self, on: db) == 0)
    gate.open()
    let a = try #require(try await first.value)
    let b = try #require(try await second.value)
    #expect(a === b)
    #expect(await LrSupport.entryCount(User.self, on: db) == 1)
    await db.close()
  }

  // MARK: `close()` between the hops of one call (§6.1 rule 5)

  /// The call is held on `MainActor` after its first hop, the database is closed, and the gate is opened: every form
  /// throws `.databaseClosed` and no service stays behind, whether the registry existed before the call or not.
  @Test(arguments: LrForm.allCases, [false, true])
  func closeBetweenTheHopsMakesTheCallThrow(_ form: LrForm, registryExisted: Bool) async throws {
    let db = try await ObsSupport.open()
    let users = try await LrSupport.insertUsers(2, on: db)
    var existing: User.Live?
    if registryExisted {
      existing = try await db.live(User.self, id: users[1].id)
      #expect(existing != nil)
    } else {
      #expect(await LrSupport.hasNoLiveServices(db))
    }

    let gate = ObservationTestGate.install(.liveConstruction, on: db)
    let call = Task { @MainActor in try await form.live(users[0], on: db) }
    await gate.arrived()
    // The first hop created or found the registry.
    #expect(await LrSupport.hasNoLiveServices(db) == false)
    await db.close()
    #expect(await LrSupport.hasNoLiveServices(db))
    gate.open()

    let result = await call.result
    switch result {
    case .success(let lives):
      Issue.record("live(…) returned \(lives.count) objects after close()")
    case .failure(let error):
      #expect(LrSupport.isDatabaseClosed(error), "\(error)")
    }
    // The registry the last hop created for its test was removed again, and so was its tracker.
    #expect(await LrSupport.hasNoLiveServices(db))
    #expect(existing?.value == (registryExisted ? users[1] : nil))
    #expect(existing?.isDeleted != true)
  }

  /// A call that found its key registered has nothing to enter; its last hop is made all the same and throws.
  @Test func closeBetweenTheHopsOfACallForARegisteredKey() async throws {
    let db = try await ObsSupport.open()
    let users = try await LrSupport.insertUsers(1, on: db)
    let live = try #require(try await db.live(User.self, id: users[0].id))

    let gate = ObservationTestGate.install(.liveConstruction, on: db)
    let call = Task { @MainActor in try await db.live(users[0]) }
    await gate.arrived()
    await db.close()
    gate.open()
    let result = await call.result
    #expect(LrSupport.isDatabaseClosed(result.failure), "\(result)")
    #expect(await LrSupport.hasNoLiveServices(db))
    #expect(live.value == users[0])
  }

  // MARK: `close()` and `shutdown()` (§6.2 rule 9)

  @Test func closeStopsRefreshesAndLaterCallsThrow() async throws {
    let db = try await ObsSupport.open()
    let users = try await LrSupport.insertUsers(3, on: db)
    let live = try #require(try await db.live(User.self, id: users[0].id))
    let deleted = try #require(try await db.live(User.self, id: users[1].id))
    #expect(try await db.delete(User.self, id: users[1].id))
    await LiveSupport.idle(db)
    #expect(deleted.isDeleted)

    // A pass that has read the new row and waits before its `MainActor` hop.
    let gate = ObservationTestGate.install(.liveApply, on: db)
    _ = try await db.update(User.self, id: users[0].id) { $0.name = .set("never applied") }
    await gate.arrived()
    #expect(await LrSupport.isRefreshing(db) == true)

    await db.close()
    #expect(await LrSupport.hasNoLiveServices(db))
    gate.open()
    await LrSupport.drain()
    // No hop was made: the objects are frozen at their last value.
    #expect(live.value == users[0])
    #expect(!live.isDeleted)
    #expect(deleted.isDeleted && deleted.value == users[1])

    for form in LrForm.allCases {
      // A registered key and a new one.
      for user in [users[0], users[2]] {
        let error = await LrSupport.error { _ = try await form.live(user, on: db) }
        #expect(LrSupport.isDatabaseClosed(error), "\(form) \(String(describing: error))")
        #expect(await LrSupport.hasNoLiveServices(db))
      }
    }
    #expect(live.value == users[0])
    #expect(live.database === db)
  }

  /// A database that was closed before anything was made live keeps no registry either.
  @Test func liveOnADatabaseClosedFromTheStartThrows() async throws {
    let db = try await ObsSupport.open()
    let users = try await LrSupport.insertUsers(1, on: db)
    await db.close()
    for form in LrForm.allCases {
      let error = await LrSupport.error { _ = try await form.live(users[0], on: db) }
      #expect(LrSupport.isDatabaseClosed(error), "\(form) \(String(describing: error))")
      #expect(await LrSupport.hasNoLiveServices(db))
    }
  }

  /// A pass that waits before its transaction when the database is closed ends without reading and without a hop.
  @Test func closeBeforeAnIterationsTransactionEndsThePass() async throws {
    let db = try await ObsSupport.open()
    let users = try await LrSupport.insertUsers(1, on: db)
    let live = try #require(try await db.live(User.self, id: users[0].id))
    let registry = try #require(await db.service(LiveRegistry.self))

    let gate = ObservationTestGate.install(.liveIteration, on: db)
    _ = try await db.update(User.self, id: users[0].id) { $0.name = .set("never read") }
    await gate.arrived()
    await db.close()
    #expect(await registry.isRefreshing == false)
    gate.open()
    await registry.idle()
    await LrSupport.drain()
    #expect(live.value == users[0])
    #expect(await registry.isActive == false)
  }

  /// LoomCore's failed-rollback path calls `close()` from inside the transaction scope whose `ROLLBACK` failed, with
  /// that transaction's changes buffered and a pass waiting at the gate. A `ROLLBACK` that fails cannot be produced
  /// in a test, so the same call is made from inside a `write {}` body that then throws (as
  /// `ObservationLifecycleTests` does for `07`).
  @Test func shutdownFromInsideATransactionScopeFreezesTheObjects() async throws {
    let db = try await ObsSupport.open()
    let users = try await LrSupport.insertUsers(3, on: db)
    let live = try #require(try await db.live(User.self, id: users[0].id))
    let deleted = try #require(try await db.live(User.self, id: users[1].id))
    #expect(try await db.delete(User.self, id: users[1].id))
    await LiveSupport.idle(db)
    let registry = try #require(await db.service(LiveRegistry.self))
    let inside = LrBox<User.Live>()

    await #expect(throws: LrFailure.self) {
      try await db.write { db in
        _ = try await db.update(User.self, id: users[0].id) { $0.name = .set("rolled back") }
        // An object created inside the scope: unverified, holding the uncommitted row.
        inside.set(try #require(try await db.live(User.self, id: users[2].id)))
        _ = try await db.update(User.self, id: users[2].id) { $0.name = .set("uncommitted") }
        // A pass that waits at the gate for this scope.
        db.notifyChanges(in: User.self)
        #expect(registry.isRefreshing)
        db.close()
        #expect(!registry.isRefreshing)
        throw LrFailure()
      }
    }
    await registry.idle()
    await LrSupport.drain()
    #expect(await LrSupport.hasNoLiveServices(db))
    #expect(await registry.isActive == false)
    // Frozen: the last value, the last `isDeleted`, and no change afterwards.
    #expect(live.value == users[0] && !live.isDeleted)
    #expect(deleted.value == users[1] && deleted.isDeleted)
    #expect(inside.value?.value == users[2])
    #expect(inside.value?.isDeleted == false)

    for form in LrForm.allCases {
      let error = await LrSupport.error { _ = try await form.live(users[0], on: db) }
      #expect(LrSupport.isDatabaseClosed(error), "\(form) \(String(describing: error))")
    }
    #expect(await LrSupport.hasNoLiveServices(db))
  }

  /// `shutdownService`, which is how LoomCore removes one service, delivers the same `shutdown()`: the objects of
  /// the removed registry freeze, and the database, which is still open, starts a new registry for the next call.
  @Test func shutdownOfTheServiceFreezesItsObjects() async throws {
    let db = try await ObsSupport.open()
    let users = try await LrSupport.insertUsers(1, on: db)
    let frozen = try #require(try await db.live(User.self, id: users[0].id))

    await db.shutdownService(LiveRegistry.self)
    _ = try await db.update(User.self, id: users[0].id) { $0.name = .set("later") }
    await LiveSupport.idle(db)
    await LrSupport.drain()
    #expect(frozen.value == users[0])
    #expect(!frozen.isDeleted)

    let fresh = try #require(try await db.live(User.self, id: users[0].id))
    #expect(fresh !== frozen)
    #expect(fresh.name == "later")
    await db.close()
  }
}

extension Result {
  /// The error of a failure, `nil` for a success.
  fileprivate var failure: Failure? {
    if case .failure(let error) = self { return error }
    return nil
  }
}
