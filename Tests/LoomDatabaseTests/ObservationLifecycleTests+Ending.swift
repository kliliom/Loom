import Foundation
@_spi(Testing) import LoomCore
import LoomTesting
import Testing

@testable import Loom

/// Errors and closing (`07-observation.md` §6.5).
extension ObservationLifecycleTests {
  // MARK: Error terminates (rule 23)

  @Test func errorTerminates() async throws {
    let db = try await ObsSupport.open()
    defer { db.close() }
    let fetches = OlCounter()
    let counts = Collector(
      db.observe { db in
        if fetches.increment() == 2 {
          throw OlFailure()
        }
        return try await db.from(User.self).fetchCount()
      }
    )
    #expect(try await counts.values(atLeast: 1) == [0])
    await ObsSupport.settle(db)

    _ = try await db.insert(User.Draft(name: "ada"))
    try await counts.end()
    #expect(counts.error as? OlFailure == OlFailure())
    #expect(counts.values == [0])
    // The stream is finished in the actor step that removes the observer.
    #expect(db.service(ObservationService.self)?.observerCount == 0)
    #expect(!ObsSupport.isActive(db))

    // The observer does not retry.
    await ObsSupport.settle(db)
    let statements = ObsSupport.statementCount(db)
    _ = try await db.insert(User.Draft(name: "bob"))
    await ObsSupport.settle(db)
    #expect(fetches.value == 2)
    #expect(ObsSupport.statementCount(db) == statements + 1)
  }

  @Test func errorOfTheInitialFetchTerminates() async throws {
    let db = try await ObsSupport.open()
    defer { db.close() }
    let rows = Collector(
      db.observe { db in
        try await db.query(raw: #"SELECT "nothing" FROM "ol_missing""#) { stmt, index, _ in
          try Int.column(of: stmt, at: &index)
        }
      }
    )
    try await rows.end()
    #expect(rows.values.isEmpty)
    let error = try #require(rows.error as? LoomError)
    #expect(error.message.contains("no such table: ol_missing"))
    #expect(db.service(ObservationService.self)?.observerCount == 0)
  }

  /// After the error the iterator is over: every later `next()` returns `nil`.
  @Test func iteratorReturnsNilAfterItsError() async throws {
    let db = try await ObsSupport.open()
    defer { db.close() }
    let observation = db.observe { _ -> Int in throw OlFailure() }
    var iterator = observation.makeAsyncIterator()
    do {
      _ = try await iterator.next()
      Issue.record("next() returned")
    } catch {
      #expect(error is OlFailure)
    }
    let second = try await iterator.next()
    let third = try await iterator.next()
    #expect(second == nil && third == nil)
  }

  // MARK: Unbound query (rule 24)

  @Test func unboundQueryEndsWithUnboundQuery() async throws {
    let db = try await ObsSupport.open()
    defer { db.close() }
    let observation = UserFile.all().observe()
    #expect(observation.database == nil)

    let rows = Collector(observation)
    try await rows.end()
    #expect(rows.values.isEmpty)
    #expect(rows.error as? LoomORMError == .unboundQuery)

    // The first `next()` throws; the stream is over afterwards.
    var iterator = observation.makeAsyncIterator()
    do {
      _ = try await iterator.next()
      Issue.record("next() returned")
    } catch {
      #expect(error as? LoomORMError == .unboundQuery)
    }
    let second = try await iterator.next()
    #expect(second == nil)

    // No service is created, on no database. `on:` binds the same query.
    #expect(db.service(ObservationService.self) == nil)
    #expect(db.service(ChangeTracker.self) == nil)
    #expect(!db.isChangeTrackingInstalled)
    let bound = Collector(UserFile.all().observe(on: db))
    #expect(try await bound.values(atLeast: 1) == [[]])
    #expect(db.service(ObservationService.self) != nil)
    bound.cancel()
  }

  // MARK: Close ends streams (rule 25)

  /// RelationalSwift "cleans up after service shutdown".
  @Test func closeEndsEveryStream() async throws {
    let db = try await ObsSupport.open()
    let ada = try await db.insert(User.Draft(name: "ada"))
    let names = Collector(db.observe { db in try await OlSupport.names(db) })
    let one = Collector(db.observe(User.self, id: ada.id))
    let files = Collector(db.from(UserFile.self).observe().includingDuplicates())
    let events = Collector(db.from(CustomerEvent.self).observe())
    try await names.values(atLeast: 1)
    try await one.values(atLeast: 1)
    try await files.values(atLeast: 1)
    try await events.values(atLeast: 1)
    await ObsSupport.settle(db)
    let service = try #require(db.service(ObservationService.self))
    #expect(service.observerCount == 4)

    db.close()
    // `shutdown()` has finished the streams and removed the observers before `close()` returned.
    #expect(service.observerCount == 0)
    #expect(db.service(ObservationService.self) == nil)
    #expect(db.service(ChangeTracker.self) == nil)
    #expect(!db.isChangeTrackingInstalled)

    try await names.end()
    try await one.end()
    try await files.end()
    try await events.end()
    #expect(names.error == nil && one.error == nil && files.error == nil && events.error == nil)
    #expect(names.values == [["ada"]])
    #expect(one.values == [ada])
    #expect(files.values.count == 1)
    #expect(events.values.count == 1)
  }

  /// A refetch is suspended inside its transaction when `close()` runs. Its next statement fails
  /// with `.databaseClosed`; the result is dropped with the observer, and nothing is thrown.
  @Test func closeWithARefetchInFlight() async throws {
    let db = try await ObsSupport.open()
    let fetches = OlCounter()
    let entered = OlGate()
    let hold = OlGate()
    defer { hold.open() }
    let failure = OlBox<(any Error)?>(nil)
    let names = Collector(
      db.observe { db in
        if fetches.increment() == 2 {
          entered.open()
          await hold.wait()
        }
        do {
          return try await OlSupport.names(db)
        } catch {
          failure.value = error
          throw error
        }
      }
    )
    #expect(try await names.values(atLeast: 1) == [[]])
    await ObsSupport.settle(db)
    let service = try #require(db.service(ObservationService.self))

    _ = try await db.insert(User.Draft(name: "ada"))
    await entered.wait()
    db.close()
    try await names.end()
    #expect(names.error == nil)
    #expect(names.values == [[]])

    hold.open()
    await service.idle()
    // The fetch went on after `close()` and failed; its task was cancelled by `shutdown()`.
    let error = try #require(failure.value)
    #expect(error is CancellationError || isDatabaseClosed(error))
    #expect(names.error == nil)
    #expect(names.values == [[]])
    #expect(service.observerCount == 0)
  }

  /// The same with a fetch whose statements all ran before `close()`: its transaction can no
  /// longer commit, and the value it read is dropped.
  @Test func closeWithAFetchThatHasReadItsRows() async throws {
    let db = try await ObsSupport.open()
    let entered = OlGate()
    let hold = OlGate()
    defer { hold.open() }
    let names = Collector(
      db.observe { db in
        let names = try await OlSupport.names(db)
        entered.open()
        await hold.wait()
        return names
      }
    )
    await entered.wait()
    let service = try #require(db.service(ObservationService.self))
    db.close()
    hold.open()
    try await names.end()
    await service.idle()
    #expect(names.error == nil)
    #expect(names.values.isEmpty)
    #expect(service.yieldCount == 0)
  }

  /// A refetch that was scheduled and has not reached the actor when `close()` runs.
  @Test func closeWithARefetchThatHasNotStarted() async throws {
    let db = try await ObsSupport.open()
    let fetches = OlCounter()
    let names = Collector(
      db.observe { db in
        fetches.increment()
        return try await OlSupport.names(db)
      }
    )
    try await names.values(atLeast: 1)
    await ObsSupport.settle(db)
    let service = try #require(db.service(ObservationService.self))

    // One synchronous stretch: the fetch task exists and cannot have run.
    db.notifyChanges(in: User.self)
    db.close()

    try await names.end()
    await service.idle()
    #expect(names.error == nil)
    #expect(names.values == [[]])
    #expect(fetches.value == 1)
  }

  /// LoomCore's failed-rollback path calls `close()` from inside the transaction scope whose
  /// `ROLLBACK` failed, with that transaction's changes buffered and other tasks waiting at the
  /// gate. A `ROLLBACK` that fails cannot be produced in a test, so the same call is made from
  /// inside a `write {}` body that then throws.
  @Test func shutdownFromInsideATransactionScopeEndsStreams() async throws {
    let db = try await ObsSupport.open()
    let fetches = OlCounter()
    let names = Collector(
      db.observe { db in
        fetches.increment()
        return try await OlSupport.names(db)
      }
    )
    let counts = Collector(db.observe { db in try await db.from(File.self).fetchCount() }.includingDuplicates())
    #expect(try await names.values(atLeast: 1) == [[]])
    #expect(try await counts.values(atLeast: 1) == [0])
    await ObsSupport.settle(db)
    let service = try #require(db.service(ObservationService.self))
    let tracker = try #require(db.service(ChangeTracker.self))

    await #expect(throws: OlFailure.self) {
      try await db.write { db in
        _ = try await db.insert(User.Draft(name: "ada"))
        // A refetch that waits at the gate for this scope.
        db.notifyChanges(in: File.self)
        #expect(!tracker.buffer.frames[0].isEmpty)
        db.close()
        throw OlFailure()
      }
    }
    try await names.end()
    try await counts.end()
    await service.idle()
    #expect(names.error == nil && counts.error == nil)
    #expect(names.values == [[]])
    #expect(counts.values == [0])
    #expect(fetches.value == 1)
    #expect(service.observerCount == 0)
    #expect(!tracker.isPolling)
    #expect(db.service(ObservationService.self) == nil)
    #expect(db.service(ChangeTracker.self) == nil)
    #expect(!db.isChangeTrackingInstalled)
  }

  /// `shutdownService`, which is how any one service is removed, ends the streams as well.
  @Test func shutdownOfTheServiceEndsStreams() async throws {
    let db = try await ObsSupport.open()
    defer { db.close() }
    let names = Collector(db.observe { db in try await OlSupport.names(db) })
    try await names.values(atLeast: 1)
    await ObsSupport.settle(db)

    db.shutdownService(ObservationService.self)
    try await names.end()
    #expect(names.error == nil)
    #expect(names.values == [[]])
  }

  // MARK: Closed database (rule 26)

  @Test func subscribingAfterCloseEndsWithoutAValue() async throws {
    let db = try await ObsSupport.open()
    let ada = try await db.insert(User.Draft(name: "ada"))
    db.close()

    let fetches = OlCounter()
    let names = Collector(
      db.observe { db in
        fetches.increment()
        return try await OlSupport.names(db)
      }
    )
    let one = Collector(db.observe(User.self, id: ada.id))
    let rows = Collector(db.from(User.self).observe())
    try await names.end()
    try await one.end()
    try await rows.end()
    #expect(names.values.isEmpty && one.values.isEmpty && rows.values.isEmpty)
    #expect(names.error == nil && one.error == nil && rows.error == nil)
    #expect(fetches.value == 0)
    #expect(db.service(ObservationService.self) == nil)
    #expect(db.service(ChangeTracker.self) == nil)
    #expect(!db.isChangeTrackingInstalled)
  }

  /// `close()` runs between `makeAsyncIterator()` and the registration: the consumer cannot tell
  /// this from the case above, and gets the same end.
  @Test func closeBeforeTheRegistrationEndsWithoutAValue() async throws {
    let db = try await ObsSupport.open()
    let registration = ObservationTestGate.install(.registration, on: db)
    defer { registration.open() }
    let fetches = OlCounter()
    let names = Collector(
      db.observe { db in
        fetches.increment()
        return try await OlSupport.names(db)
      }
    )
    await registration.arrived(1)
    #expect(db.service(ObservationService.self) == nil)
    db.close()
    registration.open()

    try await names.end()
    #expect(names.values.isEmpty)
    #expect(names.error == nil)
    #expect(fetches.value == 0)
    // The registration removed the two services it created before it finished the stream.
    #expect(db.service(ObservationService.self) == nil)
    #expect(db.service(ChangeTracker.self) == nil)
    #expect(!db.isChangeTrackingInstalled)
  }

  /// A database that had observers, was closed, and is subscribed to again.
  @Test func subscribingAgainAfterCloseEndsWithoutAValue() async throws {
    let db = try await ObsSupport.open()
    let first = Collector(db.observe { db in try await OlSupport.names(db) })
    try await first.values(atLeast: 1)
    db.close()
    try await first.end()

    let second = Collector(db.observe { db in try await OlSupport.names(db) })
    try await second.end()
    #expect(second.values.isEmpty)
    #expect(second.error == nil)
    #expect(db.service(ObservationService.self) == nil)
    #expect(db.service(ChangeTracker.self) == nil)

    // `notifyChanges` on a closed database is a no-op (§8).
    db.notifyChanges(in: User.self)
    #expect(db.service(ChangeTracker.self) == nil)
  }

  // MARK: Interrupt (rule 23)

  /// `Database.interrupt()` hits the statement a refetch is inside. The statement runs
  /// synchronously on `DatabaseActor`, so the interrupt comes from a task outside it.
  @Test func interruptEndsTheObservationWithItsError() async throws {
    let db = try await ObsSupport.open()
    defer { db.close() }
    let fetches = OlCounter()
    let running = OlGate()
    let statement = OlInterruptTarget()
    let counts = Collector(
      db.observe { db in
        let count = try await db.from(User.self).fetchCount()
        if fetches.increment() == 2 {
          running.open()
          defer { statement.finish() }
          // Counts for many seconds unless it is interrupted.
          _ = try await db.query(
            raw: """
              WITH RECURSIVE "c"("x") AS (SELECT 1 UNION ALL SELECT "x" + 1 FROM "c" WHERE "x" < 400000000)
              SELECT count(*) FROM "c"
              """
          ) { stmt, index, _ in try Int.column(of: stmt, at: &index) }
        }
        return count
      }
    )
    #expect(try await counts.values(atLeast: 1) == [0])
    await ObsSupport.settle(db)

    let interrupter = Task.detached {
      await running.wait()
      // An interrupt that arrives before the statement started is forgotten by SQLite, so the
      // call is repeated until the statement has ended, and not once after that.
      while statement.interruptUnlessFinished(db) {
        try? await Task.sleep(for: .microseconds(200))
      }
    }
    _ = try await db.insert(User.Draft(name: "ada"))
    try await counts.end(timeout: .seconds(120))
    await interrupter.value

    let error = try #require(counts.error as? LoomError)
    #expect(error.sqlite == .interrupt)
    #expect(counts.values == [0])
    #expect(db.service(ObservationService.self)?.observerCount == 0)

    // The connection is intact and the observer does not retry.
    await ObsSupport.settle(db)
    _ = try await db.insert(User.Draft(name: "bob"))
    await ObsSupport.settle(db)
    #expect(fetches.value == 2)
    #expect(try await OlSupport.names(db) == ["ada", "bob"])
  }
}

/// Serialises `Database.interrupt()` with the end of the statement it is meant for.
final class OlInterruptTarget: @unchecked Sendable {
  private let lock = NSLock()
  private var finished = false

  func finish() {
    lock.withLock { finished = true }
  }

  /// Interrupts `db` and returns `true`, unless the statement has ended.
  func interruptUnlessFinished(_ db: Database) -> Bool {
    lock.withLock {
      if finished {
        return false
      }
      db.interrupt()
      return true
    }
  }
}
