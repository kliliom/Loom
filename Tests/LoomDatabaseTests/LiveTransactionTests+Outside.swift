import Foundation
@_spi(Testing) import LoomCore
import LoomTesting
import Observation
import Testing

@testable import Loom

/// `08-live-objects.md` §6.10 rule 34: who gets an unverified object.
///
/// "B has not returned" is asserted when B is known to be suspended in `waitUntilVerified`
/// (`LiveRegistry.waiterCount`): from then on B goes on only when an iteration of a pass has finished, and the
/// pass cannot read while A's scope is open.
extension LiveTransactionTests {
  // MARK: The outside caller

  /// Task A updates row 1 inside `write {}`, creates its object and holds the scope open; task B asks for the
  /// same key from a detached task, through each form. B has not returned while the scope is open. When A
  /// throws, B returns the same instance, holding the committed row; when A commits, the new row.
  @Test(arguments: LtForm.allCases, LtOutcome.allCases)
  func outsideCallerWaitsForTheScope(form: LtForm, outcome: LtOutcome) async throws {
    let db = try await ObsSupport.open()
    let ada = try await db.insert(User.Draft(name: "ada"))
    let holder = LtHolder(db, id: ada.id, outcome: outcome)
    let mine = try await holder.object()
    #expect(mine.name == LtHolder.uncommittedName)

    var seed = ada
    seed.name = "seed"
    let returned = LtSlot<User.Live>()
    let other = Task.detached {
      let live = try await ltLive(db, form, seed)
      returned.set(live)
      return live
    }
    try await LtSupport.waiters(1, on: db)
    #expect(!returned.isSet)
    #expect(await LtSupport.isVerified(ada.id, on: db) == false)
    #expect(await LtSupport.isRefreshing(db))
    #expect(mine.name == LtHolder.uncommittedName)

    let thrown = await holder.finish()
    #expect((thrown is LtFailure) == (outcome == .rollback), "unexpected \(String(describing: thrown))")
    let theirs = try #require(try await ltResult(of: other).get())
    #expect(theirs === mine)
    // B's object is verified when B gets it: the row it holds was applied before.
    let expected = outcome == .rollback ? "ada" : LtHolder.uncommittedName
    #expect(theirs.name == expected)
    #expect(!theirs.isDeleted)
    #expect(await LtSupport.isVerified(ada.id, on: db) == true)
    await LiveSupport.idle(db)
    #expect(theirs.name == expected)
    #expect(await LtSupport.waiterCount(db) == 0)
    await db.close()
  }

  /// A B whose own object lost the race in `register`: B is held between its first hop and its `register`
  /// (test gate), A registers meanwhile, and B gets A's instance once it is verified.
  @Test(arguments: LtForm.allCases, LtOutcome.allCases)
  func outsideCallerThatLostTheRaceWaits(form: LtForm, outcome: LtOutcome) async throws {
    let db = try await ObsSupport.open()
    let ada = try await db.insert(User.Draft(name: "ada"))
    var seed = ada
    seed.name = "seed"

    // B looks the key up (and, for the id forms, fetches the committed row) before A's scope begins.
    let construction = ObservationTestGate.install(.liveConstruction, on: db)
    let returned = LtSlot<User.Live>()
    let other = Task.detached {
      let live = try await ltLive(db, form, seed)
      returned.set(live)
      return live
    }
    try await LtSupport.arrival(at: construction)
    #expect(await LtSupport.isVerified(ada.id, on: db) == nil)

    // A registers without passing the gate that holds B.
    let holder = LtHolder(db, id: ada.id, outcome: outcome, bypassingGate: true)
    let mine = try await holder.object()
    #expect(await LtSupport.waiterCount(db) == 0)

    construction.open()
    try await LtSupport.waiters(1, on: db)
    #expect(!returned.isSet)
    #expect(mine.name == LtHolder.uncommittedName)

    let thrown = await holder.finish()
    #expect((thrown is LtFailure) == (outcome == .rollback), "unexpected \(String(describing: thrown))")
    let theirs = try #require(try await ltResult(of: other).get())
    #expect(theirs === mine)
    let expected = outcome == .rollback ? "ada" : LtHolder.uncommittedName
    #expect(theirs.name == expected)
    #expect(await LtSupport.isVerified(ada.id, on: db) == true)
    await LiveSupport.idle(db)
    #expect(theirs.name == expected)
    await db.close()
  }

  /// An outside caller also waits for an object another call seeded from a row: the pass is held before its
  /// transaction, and B returns the seeded instance with the stored row.
  @Test(arguments: LtForm.allCases)
  func outsideCallerWaitsForAnotherCallsSeed(form: LtForm) async throws {
    let db = try await ObsSupport.open()
    let ada = try await db.insert(User.Draft(name: "ada"))
    var stale = ada
    stale.name = "stale"

    let iteration = ObservationTestGate.install(.liveIteration, on: db)
    let seeded = try await db.live(stale)
    try await LtSupport.arrival(at: iteration)
    let returned = LtSlot<User.Live>()
    let other = Task.detached {
      let live = try await ltLive(db, form, ada)
      returned.set(live)
      return live
    }
    try await LtSupport.waiters(1, on: db)
    #expect(!returned.isSet)
    #expect(seeded.name == "stale")

    iteration.open()
    let theirs = try #require(try await ltResult(of: other).get())
    #expect(theirs === seeded)
    #expect(theirs.value == ada)
    await LiveSupport.idle(db)
    #expect(await LiveSupport.iterationCount(db) == 1)
    await db.close()
  }

  // MARK: Who does not wait

  /// The caller's own seed: `live(row)` and `live(rows)` outside a transaction return at once although the
  /// entry is unverified.
  @Test(arguments: [LtForm.row, .rows])
  func ownSeedIsReturnedAtOnce(form: LtForm) async throws {
    let db = try await ObsSupport.open()
    let ada = try await db.insert(User.Draft(name: "ada"))
    var stale = ada
    stale.name = "stale"

    // No pass can verify the seed while this gate is closed, so a call that waited would not return.
    let iteration = ObservationTestGate.install(.liveIteration, on: db)
    let live = try #require(try await ltLive(db, form, stale))
    #expect(live.name == "stale")
    #expect(await LtSupport.isVerified(ada.id, on: db) == false)
    #expect(await LtSupport.waiterCount(db) == 0)
    try await LtSupport.arrival(at: iteration)
    #expect(live.name == "stale")

    iteration.open()
    await LiveSupport.idle(db)
    #expect(live.value == ada)
    #expect(await LtSupport.isVerified(ada.id, on: db) == true)
    await db.close()
  }

  /// The inside caller: a task inside A's scope gets A's object at once, through every form, and so does a
  /// child task of it.
  @Test func insideCallerGetsTheObjectAtOnce() async throws {
    let db = try await ObsSupport.open()
    let ada = try await db.insert(User.Draft(name: "ada"))
    let live = try await db.write { db in
      let changed = try await db.update(User.self, id: ada.id) { $0.name = .set("changed") }
      let mine = try #require(try await db.live(User.self, id: ada.id))
      for form in LtForm.allCases {
        let again = try await ltLive(db, form, changed)
        #expect(again === mine, "\(form)")
      }
      async let child = ltLive(db, .id, changed)
      #expect(try await child === mine)
      // Nobody waited, and the object is still what the scope wrote.
      #expect(LtSupport.waiterCount(db) == 0)
      #expect(LtSupport.isVerified(ada.id, on: db) == false)
      #expect(await mine.value == changed)
      return mine
    }
    await LiveSupport.idle(db)
    #expect(live.name == "changed")
    #expect(await LtSupport.isVerified(ada.id, on: db) == true)
    await db.close()
  }

  /// The other inside caller of rule 34: a transaction that began after the creating one ended and before the
  /// pass ran gets the object as it is, with the rows of the transaction that rolled back.
  @Test func laterTransactionGetsTheUnverifiedObjectAtOnce() async throws {
    let db = try await ObsSupport.open()
    let ada = try await db.insert(User.Draft(name: "ada"))
    // Holds the pass before its transaction, so that it has not read when the second scope begins.
    let iteration = ObservationTestGate.install(.liveIteration, on: db)
    let holder = LtHolder(db, id: ada.id, outcome: .rollback)
    let mine = try await holder.object()
    try await LtSupport.arrival(at: iteration)
    #expect(await holder.finish() is LtFailure)

    try await db.write { db in
      let again = try await db.live(User.self, id: ada.id)
      #expect(again === mine)
      #expect(LtSupport.isVerified(ada.id, on: db) == false)
      #expect(await mine.value.name == LtHolder.uncommittedName)
    }
    iteration.open()
    await LiveSupport.idle(db)
    #expect(mine.value == ada)
    #expect(await LtSupport.isVerified(ada.id, on: db) == true)
    await db.close()
  }

  // MARK: The wait ends early

  /// B cancelled while it waits throws `CancellationError`; A's object is verified as usual afterwards.
  @Test(arguments: LtForm.allCases)
  func cancelledWaiterThrows(form: LtForm) async throws {
    let db = try await ObsSupport.open()
    let ada = try await db.insert(User.Draft(name: "ada"))
    let holder = LtHolder(db, id: ada.id, outcome: .commit)
    let mine = try await holder.object()

    let other = Task.detached { try await ltLive(db, form, ada) }
    try await LtSupport.waiters(1, on: db)
    other.cancel()
    let result = await ltResult(of: other)
    #expect(throws: CancellationError.self) { try result.get() }
    #expect(await LtSupport.waiterCount(db) == 0)
    // Still inside A's scope: the cancellation did not end the wait by letting the object out.
    #expect(await LtSupport.isVerified(ada.id, on: db) == false)

    #expect(await holder.finish() == nil)
    await LiveSupport.idle(db)
    #expect(mine.name == LtHolder.uncommittedName)
    #expect(await LtSupport.isVerified(ada.id, on: db) == true)
    #expect(try await db.live(User.self, id: ada.id) === mine)
    await db.close()
  }

  /// `close()` while B waits makes B throw `.databaseClosed`. The object B waited for is another call's seed,
  /// whose pass is held before its transaction.
  @Test(arguments: LtForm.allCases)
  func closeWhileWaitingThrowsDatabaseClosed(form: LtForm) async throws {
    let db = try await ObsSupport.open()
    let ada = try await db.insert(User.Draft(name: "ada"))
    var stale = ada
    stale.name = "stale"

    let iteration = ObservationTestGate.install(.liveIteration, on: db)
    let seeded = try await db.live(stale)
    try await LtSupport.arrival(at: iteration)
    let other = Task.detached { try await ltLive(db, form, ada) }
    try await LtSupport.waiters(1, on: db)

    await db.close()
    let result = await ltResult(of: other)
    let error = #expect(throws: LoomError.self) { try result.get() }
    #expect(error?.core == .databaseClosed, "unexpected \(String(describing: error))")
    iteration.open()

    // The object is frozen at its last value, and no service is left.
    #expect(seeded.name == "stale")
    #expect(await db.service(LiveRegistry.self) == nil)
    #expect(await db.service(ChangeTracker.self) == nil)
    await #expect(throws: LoomError.self) { _ = try await db.live(User.self, id: ada.id) }
    #expect(seeded.name == "stale")
  }

  /// `close()` while B waits for an object of A's open scope: B throws `.databaseClosed`.
  @Test func closeInsideTheScopeThrowsDatabaseClosed() async throws {
    let db = try await ObsSupport.open()
    let ada = try await db.insert(User.Draft(name: "ada"))
    let holder = LtHolder(db, id: ada.id, outcome: .commit)
    let mine = try await holder.object()
    let other = Task.detached { try await db.live(User.self, id: ada.id) }
    try await LtSupport.waiters(1, on: db)

    await db.close()
    let result = await ltResult(of: other)
    let error = #expect(throws: LoomError.self) { try result.get() }
    #expect(error?.core == .databaseClosed, "unexpected \(String(describing: error))")
    // A's scope lost its connection; whatever it throws, the object keeps its last value.
    #expect(await holder.finish() != nil)
    #expect(mine.name == LtHolder.uncommittedName)
    #expect(await db.service(LiveRegistry.self) == nil)
  }

  /// With a fetch that fails for the type B throws that error; a later call waits again, and succeeds once
  /// the cause is gone.
  @Test(arguments: LtForm.allCases, LtOutcome.allCases)
  func failingFetchEndsTheWait(form: LtForm, outcome: LtOutcome) async throws {
    let db = try await ObsSupport.open()
    let ada = try await db.insert(User.Draft(name: "ada"))
    try await LtSupport.setUserFetch(fails: true, on: db)
    let warnings = try await LtSupport.recordWarnings(on: db)
    let holder = LtHolder(db, id: ada.id, outcome: outcome)
    let mine = try await holder.object()

    let other = Task.detached { try await ltLive(db, form, ada) }
    try await LtSupport.waiters(1, on: db)
    _ = await holder.finish()
    let result = await ltResult(of: other)
    #expect(throws: LtFetchFailure.self) { try result.get() }
    await LiveSupport.idle(db)
    #if DEBUG
    #expect(warnings.messages == ["live refresh failed: LtFetchFailure"])
    #endif
    // The entry stays unverified and the object keeps its last value, committed or not.
    #expect(await LtSupport.isVerified(ada.id, on: db) == false)
    #expect(mine.name == LtHolder.uncommittedName)

    // A later call waits again, which starts a new pass; that pass fails like the first.
    var passes = await LiveSupport.passCount(db)
    await #expect(throws: LtFetchFailure.self) { _ = try await ltLive(db, form, ada) }
    #expect(await LiveSupport.passCount(db) == passes + 1)
    #expect(await LtSupport.isVerified(ada.id, on: db) == false)

    // The cause is gone: the next call waits for its pass and returns the verified object.
    try await LtSupport.setUserFetch(fails: false, on: db)
    passes = await LiveSupport.passCount(db)
    let later = try #require(try await ltLive(db, form, ada))
    #expect(later === mine)
    #expect(await LiveSupport.passCount(db) == passes + 1)
    #expect(await LtSupport.isVerified(ada.id, on: db) == true)
    #expect(later.name == (outcome == .rollback ? "ada" : LtHolder.uncommittedName))
    #expect(!later.isDeleted)
    await db.close()
  }

  /// The same with a stored value that cannot be decoded: a row whose JSON column A's scope overwrites by raw
  /// SQL after it created the object.
  @Test func undecodableRowEndsTheWait() async throws {
    let db = try await ObsSupport.open()
    try await db.exec(
      raw: """
        CREATE TABLE "lt_note" ("id" INTEGER PRIMARY KEY, "tags" TEXT NOT NULL)
        """
    )
    try await db.exec(raw: #"INSERT INTO "lt_note" ("id", "tags") VALUES (1, '["a"]')"#)
    let id = LtNote.ID(1)
    // A pass takes the sink it logs to when it starts, which is when A registers.
    let warnings = try await LtSupport.recordWarnings(on: db)
    let gate = LtGate()
    let slot = LtSlot<LtNote.Live>()
    let scope = Task.detached {
      try await db.write { db in
        slot.set(try await db.live(LtNote.self, id: id))
        try await db.exec(raw: #"UPDATE "lt_note" SET "tags" = 'no json' WHERE "id" = 1"#)
        await gate.hold()
      }
    }
    try await gate.arrived()
    let mine = try #require(slot.value)
    #expect(mine.tags == ["a"])

    let other = Task.detached { try await db.live(LtNote.self, id: id) }
    try await LtSupport.waiters(1, on: db)
    gate.open()
    try await scope.value
    let result = await ltResult(of: other)
    #expect(throws: DecodingError.self) { try result.get() }
    await LiveSupport.idle(db)
    #expect(mine.tags == ["a"])
    #if DEBUG
    #expect(warnings.messages == ["live refresh failed: DecodingError.dataCorrupted (coding path: 0 components)"])
    #endif

    // The cause is gone: a later call waits again and gets the verified object.
    try await db.exec(raw: #"UPDATE "lt_note" SET "tags" = '["b"]' WHERE "id" = 1"#)
    let later = try #require(try await db.live(LtNote.self, id: id))
    #expect(later === mine)
    #expect(later.tags == ["b"])
    await db.close()
  }
}

/// A row with a JSON column, on a table the test creates itself.
@Table("lt_note")
struct LtNote {
  typealias RawID = Int
  var id: ID
  @Column(as: JSON<[String]>.self) var tags: [String]
}
