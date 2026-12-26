import Foundation
@_spi(Testing) import LoomCore
import LoomTesting
import Testing

@testable import Loom

/// `07-observation.md` §11, `ChangeTrackerTests`: polling (§6.8 rule 32) and ownership (§6.15 rule 55).
///
/// A polling tick is one `PRAGMA data_version`, which the statistics count as one statement. "The statistics
/// move" is asserted by waiting for them to grow, "they do not move" over a pause of many intervals.
extension ChangeTrackerTests {
  private static var interval: Duration { .milliseconds(10) }
  /// Many polling intervals.
  private static var pause: Duration { .milliseconds(150) }

  private static func names(_ db: Database) -> ValueObservation<[String]> {
    db.observe { db in try await db.from(User.self).order(\.id).fetch().map(\.name) }
  }

  /// Polling runs only while a consumer is active, and a tick runs `PRAGMA data_version` and nothing else.
  @Test func pollingRunsOnlyWhileAConsumerIsActive() async throws {
    let db = try await ObsSupport.open(pollExternalChanges: Self.interval)
    defer { db.close() }

    // Before the first observer: no tracker, no statement.
    var count = ObsSupport.statementCount(db)
    try await CtSupport.sleep(Self.pause)
    #expect(ObsSupport.statementCount(db) == count)
    #expect(db.service(ChangeTracker.self) == nil)

    // A tracker without an active consumer does not poll either.
    let recorder = CtSupport.recorder(on: db)
    let tracker = CtSupport.tracker(db)
    tracker.activityChanged()
    #expect(!tracker.isPolling)
    try await CtSupport.sleep(Self.pause)
    #expect(ObsSupport.statementCount(db) == count)

    // While an observer is registered the statistics move. The first reading is reported, so an observer that
    // includes duplicates yields twice: the initial value and the refetch that follows that reading.
    let rows = Collector(Self.names(db).includingDuplicates())
    try await ObsSupport.eventually { ObsSupport.yieldCount(db) >= 2 }
    await ObsSupport.settle(db)
    #expect(tracker.isPolling)
    #expect(recorder.everythingCount == 1)
    count = ObsSupport.statementCount(db)
    try await ObsSupport.eventually { ObsSupport.statementCount(db) >= count + 5 }

    // Over several intervals, with no write in between, the ticks are the only statements.
    let (_, statements) = try await db.recordingExecutedSQL(allTasks: true) {
      let start = ObsSupport.statementCount(db)
      try await ObsSupport.eventually { ObsSupport.statementCount(db) >= start + 5 }
      await ObsSupport.settle(db)
    }
    #expect(statements.count >= 5)
    #expect(statements.allSatisfy { $0 == "PRAGMA data_version" })
    // `data_version` does not change for this connection: nothing was reported after the first reading.
    #expect(recorder.everythingCount == 1)
    #expect(ObsSupport.yieldCount(db) == 2)
    #expect(rows.values.allSatisfy { $0.isEmpty })

    // After the last observer unregistered the task ends itself at its next tick.
    rows.cancel()
    try await rows.end()
    try await ObsSupport.eventually { !tracker.isPolling }
    count = ObsSupport.statementCount(db)
    try await CtSupport.sleep(Self.pause)
    #expect(ObsSupport.statementCount(db) == count)
  }

  /// Stop and start: an observer that registers before the tick that would have ended the task keeps the same task
  /// (no first reading is reported again); one that registers after it starts a new task, whose first reading is
  /// reported.
  @Test func pollingStopAndStart() async throws {
    let db = try await ObsSupport.open(pollExternalChanges: Self.interval)
    defer { db.close() }
    let recorder = CtSupport.recorder(on: db)
    let tracker = CtSupport.tracker(db)

    let first = Collector(Self.names(db))
    try await first.values(atLeast: 1)
    try await ObsSupport.eventually { recorder.everythingCount == 1 }
    await ObsSupport.settle(db)
    let service = try #require(db.service(ObservationService.self))
    let old = try #require(service.registeredObservers.first)

    // The last observer unregisters and a new one registers in one actor step: no tick can come between.
    let (stream, continuation) = AsyncThrowingStream<[String], any Error>.makeStream(
      bufferingPolicy: .bufferingNewest(1)
    )
    let id = UUID()
    service.unregister(old.id)
    #expect(!service.isActive)
    #expect(tracker.isPolling)
    ObservationService.register(Self.names(db), id: id, continuation: continuation, warningSink: nil, on: db)
    #expect(service.isActive)

    var count = ObsSupport.statementCount(db)
    try await ObsSupport.eventually { ObsSupport.statementCount(db) >= count + 6 }
    await ObsSupport.settle(db)
    // The same task went on: it is still polling and it reported no second first reading.
    #expect(tracker.isPolling)
    #expect(recorder.everythingCount == 1)
    #expect(service.observer(id)?.yields.count == 1)

    // The observer leaves and the task ends at its next tick.
    service.unregister(id)
    try await ObsSupport.eventually { !tracker.isPolling }
    count = ObsSupport.statementCount(db)
    try await CtSupport.sleep(Self.pause)
    #expect(ObsSupport.statementCount(db) == count)
    #expect(recorder.everythingCount == 1)

    // A new observer after that tick starts a new task, and its first reading is reported.
    let third = Collector(Self.names(db))
    try await third.values(atLeast: 1)
    try await ObsSupport.eventually { recorder.everythingCount == 2 }
    #expect(tracker.isPolling)
    count = ObsSupport.statementCount(db)
    try await ObsSupport.eventually { ObsSupport.statementCount(db) >= count + 5 }
    await ObsSupport.settle(db)
    #expect(recorder.everythingCount == 2)

    first.cancel()
    // The stream of the observer registered by hand has to outlive it: a yield to a released stream would
    // unregister the observer.
    withExtendedLifetime(stream) {}
  }

  /// A reading that fails is skipped. In `journal_mode=delete`, `PRAGMA data_version` fails with `SQLITE_BUSY`
  /// while another connection holds the file exclusively.
  @Test func pollingSurvivesAFailedReading() async throws {
    let url = Support.temporaryURL()
    defer { Support.removeDirectory(of: url) }
    var configuration = Support.configuration(Support.runningMigrator())
    configuration.journalMode = .delete
    configuration.busyTimeout = .milliseconds(1)
    var polling = configuration
    polling.pollExternalChanges = Self.interval
    let first = try await Database.open(url: url, configuration: polling)
    defer { first.close() }
    let second = try await Database.open(url: url, configuration: configuration)
    defer { second.close() }

    let recorder = CtSupport.recorder(on: first)
    let tracker = CtSupport.tracker(first)
    let names = Collector(Self.names(first))
    #expect(try await names.values(atLeast: 1) == [[]])
    try await ObsSupport.eventually { recorder.everythingCount == 1 }
    await ObsSupport.settle(first)

    try await second.transaction(kind: .exclusive) { db in
      _ = try await db.insert(User.Draft(name: "outside"))
      // What a tick meets now.
      let busy = await Support.error { _ = try await first.getDataVersion() }
      #expect((busy as? LoomError)?.sqlite == .busy)
      // Several ticks fail while the file is held.
      let count = ObsSupport.statementCount(first)
      try await ObsSupport.eventually { ObsSupport.statementCount(first) >= count + 5 }
      #expect(recorder.everythingCount == 1)
      #expect(tracker.isPolling)
    }

    // Polling did not end: the tick after the release sees the change.
    try await ObsSupport.eventually { names.values.last == ["outside"] }
    #expect(recorder.everythingCount == 2)
    #expect(tracker.isPolling)
    #expect(names.error == nil)
    #expect(!names.isFinished)
  }

  /// The first reading after each start is reported: a commit of another connection between an observer's first
  /// fetch and that reading is not lost.
  @Test func pollingReportsItsFirstReading() async throws {
    let url = Support.temporaryURL()
    defer { Support.removeDirectory(of: url) }
    var configuration = Support.configuration(Support.runningMigrator())
    let second = try await Database.open(url: url, configuration: configuration)
    defer { second.close() }
    configuration.pollExternalChanges = Self.interval
    let first = try await Database.open(url: url, configuration: configuration)
    defer { first.close() }

    // The polling task is held before its first reading.
    var gate = ObservationTestGate.install(.pollingReading, on: first)
    let names = Collector(Self.names(first))
    #expect(try await names.values(atLeast: 1) == [[]])
    try await ObsSupport.eventually { gate.arrivalCount == 1 }
    await ObsSupport.settle(first)
    _ = try await second.insert(User.Draft(name: "one"))
    await ObsSupport.settle(first)
    #expect(names.values == [[]])
    gate.open()
    try await ObsSupport.eventually { names.values.last == ["one"] }

    // Polling stops with the last observer.
    let tracker = CtSupport.tracker(first)
    names.cancel()
    try await names.end()
    try await ObsSupport.eventually { !tracker.isPolling }

    // The same after it started again with a new observer.
    gate = ObservationTestGate.install(.pollingReading, on: first)
    let again = Collector(Self.names(first))
    #expect(try await again.values(atLeast: 1) == [["one"]])
    try await ObsSupport.eventually { gate.arrivalCount == 1 }
    await ObsSupport.settle(first)
    _ = try await second.insert(User.Draft(name: "two"))
    gate.open()
    try await ObsSupport.eventually { again.values.last == ["one", "two"] }
    #expect(tracker.isPolling)
  }

  /// Observation does not keep itself alive. The half with a live object, and the weak reference to the
  /// `LiveRegistry`, are `ChangeTrackerLiveTests.ownership`.
  @Test func ownership() async throws {
    let observed = try await CtSupport.observedDatabase()
    // The test holds no reference to the database; its observer does.
    try await CtSupport.sleep(Self.pause)
    #expect(observed.database.object != nil)
    #expect(observed.tracker.object != nil)
    #expect(observed.service.object != nil)
    #expect(observed.tracker.object?.isPolling == true)

    // The consuming task is cancelled: nothing is left that refers to the database, and `close()` was not called.
    observed.collector.cancel()
    try await observed.collector.end()
    try await ObsSupport.eventually {
      observed.database.object == nil && observed.tracker.object == nil && observed.service.object == nil
    }
  }
}
