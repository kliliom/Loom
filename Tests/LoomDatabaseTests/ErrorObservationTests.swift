import Foundation
@_spi(Testing) import LoomCore
import LoomTesting
import OSLog
import Testing

@testable import Loom

/// The Phase 5 part of `11-errors.md` §11 (`13-roadmap.md` §2): the observation clauses of the cases in
/// `ErrorPropagationTests` and `QueryErrorTests`. The clauses of the same cases about a live object are Phase 6
/// (`08-live-objects.md`): they are in `ErrorLiveTests`.
@DatabaseActor
@Suite struct ErrorObservationTests {
  struct SxFailure: Error, Equatable {
    var code: Int
  }

  /// The values and the error of an observation iterated to its end in this task, with what Loom logged for the
  /// subscription meanwhile. The iterator is made here because a warning goes to the sink of the subscribing task.
  private static func drain<Value: Sendable>(
    _ observation: ValueObservation<Value>
  ) async -> (values: [Value], error: (any Error)?, warnings: [String]) {
    var values: [Value] = []
    let (error, warnings) = await Support.recordingWarnings { () -> (any Error)? in
      var iterator = observation.makeAsyncIterator()
      do {
        while let value = try await iterator.next() {
          values.append(value)
        }
        return nil
      } catch {
        // An iterator that threw is over.
        do {
          let again = try await iterator.next()
          #expect(again == nil)
        } catch {
          Issue.record("next() threw a second time: \(error)")
        }
        return error
      }
    }
    return (values, error, warnings)
  }

  // MARK: A decoding failure after a write (§6.3)

  /// "… is patched in another column outside a transaction scope: the call throws … and an observation of the
  /// table emits. The same patch inside `write {}`: the error leaves the scope" and nothing is emitted, for the
  /// enum column and for the JSON-valued one. The observation reads a column that decodes.
  @Test func decodingFailureAfterAWriteNotifiesObservers() async throws {
    let db = try await ErSupport.migrated(ErDoc.self)
    defer { db.close() }
    // Row 1 holds a raw value `Status` does not have; row 2 holds JSON of another shape.
    try await db.exec(
      raw: """
        INSERT INTO "er_doc" ("id", "title", "status", "samples")
        VALUES (1, 'old', 'archived', '[]'), (2, 'old', 'draft', '{"a": 1}')
        """
    )
    let query = db.from(ErDoc.self).order(\.id).select(\.title)
    let titles = Collector(query.observe())
    #expect(try await titles.values(atLeast: 1) == [["old", "old"]])
    await ObsSupport.settle(db)
    let yields = ObsSupport.yieldCount(db)

    // The enum column, outside a transaction scope: the write is committed and the observation emits.
    let enumError = await Support.error { _ = try await db.update(ErDoc.ID(1)) { $0.title = .set("new") } }
    #expect((enumError as? LoomError)?.core == .typeMappingFailed)
    await ObsSupport.settle(db)
    #expect(ObsSupport.yieldCount(db) == yields + 1)
    #expect(try await titles.values(atLeast: 2).last == ["new", "old"])

    // Inside `write {}` the write rolls back with the scope: no refetch and no emission.
    let scoped = try await SxObs.statements(on: db) {
      let error = await Support.error {
        try await db.write { db in _ = try await db.update(ErDoc.ID(1)) { $0.title = .set("newer") } }
      }
      #expect((error as? LoomError)?.core == .typeMappingFailed)
    }
    #expect(!scoped.contains(query.statement().sql))
    #expect(SxObs.work(scoped).count == 1)
    #expect(ObsSupport.yieldCount(db) == yields + 1)

    // The JSON-valued column: `DecodingError`, with the same two outcomes.
    let jsonError = await Support.error { _ = try await db.update(ErDoc.ID(2)) { $0.title = .set("new") } }
    #expect(jsonError is DecodingError)
    await ObsSupport.settle(db)
    #expect(ObsSupport.yieldCount(db) == yields + 2)
    #expect(try await titles.values(atLeast: 3).last == ["new", "new"])
    let scopedJSON = try await SxObs.statements(on: db) {
      let error = await Support.error {
        try await db.write { db in _ = try await db.update(ErDoc.ID(2)) { $0.title = .set("newer") } }
      }
      #expect(error is DecodingError)
    }
    #expect(!scopedJSON.contains(query.statement().sql))
    #expect(ObsSupport.yieldCount(db) == yields + 2)
    #expect(titles.values.last == ["new", "new"])
    #expect(!titles.isFinished)
  }

  // MARK: .databaseClosed (§6.3)

  /// "Call after `close()` → `.databaseClosed`; subscribing to an observation after `close()` ends normally and
  /// throws nothing."
  @Test func subscribingAfterCloseEndsNormally() async throws {
    let db = try await ErSupport.migrated(User.self)
    _ = try await db.insert(User.Draft(name: "ada"))
    db.close()

    let call = await Support.error { _ = try await db.find(User.self, id: 1) }
    #expect((call as? LoomError)?.core == .databaseClosed)
    let fetch = await Support.error { _ = try await db.from(User.self).fetch() }
    #expect((fetch as? LoomError)?.core == .databaseClosed)

    let rows = await Self.drain(db.from(User.self).observe())
    #expect(rows.values.isEmpty)
    #expect(rows.error == nil)
    #expect(rows.warnings.isEmpty)
    let one = await Self.drain(db.observe(User.self, id: 1))
    #expect(one.values.isEmpty)
    #expect(one.error == nil)
    let closure = await Self.drain(db.observe { db in try await db.from(User.self).fetchCount() })
    #expect(closure.values.isEmpty)
    #expect(closure.error == nil)
    // A fetch closure that would throw something else is never run.
    let failing = await Self.drain(db.observe { _ -> Int in throw SxFailure(code: 1) })
    #expect(failing.values.isEmpty)
    #expect(failing.error == nil)
  }

  // MARK: .unboundQuery (§6.6)

  /// The `observe()` half of §6.6: `observe()` on a query without a database does not throw; the first `next()`
  /// of its observation throws `.unboundQuery`. With `on:` the same query observes.
  @Test func observeOnAnUnboundQueryThrowsFromTheFirstNext() async throws {
    let db = try await ErSupport.migrated(User.self)
    defer { db.close() }
    let ada = try await db.insert(User.Draft(name: "ada"))

    let unbound = User.all().where { $0.name == "ada" }
    let observation = unbound.observe()
    #expect(observation.database == nil)
    let failed = await Self.drain(observation)
    #expect(failed.values.isEmpty)
    #expect(failed.error as? LoomORMError == .unboundQuery)
    #expect(failed.warnings.isEmpty)
    // A projection and a joined query likewise.
    #expect(await Self.drain(User.all().select(\.name).observe()).error as? LoomORMError == .unboundQuery)
    // Nothing was registered for it.
    #expect(db.service(ObservationService.self) == nil)

    let bound = Collector(unbound.observe(on: db))
    #expect(try await bound.values(atLeast: 1) == [[ada]])
    // Inside a transaction scope the bound observation is refused with `.unsupported`, not `.unboundQuery`.
    let refused = try await db.read { _ in await Self.drain(unbound.observe(on: db)).error }
    #expect((refused as? LoomORMError)?.unsupportedMessage?.contains("inside a transaction") == true)
  }

  // MARK: An observation hands on what its fetch threw (§6.3 "Observation and live objects")

  /// The error of the fetch reaches the consumer unchanged, ends the sequence and unregisters the observer; it is
  /// not logged.
  @Test func theErrorOfTheFetchReachesTheConsumerUnchanged() async throws {
    let db = try await ErSupport.migrated(User.self)
    defer { db.close() }

    // An error of the application's own.
    let own = await Self.drain(db.observe { _ -> Int in throw SxFailure(code: 7) })
    #expect(own.values.isEmpty)
    #expect(own.error as? SxFailure == SxFailure(code: 7))
    #expect(own.warnings.isEmpty)

    // A `LoomError` of a statement.
    let sqlite = await Self.drain(
      db.observe { db in try await Support.strings(#"SELECT "x" FROM "sx_missing""#, on: db) }
    )
    let loom = try #require(sqlite.error as? LoomError)
    #expect(loom.sqlite == .error)
    #expect(!(sqlite.error is LoomORMError))
    #expect(sqlite.warnings.isEmpty)

    // A `LoomORMError` of an ORM call inside the fetch.
    let missing = await Self.drain(db.observe { db in try await db.require(User.self, id: 42) })
    #expect(missing.error as? LoomORMError == .notFound(entity: "user", id: "User#42"))

    // After a first value: the refetch that throws ends the sequence with that error.
    _ = try await db.insert(User.Draft(name: "ada"))
    let names = Collector(
      db.observe { db -> [String] in
        let names = try await db.from(User.self).order(\.id).select(\.name).fetch()
        if names.count > 1 { throw SxFailure(code: names.count) }
        return names
      }
    )
    #expect(try await names.values(atLeast: 1) == [["ada"]])
    _ = try await db.insert(User.Draft(name: "bob"))
    try await names.end()
    #expect(names.error as? SxFailure == SxFailure(code: 2))
    #expect(names.values == [["ada"]])
    try await ObsSupport.eventually { !ObsSupport.isActive(db) }
  }

  // MARK: JSON (§6.3)

  /// "A row whose JSON column holds text that does not decode as the property's type: … the first `next()` of an
  /// observation … throw `DecodingError`, not `LoomError`."
  @Test func theFirstNextOfAnObservationThrowsTheDecodingError() async throws {
    let db = try await ErSupport.migrated(ErDoc.self)
    defer { db.close() }
    try await db.exec(
      raw: #"INSERT INTO "er_doc" ("id", "title", "status", "samples") VALUES (1, 't', 'draft', '{"a": 1}')"#
    )

    let query = await Self.drain(db.from(ErDoc.self).observe())
    #expect(query.values.isEmpty)
    #expect(query.error is DecodingError)
    #expect(!(query.error is LoomError))
    #expect(query.warnings.isEmpty)
    let byID = await Self.drain(db.observe(ErDoc.self, id: 1))
    #expect(byID.values.isEmpty)
    #expect(byID.error is DecodingError)
    let closure = await Self.drain(db.observe { db in try await db.find(ErDoc.self, id: 1) })
    #expect(closure.error is DecodingError)
    let fetchOne = await Self.drain(db.observe { db in try await db.from(ErDoc.self).fetchOne() })
    #expect(fetchOne.error is DecodingError)
    #expect(!(fetchOne.error is LoomError))
    // Each failed subscription unregistered its observer.
    try await ObsSupport.eventually { !ObsSupport.isActive(db) }

    // A selection that does not read the column observes the same row.
    let titles = Collector(db.from(ErDoc.self).select(\.title).observe())
    #expect(try await titles.values(atLeast: 1) == [["t"]])
    // Once the stored text decodes, a new subscription delivers the row.
    try await db.exec(raw: #"UPDATE "er_doc" SET "samples" = '[1.5]' WHERE "id" = 1"#)
    let repaired = Collector(db.observe(ErDoc.self, id: 1))
    #expect(try await repaired.values(atLeast: 1).first??.samples == [1.5])
  }

  // MARK: No column values in texts (§6.9, requirement 7)

  /// "… an observation that ends on it [the `String`-backed enum column that holds the sentinel] leave[s] nothing
  /// containing the sentinel in what Loom wrote to `os.Logger` during the test (captured with `OSLogStore`)."
  ///
  /// Two captures. Loom's warnings of the subscribing task are captured through the sink the other suites use,
  /// which holds every warning of the subscription whatever the log store does. Then the same observations run
  /// without a sink and the process's entries of the subsystem `Loom` are read back from `OSLogStore`.
  @Test func anObservationThatEndsOnTheSentinelLogsNothingOfIt() async throws {
    let sentinel = ErSupport.sentinel
    let start = Date()
    let db = try await ErSupport.migrated(ErDoc.self)
    defer { db.close() }
    let doc = try await db.insert(ErDoc.Draft(title: "t", status: .draft, samples: [1]))

    /// Stores the sentinel in the enum column of the row, or a raw value the enum has.
    func setStatus(_ value: String) async throws {
      try await db.exec(raw: #"UPDATE "er_doc" SET "status" = '\#(value)' WHERE "id" = \#(doc.id.rawValue)"#)
    }
    func check(_ error: (any Error)?, sourceLocation: SourceLocation = #_sourceLocation) throws {
      let error = try #require(error, sourceLocation: sourceLocation)
      #expect((error as? LoomError)?.core == .typeMappingFailed, sourceLocation: sourceLocation)
      for text in ErSupport.texts(of: error) {
        #expect(!text.isEmpty, sourceLocation: sourceLocation)
        #expect(!text.contains("S3NTINEL"), sourceLocation: sourceLocation)
      }
    }

    // Through the sink: an observation whose first fetch fails on the column, by query and by key.
    try await setStatus(sentinel)
    let query = await Self.drain(db.from(ErDoc.self).observe())
    try check(query.error)
    #expect(query.values.isEmpty)
    #expect(query.warnings.isEmpty)
    let byID = await Self.drain(db.observe(ErDoc.self, id: doc.id))
    try check(byID.error)
    #expect(byID.warnings.isEmpty)

    // Through the sink: an observation that runs and ends on the column when a refetch reads the sentinel.
    try await setStatus("draft")
    let observation = db.observe(ErDoc.self, id: doc.id)
    let (ended, warnings) = try await Support.recordingWarnings { () -> (any Error)? in
      var iterator = observation.makeAsyncIterator()
      #expect(try await iterator.next() == doc)
      try await setStatus(sentinel)
      do {
        _ = try await iterator.next()
        return nil
      } catch {
        return error
      }
    }
    try check(ended)
    #expect(warnings.isEmpty)
    try await ObsSupport.eventually { !ObsSupport.isActive(db) }

    // Without a sink, so that whatever Loom logs goes to `os.Logger`: the same two ends.
    let failing = Collector(db.from(ErDoc.self).observe())
    try await failing.end()
    try check(failing.error)
    try await setStatus("draft")
    let running = Collector(db.observe(ErDoc.self, id: doc.id))
    #expect(try await running.values(atLeast: 1) == [doc])
    try await setStatus(sentinel)
    try await running.end()
    try check(running.error)
    #expect(running.values == [doc])

    // What this process wrote to the log under Loom's subsystem since the test began. A marker written last
    // shows that the store returns the entries of that subsystem up to this point.
    let marker = "sx-marker-\(UUID().uuidString)"
    Logger(subsystem: "Loom", category: "tests").notice("\(marker, privacy: .public)")
    let store = try OSLogStore(scope: .currentProcessIdentifier)
    var messages: [String] = []
    try await ObsSupport.eventually {
      messages = try store.getEntries(
        at: store.position(date: start.addingTimeInterval(-1)),
        matching: NSPredicate(format: "subsystem == %@", "Loom")
      ).map(\.composedMessage)
      return messages.contains(marker)
    }
    for message in messages {
      #expect(!message.contains("S3NTINEL"), "\(message)")
    }
  }
}
