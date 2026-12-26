import Foundation
@_spi(Testing) import LoomCore
import LoomTesting
import Testing

@testable import Loom

/// The slow consumer of §6.4 rule 21 and the escape hatches of §6.8 (`07-observation.md`).
extension ObservationLifecycleTests {
  // MARK: Slow consumer, value restored

  /// Renames user 1 and waits until the refetch that follows has yielded.
  private static func rename(_ id: User.ID, to name: String, on db: Database) async throws {
    _ = try await db.update(User.self, id: id) { $0.name = .set(name) }
    await ObsSupport.settle(db)
  }

  @Test func slowConsumerDoesNotReadARestoredValueTwice() async throws {
    let db = try await ObsSupport.open()
    defer { db.close() }
    let user = try await db.insert(User.Draft(name: "A"))
    let consumer = OlSteppedConsumer(db.observe { db in try await db.find(User.self, id: user.id)?.name })
    defer { consumer.stop() }

    consumer.allow()
    #expect(try await consumer.values(atLeast: 1) == ["A"])
    await ObsSupport.settle(db)
    #expect(ObsSupport.yieldCount(db) == 1)

    // The consumer is held. B is yielded and never read; A takes its place in the buffer.
    try await Self.rename(user.id, to: "B", on: db)
    try await Self.rename(user.id, to: "A", on: db)
    #expect(ObsSupport.yieldCount(db) == 3)

    // Released, it finds A, which it read last, and receives nothing.
    consumer.allow()
    try await consumer.reading(2)
    #expect(consumer.values == ["A"])
    try await Self.rename(user.id, to: "C", on: db)
    #expect(try await consumer.values(atLeast: 2) == ["A", "C"])

    // Held again: D, then C again.
    try await Self.rename(user.id, to: "D", on: db)
    try await Self.rename(user.id, to: "C", on: db)
    #expect(ObsSupport.yieldCount(db) == 6)
    consumer.allow()
    try await consumer.reading(3)
    #expect(consumer.values == ["A", "C"])
    try await Self.rename(user.id, to: "E", on: db)
    #expect(try await consumer.values(atLeast: 3) == ["A", "C", "E"])
    #expect(ObsSupport.yieldCount(db) == 7)
  }

  /// The same commits with `includingDuplicates()`: both comparisons are off, and the buffer of
  /// one element is what remains (`.bufferingNewest(1)`): B and D are never read.
  @Test func slowConsumerIncludingDuplicatesReadsTheRestoredValue() async throws {
    let db = try await ObsSupport.open()
    defer { db.close() }
    let user = try await db.insert(User.Draft(name: "A"))
    let observation = db.observe { db in try await db.find(User.self, id: user.id)?.name }
    let consumer = OlSteppedConsumer(observation.includingDuplicates())
    defer { consumer.stop() }

    consumer.allow()
    #expect(try await consumer.values(atLeast: 1) == ["A"])
    await ObsSupport.settle(db)

    try await Self.rename(user.id, to: "B", on: db)
    try await Self.rename(user.id, to: "A", on: db)
    consumer.allow()
    #expect(try await consumer.values(atLeast: 2) == ["A", "A"])

    consumer.allow()
    try await consumer.reading(3)
    #expect(consumer.values == ["A", "A"])
    try await Self.rename(user.id, to: "C", on: db)
    #expect(try await consumer.values(atLeast: 3) == ["A", "A", "C"])

    try await Self.rename(user.id, to: "D", on: db)
    try await Self.rename(user.id, to: "C", on: db)
    consumer.allow()
    #expect(try await consumer.values(atLeast: 4) == ["A", "A", "C", "C"])

    consumer.allow()
    try await consumer.reading(5)
    #expect(consumer.values == ["A", "A", "C", "C"])
    try await Self.rename(user.id, to: "E", on: db)
    #expect(try await consumer.values(atLeast: 5) == ["A", "A", "C", "C", "E"])
    #expect(ObsSupport.yieldCount(db) == 7)
  }

  /// A slow consumer sees the latest value only: the producer never waits for it (rule 39).
  @Test func slowConsumerSeesTheLatestValueOnly() async throws {
    let db = try await ObsSupport.open()
    defer { db.close() }
    let consumer = OlSteppedConsumer(db.observe { db in try await db.from(User.self).fetchCount() })
    defer { consumer.stop() }
    consumer.allow()
    #expect(try await consumer.values(atLeast: 1) == [0])
    await ObsSupport.settle(db)

    for index in 1...20 {
      _ = try await db.insert(User.Draft(name: "user \(index)"))
      await ObsSupport.settle(db)
    }
    #expect(ObsSupport.yieldCount(db) == 21)
    consumer.allow()
    #expect(try await consumer.values(atLeast: 2) == [0, 20])
  }

  // MARK: notifyChanges (rule 31)

  @Test func notifyChangesReachesTheObserversOfItsTables() async throws {
    let db = try await ObsSupport.open()
    defer { db.close() }
    let files = Collector(db.from(UserFile.self).observe().includingDuplicates())
    let users = Collector(db.from(User.self).observe().includingDuplicates())
    let events = Collector(db.from(CustomerEvent.self).observe().includingDuplicates())
    try await files.values(atLeast: 1)
    try await users.values(atLeast: 1)
    try await events.values(atLeast: 1)
    await ObsSupport.settle(db)
    #expect(ObsSupport.yieldCount(db) == 3)
    var statements = ObsSupport.statementCount(db)

    // One refetch, of the `user_file` observer; the call itself runs no statement.
    db.notifyChanges(tables: ["user_file"])
    await ObsSupport.settle(db)
    #expect(try await files.values(atLeast: 2).count == 2)
    #expect(ObsSupport.yieldCount(db) == 4)
    #expect(ObsSupport.statementCount(db) == statements + 1)
    #expect(users.count == 1)
    #expect(events.count == 1)
    statements += 1

    // `notifyChanges(in:)` is the same call.
    db.notifyChanges(in: UserFile.self)
    await ObsSupport.settle(db)
    #expect(try await files.values(atLeast: 3).count == 3)
    #expect(ObsSupport.yieldCount(db) == 5)
    #expect(ObsSupport.statementCount(db) == statements + 1)
    #expect(users.count == 1)
    #expect(events.count == 1)
    statements += 1

    // A view observer is reached through the view's name, which no row change ever carries.
    db.notifyChanges(tables: ["v_custom_data"])
    await ObsSupport.settle(db)
    #expect(try await events.values(atLeast: 2).count == 2)
    #expect(ObsSupport.yieldCount(db) == 6)
    #expect(ObsSupport.statementCount(db) == statements + 1)
    statements += 1

    // The same through the record type of the view, and through its base table.
    db.notifyChanges(in: CustomerEvent.self)
    await ObsSupport.settle(db)
    #expect(try await events.values(atLeast: 3).count == 3)
    db.notifyChanges(in: Attributes.self)
    await ObsSupport.settle(db)
    #expect(try await events.values(atLeast: 4).count == 4)
    #expect(ObsSupport.yieldCount(db) == 8)
    statements += 2

    // Several tables in one call are one batch: one refetch per observer reached.
    db.notifyChanges(in: UserFile.self, User.self)
    await ObsSupport.settle(db)
    #expect(try await files.values(atLeast: 4).count == 4)
    #expect(try await users.values(atLeast: 2).count == 2)
    #expect(ObsSupport.yieldCount(db) == 10)
    #expect(ObsSupport.statementCount(db) == statements + 2)
    statements += 2

    // A table nobody observes, and no table at all.
    db.notifyChanges(tables: ["file"])
    db.notifyChanges(tables: ["ol_no_such_table"])
    db.notifyChanges(tables: [])
    await ObsSupport.settle(db)
    #expect(ObsSupport.yieldCount(db) == 10)
    #expect(ObsSupport.statementCount(db) == statements)
    #expect(files.count == 4 && users.count == 2 && events.count == 4)
  }

  /// A deduplicating observer refetches and, the rows being the same, delivers nothing.
  @Test func notifyChangesRefetchesADeduplicatingObserverSilently() async throws {
    let db = try await ObsSupport.open()
    defer { db.close() }
    let files = Collector(db.from(UserFile.self).observe())
    try await files.values(atLeast: 1)
    await ObsSupport.settle(db)
    let statements = ObsSupport.statementCount(db)

    db.notifyChanges(in: UserFile.self)
    await ObsSupport.settle(db)
    #expect(ObsSupport.statementCount(db) == statements + 1)
    #expect(ObsSupport.yieldCount(db) == 1)
    #expect(files.count == 1)
  }

  /// The call takes effect immediately, also inside a transaction; the refetch waits for the
  /// scope and reads what it committed.
  @Test func notifyChangesInsideATransactionRefetchesAfterIt() async throws {
    let db = try await ObsSupport.open()
    defer { db.close() }
    let fetches = OlCounter()
    let names = Collector(
      db.observe { db in
        fetches.increment()
        return try await db.from(File.self).order(\.path).fetch().map(\.path)
      }
    )
    try await names.values(atLeast: 1)
    await ObsSupport.settle(db)

    try await db.write { db in
      db.notifyChanges(in: File.self)
      try await OlSupport.letActorDrain()
      #expect(fetches.value == 1)
      _ = try await db.insert(File.Draft(path: "a"))
    }
    await ObsSupport.settle(db)
    #expect(try await names.values(atLeast: 2) == [[], ["a"]])
    // The notification started the refetch; the commit found it in flight and marked it.
    #expect((2...3).contains(fetches.value))
    #expect(ObsSupport.yieldCount(db) == 2)
  }

  @Test func notifyChangesWithoutObserversCreatesNothing() async throws {
    let db = try await ObsSupport.open()
    defer { db.close() }
    let statements = ObsSupport.statementCount(db)
    db.notifyChanges(tables: ["user_file"])
    db.notifyChanges(tables: ["v_custom_data", "USER"])
    db.notifyChanges(in: UserFile.self, CustomerEvent.self)
    #expect(db.service(ChangeTracker.self) == nil)
    #expect(db.service(ObservationService.self) == nil)
    #expect(!db.isChangeTrackingInstalled)
    #expect(ObsSupport.statementCount(db) == statements)
  }

  /// After the last observer is gone the tracker stays, and a notification refetches nothing.
  @Test func notifyChangesAfterTheLastObserverRunsNoFetch() async throws {
    let db = try await ObsSupport.open()
    defer { db.close() }
    let users = Collector(db.from(User.self).observe().includingDuplicates())
    try await users.values(atLeast: 1)
    users.cancel()
    try await users.end()
    try await ObsSupport.eventually { !ObsSupport.isActive(db) }
    await ObsSupport.settle(db)

    let statements = ObsSupport.statementCount(db)
    db.notifyChanges(in: User.self)
    await ObsSupport.settle(db)
    #expect(ObsSupport.statementCount(db) == statements)
    #expect(ObsSupport.yieldCount(db) == 1)
  }

  // MARK: data_version polling (rule 32)

  /// Two `Database` instances on one file.
  private static func openPair(
    pollExternalChanges: Duration?
  ) async throws -> (first: Database, second: Database, url: URL) {
    let url = Support.temporaryURL()
    var configuration = Support.configuration(Support.runningMigrator())
    configuration.pollExternalChanges = pollExternalChanges
    let first = try await Database.open(url: url, configuration: configuration)
    let second = try await Database.open(url: url, configuration: Support.configuration(Support.runningMigrator()))
    return (first, second, url)
  }

  @Test func pollingDeliversACommitOfAnotherConnection() async throws {
    let (first, second, url) = try await Self.openPair(pollExternalChanges: .milliseconds(20))
    defer {
      first.close()
      second.close()
      Support.removeDirectory(of: url)
    }
    let names = Collector(first.observe { db in try await OlSupport.names(db) })
    #expect(try await names.values(atLeast: 1) == [[]])
    #expect(first.service(ChangeTracker.self)?.isPolling == true)
    // The second connection observes nothing and polls nothing.
    #expect(second.service(ChangeTracker.self) == nil)

    _ = try await second.insert(User.Draft(name: "outside"))
    #expect(try await names.values(atLeast: 2) == [[], ["outside"]])

    _ = try await second.insert(User.Draft(name: "again"))
    #expect(try await names.values(atLeast: 3).last == ["outside", "again"])

    // This connection's own commits arrive through the hooks, as ever.
    _ = try await first.insert(User.Draft(name: "inside"))
    #expect(try await names.values(atLeast: 4).last == ["outside", "again", "inside"])

    // Polling ends with the last observer.
    names.cancel()
    try await names.end()
    try await ObsSupport.eventually { first.service(ChangeTracker.self)?.isPolling == false }
  }

  @Test func withoutPollingACommitOfAnotherConnectionIsNotSeen() async throws {
    let (first, second, url) = try await Self.openPair(pollExternalChanges: nil)
    defer {
      first.close()
      second.close()
      Support.removeDirectory(of: url)
    }
    let names = Collector(first.observe { db in try await OlSupport.names(db) })
    #expect(try await names.values(atLeast: 1) == [[]])
    await ObsSupport.settle(first)
    #expect(first.service(ChangeTracker.self)?.isPolling == false)
    let statements = ObsSupport.statementCount(first)

    _ = try await second.insert(User.Draft(name: "outside"))
    // Nothing on the first connection can notice; give a task that should not exist its time.
    try await Task.sleep(for: .milliseconds(150))
    await ObsSupport.settle(first)
    #expect(ObsSupport.statementCount(first) == statements)
    #expect(ObsSupport.yieldCount(first) == 1)
    #expect(names.values == [[]])
    #expect(first.service(ChangeTracker.self)?.isPolling == false)

    // The escape hatch for exactly this case delivers the row.
    first.notifyChanges(in: User.self)
    #expect(try await names.values(atLeast: 2) == [[], ["outside"]])
  }

  /// `close()` ends polling together with the streams.
  @Test func closeEndsPolling() async throws {
    let (first, second, url) = try await Self.openPair(pollExternalChanges: .milliseconds(5))
    defer {
      second.close()
      Support.removeDirectory(of: url)
    }
    let names = Collector(first.observe { db in try await OlSupport.names(db) })
    try await names.values(atLeast: 1)
    let tracker = try #require(first.service(ChangeTracker.self))
    #expect(tracker.isPolling)

    first.close()
    #expect(!tracker.isPolling)
    try await names.end()
    #expect(names.error == nil)

    // A commit from outside reaches nobody, and nothing throws in the task that polled.
    _ = try await second.insert(User.Draft(name: "outside"))
    try await Task.sleep(for: .milliseconds(50))
    #expect(names.values == [[]])
    #expect(!tracker.isPolling)
    #expect(first.service(ChangeTracker.self) == nil)
  }
}
