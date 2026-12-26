import Foundation
@_spi(Testing) import LoomCore
import LoomTesting
import Testing

@testable import Loom

/// The lifecycle half of `ObservationServiceTests` (`07-observation.md` §11): how a subscription
/// starts and ends, in every order Loom's detached tasks can reach `DatabaseActor`.
///
/// This file holds the terminations of §6.1 rule 5. Errors and closing are in
/// `ObservationLifecycleTests+Ending.swift`, transactions in `+Transactions.swift`, the escape
/// hatches of §6.8 in `+EscapeHatches.swift`.
@DatabaseActor
@Suite struct ObservationLifecycleTests {
  // MARK: Cancellation unregisters

  /// RelationalSwift "can be cancelled".
  @Test func cancellationUnregisters() async throws {
    let db = try await ObsSupport.open()
    defer { db.close() }
    _ = try await db.insert(User.Draft(name: "ada"))
    let fetches = OlCounter()
    let names = Collector(
      db.observe { db in
        fetches.increment()
        return try await OlSupport.names(db)
      }
    )
    #expect(try await names.values(atLeast: 1) == [["ada"]])
    #expect(ObsSupport.isActive(db))

    names.cancel()
    try await names.end()
    #expect(names.error == nil)
    try await ObsSupport.eventually { !ObsSupport.isActive(db) }
    #expect(db.service(ObservationService.self)?.observerCount == 0)

    // No further fetch runs for it and nothing is emitted.
    await ObsSupport.settle(db)
    let statements = ObsSupport.statementCount(db)
    let yields = ObsSupport.yieldCount(db)
    _ = try await db.insert(User.Draft(name: "bob"))
    await ObsSupport.settle(db)
    #expect(ObsSupport.statementCount(db) == statements + 1)
    #expect(ObsSupport.yieldCount(db) == yields)
    #expect(fetches.value == 1)
    #expect(names.values == [["ada"]])
    // Change tracking stays installed until `close()` (§7).
    #expect(db.isChangeTrackingInstalled)
  }

  /// RelationalSwift "cancelled before first event": the consumer is gone before the registration
  /// reached the actor, so nothing is registered and nothing is created.
  @Test func cancelledBeforeFirstEventRegistersNothing() async throws {
    let db = try await ObsSupport.open()
    defer { db.close() }
    let registration = ObservationTestGate.install(.registration, on: db)
    defer { registration.open() }
    let fetches = OlCounter()
    let released: OlWeak
    do {
      let tracked = OlSupport.tracked(on: db) { db in
        fetches.increment()
        return try await OlSupport.names(db)
      }
      released = tracked.released
      let names = Collector(tracked.observation)
      await registration.arrived(1)
      names.cancel()
      try await names.end()
      #expect(names.values.isEmpty)
      #expect(names.error == nil)
    }
    registration.open()
    try await OlSupport.released(released)

    #expect(db.service(ObservationService.self) == nil)
    #expect(db.service(ChangeTracker.self) == nil)
    #expect(!db.isChangeTrackingInstalled)
    let statements = ObsSupport.statementCount(db)
    _ = try await db.insert(User.Draft(name: "ada"))
    #expect(ObsSupport.statementCount(db) == statements + 1)
    #expect(fetches.value == 0)
  }

  /// The same without a gate: whichever of registration, first fetch and cancellation comes
  /// first, no observer stays behind.
  @Test func cancelledAtOnceLeavesNoObserver() async throws {
    let db = try await ObsSupport.open()
    defer { db.close() }
    let fetches = OlCounter()
    let released: OlWeak
    do {
      let tracked = OlSupport.tracked(on: db) { db in
        fetches.increment()
        return try await OlSupport.names(db)
      }
      released = tracked.released
      let names = Collector(tracked.observation)
      names.cancel()
      try await names.end()
      // A cancelled consumer still receives a value that was buffered already.
      #expect(names.values.count <= 1)
      #expect(names.error == nil)
    }
    try await OlSupport.released(released)
    await ObsSupport.settle(db)
    #expect(!ObsSupport.isActive(db))

    let count = fetches.value
    #expect(count <= 1)
    let statements = ObsSupport.statementCount(db)
    _ = try await db.insert(User.Draft(name: "ada"))
    await ObsSupport.settle(db)
    #expect(fetches.value == count)
    #expect(ObsSupport.statementCount(db) == statements + 1)
  }

  /// A cancellation that arrives while the observer's fetch is running: the fetch task is
  /// cancelled, its result is dropped, and no second fetch starts.
  @Test func cancellationDuringAFetchDropsItsResult() async throws {
    let db = try await ObsSupport.open()
    defer { db.close() }
    let fetches = OlCounter()
    let entered = OlGate()
    let hold = OlGate()
    defer { hold.open() }
    let released: OlWeak
    do {
      let tracked = OlSupport.tracked(on: db) { db in
        fetches.increment()
        entered.open()
        await hold.wait()
        return try await OlSupport.names(db)
      }
      released = tracked.released
      let names = Collector(tracked.observation)
      await entered.wait()
      #expect(ObsSupport.isActive(db))

      names.cancel()
      try await names.end()
      #expect(names.values.isEmpty)
      #expect(names.error == nil)
      // The unregistration does not wait for the fetch: it needs no transaction.
      try await ObsSupport.eventually { !ObsSupport.isActive(db) }
    }
    hold.open()
    try await OlSupport.released(released)
    await ObsSupport.settle(db)
    #expect(!ObsSupport.isActive(db))
    #expect(ObsSupport.yieldCount(db) == 0)

    _ = try await db.insert(User.Draft(name: "ada"))
    await ObsSupport.settle(db)
    #expect(fetches.value == 1)
  }

  // MARK: Iterator drop unregisters

  @Test func iteratorDropUnregisters() async throws {
    let db = try await ObsSupport.open()
    defer { db.close() }
    _ = try await db.insert(User.Draft(name: "ada"))
    let fetches = OlCounter()
    let observation = db.observe { db in
      fetches.increment()
      return try await OlSupport.names(db)
    }

    // The `for` loop breaks; nothing is cancelled.
    let first = try await Task.detached {
      for try await names in observation {
        return Optional(names)
      }
      return nil
    }.value
    #expect(first == ["ada"])
    try await ObsSupport.eventually { !ObsSupport.isActive(db) }

    await ObsSupport.settle(db)
    let statements = ObsSupport.statementCount(db)
    let yields = ObsSupport.yieldCount(db)
    _ = try await db.insert(User.Draft(name: "bob"))
    await ObsSupport.settle(db)
    #expect(ObsSupport.statementCount(db) == statements + 1)
    #expect(ObsSupport.yieldCount(db) == yields)
    #expect(fetches.value == 1)
  }

  /// Each iterator is a subscription of its own: dropping one leaves the other registered.
  @Test func droppingOneIteratorKeepsTheOther() async throws {
    let db = try await ObsSupport.open()
    defer { db.close() }
    let observation = db.observe { db in try await OlSupport.names(db) }
    let kept = Collector(observation)
    try await kept.values(atLeast: 1)

    var dropped: ValueObservation<[String]>.AsyncIterator? = observation.makeAsyncIterator()
    let read = try await dropped?.next()
    #expect(read == [])
    #expect(db.service(ObservationService.self)?.observerCount == 2)
    dropped = nil
    try await ObsSupport.eventually { db.service(ObservationService.self)?.observerCount == 1 }

    _ = try await db.insert(User.Draft(name: "ada"))
    #expect(try await kept.values(atLeast: 2).last == ["ada"])
    await ObsSupport.settle(db)
    #expect(ObsSupport.yieldCount(db) == 3)
  }

  // MARK: Termination before registration

  /// 300 iterators are created and dropped in one synchronous stretch on `DatabaseActor`: no
  /// registration and no unregistration can run before the last one is gone, and afterwards
  /// 600 tasks arrive in whatever order the scheduler picks.
  @Test func iteratorsDroppedWhileTheActorIsBusy() async throws {
    let db = try await ObsSupport.open()
    defer { db.close() }
    let fetches = OlCounter()
    let released: OlWeak
    do {
      let tracked = OlSupport.tracked(on: db) { db in
        fetches.increment()
        return try await OlSupport.names(db)
      }
      released = tracked.released
      for _ in 0..<300 {
        _ = tracked.observation.makeAsyncIterator()
      }
      #expect(db.service(ObservationService.self) == nil)
    }
    try await OlSupport.released(released)
    await ObsSupport.settle(db)
    #expect(!ObsSupport.isActive(db))

    let count = fetches.value
    let statements = ObsSupport.statementCount(db)
    _ = try await db.insert(User.Draft(name: "ada"))
    await ObsSupport.settle(db)
    #expect(fetches.value == count)
    #expect(ObsSupport.statementCount(db) == statements + 1)
  }

  /// 300 consumer tasks are cancelled before they reach `for try await`.
  @Test func consumersCancelledBeforeTheyIterate() async throws {
    let db = try await ObsSupport.open()
    defer { db.close() }
    let fetches = OlCounter()
    let start = OlGate()
    defer { start.open() }
    var consumers: [Task<Int, any Error>] = []
    let released: OlWeak
    do {
      let tracked = OlSupport.tracked(on: db) { db in
        fetches.increment()
        return try await OlSupport.names(db)
      }
      released = tracked.released
      let observation = tracked.observation
      for _ in 0..<300 {
        consumers.append(
          Task.detached {
            await start.wait()
            var count = 0
            for try await _ in observation {
              count += 1
            }
            return count
          }
        )
      }
    }
    for consumer in consumers {
      consumer.cancel()
    }
    start.open()
    for consumer in consumers {
      // A cancelled consumer ends without an error; it can still read a value that was buffered.
      #expect(try await consumer.value <= 1)
    }
    consumers = []
    try await OlSupport.released(released)
    await ObsSupport.settle(db)
    #expect(!ObsSupport.isActive(db))

    let count = fetches.value
    let statements = ObsSupport.statementCount(db)
    _ = try await db.insert(User.Draft(name: "ada"))
    await ObsSupport.settle(db)
    #expect(fetches.value == count)
    #expect(ObsSupport.statementCount(db) == statements + 1)
  }

  /// The unregistration task reaches the actor before the registration task, which is held at a
  /// gate: the registration finds itself cancelled, registers no observer and runs no fetch.
  /// Another observer keeps the service alive, so a registration that went through would show.
  @Test func unregistrationBeforeRegistrationRegistersNothing() async throws {
    let db = try await ObsSupport.open()
    defer { db.close() }
    let other = Collector(db.observe { db in try await OlSupport.names(db) })
    try await other.values(atLeast: 1)
    await ObsSupport.settle(db)
    let service = try #require(db.service(ObservationService.self))
    let statements = ObsSupport.statementCount(db)

    let registration = ObservationTestGate.install(.registration, on: db)
    defer { registration.open() }
    let unregistration = ObservationTestGate.install(.unregistration, on: db)
    defer { unregistration.open() }
    let fetches = OlCounter()
    let released: OlWeak
    do {
      let tracked = OlSupport.tracked(on: db) { db in
        fetches.increment()
        return try await OlSupport.names(db)
      }
      released = tracked.released
      _ = tracked.observation.makeAsyncIterator()
    }
    // Both tasks exist: the handler ran when the iterator was dropped.
    await registration.arrived(1)
    await unregistration.arrived(1)
    unregistration.open()
    // Whether the unregistration has run on the actor cannot be seen from outside: it finds no
    // observer and changes nothing. The registration is given the later place.
    try await OlSupport.letActorDrain()
    #expect(service.observerCount == 1)
    registration.open()
    try await OlSupport.released(released)

    await ObsSupport.settle(db)
    #expect(service.observerCount == 1)
    #expect(fetches.value == 0)
    #expect(ObsSupport.statementCount(db) == statements)
    #expect(ObsSupport.yieldCount(db) == 1)
    other.cancel()
  }

  /// The other order, forced the same way: the registration registers, the unregistration that
  /// follows removes what it registered.
  @Test func registrationBeforeUnregistrationIsRemoved() async throws {
    let db = try await ObsSupport.open()
    defer { db.close() }
    let unregistration = ObservationTestGate.install(.unregistration, on: db)
    defer { unregistration.open() }
    let entered = OlGate()
    let hold = OlGate()
    defer { hold.open() }
    let fetches = OlCounter()
    let released: OlWeak
    do {
      let tracked = OlSupport.tracked(on: db) { db in
        fetches.increment()
        entered.open()
        await hold.wait()
        return try await OlSupport.names(db)
      }
      released = tracked.released
      var iterator: ValueObservation<[String]>.AsyncIterator? = tracked.observation.makeAsyncIterator()
      // The initial fetch runs, so the registration went through before the stream ends.
      await entered.wait()
      iterator = nil
      #expect(iterator == nil)
    }
    await unregistration.arrived(1)
    #expect(db.service(ObservationService.self)?.observerCount == 1)
    unregistration.open()
    try await ObsSupport.eventually { !ObsSupport.isActive(db) }
    hold.open()
    try await OlSupport.released(released)
    await ObsSupport.settle(db)
    #expect(fetches.value == 1)
    #expect(!ObsSupport.isActive(db))
  }

  // MARK: Terminated stream found by a fetch

  /// The second line of defence of §6.1 rule 5: the unregistration task is held back, and the
  /// next fetch of the dropped iterator's observer finds the stream terminated.
  @Test func terminatedStreamFoundByAFetch() async throws {
    let db = try await ObsSupport.open()
    defer { db.close() }
    let fetches = OlCounter()
    let observation = db.observe { db in
      fetches.increment()
      return try await OlSupport.names(db)
    }
    var iterator: ValueObservation<[String]>.AsyncIterator? = observation.makeAsyncIterator()
    let read = try await iterator?.next()
    #expect(read == [])
    await ObsSupport.settle(db)
    let unregistration = ObservationTestGate.install(.unregistration, on: db)
    defer { unregistration.open() }
    iterator = nil
    #expect(iterator == nil)
    await unregistration.arrived(1)

    // Still registered: nobody has told the service.
    #expect(db.service(ObservationService.self)?.observerCount == 1)
    #expect(fetches.value == 1)

    _ = try await db.insert(User.Draft(name: "ada"))
    await ObsSupport.settle(db)
    #expect(fetches.value == 2)
    #expect(!ObsSupport.isActive(db))

    // No further fetch runs for it.
    let statements = ObsSupport.statementCount(db)
    _ = try await db.insert(User.Draft(name: "bob"))
    await ObsSupport.settle(db)
    #expect(fetches.value == 2)
    #expect(ObsSupport.statementCount(db) == statements + 1)

    // The unregistration that arrives at last finds nothing to remove.
    unregistration.open()
    try await OlSupport.letActorDrain()
    #expect(!ObsSupport.isActive(db))
    #expect(db.service(ObservationService.self) != nil)
  }

  // MARK: Nothing created by a termination (§6.1 rule 5)

  @Test func terminationCreatesNothing() async throws {
    let db = try await ObsSupport.open()
    defer { db.close() }
    let registration = ObservationTestGate.install(.registration, on: db)
    defer { registration.open() }
    let unregistration = ObservationTestGate.install(.unregistration, on: db)
    defer { unregistration.open() }
    let fetches = OlCounter()
    let released: OlWeak
    do {
      let tracked = OlSupport.tracked(on: db) { db in
        fetches.increment()
        return try await OlSupport.names(db)
      }
      released = tracked.released
      _ = tracked.observation.makeAsyncIterator()
    }
    await registration.arrived(1)
    // The unregistration task exists, so the handler has cancelled the registration.
    await unregistration.arrived(1)

    // The unregistration first: `service(_:)` creates nothing.
    unregistration.open()
    try await OlSupport.letActorDrain()
    #expect(db.service(ObservationService.self) == nil)
    #expect(db.service(ChangeTracker.self) == nil)

    // Then the cancelled registration.
    registration.open()
    try await OlSupport.released(released)
    #expect(db.service(ObservationService.self) == nil)
    #expect(db.service(ChangeTracker.self) == nil)
    #expect(!db.isChangeTrackingInstalled)
    #expect(fetches.value == 0)
  }

  /// On a closed database the registration ends the stream itself (§6.5 rule 26). Subscribed
  /// from outside the actor, it can do so before the termination handler is installed (§6.1
  /// rule 1); the handler then runs with `.cancelled` when the stream is released. In either
  /// order the termination creates nothing.
  @Test func terminationOnAClosedDatabaseCreatesNothing() async throws {
    let db = try await ObsSupport.open()
    db.close()
    let released: OlWeak
    do {
      let tracked = OlSupport.tracked(on: db) { db in try await OlSupport.names(db) }
      released = tracked.released
      let observation = tracked.observation
      for _ in 0..<50 {
        guard case .returned(nil) = await OlSupport.firstOutcome(of: observation) else {
          Issue.record("a subscription to a closed database did not end normally without a value")
          continue
        }
      }
    }
    try await OlSupport.released(released)
    try await OlSupport.letActorDrain()
    #expect(db.service(ObservationService.self) == nil)
    #expect(db.service(ChangeTracker.self) == nil)
    #expect(!db.isChangeTrackingInstalled)
  }
}
