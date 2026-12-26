import Foundation
@_spi(Testing) import LoomCore
import LoomTesting
import Testing

@testable import Loom

/// `08-live-objects.md` §11 `LiveMarkingTests` (§6.3 rule 11): marking a whole type sets one flag and touches no
/// entry, and an iteration that fails puts the flag back.
@DatabaseActor
@Suite struct LiveMarkingTests {
  /// The running example with one user, one file and `count` `user_file` rows that join them.
  static func seeded(_ count: Int) async throws -> (db: Database, user: User, rows: [UserFile]) {
    let db = try await ObsSupport.open()
    let user = try await db.insert(User.Draft(name: "ada"))
    let file = try await db.insert(File.Draft(path: "/a"))
    let drafts = (0..<count).map { UserFile.Draft(userID: user.id, fileID: file.id, size: $0, count: 1) }
    let rows = try await db.insert(contentsOf: drafts)
    return (db, user, rows)
  }

  /// "With 1 000 live `UserFile` objects, a commit that inserts one `attributes` row leaves `dirty` empty and
  /// `allDirty` set when the batch has been delivered (read through a test consumer registered after the
  /// registry), and the pass fetches all of them in one transaction with two row statements: recorded with
  /// `allTasks: true`, one `BEGIN DEFERRED TRANSACTION`, two statements that select from `"user_file"`, each with
  /// an `IN` list of 500 placeholders, the relationship batches, and one `COMMIT TRANSACTION`."
  ///
  /// The pass is held at the `.liveIteration` gate while the commit runs, so the recording holds the statements
  /// of the pass and not those of the insert.
  @Test func aRelationshipChangeMarksTheTypeWithOneFlag() async throws {
    let (db, _, rows) = try await Self.seeded(1_000)
    defer { db.close() }
    let lives = try await db.live(rows)
    #expect(lives.count == 1_000)
    await LiveSupport.idle(db)
    let registry = try LeSupport.registry(db)
    let state = try #require(LiveSupport.state(UserFile.self, on: db))
    #expect(state.entries.count == 1_000)
    #expect(state.entries.values.allSatisfy { $0.isVerified })
    #expect(state.dirty.isEmpty)
    #expect(!state.allDirty)
    #expect(state.region?.tables.keys.sorted() == ["attributes", "file", "user_file"])

    // Registered after the registry: it is called when the registry has marked its entries for the batch.
    let probe = LeBatchProbe { (dirty: state.dirty.count, allDirty: state.allDirty) }
    try #require(db.service(ChangeTracker.self)).add(probe)

    let gate = ObservationTestGate.install(.liveIteration, on: db)
    let passes = LiveSupport.passCount(db)
    let iterations = LiveSupport.iterationCount(db)
    let attribute = try await db.insert(Attributes.Draft(userFileID: rows[0].id, key: "color", value: "red"))
    #expect(probe.readings.count == 1)
    #expect(probe.readings.first?.dirty == 0)
    #expect(probe.readings.first?.allDirty == true)
    await gate.arrived()
    #expect(state.dirty.isEmpty)
    #expect(state.allDirty)

    let statements = try await LiveSupport.recordingAllTasks(on: db) { gate.open() }
    #expect(LiveSupport.passCount(db) == passes + 1)
    #expect(LiveSupport.iterationCount(db) == iterations + 1)
    #expect(statements.first == "BEGIN DEFERRED TRANSACTION")
    #expect(statements.last == "COMMIT TRANSACTION")
    #expect(statements.count { $0.hasPrefix("BEGIN") } == 1)
    #expect(statements.count { $0.hasPrefix("COMMIT") } == 1)
    let rowStatements = statements.filter { $0.contains(#"FROM "user_file""#) }
    #expect(rowStatements.count == 2)
    #expect(rowStatements.map(LeSupport.placeholderCount) == [500, 500])
    // Everything else between the two is a relationship batch.
    let others = statements.dropFirst().dropLast().filter { !$0.contains(#"FROM "user_file""#) }
    #expect(!others.isEmpty)
    #expect(others.allSatisfy { $0.contains(#"FROM "file""#) || $0.contains(#"FROM "attributes""#) })
    #expect(others.contains { $0.contains(#"FROM "attributes""#) })

    // The pass applied what it read, and took the flag.
    #expect(await lives[0].value.attributes == [attribute])
    #expect(await lives[999].value.attributes.isEmpty)
    #expect(!state.allDirty)
    #expect(state.dirty.isEmpty)
    #expect(!registry.hasStrandedWork)
    withExtendedLifetime(lives) {}
  }

  /// "An iteration that fails restores `allDirty`": a failure whose cause is the connection, thrown for a type
  /// that is fetched after `UserFile` in the same iteration. The fetch hook throws it, because a busy database
  /// would fail the first type's fetch before the flag was taken; the hook also reads the flag.
  @Test func anAbandonedIterationRestoresAllDirty() async throws {
    let (db, user, rows) = try await Self.seeded(20)
    defer { db.close() }
    let box = WarningBox()
    let lives = try await LeSupport.logging(to: box) { try await db.live(rows) }
    let liveUser = try #require(try await db.live(User.self, id: user.id))
    await LiveSupport.idle(db)
    let registry = try LeSupport.registry(db)
    let state = try #require(LiveSupport.state(UserFile.self, on: db))

    // What the flag was: before `UserFile` is fetched, and when `User`, the type after it, is about to be.
    let flags = LeBox<[String]>([])
    let userFetches = LeBox(0)
    registry.fetchHook = { type in
      flags.update { $0.append("\(type.tableName): \(state.allDirty), \(state.dirty.count)") }
      if LeSupport.isType(type, User.self), userFetches.increment() == 1 {
        throw LoomError(code: SQLiteResultCode.busy, message: "database is locked")
      }
    }
    let iterations = LiveSupport.iterationCount(db)
    let clock = ContinuousClock()
    let start = clock.now
    try await db.write { db in
      _ = try await db.insert(Attributes.Draft(userFileID: rows[0].id, key: "color", value: "red"))
      _ = try await db.update(User.self, id: user.id) { $0.name = .set("lovelace") }
    }
    await LiveSupport.idle(db)

    #expect(
      flags.value == [
        // The first iteration took the flag, and was abandoned.
        "user_file: true, 0", "user: false, 0",
        // The retry found it restored, and took it again.
        "user_file: true, 0", "user: false, 0",
      ]
    )
    #expect(LiveSupport.iterationCount(db) == iterations + 2)
    #expect(clock.now - start >= .milliseconds(90))
    #expect(box.messages.isEmpty)
    #expect(await lives[0].value.attributes.count == 1)
    #expect(await liveUser.value.name == "lovelace")
    #expect(!state.allDirty)
    #expect(state.failure == nil)
  }

  /// The same for a failure whose cause is the type: a relationship batch of the fetch fails after the row
  /// statement ran, so the flag had been taken. The type is left out with the flag set.
  @Test func aFailedFetchRestoresAllDirty() async throws {
    let (db, _, rows) = try await Self.seeded(20)
    defer { db.close() }
    let box = WarningBox()
    let lives = try await LeSupport.logging(to: box) { try await db.live(rows) }
    await LiveSupport.idle(db)
    let registry = try LeSupport.registry(db)
    let state = try #require(LiveSupport.state(UserFile.self, on: db))

    let before = await lives[0].value
    #expect(before.file != nil)

    try await db.exec(raw: #"ALTER TABLE "attributes" RENAME COLUMN "value" TO "text""#)
    await LiveSupport.idle(db)
    let logged = box.messages.count
    let taken = LeBox<[Bool]>([])
    registry.fetchHook = { _ in taken.update { $0.append(state.allDirty) } }
    let iterations = LiveSupport.iterationCount(db)

    db.notifyChanges(in: Attributes.self)
    #expect(state.allDirty)
    #expect(state.dirty.isEmpty)
    await LiveSupport.idle(db)
    #expect(LiveSupport.iterationCount(db) == iterations + 1)
    #expect(taken.value == [true])
    let failure = try #require(state.failure as? LoomError)
    #expect(box.messages.count == logged + 1)
    #expect(box.messages.last == LeSupport.prefix + failure.description)
    #expect(state.allDirty)
    #expect(state.dirty.isEmpty)
    #expect(!registry.hasStrandedWork)
    #expect(await lives[0].value == before)

    // The next pass takes the flag and refreshes the type.
    try await db.exec(raw: #"ALTER TABLE "attributes" RENAME COLUMN "text" TO "value""#)
    await LiveSupport.idle(db)
    db.notifyChanges(in: Attributes.self)
    await LiveSupport.idle(db)
    #expect(!state.allDirty)
    #expect(state.failure == nil)
  }
}
