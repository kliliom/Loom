import Foundation
@_spi(Testing) import LoomCore
import LoomTesting
import Testing

@testable import Loom

/// Transactions, coalescing and deduplication (`07-observation.md` §6.2 to §6.4, §6.6).
extension ObservationEmissionTests {
  // MARK: Transactions

  /// RelationalSwift "batches changes".
  @Test func oneTransactionWithManyWritesEmitsOnce() async throws {
    let db = try await ObSupport.open()
    defer { db.close() }
    let names = Collector(db.observe { db in try await db.from(User.self).order(\.id).fetch().map(\.name) })
    try await names.values(atLeast: 1)

    let delta = try await ObSupport.delta(db) {
      try await db.write { db in
        let ada = try await db.insert(User.Draft(name: "ada"))
        _ = try await db.insert(User.Draft(name: "bob"))
        _ = try await db.insert(User.Draft(name: "cy"))
        _ = try await db.update(User.self, id: ada.id) { $0.name = .set("lovelace") }
      }
    }
    // Four writes, one refetch, one value with the final state.
    #expect(delta == ObDelta(statements: 5, yields: 1))
    #expect(try await names.values(atLeast: 2) == [[], ["lovelace", "bob", "cy"]])
  }

  @Test func rollbackDiscardsItsChanges() async throws {
    let db = try await ObSupport.open()
    defer { db.close() }
    let names = Collector(db.observe { db in try await db.from(User.self).fetch().map(\.name) })
    try await names.values(atLeast: 1)

    let delta = await ObSupport.delta(db) {
      await #expect(throws: ObFailure.self) {
        try await db.write { db in
          _ = try await db.insert(User.Draft(name: "ada"))
          throw ObFailure()
        }
      }
    }
    #expect(delta == ObDelta(statements: 1, yields: 0))

    // The buffer is empty again: the next commit reports its own row and nothing else.
    let next = try await ObSupport.delta(db) { _ = try await db.insert(File.Draft(path: "a")) }
    #expect(next == ObDelta(statements: 1, yields: 0))
    #expect(names.values == [[]])
  }

  @Test func savepointRollbackDiscardsItsSubset() async throws {
    let db = try await ObSupport.open()
    defer { db.close() }
    let names = Collector(db.observe { db in try await db.from(User.self).fetch().map(\.name) })
    let paths = Collector(db.observe { db in try await db.from(File.self).fetch().map(\.path) })
    try await names.values(atLeast: 1)
    try await paths.values(atLeast: 1)

    let delta = try await ObSupport.delta(db) {
      try await db.transaction(kind: .immediate) { db in
        _ = try await db.insert(User.Draft(name: "A"))
        do {
          try await db.transaction { db -> Void in
            _ = try await db.insert(File.Draft(path: "B"))
            throw ObFailure()
          }
        } catch is ObFailure {
          // The outer scope goes on.
        }
      }
    }
    // Two inserts and the refetch of the `user` observer; the `file` observer is not marked.
    #expect(delta == ObDelta(statements: 3, yields: 1))
    #expect(try await names.values(atLeast: 2) == [[], ["A"]])
    #expect(paths.values == [[]])
  }

  @Test func savepointReleaseMergesIntoTheOuterCommit() async throws {
    let db = try await ObSupport.open()
    defer { db.close() }
    let names = Collector(db.observe { db in try await db.from(User.self).fetch().map(\.name) })
    let paths = Collector(db.observe { db in try await db.from(File.self).fetch().map(\.path) })
    try await names.values(atLeast: 1)
    try await paths.values(atLeast: 1)

    let delta = try await ObSupport.delta(db) {
      try await db.transaction(kind: .immediate) { db in
        _ = try await db.insert(User.Draft(name: "A"))
        try await db.transaction { db in
          _ = try await db.insert(File.Draft(path: "B"))
        }
        // Nothing is reported before the outermost commit.
        #expect(ObsSupport.yieldCount(db) == 2)
      }
    }
    #expect(delta == ObDelta(statements: 4, yields: 2))
    #expect(try await names.values(atLeast: 2) == [[], ["A"]])
    #expect(try await paths.values(atLeast: 2) == [[], ["B"]])
  }

  /// §6.2 rule 12: the rows a failed statement reported stay in the buffer.
  @Test func statementLevelAbortRefetchesOnceAndEmitsNothing() async throws {
    let db = try await ObSupport.open()
    defer { db.close() }
    let first = try await db.insert(ObAccount.Draft(email: "a@x", name: "a"))
    let second = try await db.insert(ObAccount.Draft(email: "b@x", name: "b"))
    let accounts = Collector(db.from(ObAccount.self).order(\.id).observe())
    #expect(try await accounts.values(atLeast: 1) == [[first, second]])

    let delta = try await ObSupport.delta(db) {
      try await db.write { db in
        // The first row is updated and reported; the second violates the unique constraint.
        let error = await Support.error { try await db.exec(raw: #"UPDATE "ob_account" SET "email" = 'same'"#) }
        #expect((error as? LoomError)?.sqlite == .constraint)
      }
    }
    // The failed statement and one refetch.
    #expect(delta == ObDelta(statements: 2, yields: 0))
    #expect(accounts.values == [[first, second]])
    #expect(try await db.from(ObAccount.self).order(\.id).fetch() == [first, second])
  }

  // MARK: Coalescing

  /// Requirement 7. A fetch holds its read transaction while it waits at the test gate, so the 99 writers queue at
  /// LoomCore's gate behind it and commit in one run when it ends: the refetch their first commit starts is in
  /// flight for all the others.
  @Test func rapidCommitsAreCoalesced() async throws {
    let db = try await ObSupport.open()
    defer { db.close() }
    let gate = ObGate()
    let counts = Collector(
      db.observe { db in
        let count = try await db.from(User.self).fetchCount()
        await gate.pass()
        return count
      }
    )
    #expect(try await counts.values(atLeast: 1) == [0])
    await ObsSupport.settle(db)

    gate.close()
    _ = try await db.insert(User.Draft(name: "u0"))
    try await ObsSupport.eventually { gate.arrivalCount == 1 }

    // Each writer runs on `DatabaseActor` up to its first suspension, which is LoomCore's gate.
    let started = ObCounter()
    var writers: [Task<Void, any Error>] = []
    for index in 1..<100 {
      writers.append(
        Task(priority: .userInitiated) {
          started.increment()
          _ = try await db.insert(User.Draft(name: "u\(index)"))
        }
      )
    }
    try await ObsSupport.eventually { started.value == 99 }
    gate.open()
    for writer in writers {
      try await writer.value
    }
    await ObsSupport.settle(db)

    #expect(ObsSupport.yieldCount(db) < 100)
    try await ObsSupport.eventually { counts.values.last == 100 }
    #expect(ObSupport.isStrictlyIncreasing(counts.values))
    #expect(ObSupport.observers(db).first?.state == .idle)
  }

  // MARK: Deduplication

  /// An `UPDATE` that writes the values a row already has, on a database with one observer.
  private static func sameValueUpdate<Value: Sendable>(
    _ observation: @DatabaseActor (Database) -> ValueObservation<Value>
  ) async throws -> ObDelta {
    let db = try await ObSupport.open()
    defer { db.close() }
    _ = try await db.insert(User.Draft(name: "ada"))
    let values = Collector(observation(db))
    try await values.values(atLeast: 1)
    return try await ObSupport.delta(db) { try await db.exec(raw: #"UPDATE "user" SET "name" = "name""#) }
  }

  @Test func duplicatesAreSuppressedUnlessIncluded() async throws {
    // The update and one refetch in every case; what differs is whether the equal value is delivered.
    let deduplicated = try await Self.sameValueUpdate { $0.from(User.self).observe() }
    #expect(deduplicated == ObDelta(statements: 2, yields: 0))

    let included = try await Self.sameValueUpdate { $0.from(User.self).observe().includingDuplicates() }
    #expect(included == ObDelta(statements: 2, yields: 1))

    // Tuples are not `Equatable`: a tuple projection is not compared.
    let tuples = try await Self.sameValueUpdate { $0.from(User.self).select(\.id, \.name).observe() }
    #expect(tuples == ObDelta(statements: 2, yields: 1))

    let compared = try await Self.sameValueUpdate {
      $0.from(User.self).select(\.id, \.name).observe().removingDuplicates { $0.elementsEqual($1, by: ==) }
    }
    #expect(compared == ObDelta(statements: 2, yields: 0))
  }

  @Test func observeOverloadsFollowEquatable() async throws {
    let equatable = try await Self.sameValueUpdate { db in
      db.observe { db in try await db.from(User.self).fetch().map(\.name) }
    }
    #expect(equatable == ObDelta(statements: 2, yields: 0))

    let opaque = try await Self.sameValueUpdate { db in
      db.observe { db in ObNames(names: try await db.from(User.self).fetch().map(\.name)) }
    }
    #expect(opaque == ObDelta(statements: 2, yields: 1))
  }

  /// A value that changes is delivered by both overloads.
  @Test func observeOverloadsDeliverChanges() async throws {
    let db = try await ObSupport.open()
    defer { db.close() }
    let equatable = Collector(db.observe { db in try await db.from(User.self).fetch().map(\.name) })
    let opaque = Collector(db.observe { db in ObNames(names: try await db.from(User.self).fetch().map(\.name)) })
    try await equatable.values(atLeast: 1)
    try await opaque.values(atLeast: 1)

    let delta = try await ObSupport.delta(db) { _ = try await db.insert(User.Draft(name: "ada")) }
    #expect(delta == ObDelta(statements: 3, yields: 2))
    #expect(try await equatable.values(atLeast: 2).last == ["ada"])
    #expect(try await opaque.values(atLeast: 2).last?.names == ["ada"])
  }
}
