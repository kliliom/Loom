import Foundation
@_spi(Testing) import LoomCore
import LoomTesting
import Testing

@testable import Loom

/// A polling database with an observer and a live object, and nothing else that refers to it.
@DatabaseActor
private struct Sx6Observed {
  var collector: Collector<[User]>
  var live: User.Live?
  var database: CtWeak<Database>
  var tracker: CtWeak<ChangeTracker>
  var service: CtWeak<ObservationService>
  var registry: CtWeak<LiveRegistry>

  var isReleased: Bool {
    database.object == nil && tracker.object == nil && service.object == nil && registry.object == nil
  }
}

/// The Phase 6 part of `07-observation.md` §11, `ChangeTrackerTests` (`13-roadmap.md` §2): the halves of its
/// cases that create a live object. The observer halves are in `ChangeTrackerTests`.
///
/// A live object is read from `DatabaseActor` through `value` (`08-live-objects.md` §6.7 rule 26).
@DatabaseActor
@Suite(.timeLimit(.minutes(2))) struct ChangeTrackerLiveTests {
  /// A few polling intervals: room for something that must not happen.
  private static var pause: Duration { .milliseconds(150) }
  private static var interval: Duration { .milliseconds(10) }

  // MARK: Installation

  /// Requirement 20: after `open`, a migration and CRUD calls nothing is installed; the first `db.live(…)`
  /// installs change tracking, in each of its forms, and `close()` removes it.
  @Test(arguments: Sx6LiveForm.allCases)
  func theFirstLiveCallInstallsChangeTracking(form: Sx6LiveForm) async throws {
    let db = try await ObsSupport.open()
    let user = try await db.insert(User.Draft(name: "ada"))
    _ = try await db.update(User.self, id: user.id) { $0.name = .set("lovelace") }
    let stored = try #require(try await db.find(User.self, id: user.id))
    #expect(try await db.from(User.self).fetchCount() == 1)
    try await db.write { db in
      let scratch = try await db.insert(User.Draft(name: "scratch"))
      _ = try await db.delete(User.self, id: scratch.id)
    }
    #expect(!db.isChangeTrackingInstalled)
    #expect(db.service(ChangeTracker.self) == nil)
    #expect(db.service(LiveRegistry.self) == nil)

    let live = try #require(try await form.make(stored, on: db))
    #expect(db.isChangeTrackingInstalled)
    #expect(db.service(ChangeTracker.self) != nil)
    #expect(db.service(LiveRegistry.self) != nil)
    // A live object is no observer: the other consumer is not created.
    #expect(db.service(ObservationService.self) == nil)

    // What was installed works: a commit reaches the object.
    await LiveSupport.idle(db)
    _ = try await db.update(User.self, id: user.id) { $0.name = .set("countess") }
    await LiveSupport.idle(db)
    #expect(await live.value.name == "countess")

    db.close()
    #expect(!db.isChangeTrackingInstalled)
    #expect(db.service(ChangeTracker.self) == nil)
    #expect(db.service(LiveRegistry.self) == nil)
    #expect(await live.value.name == "countess")
  }

  /// The call installs tracking before it knows whether the row exists: `live(T.self, id:)` for a missing row
  /// returns `nil` and leaves the tracker in place. An empty collection touches nothing
  /// (`08-live-objects.md` §3).
  @Test func aLiveCallWithoutARowInstallsChangeTrackingAndAnEmptyCollectionDoesNot() async throws {
    let db = try await ObsSupport.open()
    defer { db.close() }

    #expect(try await db.live([User]()).isEmpty)
    #expect(try await db.live(User.self, ids: [User.ID]()).isEmpty)
    #expect(!db.isChangeTrackingInstalled)
    #expect(db.service(LiveRegistry.self) == nil)

    #expect(try await db.live(User.self, id: 404) == nil)
    #expect(db.isChangeTrackingInstalled)
    #expect(db.service(ChangeTracker.self) != nil)
    #expect(db.service(LiveRegistry.self)?.isActive == false)
  }

  // MARK: One buffer

  /// `07` §3.4: row changes are buffered once per database. With an observer and a live object on the same
  /// table, the tracker records one change per changed row, and both are served from it.
  @Test func oneBufferForAnObserverAndALiveObject() async throws {
    let db = try await ObsSupport.open()
    defer { db.close() }
    let ada = try await db.insert(User.Draft(name: "ada"))

    let names = Collector(db.observe { db in try await db.from(User.self).order(\.id).fetch().map(\.name) })
    #expect(try await names.values(atLeast: 1) == [["ada"]])
    await ObsSupport.settle(db)
    let live = try #require(try await db.live(User.self, id: ada.id))
    await LiveSupport.idle(db)
    // One tracker for both consumers; the recorder is a third one and sees what they are given.
    let tracker = try #require(db.service(ChangeTracker.self))
    let recorder = CtSupport.recorder(on: db)
    #expect(db.service(ChangeTracker.self) === tracker)
    #expect(db.service(ObservationService.self) != nil)
    #expect(db.service(LiveRegistry.self) != nil)

    let before = tracker.recordedRowChanges
    _ = try await db.update(User.self, id: ada.id) { $0.name = .set("lovelace") }
    #expect(tracker.recordedRowChanges == before + 1)
    let created = try await db.write { db in
      try await db.insert(contentsOf: ["a", "b", "c"].map { User.Draft(name: $0) })
    }
    #expect(tracker.recordedRowChanges == before + 4)
    _ = try await db.delete(User.self, id: created[1].id)
    #expect(tracker.recordedRowChanges == before + 5)

    // One batch per commit, whatever the number of consumers.
    #expect(
      recorder.tableBatches == [
        ["user": .rows([Int64(ada.id.rawValue)])],
        ["user": .rows(Set(created.map { Int64($0.id.rawValue) }))],
        ["user": .rows([Int64(created[1].id.rawValue)])],
      ]
    )
    // Both were served from those batches.
    await LiveSupport.idle(db)
    await ObsSupport.settle(db)
    #expect(await live.value.name == "lovelace")
    try await ObsSupport.eventually { names.values.last == ["lovelace", "a", "c"] }
  }

  // MARK: Frames out of step (§6.2 rule 8)

  /// `07` §6.1 rule 6 and §6.2 rule 8, end to end: the first `live(…)` of a database is called inside a nested
  /// `write {}` that then throws, and the outer `write {}` commits. Nothing crashes, the outer scope's changes
  /// are delivered, and the objects created inside the scope that rolled back end on what was committed
  /// (`08-live-objects.md` §6.7 rule 27).
  @Test func theFirstLiveCallInsideANestedScopeThatThrows() async throws {
    struct Failure: Error {}

    let db = try await ObsSupport.open()
    defer { db.close() }
    let before = try await db.insert(User.Draft(name: "before"))
    var recorder: CtBatchRecorder?
    var undone: User.Live?
    var outer: User.Live?
    let kept = try await db.write { db in
      _ = try await db.update(User.self, id: before.id) { $0.name = .set("outer") }
      await #expect(throws: Failure.self) {
        try await db.write { db in
          let row = try await db.insert(User.Draft(name: "undone"))
          #expect(!db.isChangeTrackingInstalled)
          undone = try await db.live(User.self, id: row.id)
          #expect(db.isChangeTrackingInstalled)
          // One frame, whatever the depth of the scope that is open; the rows written before are not in it.
          #expect(CtSupport.tracker(db).buffer.frames == [[:]])
          recorder = CtSupport.recorder(on: db)
          outer = try await db.live(User.self, id: before.id)
          // Both objects start from the uncommitted rows of the transaction they were created in.
          #expect(await undone?.value.name == "undone")
          #expect(await outer?.value.name == "outer")
          _ = try await db.update(User.self, id: before.id) { $0.name = .set("nested") }
          throw Failure()
        }
      }
      // The rollback of a scope whose begin the tracker never saw: collapsed, not dropped.
      #expect(CtSupport.tracker(db).buffer.frames.count == 1)
      // With a key of its own: a draft would be given the rowid of the row that was undone, and the object of
      // that key would rightly hold this row.
      return try await db.insert(User(id: 100, name: "kept"))
    }
    await LiveSupport.idle(db)

    #expect(recorder?.batches.count == 1)
    let batch = try #require(recorder?.tableBatches.first)
    guard case .rows(let rows) = batch["user"] else {
      Issue.record("unexpected batch \(batch)")
      return
    }
    // The outer scope's change is delivered; the undone rows may be named too (over-notification).
    #expect(rows.contains(Int64(kept.id.rawValue)))
    #expect(batch.count == 1)
    #expect(try await db.from(User.self).order(\.id).fetch().map(\.name) == ["outer", "kept"])

    // The row of the nested scope was never committed; the other object holds the outer scope's update.
    #expect(await undone?.isDeleted == true)
    #expect(await outer?.isDeleted == false)
    #expect(await outer?.value.name == "outer")

    // The registry that was created inside the scope serves later commits.
    _ = try await db.update(User.self, id: before.id) { $0.name = .set("after") }
    await LiveSupport.idle(db)
    #expect(await outer?.value.name == "after")
  }

  // MARK: Commits that fail (§6.3 rule 19)

  /// A commit that fails after its hook, as in `ChangeTrackerTests.commitHookFollowedByRollback`: the batch was
  /// delivered and cannot be taken back, so a live `UserFile` is fetched once, and `withObservationTracking` on
  /// its `value` does not fire, because the row it reads is the one it has.
  @Test func commitHookFollowedByRollbackFetchesALiveObjectOnce() async throws {
    struct Failure: Error {}

    let db = try await ObsSupport.open()
    defer { db.close() }
    let existing = try await CtSupport.insertRunningRow(on: db)
    let draft = UserFile.Draft(userID: existing.userID, fileID: existing.fileID, size: 1, count: 1)
    let stored = try await db.require(UserFile.self, id: existing.id)

    let live = try #require(try await db.live(UserFile.self, id: existing.id))
    await LiveSupport.idle(db)
    #expect(await live.value == stored)
    let tracker = CtSupport.tracker(db)
    let assignments = Sx6Counter()
    await Sx6Live.track(live, into: assignments)

    // What a transaction that simply rolls back costs: no batch, and so no pass (Requirement 3).
    var iterations = LiveSupport.iterationCount(db)
    let passes = LiveSupport.passCount(db)
    await #expect(throws: Failure.self) {
      try await db.write { db in
        _ = try await db.insert(draft)
        throw Failure()
      }
    }
    await LiveSupport.idle(db)
    #expect(LiveSupport.iterationCount(db) == iterations)
    #expect(LiveSupport.passCount(db) == passes)

    iterations = LiveSupport.iterationCount(db)
    let recorded = try await LiveSupport.recordingAllTasks(on: db) {
      await #expect(throws: Failure.self) {
        try await db.write { db in
          _ = try await db.insert(draft)
          #expect(tracker.buffer.frames.first?["user_file"] != nil)
          tracker.connectionWillCommit()
          tracker.connectionDidRollback()
          #expect(tracker.buffer.frames == [[:]])
          throw Failure()
        }
      }
    }
    #expect(tracker.buffer.frames == [[:]])
    #expect(try await Support.count("user_file", on: db) == 1)

    // Exactly one fetch of the type: one pass with one iteration, whose row statement ran once.
    #expect(LiveSupport.passCount(db) == passes + 1)
    #expect(LiveSupport.iterationCount(db) == iterations + 1)
    #expect(recorded.filter { $0.contains(#"FROM "user_file" WHERE "user_file"."id" IN"#) }.count == 1)
    // It read the old row: nothing was assigned.
    #expect(assignments.count == 0)
    #expect(await live.value == stored)
    #expect(await live.isDeleted == false)
  }

  // MARK: Ownership (§6.15 rule 55)

  /// A polling database with one observer and one live object, which the caller holds through them only.
  private static func observedLiveDatabase() async throws -> Sx6Observed {
    let db = try await ObsSupport.open(pollExternalChanges: interval)
    let ada = try await db.insert(User.Draft(name: "ada"))
    let collector = Collector(db.from(User.self).observe())
    try await collector.values(atLeast: 1)
    await ObsSupport.settle(db)
    let live = try #require(try await db.live(User.self, id: ada.id))
    await LiveSupport.idle(db)
    return Sx6Observed(
      collector: collector,
      live: live,
      database: CtWeak(db),
      tracker: CtWeak(db.service(ChangeTracker.self)),
      service: CtWeak(db.service(ObservationService.self)),
      registry: CtWeak(db.service(LiveRegistry.self))
    )
  }

  /// Observation does not keep itself alive (Requirement 30). A database with polling on has an observer and a
  /// live object, and the test holds no reference to it and never calls `close()`: it stays while either of
  /// the two is left, in both orders of their going, and database, tracker and both consumers are released once
  /// both are gone.
  @Test(arguments: [false, true])
  func ownership(liveObjectGoesFirst: Bool) async throws {
    var observed = try await Self.observedLiveDatabase()
    try await CtSupport.sleep(Self.pause)
    #expect(observed.database.object != nil)
    #expect(observed.tracker.object != nil)
    #expect(observed.service.object != nil)
    #expect(observed.registry.object != nil)
    #expect(observed.tracker.object?.isPolling == true)

    if liveObjectGoesFirst {
      observed.live = nil
      try await ObsSupport.eventually { observed.registry.object?.isActive == false }
      // The observer is what holds the database now.
      try await CtSupport.sleep(Self.pause)
      #expect(observed.database.object != nil)
      #expect(observed.tracker.object?.isPolling == true)
      _ = try await observed.database.object?.insert(User.Draft(name: "bob"))
      try await ObsSupport.eventually { observed.collector.values.last?.map(\.name) == ["ada", "bob"] }
      observed.collector.cancel()
      try await observed.collector.end()
    } else {
      observed.collector.cancel()
      try await observed.collector.end()
      try await ObsSupport.eventually { observed.service.object?.isActive == false }
      // The live object is what holds the database now: it is open, polled, and the object is refreshed.
      try await CtSupport.sleep(Self.pause)
      #expect(observed.database.object != nil)
      #expect(observed.tracker.object?.isPolling == true)
      #expect(observed.live?.database === observed.database.object)
      if let live = observed.live {
        _ = try await live.database.update(User.self, id: live.id) { $0.name = .set("lovelace") }
        await LiveSupport.idle(live.database)
        #expect(await live.value.name == "lovelace")
      }
      observed.live = nil
    }

    // Nothing is left that refers to the database, and `close()` was not called.
    try await ObsSupport.eventually { observed.isReleased }
  }

  /// Polling runs while a consumer is active (§6.8 rule 32), and a live object makes its registry active: the
  /// first live object of a database starts the polling task, a commit of another connection reaches the
  /// object, and the task ends once the object is released. A later object starts it again.
  @Test func pollingRunsWhileALiveObjectExistsAndStopsAfterItIsReleased() async throws {
    let (first, second, url) = try await Sx6Live.openPair(pollExternalChanges: Self.interval)
    defer {
      first.close()
      second.close()
      Support.removeDirectory(of: url)
    }
    let ada = try await first.insert(User.Draft(name: "ada"))
    #expect(first.service(ChangeTracker.self) == nil)

    var live = try await first.live(User.self, id: ada.id)
    #expect(live != nil)
    let tracker = try #require(first.service(ChangeTracker.self))
    #expect(tracker.isPolling)
    #expect(first.service(ObservationService.self) == nil)

    _ = try await second.update(User.self, id: ada.id) { $0.name = .set("lovelace") }
    try await ObsSupport.eventually { await live?.value.name == "lovelace" }
    // It goes on while the object exists.
    try await CtSupport.sleep(Self.pause)
    #expect(tracker.isPolling)

    live = nil
    try await ObsSupport.eventually { !tracker.isPolling }
    #expect(first.service(LiveRegistry.self)?.isActive == false)

    // A commit that nobody polled for is read by the creating fetch of the next object, which starts the task
    // again.
    _ = try await second.update(User.self, id: ada.id) { $0.name = .set("countess") }
    let again = try #require(try await first.live(User.self, id: ada.id))
    #expect(tracker.isPolling)
    #expect(await again.value.name == "countess")
    _ = try await second.update(User.self, id: ada.id) { $0.name = .set("byron") }
    try await ObsSupport.eventually { await again.value.name == "byron" }
  }
}
