import Foundation
@_spi(Testing) import LoomCore
import LoomTesting
import Observation
import Testing

@testable import Loom

/// `08-live-objects.md` §11, `LiveTransactionTests`: live objects created inside a transaction scope
/// (§6.7 rule 27, Requirement 13). Each assertion about the outcome comes after `LiveRegistry.idle()`, awaited
/// outside the transaction. The cases of §6.10 rule 34 are in `LiveTransactionTests+Outside.swift`.
@MainActor
@Suite struct LiveTransactionTests {
  // MARK: Rolled-back scopes

  /// `write {}` inserts a row, creates its object and throws: the object is `isDeleted`.
  @Test(arguments: LtForm.allCases)
  func rolledBackInsert(form: LtForm) async throws {
    let db = try await ObsSupport.open()
    let slot = LtSlot<User.Live>()
    let inserted = LtSlot<User>()
    await #expect(throws: LtFailure.self) {
      try await db.write { db in
        let carol = try await db.insert(User.Draft(name: "carol"))
        inserted.set(carol)
        let live = try #require(try await ltLive(db, form, carol))
        // The object starts from the uncommitted row and is unverified.
        #expect(await live.value == carol)
        #expect(await !live.isDeleted)
        #expect(LtSupport.isVerified(carol.id, on: db) == false)
        slot.set(live)
        throw LtFailure()
      }
    }
    let live = try #require(slot.value)
    await LiveSupport.idle(db)
    #expect(live.isDeleted)
    // The last snapshot stays (§6.4 rule 17).
    #expect(live.value == inserted.value)
    #expect(await LtSupport.isVerified(live.id, on: db) == true)
    #expect(try await Support.count("user", on: db) == 0)
    await db.close()
  }

  /// `write {}` updates a committed row, creates its object (none was registered) and throws: the object holds
  /// the committed row.
  @Test(arguments: LtForm.allCases)
  func rolledBackUpdate(form: LtForm) async throws {
    let db = try await ObsSupport.open()
    let ada = try await db.insert(User.Draft(name: "ada"))
    let slot = LtSlot<User.Live>()
    await #expect(throws: LtFailure.self) {
      try await db.write { db in
        let changed = try await db.update(User.self, id: ada.id) { $0.name = .set("changed") }
        let live = try #require(try await ltLive(db, form, changed))
        #expect(await live.value.name == "changed")
        slot.set(live)
        throw LtFailure()
      }
    }
    let live = try #require(slot.value)
    await LiveSupport.idle(db)
    #expect(live.value == ada)
    #expect(!live.isDeleted)
    #expect(await LtSupport.isVerified(ada.id, on: db) == true)
    await db.close()
  }

  /// An outer `write {}` that commits contains a nested `write {}` that inserts a row, creates its object and
  /// throws: the object is `isDeleted`. The outer scope changes another row of the same table, so the committed
  /// batch is not empty and names other rowids only.
  @Test(arguments: LtForm.allCases)
  func rolledBackNestedScope(form: LtForm) async throws {
    let db = try await ObsSupport.open()
    let bob = try await db.insert(User.Draft(name: "bob"))
    let slot = LtSlot<User.Live>()
    let inserted = LtSlot<User>()
    try await db.write { db in
      _ = try await db.update(User.self, id: bob.id) { $0.name = .set("robert") }
      do {
        try await db.write { db in
          let carol = try await db.insert(User.Draft(name: "carol"))
          inserted.set(carol)
          slot.set(try await ltLive(db, form, carol))
          throw LtFailure()
        }
      } catch is LtFailure {
        // The outer scope goes on and commits.
      }
    }
    let live = try #require(slot.value)
    await LiveSupport.idle(db)
    #expect(live.isDeleted)
    #expect(live.value == inserted.value)
    #expect(await LtSupport.isVerified(live.id, on: db) == true)
    #expect(try await db.from(User.self).fetch().map(\.name) == ["robert"])
    await db.close()
  }

  /// A nested scope that rolls back an update inside a transaction that commits: the object takes the row the
  /// outer scope committed.
  @Test(arguments: LtForm.allCases)
  func rolledBackNestedUpdate(form: LtForm) async throws {
    let db = try await ObsSupport.open()
    let ada = try await db.insert(User.Draft(name: "ada"))
    let bob = try await db.insert(User.Draft(name: "bob"))
    let slot = LtSlot<User.Live>()
    try await db.write { db in
      _ = try await db.update(User.self, id: bob.id) { $0.name = .set("robert") }
      do {
        try await db.write { db in
          let changed = try await db.update(User.self, id: ada.id) { $0.name = .set("changed") }
          slot.set(try await ltLive(db, form, changed))
          throw LtFailure()
        }
      } catch is LtFailure {
        // The outer scope goes on and commits.
      }
    }
    let live = try #require(slot.value)
    await LiveSupport.idle(db)
    #expect(live.value == ada)
    #expect(!live.isDeleted)
    await db.close()
  }

  // MARK: Committed scopes

  /// The object keeps its value, `isDeleted` stays `false`, and `withObservationTracking` does not fire.
  @Test(arguments: LtForm.allCases)
  func committedScope(form: LtForm) async throws {
    let db = try await ObsSupport.open()
    let ada = try await db.insert(User.Draft(name: "ada"))
    let values = LtCounter()
    let deletions = LtCounter()
    let (created, changed) = try await db.write { db in
      let carol = try await db.insert(User.Draft(name: "carol"))
      let lovelace = try await db.update(User.self, id: ada.id) { $0.name = .set("lovelace") }
      let created = try #require(try await ltLive(db, form, carol))
      let changed = try #require(try await ltLive(db, form, lovelace))
      for live in [created, changed] {
        await ltTrackValue(live, values)
        await ltTrackDeleted(live, deletions)
      }
      return (created, changed)
    }
    let iterations = await LiveSupport.iterationCount(db)
    await LiveSupport.idle(db)
    // The verification ran, and assigned nothing.
    #expect(await LiveSupport.iterationCount(db) >= max(iterations, 1))
    #expect(await LtSupport.isVerified(created.id, on: db) == true)
    #expect(await LtSupport.isVerified(changed.id, on: db) == true)
    #expect(created.name == "carol")
    #expect(changed.name == "lovelace")
    #expect(!created.isDeleted)
    #expect(!changed.isDeleted)
    #expect(values.count == 0)
    #expect(deletions.count == 0)
    await db.close()
  }

  /// An object registered before the transaction is returned by every form inside it with its committed
  /// value, and changes after the commit.
  @Test func objectRegisteredBeforeTheTransaction() async throws {
    let db = try await ObsSupport.open()
    let ada = try await db.insert(User.Draft(name: "ada"))
    let live = try #require(try await db.live(User.self, id: ada.id))
    await LiveSupport.idle(db)
    let values = LtCounter()
    ltTrackValue(live, values)

    try await db.write { db in
      let lovelace = try await db.update(User.self, id: ada.id) { $0.name = .set("lovelace") }
      for form in LtForm.allCases {
        let inside = try await ltLive(db, form, lovelace)
        #expect(inside === live, "\(form)")
      }
      // Not affected by the uncommitted write, and not unverified because of it.
      #expect(await live.value == ada)
      #expect(LtSupport.isVerified(ada.id, on: db) == true)
      #expect(values.count == 0)
    }
    await LiveSupport.idle(db)
    #expect(live.name == "lovelace")
    #expect(values.count == 1)

    // The same when the transaction rolls back: the object never shows the uncommitted row.
    ltTrackValue(live, values)
    await #expect(throws: LtFailure.self) {
      try await db.write { db in
        _ = try await db.update(User.self, id: ada.id) { $0.name = .set("never") }
        #expect(try await db.live(User.self, id: ada.id) === live)
        #expect(await live.value.name == "lovelace")
        throw LtFailure()
      }
    }
    await LiveSupport.idle(db)
    #expect(live.name == "lovelace")
    #expect(values.count == 1)
    await db.close()
  }

  /// Created inside `read {}`: one verification fetch follows the scope and assigns nothing.
  @Test(arguments: LtForm.allCases)
  func createdInsideRead(form: LtForm) async throws {
    let db = try await ObsSupport.open()
    let ada = try await db.insert(User.Draft(name: "ada"))
    let bob = try await db.insert(User.Draft(name: "bob"))
    // Another object of the type, so that the registry, the type's region and the table list exist.
    let other = try #require(try await db.live(User.self, id: bob.id))
    await LiveSupport.idle(db)

    let iterations = await LiveSupport.iterationCount(db)
    let passes = await LiveSupport.passCount(db)
    let values = LtCounter()
    let (live, statements) = try await db.read { db in
      let live = try #require(try await ltLive(db, form, ada))
      await ltTrackValue(live, values)
      await ltTrackDeleted(live, values)
      #expect(LtSupport.isVerified(ada.id, on: db) == false)
      // The pass waits for this scope: nothing it runs is counted yet.
      return (live, ObsSupport.statementCount(db))
    }
    await LiveSupport.idle(db)
    // `User` has no relationship: the by-id fetch is one statement, for the one id that is dirty.
    #expect(await ObsSupport.statementCount(db) == statements + 1)
    #expect(await LiveSupport.iterationCount(db) == iterations + 1)
    #expect(await LiveSupport.passCount(db) == passes + 1)
    #expect(await LtSupport.isVerified(ada.id, on: db) == true)
    #expect(live.value == ada)
    #expect(!live.isDeleted)
    #expect(values.count == 0)
    #expect(other.name == "bob")
    await db.close()
  }

  // MARK: A commit that fails after its hook (`07-observation.md` §6.3 rule 19)

  /// The case of `07` §11 (`ChangeTrackerTests.commitHookFollowedByRollback`): the batch was delivered and
  /// cannot be taken back, so a live `UserFile` is fetched exactly once, reads the old rows and assigns nothing.
  @Test func commitHookFollowedByRollback() async throws {
    let db = try await ObsSupport.open()
    let user = try await db.insert(User.Draft(name: "ada"))
    let file = try await db.insert(File.Draft(path: "/a"))
    let stored = try await db.insert(UserFile.Draft(userID: user.id, fileID: file.id, size: 1, count: 1))
    let draft = UserFile.Draft(userID: user.id, fileID: file.id, size: 2, count: 2)
    let live = try #require(try await db.live(UserFile.self, id: stored.id))
    await LiveSupport.idle(db)
    let snapshot = live.value
    #expect(snapshot.file == file)

    let changes = LtCounter()
    ltTrackValue(live, changes)
    ltTrackDeleted(live, changes)

    // A transaction that simply rolls back delivers no batch: no pass.
    var iterations = await LiveSupport.iterationCount(db)
    await #expect(throws: LtFailure.self) {
      try await db.write { db in
        _ = try await db.insert(draft)
        throw LtFailure()
      }
    }
    await LiveSupport.idle(db)
    #expect(await LiveSupport.iterationCount(db) == iterations)

    // The two callbacks in the order SQLite calls them for a commit that fails after its hook.
    iterations = await LiveSupport.iterationCount(db)
    let passes = await LiveSupport.passCount(db)
    let statements = try await LiveSupport.recordingAllTasks(on: db) {
      await #expect(throws: LtFailure.self) {
        try await db.write { db in
          _ = try await db.insert(draft)
          let tracker = try #require(db.service(ChangeTracker.self))
          tracker.connectionWillCommit()
          tracker.connectionDidRollback()
          throw LtFailure()
        }
      }
    }
    #expect(await LiveSupport.iterationCount(db) == iterations + 1)
    #expect(await LiveSupport.passCount(db) == passes + 1)
    let rowFetches = statements.filter { $0.hasPrefix("SELECT") && $0.contains(#"FROM "user_file""#) }
    #expect(rowFetches.count == 1, "\(statements)")
    #expect(statements.filter { $0 == "BEGIN DEFERRED TRANSACTION" }.count == 1, "\(statements)")
    #expect(try await Support.count("user_file", on: db) == 1)
    #expect(live.value == snapshot)
    #expect(!live.isDeleted)
    #expect(changes.count == 0)
    await db.close()
  }
}
