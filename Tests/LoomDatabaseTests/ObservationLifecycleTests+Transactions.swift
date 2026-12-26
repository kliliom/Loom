import Foundation
@_spi(Testing) import LoomCore
import LoomTesting
import Testing

@testable import Loom

/// Observation and transaction scopes (`07-observation.md` §6.6, §6.1 rule 6). Every test that
/// would hang if rule 29 were not enforced runs under `OlSupport.withTimeout`.
extension ObservationLifecycleTests {
  private static let insideATransaction = "ValueObservation awaited inside a transaction on the same database"

  // MARK: Awaiting inside a transaction (rule 29)

  @Test func awaitingInsideWriteThrows() async throws {
    let db = try await ObsSupport.open()
    defer { db.close() }
    let fetches = OlCounter()
    let released = try await OlSupport.withTimeout {
      let tracked = OlSupport.tracked(on: db) { db in
        fetches.increment()
        return try await OlSupport.names(db)
      }
      let observation = tracked.observation
      let afterwards = try await db.write { db in
        _ = try await db.insert(User.Draft(name: "ada"))
        var iterator = observation.makeAsyncIterator()
        do {
          _ = try await iterator.next()
          Issue.record("next() returned inside write {}")
        } catch {
          #expect((error as? LoomORMError)?.unsupportedMessage == Self.insideATransaction)
        }
        // The subscription is over: no error a second time, and no value.
        let second = try await iterator.next()
        let third = try await iterator.next()
        return [second, third]
      }
      #expect(afterwards == [nil, nil])
      return tracked.released
    }
    // The iterator released its stream when it threw, which unregistered the observer.
    try await OlSupport.released(released)
    await ObsSupport.settle(db)
    #expect(!ObsSupport.isActive(db))

    // The scope committed, and no fetch runs for the subscription that ended.
    #expect(try await OlSupport.names(db) == ["ada"])
    let count = fetches.value
    #expect(count <= 1)
    _ = try await db.insert(User.Draft(name: "bob"))
    await ObsSupport.settle(db)
    #expect(fetches.value == count)
  }

  @Test func awaitingInsideReadThrows() async throws {
    let db = try await ObsSupport.open()
    defer { db.close() }
    let released = try await OlSupport.withTimeout {
      let tracked = OlSupport.tracked(on: db) { db in try await OlSupport.names(db) }
      let observation = tracked.observation
      let afterwards = try await db.read { _ in
        var iterator = observation.makeAsyncIterator()
        do {
          _ = try await iterator.next()
          Issue.record("next() returned inside read {}")
        } catch {
          #expect((error as? LoomORMError)?.unsupportedMessage == Self.insideATransaction)
        }
        return try await iterator.next()
      }
      #expect(afterwards == nil)
      return tracked.released
    }
    try await OlSupport.released(released)
    await ObsSupport.settle(db)
    #expect(!ObsSupport.isActive(db))
  }

  /// Nested scopes and `transaction {}` are refused like the outermost `write {}`.
  @Test func awaitingInsideANestedScopeThrows() async throws {
    let db = try await ObsSupport.open()
    defer { db.close() }
    let outcomes = try await OlSupport.withTimeout {
      let observation = db.observe { db in try await OlSupport.names(db) }
      return try await db.transaction { db in
        let outer = await OlSupport.firstOutcome(of: observation)
        let inner = try await db.write { _ in await OlSupport.firstOutcome(of: observation) }
        return [outer, inner]
      }
    }
    #expect(outcomes.map(\.unsupportedMessage) == [Self.insideATransaction, Self.insideATransaction])
    try await ObsSupport.eventually { !ObsSupport.isActive(db) }
  }

  /// An observation of another database is not refused: its fetch does not wait for this scope.
  @Test func awaitingAnotherDatabaseInsideWriteWorks() async throws {
    let db = try await ObsSupport.open()
    defer { db.close() }
    let other = try await ObsSupport.open()
    defer { other.close() }
    _ = try await other.insert(User.Draft(name: "elsewhere"))
    let outcome = try await OlSupport.withTimeout {
      let observation = other.observe { db in try await OlSupport.names(db) }
      return try await db.write { _ in await OlSupport.firstOutcome(of: observation) }
    }
    guard case .returned(let names) = outcome else {
      Issue.record("next() threw: \(outcome)")
      return
    }
    #expect(names == ["elsewhere"])
  }

  /// An iterator created inside `write {}` and awaited after it works: only `next()` is refused.
  @Test func iteratorCreatedInsideWriteWorksAfterIt() async throws {
    let db = try await ObsSupport.open()
    defer { db.close() }
    try await OlSupport.withTimeout {
      let observation = db.observe { db in try await OlSupport.names(db) }
      var iterator: ValueObservation<[String]>.AsyncIterator?
      try await db.write { db in
        _ = try await db.insert(User.Draft(name: "ada"))
        iterator = observation.makeAsyncIterator()
        _ = try await db.insert(User.Draft(name: "bob"))
      }
      // The fetch waited at the gate for the scope and read what it committed.
      let first = try await iterator?.next()
      #expect(first == ["ada", "bob"])

      _ = try await db.insert(User.Draft(name: "cy"))
      let second = try await iterator?.next()
      #expect(second == ["ada", "bob", "cy"])
      iterator = nil
    }
    try await ObsSupport.eventually { !ObsSupport.isActive(db) }
  }

  // MARK: Awaiting from a sibling task

  /// One child task of the scope holds a nested `write {}` open while another calls `next()`:
  /// the caller belongs to the scope, whichever task opened the innermost one.
  @Test func awaitingFromASiblingTaskThrows() async throws {
    let db = try await ObsSupport.open()
    defer { db.close() }
    let hold = OlGate()
    defer { hold.open() }
    let outcome = try await OlSupport.withTimeout {
      let entered = OlGate()
      let observation = db.observe { db in try await OlSupport.names(db) }
      return try await db.write { db in
        _ = try await db.insert(User.Draft(name: "outer"))
        async let nested: Void = db.write { db in
          _ = try await db.insert(User.Draft(name: "nested"))
          entered.open()
          await hold.wait()
        }
        async let sibling = OlSupport.firstOutcome(of: observation, after: entered)
        let outcome = await sibling
        // `next()` has returned while the nested scope was still open.
        hold.open()
        try await nested
        return outcome
      }
    }
    #expect(outcome.unsupportedMessage == Self.insideATransaction)
    // The outer scope committed, the nested one included.
    #expect(try await OlSupport.names(db) == ["outer", "nested"])
    try await ObsSupport.eventually { !ObsSupport.isActive(db) }
  }

  // MARK: Unstructured task inside a scope

  /// A `Task {}` created inside a scope carries the scope's task-locals and is refused while
  /// the scope is open. The body waits for the task's first `next()`, so the scope is open then.
  @Test func unstructuredTaskInsideAScopeIsRefused() async throws {
    let db = try await ObsSupport.open()
    defer { db.close() }
    let outcome = try await OlSupport.withTimeout {
      let observation = db.observe { db in try await OlSupport.names(db) }
      return try await db.write { db in
        _ = try await db.insert(User.Draft(name: "ada"))
        let done = OlGate()
        let result = OlBox<OlOutcome<[String]>?>(nil)
        Task {
          result.value = await OlSupport.firstOutcome(of: observation)
          done.open()
        }
        await done.wait()
        return result.value
      }
    }
    #expect(outcome?.unsupportedMessage == Self.insideATransaction)
    #expect(try await OlSupport.names(db) == ["ada"])
    try await ObsSupport.eventually { !ObsSupport.isActive(db) }
  }

  /// `Task.detached` copies no task-local: the task is outside the scope and receives the
  /// committed value after it.
  @Test func detachedTaskInsideAScopeReceivesTheCommittedValue() async throws {
    let db = try await ObsSupport.open()
    defer { db.close() }
    let outcome = try await OlSupport.withTimeout {
      let observation = db.observe { db in try await OlSupport.names(db) }
      let task = try await db.write { db in
        _ = try await db.insert(User.Draft(name: "ada"))
        let task = Task.detached { await OlSupport.firstOutcome(of: observation) }
        _ = try await db.insert(User.Draft(name: "bob"))
        return task
      }
      return await task.value
    }
    guard case .returned(let names) = outcome else {
      Issue.record("next() threw: \(outcome)")
      return
    }
    #expect(names == ["ada", "bob"])
    try await ObsSupport.eventually { !ObsSupport.isActive(db) }
  }

  // MARK: Subscription started while another task holds write {}

  /// §6.1 rule 6: tracking is installed while the transaction is open. The rows it wrote before
  /// were not buffered, and nothing is lost: the first fetch waits for the scope.
  @Test func subscriptionStartedWhileAnotherTaskHoldsWrite() async throws {
    let db = try await ObsSupport.open()
    defer { db.close() }
    let entered = OlGate()
    let hold = OlGate()
    defer { hold.open() }
    let writer = Task {
      try await db.write { db in
        _ = try await db.insert(User.Draft(name: "before"))
        entered.open()
        await hold.wait()
        _ = try await db.insert(User.Draft(name: "after"))
      }
    }
    await entered.wait()
    #expect(!db.isChangeTrackingInstalled)

    let fetches = OlCounter()
    let names = Collector(
      db.observe { db in
        fetches.increment()
        return try await OlSupport.names(db)
      }
    )
    // The registration needs no transaction; the fetch it starts waits at the gate.
    try await ObsSupport.eventually { ObsSupport.isActive(db) }
    #expect(db.isChangeTrackingInstalled)
    try await OlSupport.letActorDrain()
    #expect(fetches.value == 0)
    #expect(names.count == 0)

    hold.open()
    try await writer.value
    #expect(try await names.values(atLeast: 1) == [["before", "after"]])
    await ObsSupport.settle(db)
    // The commit met an observer without a region and marked it; whatever that cost in
    // fetches, one value was produced.
    #expect(ObsSupport.yieldCount(db) == 1)
    #expect((1...2).contains(fetches.value))
    #expect(names.values == [["before", "after"]])

    // The observer has its region now.
    _ = try await db.insert(User.Draft(name: "later"))
    #expect(try await names.values(atLeast: 2).last == ["before", "after", "later"])
  }

  /// The same with a scope that rolls back: the first value is the state before it.
  @Test func subscriptionStartedWhileAWriteThatRollsBackIsOpen() async throws {
    let db = try await ObsSupport.open()
    defer { db.close() }
    _ = try await db.insert(User.Draft(name: "kept"))
    let entered = OlGate()
    let hold = OlGate()
    defer { hold.open() }
    let writer = Task {
      try await db.write { db in
        _ = try await db.insert(User.Draft(name: "undone"))
        entered.open()
        await hold.wait()
        _ = try await db.insert(User.Draft(name: "undone too"))
        throw OlFailure()
      }
    }
    await entered.wait()
    let names = Collector(db.observe { db in try await OlSupport.names(db) })
    try await ObsSupport.eventually { ObsSupport.isActive(db) }
    hold.open()
    await #expect(throws: OlFailure.self) { try await writer.value }

    #expect(try await names.values(atLeast: 1) == [["kept"]])
    await ObsSupport.settle(db)
    #expect(ObsSupport.yieldCount(db) == 1)
    #expect(db.service(ChangeTracker.self)?.buffer.frames == [[:]])
  }
}
