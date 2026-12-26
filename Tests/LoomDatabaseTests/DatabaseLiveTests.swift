import Foundation
@_spi(Testing) import LoomCore
import LoomTesting
import Testing

@testable import Loom

// MARK: - IsolationTests: the compile-time half (`10` §11; Requirements 7 and 19)
//
// This file builds in Swift 6 language mode. `db.live` is `@MainActor async` in each of its four forms
// (`08-live-objects.md` §3): a `@MainActor` function awaits it and reads what it got without a further `await`,
// and a function on no actor awaits it, keeps the reference, which is `Sendable`, and reads through `value`.

/// What the functions below hand to the test.
struct Sx6Lives: Sendable {
  var one: User.Live?
  var missing: User.Live?
  var many: [User.Live]
  var seeded: User.Live
  var seededMany: [User.Live]
  /// What the function read from its objects.
  var names: [String]
}

/// Thrown by `sx6LiveFromNoActor` when the nonisolated members of its objects are not what it asked for.
struct Sx6Mismatch: Error {}

/// A `@MainActor` function awaits `db.live`.
@MainActor private func sx6LiveFromTheMainActor(_ db: Database, rows: [User]) async throws -> Sx6Lives {
  let one = try await db.live(User.self, id: rows[0].id)
  let missing = try await db.live(User.self, id: 404)
  let many = try await db.live(User.self, ids: rows.map(\.id))
  let seeded = try await db.live(rows[1])
  let seededMany = try await db.live(rows)
  // On the main actor the dynamic members are read in place.
  let names = [one?.name ?? "", seeded.name] + many.map(\.name) + seededMany.map(\.value.name)
  return Sx6Lives(one: one, missing: missing, many: many, seeded: seeded, seededMany: seededMany, names: names)
}

/// A nonisolated `async` function awaits `db.live` and uses the objects after the calls: `id` and `database`
/// where it is, `value` on the main actor.
nonisolated private func sx6LiveFromNoActor(_ db: Database, rows: [User]) async throws -> Sx6Lives {
  let one = try await db.live(User.self, id: rows[0].id)
  let missing = try await db.live(User.self, id: 404)
  let many = try await db.live(User.self, ids: rows.map(\.id))
  let seeded = try await db.live(rows[1])
  let seededMany = try await db.live(rows)
  guard one?.database === db, many.map(\.id) == rows.map(\.id) else {
    throw Sx6Mismatch()
  }
  var names = [await one?.value.name ?? "", await seeded.value.name]
  for live in many + seededMany {
    names.append(await live.value.name)
  }
  return Sx6Lives(one: one, missing: missing, many: many, seeded: seeded, seededMany: seededMany, names: names)
}

// MARK: - Suite

/// The Phase 6 parts of `10-database-and-configuration.md` §11 (`13-roadmap.md` §2): the `db.live` half of
/// `IsolationTests`, the `Live` cases of `CloseTests`, and the live object of `OwnedSettingsTests`. The observer
/// halves of the same cases are in `DatabaseObservationTests`. `09-schema-and-migrations.md` §11 names no live
/// object: its cases that run while change tracking is installed are there too.
@DatabaseActor
@Suite(.timeLimit(.minutes(2))) struct DatabaseLiveTests {
  /// A few polling intervals: room for something that must not happen.
  private static var pause: Duration { .milliseconds(150) }

  // MARK: `10` §11 IsolationTests

  /// `db.live` from a `@MainActor` function and from a nonisolated `async` one (Requirements 7 and 19; §6.7).
  /// The functions are above this suite; that they compile is the case, and here what they made is used.
  @Test func liveObjectsAreCreatedFromTheMainActorAndFromNoActor() async throws {
    let db = try await ObsSupport.open()
    defer { db.close() }
    let rows = try await db.insert(contentsOf: ["ada", "bob", "carol"].map { User.Draft(name: $0) })

    let fromMain = try await sx6LiveFromTheMainActor(db, rows: rows)
    let fromNoActor = try await sx6LiveFromNoActor(db, rows: rows)
    await LiveSupport.idle(db)

    for lives in [fromMain, fromNoActor] {
      #expect(lives.one?.id == rows[0].id)
      #expect(lives.missing == nil)
      #expect(lives.many.map(\.id) == rows.map(\.id))
      #expect(lives.seeded.id == rows[1].id)
      #expect(lives.seededMany.map(\.id) == rows.map(\.id))
      #expect(lives.names == ["ada", "bob", "ada", "bob", "carol", "ada", "bob", "carol"])
      #expect(lives.one?.database === db)
    }
    // One instance per key, whatever actor asked and in whatever form (`08` Requirement 2).
    #expect(fromNoActor.one === fromMain.one)
    #expect(fromMain.seeded === fromMain.many[1])
    for (index, live) in fromMain.many.enumerated() {
      #expect(fromMain.seededMany[index] === live)
      #expect(fromNoActor.many[index] === live)
      #expect(fromNoActor.seededMany[index] === live)
    }

    _ = try await db.update(User.self, id: rows[0].id) { $0.name = .set("lovelace") }
    await LiveSupport.idle(db)
    #expect(await fromNoActor.one?.value.name == "lovelace")
  }

  // MARK: `10` §11 CloseTests

  /// "`close()` freezes a `Live` object: a later write through a second connection does not change it." The
  /// database polls, so that before `close()` such a write does reach the object.
  @Test func closeFreezesALiveObject() async throws {
    let (first, second, url) = try await Sx6Live.openPair(pollExternalChanges: .milliseconds(10))
    defer {
      first.close()
      second.close()
      Support.removeDirectory(of: url)
    }
    let ada = try await first.insert(User.Draft(name: "ada"))
    let bob = try await first.insert(User.Draft(name: "bob"))
    let live = try #require(try await first.live(User.self, id: ada.id))
    let gone = try #require(try await first.live(User.self, id: bob.id))
    await LiveSupport.idle(first)

    // Open: a write through the second connection changes it, and so does one through the first.
    _ = try await second.update(User.self, id: ada.id) { $0.name = .set("lovelace") }
    try await ObsSupport.eventually { await live.value.name == "lovelace" }
    _ = try await first.delete(User.self, id: bob.id)
    await LiveSupport.idle(first)
    #expect(await gone.isDeleted)
    await LiveSupport.idle(first)

    let assignments = Sx6Counter()
    await Sx6Live.track(live, into: assignments)
    await Sx6Live.track(gone, into: assignments)
    first.close()
    #expect(first.service(LiveRegistry.self) == nil)
    #expect(first.service(ChangeTracker.self) == nil)
    #expect(!first.isChangeTrackingInstalled)

    // Closed: neither a change of the row, nor its deletion, nor the return of a deleted row arrives.
    _ = try await second.update(User.self, id: ada.id) { $0.name = .set("countess") }
    _ = try await second.insert(User(id: bob.id, name: "bobby"))
    try await CtSupport.sleep(Self.pause)
    _ = try await second.delete(User.self, id: ada.id)
    try await CtSupport.sleep(Self.pause)
    // Nor does the escape hatch on the closed database, which is a no-op.
    first.notifyChanges(in: User.self)
    try await CtSupport.sleep(Self.pause)

    #expect(assignments.count == 0)
    #expect(await live.value == User(id: ada.id, name: "lovelace"))
    #expect(await live.isDeleted == false)
    #expect(await gone.value == bob)
    #expect(await gone.isDeleted)
    #expect(first.service(LiveRegistry.self) == nil)
    #expect(first.service(ChangeTracker.self) == nil)

    // The object still names its database, and a `live(…)` call on it throws (`08` §6.1 rule 5).
    #expect(live.database === first)
    let error = await Support.error { _ = try await first.live(User.self, id: ada.id) }
    #expect((error as? LoomError)?.core == .databaseClosed)
    #expect(first.service(LiveRegistry.self) == nil)
  }

  /// Makes a live object on a database nothing else refers to; `weak` is given the database.
  private static func liveObjectOnAnUnreferencedDatabase(
    pollExternalChanges: Duration?,
    noting weak: inout CtWeak<Database>
  ) async throws -> User.Live {
    let db = try await ObsSupport.open(pollExternalChanges: pollExternalChanges)
    let ada = try await db.insert(User.Draft(name: "ada"))
    weak = CtWeak(db)
    let live = try #require(try await db.live(User.self, id: ada.id))
    await LiveSupport.idle(db)
    return live
  }

  /// "A database referenced only by … a `Live` object is not deallocated; after … the object [is] released it is"
  /// (`08` Requirement 8, `07` §6.15 rule 55). Nothing calls `close()`. With polling on, the polling task goes
  /// with the database too.
  @Test(arguments: [false, true])
  func aDatabaseReferencedOnlyByALiveObjectLivesUntilTheObjectIsReleased(polling: Bool) async throws {
    var weak = CtWeak<Database>(nil)
    do {
      let live = try await Self.liveObjectOnAnUnreferencedDatabase(
        pollExternalChanges: polling ? .milliseconds(5) : nil,
        noting: &weak
      )
      // The object is what keeps the database: it is there, open, and still refreshing the object.
      for _ in 0..<3 {
        try await Task.sleep(for: .milliseconds(10))
        #expect(weak.object != nil)
      }
      #expect(weak.object === live.database)
      #expect(weak.object?.isChangeTrackingInstalled == true)
      #expect(weak.object?.service(LiveRegistry.self)?.isActive == true)
      #expect(weak.object?.service(ChangeTracker.self)?.isPolling == polling)
      _ = try await live.database.update(User.self, id: live.id) { $0.name = .set("lovelace") }
      await LiveSupport.idle(live.database)
      #expect(await live.value.name == "lovelace")
      #expect(weak.object != nil)
    }

    // Released without `close()`: the database is deallocated.
    try await ObsSupport.eventually { weak.object == nil }
  }

  // MARK: `10` §11 OwnedSettingsTests (Requirements 9 and 11)

  /// The live object of the scenario of `DatabaseObservationTests.ownedSettings`: inside
  /// `recordingExecutedSQL(allTasks: true)`, a pending migration with a `rebuildTable`, a live object with one
  /// refresh and, with polling on, one polling tick, whose batch is a second refresh. The creating fetch, the
  /// refresh passes and the tick run in tasks of their own and are in the recording; none of them changes a
  /// setting Loom does not own.
  @Test(arguments: [true, false])
  func ownedSettingsWithALiveObject(polling: Bool) async throws {
    var configuration = Support.configuration(Support.release1Migrator())
    // Long enough that the scenario sees the one tick the test lets through and no other.
    configuration.pollExternalChanges = polling ? .seconds(3600) : nil
    let db = try await Database.openInMemory(configuration: configuration)
    defer { db.close() }
    let pending = Migrator(
      migrations: [Support.createAttributes, Support.lowercaseAttributeKeys, DatabaseObservationTests.rebuildUser],
      schema: Support.runningSchema
    )
    let pollingGate = ObservationTestGate.install(.pollingReading, on: db)
    defer { pollingGate.open() }

    let (sizes, recorded) = try await db.recordingExecutedSQL(allTasks: true) { () -> [Int] in
      try await pending.migrate(db)
      let row = try await CtSupport.insertRunningRow(on: db)

      // A live object, the first consumer of this database.
      #expect(!db.isChangeTrackingInstalled)
      let live = try #require(try await db.live(UserFile.self, id: row.id))
      await LiveSupport.idle(db)
      var sizes = [await live.value.size]
      if polling {
        // Polling starts with the first live object. The first reading is reported as a change of every table.
        await pollingGate.arrived()
        let iterations = LiveSupport.iterationCount(db)
        pollingGate.open()
        try await ObsSupport.eventually { LiveSupport.iterationCount(db) == iterations + 1 }
        await LiveSupport.idle(db)
        sizes.append(await live.value.size)
      }

      // One refresh.
      let iterations = LiveSupport.iterationCount(db)
      _ = try await db.update(UserFile.self, id: row.id) { $0.size = .set(4096) }
      await LiveSupport.idle(db)
      #expect(LiveSupport.iterationCount(db) == iterations + 1)
      sizes.append(await live.value.size)
      return sizes
    }
    #expect(sizes == (polling ? [2048, 2048, 4096] : [2048, 4096]))

    // What the assertions below look at: the migration, the fetches of the object and the polling tick are in
    // the recording.
    #expect(recorded.contains { $0.hasPrefix(#"CREATE TABLE "attributes""#) })
    #expect(recorded.contains { $0.hasPrefix("DROP TABLE") })
    let rowStatements = recorded.filter { $0.contains(#"FROM "user_file" WHERE "user_file"."id" IN"#) }
    #expect(rowStatements.count == (polling ? 3 : 2))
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
      for name in DatabaseObservationTests.names(after: "pragma ", in: text) where text.hasPrefix("pragma ") {
        #expect(allowedPragmas.contains(name), "\(statement)")
        pragmas.insert(name)
        break
      }
      for name in DatabaseObservationTests.names(after: "pragma_", in: text) {
        #expect(allowedFunctions.contains("pragma_" + name), "\(statement)")
      }
    }
    #expect(pragmas.isSuperset(of: ["foreign_keys", "legacy_alter_table", "user_version"]))
    #expect(pragmas.contains("data_version") == polling)
  }
}
