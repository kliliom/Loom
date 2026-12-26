import Foundation
@_spi(Testing) import LoomCore
import LoomTesting
import Testing

@testable import Loom

// The failures of `08-live-objects.md` §6.3 rule 16 whose cause is the connection: a busy file, a transaction
// that cannot start, and an interrupted statement.
//
// The other connection of the busy cases is driven through SQLite's C API (`MDOutsideConnection`), so it holds
// its lock without holding LoomCore's gate or `DatabaseActor`. Where the spec's setup is a race between a timer
// and the retries of a pass, the case places the event with the registry's fetch hook or a test gate instead and
// says so; elapsed times are asserted as lower bounds only.

extension LiveErrorTests {
  /// The `Le` models in a file with a rollback journal and a busy timeout of 1 ms, holding one user; its live
  /// object, whose warnings go to `box`; and a second connection to the file.
  private static func busyFixture(
    _ url: URL,
    box: WarningBox
  ) async throws -> (db: Database, ada: LeUser, live: LeUser.Live, other: MDOutsideConnection) {
    let configuration = MD.configuration(
      journalMode: .delete,
      busyTimeout: .milliseconds(1),
      migrator: LeSupport.migrator()
    )
    let db = try await Database.open(url: url, configuration: configuration)
    #expect(try await db.getJournalMode() == .delete)
    let ada = try await db.insert(LeUser.Draft(name: "ada"))
    let live = try await LeSupport.logging(to: box) { try #require(try await db.live(LeUser.self, id: ada.id)) }
    await LiveSupport.idle(db)
    return (db, ada, live, try MDOutsideConnection(url))
  }

  private static let lockAndUpdate = [
    "BEGIN EXCLUSIVE",
    #"UPDATE "le_user" SET "name" = 'lovelace' WHERE "id" = 1"#,
  ]

  // MARK: Busy

  /// "On a file in `journalMode = .delete` with a 1 ms busy timeout, a second connection runs `BEGIN EXCLUSIVE`
  /// and updates a row; the first connection calls `notifyChanges(in:)`, which starts a pass that cannot read;
  /// the second connection commits within 200 ms → the objects show the second connection's row without a
  /// further batch, and nothing is logged."
  ///
  /// Placed deterministically: the second connection commits from the fetch hook of the pass's third attempt,
  /// which is the last retry but one, instead of from a timer. Two attempts have failed by then, 100 ms apart.
  @Test func aBusyRefreshIsRetriedUntilTheOtherConnectionCommits() async throws {
    let url = Support.temporaryURL()
    defer { Support.removeDirectory(of: url) }
    let box = WarningBox()
    let (db, ada, live, other) = try await Self.busyFixture(url, box: box)
    defer {
      db.close()
      other.close()
    }
    let registry = try LeSupport.registry(db)
    let state = try #require(LiveSupport.state(LeUser.self, on: db))
    for statement in Self.lockAndUpdate {
      try other.exec(statement)
    }
    // The file is locked: a read of the first connection is busy.
    let read = await Support.error { _ = try await db.find(LeUser.self, id: ada.id) }
    #expect(read.map(LoomORMError.isBusy) == true)

    let attempts = LeBox(0)
    registry.fetchHook = { _ in
      if attempts.increment() == 3 {
        try other.exec("COMMIT")
      }
    }
    let passes = LiveSupport.passCount(db)
    let iterations = LiveSupport.iterationCount(db)
    let clock = ContinuousClock()
    let start = clock.now
    db.notifyChanges(in: LeUser.self)
    await LiveSupport.idle(db)

    // Two failures, two sleeps of 100 ms, and a third attempt that read: one pass, and no further batch.
    #expect(attempts.value == 3)
    #expect(LiveSupport.iterationCount(db) == iterations + 3)
    #expect(LiveSupport.passCount(db) == passes + 1)
    #expect(clock.now - start >= .milliseconds(190))
    #expect(await live.value.name == "lovelace")
    #expect(box.messages.isEmpty)
    #expect(state.failure == nil)
    #expect(!state.allDirty)
    #expect(!registry.hasStrandedWork)
  }

  /// The same case with the spec's own timing: the second connection commits 100 ms after the batch, from a
  /// queue of its own. Which attempt reads is not asserted, only the outcome.
  @Test func aBusyRefreshSucceedsWhenTheLockIsReleasedWithin200Milliseconds() async throws {
    let url = Support.temporaryURL()
    defer { Support.removeDirectory(of: url) }
    let box = WarningBox()
    let (db, _, live, other) = try await Self.busyFixture(url, box: box)
    defer {
      db.close()
      other.close()
    }
    for statement in Self.lockAndUpdate {
      try other.exec(statement)
    }
    let passes = LiveSupport.passCount(db)
    let iterations = LiveSupport.iterationCount(db)

    other.exec("COMMIT", after: .milliseconds(100))
    db.notifyChanges(in: LeUser.self)
    await LiveSupport.idle(db)

    #expect(await live.value.name == "lovelace")
    #expect(box.messages.isEmpty)
    #expect(LiveSupport.passCount(db) == passes + 1)
    #expect((1...4).contains(LiveSupport.iterationCount(db) - iterations))
  }

  /// "With the lock held for a second, the pass gives up after the fourth failure and logs once; the next
  /// `notifyChanges` refreshes the objects."
  ///
  /// The lock is held until the pass has ended, however long that takes, instead of for a second.
  @Test func aRefreshThatStaysBusyGivesUpAfterTheFourthFailure() async throws {
    let url = Support.temporaryURL()
    defer { Support.removeDirectory(of: url) }
    let box = WarningBox()
    let (db, ada, live, other) = try await Self.busyFixture(url, box: box)
    defer {
      db.close()
      other.close()
    }
    let registry = try LeSupport.registry(db)
    let state = try #require(LiveSupport.state(LeUser.self, on: db))
    for statement in Self.lockAndUpdate {
      try other.exec(statement)
    }
    let attempts = LeBox(0)
    registry.fetchHook = { _ in attempts.increment() }
    let passes = LiveSupport.passCount(db)
    let iterations = LiveSupport.iterationCount(db)
    let clock = ContinuousClock()
    let start = clock.now
    db.notifyChanges(in: LeUser.self)
    await LiveSupport.idle(db)

    // Four attempts, three sleeps of 100 ms between them.
    #expect(attempts.value == 4)
    #expect(LiveSupport.iterationCount(db) == iterations + 4)
    #expect(LiveSupport.passCount(db) == passes + 1)
    #expect(clock.now - start >= .milliseconds(290))
    // Logged once, with the busy error's description.
    let failure = try #require(state.failure)
    #expect(LoomORMError.isBusy(failure))
    #expect(box.messages == [LeSupport.prefix + ((failure as? LoomError)?.description ?? "")])
    // The object keeps its last value, the type keeps what was dirty, and no pass is owed.
    #expect(await live.value == ada)
    #expect(state.allDirty)
    #expect(!registry.isRefreshing)
    #expect(!registry.hasStrandedWork)

    // The lock goes away. Nothing tells the first connection, and there is no timer beyond the three retries.
    try other.exec("COMMIT")
    try await Task.sleep(for: .milliseconds(150))
    await LiveSupport.idle(db)
    #expect(LiveSupport.passCount(db) == passes + 1)
    #expect(await live.value == ada)

    // The next `notifyChanges` refreshes the object.
    db.notifyChanges(in: LeUser.self)
    await LiveSupport.idle(db)
    #expect(LiveSupport.passCount(db) == passes + 2)
    #expect(LiveSupport.iterationCount(db) == iterations + 5)
    #expect(await live.value.name == "lovelace")
    #expect(state.failure == nil)
    #expect(!state.allDirty)
    #expect(box.messages.count == 1)
  }

  /// "After three such failures in a row the fourth ends the pass": three failures followed by an attempt that
  /// reads are not the end, and an iteration that read starts the count again. One pass fails three times,
  /// reads, is given more to do, fails three more times and reads again, and logs nothing.
  ///
  /// The busy errors are thrown by the fetch hook, which fixes their number; the second batch is delivered
  /// while the `.liveApply` gate holds the first iteration that read, so the same pass serves it.
  @Test func threeFailuresInARowAreRetriedAndAReadStartsTheCountAgain() async throws {
    let (db, rows) = try await Self.seeded()
    defer { db.close() }
    let ada = rows.users[0]
    let box = WarningBox()
    let live = try await LeSupport.logging(to: box) { try #require(try await db.live(LeUser.self, id: ada.id)) }
    await LiveSupport.idle(db)
    let registry = try LeSupport.registry(db)
    let attempts = LeBox(0)
    registry.fetchHook = { _ in
      let attempt = attempts.increment()
      if attempt != 4, attempt != 8 {
        throw LoomError(code: SQLiteResultCode.busy, message: "database is locked")
      }
    }
    let passes = LiveSupport.passCount(db)
    let iterations = LiveSupport.iterationCount(db)
    let gate = ObservationTestGate.install(.liveApply, on: db)
    let clock = ContinuousClock()
    let start = clock.now

    _ = try await db.update(LeUser.self, id: ada.id) { $0.name = .set("lovelace") }
    await gate.arrived()
    #expect(attempts.value == 4)
    #expect(clock.now - start >= .milliseconds(290))
    _ = try await db.update(LeUser.self, id: ada.id) { $0.name = .set("countess") }
    gate.open()
    await LiveSupport.idle(db)

    #expect(attempts.value == 8)
    #expect(LiveSupport.passCount(db) == passes + 1)
    #expect(LiveSupport.iterationCount(db) == iterations + 8)
    #expect(clock.now - start >= .milliseconds(590))
    #expect(await live.value.name == "countess")
    #expect(box.messages.isEmpty)
    #expect(LiveSupport.state(LeUser.self, on: db)?.failure == nil)
    #expect(!registry.hasStrandedWork)
  }

  // MARK: Both causes in one iteration

  /// Rule 16, the two causes together: one type's fetch fails for a cause of its own, and the fetch of a type
  /// after it in the same iteration is busy. The iteration is abandoned and run again without the first type,
  /// which stays left out for the rest of the pass; "a failure that leaves types out is logged once", also when
  /// the iteration it happened in applied nothing. The retry is not logged.
  ///
  /// Both errors are thrown by the fetch hook, so that the order of the two is fixed.
  @Test func aTypeFailureInAnAbandonedIterationIsLoggedOnce() async throws {
    let (db, rows) = try await Self.seeded()
    defer { db.close() }
    let box = WarningBox()
    let users = try await LeSupport.logging(to: box) { try await db.live(LeUser.self, ids: rows.users.map(\.id)) }
    let files = try await db.live(LeUserFile.self, ids: rows.files.map(\.id))
    await LiveSupport.idle(db)
    let registry = try LeSupport.registry(db)
    let hooked = LeBox<[String]>([])
    registry.fetchHook = { type in
      let calls = hooked.update { calls in
        calls.append(type.tableName)
        return calls
      }
      if LeSupport.isType(type, LeUser.self) {
        throw LeHookFailure(secret: LeSupport.sentinel)
      }
      if calls.count(where: { $0 == "le_user_file" }) == 1 {
        throw LoomError(code: SQLiteResultCode.busy, message: "database is locked")
      }
    }
    let passes = LiveSupport.passCount(db)
    let iterations = LiveSupport.iterationCount(db)

    try await db.write { db in
      _ = try await db.update(LeUser.self, id: rows.users[0].id) { $0.name = .set("lovelace") }
      try await db.exec(raw: #"UPDATE "le_user_file" SET "size" = "size" + 100"#)
    }
    await LiveSupport.idle(db)

    // One pass of two iterations; the failing type was tried once.
    #expect(LiveSupport.passCount(db) == passes + 1)
    #expect(LiveSupport.iterationCount(db) == iterations + 2)
    #expect(hooked.value == ["le_user", "le_user_file", "le_user_file"])
    #expect(box.messages == ["live refresh failed: LeHookFailure"])
    #expect(await users[0].value == rows.users[0])
    #expect(await files[0].value.size == 110)
    #expect(await files[1].value.size == 105)
    let userState = try #require(LiveSupport.state(LeUser.self, on: db))
    #expect(userState.failure is LeHookFailure)
    #expect(userState.dirty == [rows.users[0].id])
    #expect(LiveSupport.state(LeUserFile.self, on: db)?.failure == nil)
    #expect(!registry.hasStrandedWork)
  }

  // MARK: The pass's transaction cannot start

  /// "With a raw `BEGIN` open on the connection (`db.exec`), a batch starts a pass whose `BEGIN` fails → the pass
  /// ends after the fourth failure (`LiveRegistry.idle()` returns), logs once and has applied nothing; after the
  /// raw `COMMIT` the next batch refreshes the objects."
  ///
  /// The raw transaction also updates the row. A pass that read inside it would show the uncommitted name.
  @Test func aPassWhoseTransactionCannotStartEndsAfterTheFourthFailure() async throws {
    let (db, rows) = try await Self.seeded()
    defer { db.close() }
    let ada = rows.users[0]
    let box = WarningBox()
    let live = try await LeSupport.logging(to: box) { try #require(try await db.live(LeUser.self, id: ada.id)) }
    await LiveSupport.idle(db)
    let registry = try LeSupport.registry(db)
    let state = try #require(LiveSupport.state(LeUser.self, on: db))
    let fetches = LeBox(0)
    registry.fetchHook = { _ in fetches.increment() }

    try await db.exec(raw: "BEGIN")
    try await db.exec(raw: #"UPDATE "le_user" SET "name" = 'lovelace' WHERE "id" = 1"#)
    let passes = LiveSupport.passCount(db)
    let iterations = LiveSupport.iterationCount(db)
    let clock = ContinuousClock()
    let start = clock.now
    db.notifyChanges(in: LeUser.self)
    await LiveSupport.idle(db)

    #expect(LiveSupport.passCount(db) == passes + 1)
    #expect(LiveSupport.iterationCount(db) == iterations + 4)
    #expect(clock.now - start >= .milliseconds(290))
    // No iteration got as far as a fetch, and nothing was applied.
    #expect(fetches.value == 0)
    #expect(await live.value == ada)
    let failure = try #require(state.failure as? LoomError)
    #expect(failure.sqlite == .error)
    #expect(!LoomORMError.isBusy(failure))
    #expect(box.messages == [LeSupport.prefix + failure.description])
    #expect(state.allDirty)
    #expect(!registry.isRefreshing)
    #expect(!registry.hasStrandedWork)

    // The raw `COMMIT` delivers the transaction's batch, and its pass refreshes the object.
    try await db.exec(raw: "COMMIT")
    await LiveSupport.idle(db)
    #expect(LiveSupport.passCount(db) == passes + 2)
    #expect(await live.value.name == "lovelace")
    #expect(state.failure == nil)
    #expect(fetches.value == 1)
    #expect(box.messages.count == 1)
  }

  // MARK: Interrupt

  /// "`Database.interrupt()` during a refresh statement is followed by a retry that succeeds; nothing is logged."
  ///
  /// The refresh statement is the by-id fetch of a view that counts to the number in `le_knob`, so it runs for
  /// many seconds unless it is interrupted. Placed with the fetch hook and the `.liveIteration` gate: the
  /// interrupts begin when the first iteration is about to fetch, and they stop when the retry has arrived at
  /// the gate before its transaction, where the case makes the statement short again and lets the retry go on.
  /// An interrupt that arrives before the statement started is forgotten by SQLite, so the call is repeated.
  @Test func anInterruptedRefreshIsRetried() async throws {
    let db = try await LeSupport.open()
    defer { db.close() }
    let ada = try await db.insert(LeUser.Draft(name: "ada"))
    let knob = try await db.insert(LeKnob.Draft(n: 2))
    let box = WarningBox()
    let live = try await LeSupport.logging(to: box) {
      try #require(try await db.live(LeSlowView.self, id: ada.id))
    }
    await LiveSupport.idle(db)
    #expect(await live.value == LeSlowView(id: ada.id, name: "ada", work: 2))
    let registry = try LeSupport.registry(db)
    let state = try #require(LiveSupport.state(LeSlowView.self, on: db))
    let fetching = LeBox(false)
    let retrying = LeBox(false)
    let fetches = LeBox(0)
    registry.fetchHook = { _ in
      fetches.increment()
      fetching.value = true
    }
    let passes = LiveSupport.passCount(db)
    let iterations = LiveSupport.iterationCount(db)

    // The commit that makes the statement long starts the pass; its first iteration is held before its
    // transaction until the second gate is in place, at which the retry will arrive.
    let first = ObservationTestGate.install(.liveIteration, on: db)
    _ = try await db.update(LeKnob.self, id: knob.id) { $0.n = .set(400_000_000) }
    await first.arrived()
    let interrupter = Task.detached {
      while !fetching.value {
        try? await Task.sleep(for: .microseconds(200))
      }
      while !retrying.value {
        db.interrupt()
        try? await Task.sleep(for: .milliseconds(1))
      }
    }
    let second = ObservationTestGate.install(.liveIteration, on: db)
    await second.arrived()
    retrying.value = true
    await interrupter.value

    // The first iteration failed, nothing was applied or logged, and the pass is still the same one.
    #expect(registry.isRefreshing)
    #expect(LiveSupport.passCount(db) == passes + 1)
    #expect(LiveSupport.iterationCount(db) == iterations + 2)
    #expect(fetches.value == 1)
    #expect(state.allDirty)
    #expect(await live.value.work == 2)
    #expect(box.messages.isEmpty)

    // The retry succeeds.
    _ = try await db.update(LeKnob.self, id: knob.id) { $0.n = .set(3) }
    second.open()
    await LiveSupport.idle(db)
    #expect(await live.value == LeSlowView(id: ada.id, name: "ada", work: 3))
    #expect(LiveSupport.passCount(db) == passes + 1)
    #expect(LiveSupport.iterationCount(db) == iterations + 2)
    #expect(fetches.value == 2)
    #expect(state.failure == nil)
    #expect(box.messages.isEmpty)
    #expect(!registry.hasStrandedWork)
    // The connection is intact.
    #expect(try await db.find(LeUser.self, id: ada.id) == ada)
  }
}
