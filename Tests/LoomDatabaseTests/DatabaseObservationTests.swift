import Foundation
@_spi(Testing) import LoomCore
import LoomTesting
import Testing

@testable import Loom

// MARK: - Helpers

/// Holds a fetch at a point the test chooses. Everything here runs on `DatabaseActor`.
@DatabaseActor
private final class SxLatch {
  /// While `true`, `pass()` suspends until `release()`.
  var holds = false
  private var arrivals = 0
  private var held: [CheckedContinuation<Void, Never>] = []
  private var arrivalWaiters: [CheckedContinuation<Void, Never>] = []

  /// Called by the code that is to be held.
  func pass() async {
    guard holds else { return }
    arrivals += 1
    for waiter in arrivalWaiters {
      waiter.resume()
    }
    arrivalWaiters = []
    await withCheckedContinuation { held.append($0) }
  }

  /// Suspends until a caller is held.
  func arrived() async {
    if arrivals > 0 { return }
    await withCheckedContinuation { arrivalWaiters.append($0) }
  }

  func release() {
    holds = false
    for continuation in held {
      continuation.resume()
    }
    held = []
  }
}

/// A reference that does not keep its database alive.
@DatabaseActor
private final class SxWeakDatabase {
  weak var database: Database?
}

// MARK: - IsolationTests: the compile-time half (`10` §11; Requirements 7 and 19)
//
// This file builds in Swift 6 language mode and the functions below are synchronous and on no actor, or on the
// main actor: `db.observe` in each of its forms, `observe()` on a query and the two modifiers of an observation
// must be callable there, and what they return must be `Sendable` (`10` §6.7). `db.live` is Phase 6
// (`08-live-objects.md`): its half is in `DatabaseLiveTests`.

/// What the functions below hand to the test.
struct SxObservations: Sendable {
  var names: ValueObservation<[String]>
  var pairs: ValueObservation<[(User.ID, String)]>
  var one: ValueObservation<User?>
  var rows: ValueObservation<[User]>
  var columns: ValueObservation<[(User.ID, String)]>
  var every: ValueObservation<[String]>
  var compared: ValueObservation<[(User.ID, String)]>
}

/// A nonisolated synchronous function builds a query with `db.from(_:)` and clause methods and creates an
/// observation with `db.observe`.
nonisolated private func sxObserveFromNoActor(_ db: Database, id: User.ID) -> SxObservations {
  let query = db.from(User.self).where { $0.name != "" }.order(\.id)
  // The closure is not run here: it is `@DatabaseActor` and awaits the fetch on the actor.
  let names: ValueObservation<[String]> = db.observe { db in
    try await db.from(User.self).order(\.id).fetch().map(\.name)
  }
  let pairs: ValueObservation<[(User.ID, String)]> = db.observe { db in
    try await db.from(User.self).order(\.id).fetch().map { ($0.id, $0.name) }
  }
  let columns: ValueObservation<[(User.ID, String)]> = query.select(\.id, \.name).observe()
  return SxObservations(
    names: names,
    pairs: pairs,
    one: db.observe(User.self, id: id),
    rows: query.observe(),
    columns: columns,
    every: names.includingDuplicates(),
    compared: columns.removingDuplicates { $0.elementsEqual($1, by: ==) }
  )
}

/// The same on the main actor, also synchronous.
@MainActor private func sxObserveFromTheMainActor(_ db: Database, id: User.ID) -> SxObservations {
  let query = db.from(User.self).where { $0.name != "" }.order(\.id)
  let names: ValueObservation<[String]> = db.observe { db in
    try await db.from(User.self).order(\.id).fetch().map(\.name)
  }
  let pairs: ValueObservation<[(User.ID, String)]> = db.observe { db in
    try await db.from(User.self).order(\.id).fetch().map { ($0.id, $0.name) }
  }
  let columns: ValueObservation<[(User.ID, String)]> = query.select(\.id, \.name).observe()
  return SxObservations(
    names: names,
    pairs: pairs,
    one: db.observe(User.self, id: id),
    rows: query.observe(),
    columns: columns,
    every: names.includingDuplicates(),
    compared: columns.removingDuplicates { $0.elementsEqual($1, by: ==) }
  )
}

/// A nonisolated `async` function consumes an observation and uses the values after the loop.
nonisolated private func sxFirstValue<Value: Sendable>(of observation: ValueObservation<Value>) async throws -> Value? {
  for try await value in observation {
    return value
  }
  return nil
}

// MARK: - Suite

/// The Phase 5 parts of `09-schema-and-migrations.md` §11 and `10-database-and-configuration.md` §11
/// (`13-roadmap.md` §2): the migration cases that run while change tracking is installed, `OwnedSettingsTests`,
/// the observation cases of `CloseTests`, and the `db.observe` half of `IsolationTests`. The parts of the same
/// cases that need a live object are Phase 6 (`08-live-objects.md`): they are in `DatabaseLiveTests` and are named
/// where they are left out here.
@DatabaseActor
@Suite(.timeLimit(.minutes(2))) struct DatabaseObservationTests {
  /// Rebuilds `user` in the shape of the model.
  static let rebuildUser = Migration("003-rebuild-user") { m in
    try await m.rebuildTable(
      "user",
      { t in
        t.column("id", .integer)
        t.column("name", .text)
        t.primaryKey("id")
      },
      copying: [.column("id", to: "id"), .column("name", to: "name")]
    )
  }

  // MARK: `09` §11 MigratorTests: change tracking

  /// "A migration that drops a table and one that rebuilds a table succeed while change tracking is installed":
  /// here it is installed by Loom's own tracker, for a running observation of the table that is rebuilt and one
  /// of the table that is dropped. `MigratorConcurrencyTests` has the case with a service of the test.
  @Test func dropAndRebuildSucceedWhileAnObservationIsRunning() async throws {
    let db = try await Support.memory(Support.release1Migrator())
    defer { db.close() }
    for statement in [
      #"CREATE TABLE "sx_scratch" ("id" INTEGER PRIMARY KEY, "note" TEXT)"#,
      #"INSERT INTO "sx_scratch" ("note") VALUES ('a'), ('b')"#,
      #"INSERT INTO "user" ("id", "name") VALUES (1, 'Ada'), (2, 'Grace')"#,
      #"INSERT INTO "file" ("id", "path") VALUES (X'0A', '/a')"#,
      #"INSERT INTO "user_file" ("id", "user_id", "file_id", "size", "count") VALUES (X'0B', 2, X'0A', 10, 2)"#,
    ] {
      try await db.exec(raw: statement)
    }

    let names = Collector(db.from(User.self).order(\.id).select(\.name).observe())
    let notes = Collector(
      db.observe { db in try await Support.strings(#"SELECT "note" FROM "sx_scratch" ORDER BY "id""#, on: db) }
    )
    #expect(try await names.values(atLeast: 1) == [["Ada", "Grace"]])
    #expect(try await notes.values(atLeast: 1) == [["a", "b"]])
    await ObsSupport.settle(db)
    #expect(db.isChangeTrackingInstalled)
    let tracker = try #require(db.service(ChangeTracker.self))

    let migrator = Migrator(
      migrations: [
        Migration("001-rebuild-user") { m in
          try await m.rebuildTable(
            "user",
            { t in
              t.column("id", .integer)
              t.column("name", .text)
              t.primaryKey("id")
            },
            copying: [.column("id", to: "id"), .column("name", to: "name")]
          )
        },
        Migration("002-drop-scratch") { m in try await m.dropTable("sx_scratch") },
      ],
      schema: Support.release1Schema
    )
    try await migrator.migrate(db)

    #expect(try await Support.log(db) == [Migrator.baselineName, "001-rebuild-user", "002-drop-scratch"])
    #expect(try await Support.storedSQL("sx_scratch", on: db) == nil)
    #expect(try await Support.strings(#"SELECT "name" FROM "user" ORDER BY "id""#, on: db) == ["Ada", "Grace"])
    #expect(try await Support.count("user_file", on: db) == 1)
    #expect(try await db.foreignKeyCheck().isEmpty)
    #expect(try await db.getForeignKeys())
    #expect(try await migrator.validateSchema(db) == [])
    // Tracking stayed installed through the run, with the same tracker.
    #expect(db.isChangeTrackingInstalled)
    #expect(db.service(ChangeTracker.self) === tracker)

    // A migration run by hand does not notify observers of DDL; `notifyChanges(tables:)` is called afterwards
    // (`09` §6.10 rule 39). The observation of the dropped table then ends with the error of its fetch.
    db.notifyChanges(tables: ["sx_scratch"])
    try await notes.end()
    #expect((notes.error as? LoomError)?.sqlite == .error)
    #expect(notes.values == [["a", "b"]])
    // The observation of the rebuilt table is still running and sees a write to the new table.
    await ObsSupport.settle(db)
    #expect(!names.isFinished)
    _ = try await db.insert(User.Draft(name: "Edsger"))
    try await ObsSupport.eventually { names.values.last == ["Ada", "Grace", "Edsger"] }
  }

  // MARK: `10` §11 OwnedSettingsTests (Requirements 9 and 11)

  /// One scenario inside `recordingExecutedSQL(allTasks: true)`: a pending migration with a `rebuildTable`, CRUD
  /// on every write entry point, a relationship fetch, an observation with one refetch and, with polling on, one
  /// polling tick. The live object with one refresh of the same scenario is
  /// `DatabaseLiveTests.ownedSettingsWithALiveObject`.
  @Test(arguments: [true, false])
  func ownedSettings(polling: Bool) async throws {
    var configuration = Support.configuration(Support.release1Migrator())
    // Long enough that the scenario sees the one tick the test lets through and no other.
    configuration.pollExternalChanges = polling ? .seconds(3600) : nil
    let db = try await Database.openInMemory(configuration: configuration)
    defer { db.close() }
    let pending = Migrator(
      migrations: [Support.createAttributes, Support.lowercaseAttributeKeys, Self.rebuildUser],
      schema: Support.runningSchema
    )
    let pollingGate = ObservationTestGate.install(.pollingReading, on: db)
    defer { pollingGate.open() }

    let (refetched, recorded) = try await db.recordingExecutedSQL(allTasks: true) { () -> [[String]] in
      // A pending migration with a `rebuildTable`.
      try await pending.migrate(db)

      // CRUD on every write entry point.
      let ada = try await db.insert(User.Draft(name: "ada"))
      let bob = try await db.insert(User(id: 20, name: "bob"))
      let files = try await db.insert(contentsOf: [File.Draft(path: "/a"), File.Draft(path: "/b")])
      _ = try await db.insertIfAbsent(User.Draft(name: "carol"))
      let userFile = try await db.insert(UserFile.Draft(userID: ada.id, fileID: files[0].id, size: 1, count: 1))
      _ = try await db.insert(Attributes.Draft(userFileID: userFile.id, key: "k", value: "v"))
      var row = userFile
      row.size = 2
      _ = try await db.update(row)
      var patch = UserFile.Patch()
      patch.count = .set(3)
      _ = try await db.update(userFile.id, patch)
      _ = try await db.update(userFile.id) { $0.size = .set(4) }
      _ = try await db.update(User.self, id: bob.id) { $0.name = .set("bobby") }
      let dave = try await db.upsert(User(id: 30, name: "dave")).id
      _ = try await db.save(User(id: 30, name: "david"))
      _ = try await db.from(User.self).where { $0.id == dave }.update(\.name, to: "dan")
      _ = try await db.from(User.self).where { $0.id == dave }.update { $0.set(\.name, to: "don") }
      _ = try await db.from(User.self).where { $0.id == dave }.delete()
      try await db.write { db in
        let scratch = try await db.insert(User.Draft(name: "scratch"))
        _ = try await db.delete(scratch)
      }
      _ = try await db.delete(User.self, id: bob.id)
      _ = try await db.delete(File.self, ids: [files[1].id])

      // A relationship fetch.
      let found = try await db.require(UserFile.self, id: userFile.id)
      #expect(found.file == files[0])
      #expect(found.attributes.map(\.key) == ["k"])
      #expect(try await db.from(UserFile.self).fetch() == [found])

      // An observation with one refetch. It delivers every refetch, so that a polling tick shows as a value.
      #expect(!db.isChangeTrackingInstalled)
      let names = Collector(db.from(User.self).order(\.id).select(\.name).observe().includingDuplicates())
      try await names.values(atLeast: 1)
      if polling {
        // Polling starts with the first observer. The first reading is reported as a change of every table.
        await pollingGate.arrived()
        await ObsSupport.settle(db)
        let yields = ObsSupport.yieldCount(db)
        pollingGate.open()
        try await ObsSupport.eventually { ObsSupport.yieldCount(db) == yields + 1 }
        await ObsSupport.settle(db)
      }
      await ObsSupport.settle(db)
      let yields = ObsSupport.yieldCount(db)
      _ = try await db.insert(User.Draft(name: "erin"))
      await ObsSupport.settle(db)
      #expect(ObsSupport.yieldCount(db) == yields + 1)
      names.cancel()
      try await names.end()
      return names.values
    }
    #expect(refetched.last == ["ada", "carol", "erin"])
    #expect(refetched.count == (polling ? 3 : 2))

    // What the assertions below look at: the migration, the refetch and the polling tick are in the recording.
    #expect(recorded.contains { $0.hasPrefix(#"CREATE TABLE "attributes""#) })
    #expect(recorded.contains { $0.hasPrefix("DROP TABLE") })
    let observed = db.from(User.self).order(\.id).select(\.name).statement().sql
    #expect(recorded.filter { $0 == observed }.count == (polling ? 3 : 2))
    // Only the polling task executes this one (Requirement 11: no polling without `pollExternalChanges`).
    #expect(recorded.filter { $0.lowercased().contains("data_version") }.count == (polling ? 1 : 0))

    // Requirement 9.
    let allowedPragmas: Set<String> = ["foreign_keys", "legacy_alter_table", "user_version", "data_version"]
    let allowedFunctions: Set<String> = [
      "pragma_table_info", "pragma_table_list", "pragma_index_list", "pragma_index_xinfo", "pragma_foreign_key_list",
      "pragma_foreign_key_check",
    ]
    var pragmas: Set<String> = []
    for statement in recorded {
      let text = statement.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
      #expect(!text.hasPrefix("attach"), "\(statement)")
      #expect(!text.hasPrefix("detach"), "\(statement)")
      for name in Self.names(after: "pragma ", in: text) where text.hasPrefix("pragma ") {
        #expect(allowedPragmas.contains(name), "\(statement)")
        pragmas.insert(name)
        break
      }
      for name in Self.names(after: "pragma_", in: text) {
        #expect(allowedFunctions.contains("pragma_" + name), "\(statement)")
      }
    }
    // The migration is what changes `user_version` and the two pragmas of a rebuild.
    #expect(pragmas.isSuperset(of: ["foreign_keys", "legacy_alter_table", "user_version"]))
    #expect(pragmas.contains("data_version") == polling)
  }

  /// The identifier that follows each occurrence of `prefix` in `text`.
  nonisolated static func names(after prefix: String, in text: String) -> [String] {
    var names: [String] = []
    var rest = text[...]
    while let range = rest.range(of: prefix) {
      rest = rest[range.upperBound...]
      let name = rest.prefix { $0.isLetter || $0 == "_" }
      names.append(String(name))
    }
    return names
  }

  // MARK: `10` §11 CloseTests

  /// `close()` ends an active `ValueObservation`: the iterator returns `nil`, for each entry point, and throws
  /// nothing. Afterwards no service is registered and nothing is tracked.
  @Test func closeEndsAnActiveObservation() async throws {
    let db = try await ObsSupport.open()
    let ada = try await db.insert(User.Draft(name: "ada"))

    var rows = db.from(User.self).observe().makeAsyncIterator()
    var one = db.observe(User.self, id: ada.id).makeAsyncIterator()
    var count = db.observe { db in try await db.from(User.self).fetchCount() }.makeAsyncIterator()
    #expect(try await rows.next() == [ada])
    #expect(try await one.next() == ada)
    #expect(try await count.next() == 1)
    #expect(ObsSupport.isActive(db))
    #expect(db.isChangeTrackingInstalled)

    db.close()
    #expect(try await rows.next() == nil)
    #expect(try await one.next() == .none)
    #expect(try await count.next() == nil)
    // An ended iterator stays ended.
    #expect(try await rows.next() == nil)

    #expect(db.service(ObservationService.self) == nil)
    #expect(db.service(ChangeTracker.self) == nil)
    #expect(db.isChangeTrackingInstalled == false)
    #expect(db.configuration == nil)
    // A second `close()` does nothing.
    db.close()
  }

  /// A subscription started after `close()` ends normally without a value and leaves no service registered;
  /// `db.configuration` is `nil`; `isChangeTrackingInstalled` is `false`. Also for a database on which nothing
  /// was observed before.
  @Test(arguments: [true, false])
  func aSubscriptionStartedAfterCloseEndsWithoutAValue(observedBefore: Bool) async throws {
    let db = try await ObsSupport.open()
    let ada = try await db.insert(User.Draft(name: "ada"))
    if observedBefore {
      let earlier = Collector(db.from(User.self).observe())
      try await earlier.values(atLeast: 1)
      db.close()
      try await earlier.end()
      #expect(earlier.error == nil)
    } else {
      db.close()
    }

    var rows = db.from(User.self).observe().makeAsyncIterator()
    var one = db.observe(User.self, id: ada.id).makeAsyncIterator()
    var count = db.observe { db in try await db.from(User.self).fetchCount() }.makeAsyncIterator()
    #expect(try await rows.next() == nil)
    #expect(try await one.next() == .none)
    #expect(try await count.next() == nil)

    #expect(db.service(ObservationService.self) == nil)
    #expect(db.service(ChangeTracker.self) == nil)
    #expect(db.isChangeTrackingInstalled == false)
    #expect(db.configuration == nil)
    // Calls after `close()` throw `.databaseClosed`; the subscription is the one exception.
    let error = await Support.error { _ = try await db.from(User.self).fetch() }
    #expect((error as? LoomError)?.core == .databaseClosed)
    // `notifyChanges` on a closed database is a no-op.
    db.notifyChanges(in: User.self)
  }

  /// Closing with a refetch in flight does not crash and the sequence ends, normally: the refetch is suspended
  /// inside its fetch when `close()` runs, and its next statement finds the database closed.
  @Test func closingWithARefetchInFlightEndsTheSequence() async throws {
    let db = try await ObsSupport.open()
    _ = try await db.insert(User.Draft(name: "ada"))
    let latch = SxLatch()

    let counts = Collector(
      db.observe { db -> Int in
        let before = try await db.from(User.self).fetchCount()
        await latch.pass()
        return try await db.from(User.self).fetchCount() + before
      }
    )
    #expect(try await counts.values(atLeast: 1) == [2])
    await ObsSupport.settle(db)

    latch.holds = true
    _ = try await db.insert(User.Draft(name: "bob"))
    // The refetch has run its first statement and is suspended inside its `read {}`.
    await latch.arrived()
    #expect(ObsSupport.isActive(db))
    db.close()
    latch.release()

    try await counts.end()
    #expect(counts.error == nil)
    #expect(counts.values == [2])
    #expect(db.service(ObservationService.self) == nil)
    #expect(db.isChangeTrackingInstalled == false)
  }

  /// The same with the initial fetch in flight: the sequence ends without a value.
  @Test func closingWithTheInitialFetchInFlightEndsTheSequence() async throws {
    let db = try await ObsSupport.open()
    let latch = SxLatch()
    latch.holds = true

    let counts = Collector(
      db.observe { db -> Int in
        let before = try await db.from(User.self).fetchCount()
        await latch.pass()
        return try await db.from(User.self).fetchCount() + before
      }
    )
    await latch.arrived()
    db.close()
    latch.release()

    try await counts.end()
    #expect(counts.error == nil)
    #expect(counts.values.isEmpty)
  }

  /// Subscribes on a database nothing else refers to and returns the iterator after its first value; `weak` is
  /// given the database.
  private static func subscribeOnAnUnreferencedDatabase(
    pollExternalChanges: Duration?,
    noting weak: SxWeakDatabase
  ) async throws -> sending ValueObservation<[String]>.AsyncIterator {
    let db = try await ObsSupport.open(pollExternalChanges: pollExternalChanges)
    _ = try await db.insert(User.Draft(name: "ada"))
    weak.database = db
    var iterator = db.from(User.self).order(\.id).select(\.name).observe().makeAsyncIterator()
    let first = try await iterator.next()
    #expect(first == ["ada"])
    return iterator
  }

  /// "A database referenced only by an active observation … is not deallocated; after the iterator … released it
  /// is" (`07` requirement 30, §6.15 rule 55). Nothing calls `close()`. With polling on, the polling task goes
  /// with the database too. The `Live` object of the same case is
  /// `DatabaseLiveTests.aDatabaseReferencedOnlyByALiveObjectLivesUntilTheObjectIsReleased`.
  @Test(arguments: [false, true])
  func aDatabaseReferencedOnlyByAnObservationLivesUntilTheIteratorIsReleased(polling: Bool) async throws {
    let weak = SxWeakDatabase()
    do {
      // The iterator has one owner, the variable of this scope.
      var iterator = try await Self.subscribeOnAnUnreferencedDatabase(
        pollExternalChanges: polling ? .milliseconds(5) : nil,
        noting: weak
      )
      // The subscription is what keeps the database: it is there, open, and still observed.
      for _ in 0..<3 {
        try await Task.sleep(for: .milliseconds(10))
        #expect(weak.database != nil)
      }
      #expect(weak.database.map { ObsSupport.isActive($0) } == true)
      #expect(weak.database?.isChangeTrackingInstalled == true)
      _ = try await weak.database?.insert(User.Draft(name: "bob"))
      let second = try await iterator.next()
      #expect(second == ["ada", "bob"])
      #expect(weak.database != nil)
    }

    // Released without `close()`: the observer is unregistered and the database is deallocated.
    try await ObsSupport.eventually { weak.database == nil }
  }

  // MARK: `10` §11 IsolationTests

  /// `db.observe` from a nonisolated synchronous function and from a synchronous `@MainActor` function
  /// (Requirements 7 and 19; §6.7). The functions are above this suite; that they compile is the case, and
  /// here what they made is used.
  @Test func observationsAreCreatedFromNoActorAndFromTheMainActor() async throws {
    let db = try await ObsSupport.open()
    defer { db.close() }
    let ada = try await db.insert(User.Draft(name: "ada"))
    // Creating an observation registers nothing and executes nothing.
    let before = ObsSupport.statementCount(db)
    let fromNoActor = sxObserveFromNoActor(db, id: ada.id)
    let fromMain = await sxObserveFromTheMainActor(db, id: ada.id)
    #expect(ObsSupport.statementCount(db) == before)
    #expect(!db.isChangeTrackingInstalled)

    for observations in [fromNoActor, fromMain] {
      // The overloads: `Equatable` values deduplicate, tuple rows do not, the modifiers switch.
      #expect(observations.names.isDuplicate != nil)
      #expect(observations.pairs.isDuplicate == nil)
      #expect(observations.one.isDuplicate != nil)
      #expect(observations.one.rowFilter == RowFilter(table: "user", rowIDs: [Int64(ada.id.rawValue)]))
      #expect(observations.rows.isDuplicate != nil)
      #expect(observations.columns.isDuplicate == nil)
      #expect(observations.every.isDuplicate == nil)
      #expect(observations.compared.isDuplicate != nil)

      #expect(try await sxFirstValue(of: observations.names) == ["ada"])
      #expect(try await sxFirstValue(of: observations.pairs)?.map(\.1) == ["ada"])
      #expect(try await sxFirstValue(of: observations.one) == ada)
      #expect(try await sxFirstValue(of: observations.rows) == [ada])
      #expect(try await sxFirstValue(of: observations.columns)?.map(\.0) == [ada.id])
      #expect(try await sxFirstValue(of: observations.every) == ["ada"])
      #expect(try await sxFirstValue(of: observations.compared)?.map(\.1) == ["ada"])
    }
    // Every loop above returned and dropped its iterator: no observer is left.
    try await ObsSupport.eventually { !ObsSupport.isActive(db) }
  }
}
