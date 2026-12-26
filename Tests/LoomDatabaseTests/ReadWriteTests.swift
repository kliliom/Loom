import Foundation
@_spi(Testing) import LoomCore
import Testing

@testable import Loom

/// `read {}` and `write {}` (`10-database-and-configuration.md` §6.3, §6.4, §6.9; §11 `ReadWriteTests`). Rows are
/// written with raw statements: the cases that need `find` or `db.insert` are in `DatabaseWriteTests` (`13` §2).
@DatabaseActor
@Suite struct ReadWriteTests {
  // MARK: Recorded statements

  /// `10` §5: the transaction statements are LoomCore's, under LoomCore's texts.
  @Test func depthOneRecordsItsTransactionStatements() async throws {
    let db = try await MD.memoryWithRows()
    defer { db.close() }

    let (count, read) = try await db.recordingExecutedSQL {
      try await db.read { db in try await MD.rowCount(db) }
    }
    #expect(count == 0)
    #expect(read == ["BEGIN DEFERRED TRANSACTION", MD.countSQL, "COMMIT TRANSACTION"])

    let (_, write) = try await db.recordingExecutedSQL {
      try await db.write { db in try await MD.insert("a", on: db) }
    }
    #expect(write == ["BEGIN IMMEDIATE TRANSACTION", MD.insertSQL, "COMMIT TRANSACTION"])
    #expect(try await MD.labels(db) == ["a"])
  }

  /// `10` §6.3 rule 3: a nested `read {}` is the body and nothing else, whatever encloses it.
  @Test func nestedReadRecordsNoSavepoint() async throws {
    let db = try await MD.memoryWithRows()
    defer { db.close() }

    let (_, inWrite) = try await db.recordingExecutedSQL {
      try await db.write { db in
        try await MD.insert("a", on: db)
        return try await db.read { db in try await MD.rowCount(db) }
      }
    }
    #expect(inWrite == ["BEGIN IMMEDIATE TRANSACTION", MD.insertSQL, MD.countSQL, "COMMIT TRANSACTION"])

    let (_, inRead) = try await db.recordingExecutedSQL {
      try await db.read { db in
        try await db.read { db in try await MD.rowCount(db) }
      }
    }
    #expect(inRead == ["BEGIN DEFERRED TRANSACTION", MD.countSQL, "COMMIT TRANSACTION"])
    #expect(!(inWrite + inRead).contains { $0.hasPrefix("SAVEPOINT") })
  }

  /// `10` §6.4 rule 3, §6.5: a nested `write {}` is a savepoint, inside `write {}` and inside `read {}` alike.
  @Test func nestedWriteRecordsOneSavepoint() async throws {
    let db = try await MD.memoryWithRows()
    defer { db.close() }

    let (_, inWrite) = try await db.recordingExecutedSQL {
      try await db.write { db in
        try await db.write { db in try await MD.insert("a", on: db) }
      }
    }
    let (_, inRead) = try await db.recordingExecutedSQL {
      try await db.read { db in
        try await db.write { db in try await MD.insert("b", on: db) }
      }
    }
    for (statements, begin) in [(inWrite, "BEGIN IMMEDIATE TRANSACTION"), (inRead, "BEGIN DEFERRED TRANSACTION")] {
      // The savepoint's name is LoomCore's: the statements are matched by their first words (`10` §11).
      #expect(statements.count == 5)
      #expect(statements.first == begin)
      #expect(statements.filter { $0.hasPrefix("SAVEPOINT") }.count == 1)
      #expect(statements.filter { $0.hasPrefix("RELEASE SAVEPOINT") }.count == 1)
      #expect(statements.dropFirst().first?.hasPrefix("SAVEPOINT") == true)
      #expect(statements.dropFirst(3).first?.hasPrefix("RELEASE SAVEPOINT") == true)
      #expect(statements.last == "COMMIT TRANSACTION")
    }
    #expect(try await MD.labels(db) == ["a", "b"])
  }

  /// `10` §6.4 rule 3: a throw from a nested body rolls back to its savepoint and leaves the enclosing scope's work.
  @Test func throwingInnerWriteRollsBackToItsSavepoint() async throws {
    let db = try await MD.memoryWithRows()
    defer { db.close() }

    let (_, statements) = try await db.recordingExecutedSQL {
      try await db.write { db in
        try await MD.insert("outer", on: db)
        let error = await Support.error {
          try await db.write { db in
            try await MD.insert("inner", on: db)
            throw MDFailure()
          }
        }
        #expect(error is MDFailure)
        try await MD.insert("after", on: db)
      }
    }
    #expect(statements.filter { $0.hasPrefix("SAVEPOINT") }.count == 1)
    #expect(statements.filter { $0.hasPrefix("ROLLBACK TO SAVEPOINT") }.count == 1)
    #expect(!statements.contains("ROLLBACK TRANSACTION"))
    #expect(statements.last == "COMMIT TRANSACTION")
    #expect(try await MD.labels(db) == ["outer", "after"])
  }

  /// `10` §6.3 rule 5: a nested `read {}` that throws has no savepoint to roll back to, so what it wrote stays in
  /// the enclosing transaction.
  @Test func throwingInnerReadLeavesItsWritesInTheEnclosingTransaction() async throws {
    let db = try await MD.memoryWithRows()
    defer { db.close() }
    try await db.write { db in
      let error = await Support.error {
        try await db.read { db in
          try await MD.insert("in read", on: db)
          throw MDFailure()
        }
      }
      #expect(error is MDFailure)
    }
    #expect(try await MD.labels(db) == ["in read"])
  }

  // MARK: The gate

  /// `10` §6.3 rule 1: "in a transaction" is about the calling task. Another task's transaction makes the call
  /// wait at the gate, and then it begins its own.
  @Test func anotherTasksTransactionDoesNotCount() async throws {
    let db = try await MD.memoryWithRows()
    defer { db.close() }
    let entered = MDSignal()
    let release = MDSignal()
    let events = MDEvents()

    let a = Task {
      try await db.write { db in
        try await MD.insert("a", on: db)
        entered.fire()
        await release.wait()
        events.append("a returns")
      }
    }
    await entered.wait()
    // The test's task is not in A's transaction either.
    #expect(!db.isInTransaction)

    let b = Task {
      try await db.recordingExecutedSQL {
        try await db.read { db in
          events.append("b body")
          return try await MD.rowCount(db)
        }
      }
    }
    // Time for B to reach the gate; B cannot pass it before A returns, however long this is.
    try await Task.sleep(for: .milliseconds(50))
    #expect(events.all.isEmpty)
    release.fire()

    let (count, statements) = try await b.value
    try await a.value
    #expect(events.all == ["a returns", "b body"])
    #expect(count == 1)
    #expect(statements == ["BEGIN DEFERRED TRANSACTION", MD.countSQL, "COMMIT TRANSACTION"])
  }

  /// `10` §6.3 rule 4: a statement of a task outside the body's task tree waits until `read {}` returns.
  @Test func aDetachedTasksStatementWaitsUntilReadReturns() async throws {
    let db = try await MD.memoryWithRows()
    defer { db.close() }
    let events = MDEvents()

    let detached = try await db.read { db in
      let detached = Task.detached {
        try await MD.insert("detached", on: db)
        events.append("detached statement")
      }
      try await Task.sleep(for: .milliseconds(50))
      #expect(try await MD.rowCount(db) == 0)
      events.append("read returns")
      return detached
    }
    try await detached.value
    #expect(events.all == ["read returns", "detached statement"])
    #expect(try await MD.labels(db) == ["detached"])
  }

  // MARK: Two connections

  /// `10` §6.4 rule 2, §8: `BEGIN IMMEDIATE` fails after `busyTimeout`, and the body never runs.
  @Test func contentionFailsAtBeginWithoutRunningTheBody() async throws {
    let url = Support.temporaryURL()
    defer { Support.removeDirectory(of: url) }
    try await MD.makeFile(at: url, journalMode: .wal, rows: 0)
    let a = try await Database.open(url: url, configuration: MD.configuration())
    let b = try await Database.open(url: url, configuration: MD.configuration(busyTimeout: .milliseconds(50)))
    defer {
      a.close()
      b.close()
    }
    let entered = MDSignal()
    let release = MDSignal()
    let holder = Task {
      try await a.write { db in
        try await MD.insert("a", on: db)
        entered.fire()
        await release.wait()
      }
    }
    await entered.wait()

    let events = MDEvents()
    let clock = ContinuousClock()
    let start = clock.now
    let (error, statements) = await b.recordingExecutedSQL {
      await Support.error {
        try await b.write { db in
          events.append("b body")
          try await MD.insert("b", on: db)
        }
      }
    }
    // SQLite waited through the busy handler before it gave up.
    #expect(clock.now - start >= .milliseconds(40))
    release.fire()
    try await holder.value

    let busy = try #require(error as? LoomError)
    #expect(busy.sqlite == .busy)
    // SQLite reports the primary code as the extended one for a timeout (`10` §8).
    #expect(busy.sqliteExtended?.rawValue == 5)
    #expect(LoomORMError.isBusy(busy))
    #expect(events.all.isEmpty)
    // `BEGIN` failed: there is no transaction to roll back, and nothing else ran.
    #expect(statements == ["BEGIN IMMEDIATE TRANSACTION"])
    #expect(try await MD.labels(b) == ["a"])
  }

  /// `10` §6.4 rule 2, rollback-journal modes: the lock of `BEGIN IMMEDIATE` does not shut out readers, and the
  /// commit needs the file to itself. The body has run when `COMMIT` fails.
  @Test func rollbackJournalCommitFailsAgainstAReader() async throws {
    let url = Support.temporaryURL()
    defer { Support.removeDirectory(of: url) }
    try await MD.makeFile(at: url, journalMode: .delete, rows: 0)
    let a = try await Database.open(url: url, configuration: MD.configuration(journalMode: .delete))
    let b = try await Database.open(
      url: url,
      configuration: MD.configuration(journalMode: .delete, busyTimeout: .milliseconds(50))
    )
    defer {
      a.close()
      b.close()
    }
    let entered = MDSignal()
    let release = MDSignal()
    let reader = Task {
      try await a.read { db in
        let count = try await MD.rowCount(db)
        entered.fire()
        await release.wait()
        // The snapshot held: B's row never became visible to this transaction.
        return (count, try await MD.rowCount(db))
      }
    }
    await entered.wait()

    let events = MDEvents()
    let (error, statements) = await b.recordingExecutedSQL {
      await Support.error {
        try await b.write { db in
          try await MD.insert("b", on: db)
          events.append("b body ran")
        }
      }
    }
    let busy = try #require(error as? LoomError)
    #expect(busy.sqlite == .busy)
    #expect(LoomORMError.isBusy(busy))
    #expect(events.all == ["b body ran"])
    // The statement that failed is the commit, and LoomCore rolled the transaction back.
    #expect(
      statements == ["BEGIN IMMEDIATE TRANSACTION", MD.insertSQL, "COMMIT TRANSACTION", "ROLLBACK TRANSACTION"]
    )

    release.fire()
    let counts = try await reader.value
    #expect(counts == (0, 0))
    #expect(try await MD.labels(a).isEmpty)
    #expect(try await MD.labels(b).isEmpty)
    a.close()
    b.close()
    let check = try Database.open(url: url)
    defer { check.close() }
    #expect(try await MD.labels(check).isEmpty)
  }

  /// `10` §6.9: two instances on one file, both bodies awaiting only `@DatabaseActor` functions. Neither gives up
  /// the actor between `BEGIN` and `COMMIT`, so each finds the lock free. (With raw inserts; the `db.insert` form
  /// of the case is `DatabaseWriteTests.twoInstancesWithBodiesOnTheActorBothCommit`.)
  @Test func twoInstancesWithBodiesOnTheActorBothCommit() async throws {
    let url = Support.temporaryURL()
    defer { Support.removeDirectory(of: url) }
    try await MD.makeFile(at: url, journalMode: .wal, rows: 0)
    // The default busy timeout, 5 s: a body that lost the actor with its lock held would cost all of it.
    let a = try await Database.open(url: url, configuration: MD.configuration())
    let b = try await Database.open(url: url, configuration: MD.configuration())
    defer {
      a.close()
      b.close()
    }
    #expect(try await a.getBusyTimeout() == 5000)
    // The elapsed time below is mostly the wait for `DatabaseActor`, which every suite shares, so the bound must
    // not sit near the cost it is there to detect. The timeout is raised to 60 s: a body that lost the actor
    // with its lock held would cost all of it, and the bound is half of that.
    _ = try await a.setBusyTimeout(milliseconds: 60_000)
    _ = try await b.setBusyTimeout(milliseconds: 60_000)

    let clock = ContinuousClock()
    let start = clock.now
    let tasks = [("a", a), ("b", b)].map { label, db in
      Task {
        try await db.write { db in
          for number in 0..<200 {
            try await db.exec(raw: MD.insertSQL, binding: "\(label)\(number)")
          }
        }
      }
    }
    for task in tasks {
      try await task.value
    }
    let elapsed = clock.now - start
    // Far less than the timeout: the measurement of `10` §6.9 is 2 ms; the bound leaves room for a loaded machine.
    #expect(elapsed < .seconds(30))
    #expect(try await MD.rowCount(a) == 400)
    #expect(try await MD.rowCount(b) == 400)
  }

  /// `10` §6.3 rule 5: the upgrade from reader to writer after another connection committed fails at once with
  /// `SQLITE_BUSY_SNAPSHOT`; the busy timeout does not apply.
  @Test func writingInsideReadAfterAnotherCommitIsBusySnapshot() async throws {
    let url = Support.temporaryURL()
    defer { Support.removeDirectory(of: url) }
    try await MD.makeFile(at: url, journalMode: .wal, rows: 0)
    let a = try await Database.open(url: url, configuration: MD.configuration())
    let b = try await Database.open(url: url, configuration: MD.configuration(busyTimeout: .seconds(2)))
    defer {
      a.close()
      b.close()
    }

    let clock = ContinuousClock()
    var elapsed: Duration = .zero
    let error = await Support.error {
      try await b.read { db in
        #expect(try await MD.rowCount(db) == 0)
        try await MD.insert("a", on: a)
        let start = clock.now
        defer { elapsed = clock.now - start }
        try await MD.insert("b", on: db)
      }
    }
    let busy = try #require(error as? LoomError)
    #expect(busy.sqlite == .busy)
    #expect(busy.sqliteExtended == .busySnapshot)
    #expect(LoomORMError.isBusy(busy))
    #expect(elapsed < .seconds(1))
    #expect(try await MD.labels(b) == ["a"])
  }

  /// `10` §6.3 rule 5: while another connection holds the write lock the upgrade fails at once with plain
  /// `SQLITE_BUSY`; SQLite does not consult the busy handler.
  @Test func writingInsideReadAgainstAWriterFailsAtOnce() async throws {
    let url = Support.temporaryURL()
    defer { Support.removeDirectory(of: url) }
    try await MD.makeFile(at: url, journalMode: .wal, rows: 0)
    let a = try await Database.open(url: url, configuration: MD.configuration())
    let b = try await Database.open(url: url, configuration: MD.configuration(busyTimeout: .seconds(2)))
    defer {
      a.close()
      b.close()
    }
    let entered = MDSignal()
    let release = MDSignal()
    let holder = Task {
      try await a.write { db in
        try await MD.insert("a", on: db)
        entered.fire()
        await release.wait()
      }
    }
    await entered.wait()

    let clock = ContinuousClock()
    var elapsed: Duration = .zero
    let error = await Support.error {
      try await b.read { db in
        #expect(try await MD.rowCount(db) == 0)
        let start = clock.now
        defer { elapsed = clock.now - start }
        try await MD.insert("b", on: db)
      }
    }
    release.fire()
    try await holder.value

    let busy = try #require(error as? LoomError)
    #expect(busy.sqlite == .busy)
    #expect(busy.sqliteExtended != .busySnapshot)
    // No extended code beyond the primary one.
    #expect(busy.sqliteExtended?.rawValue == 5)
    // Well under the 2 s timeout.
    #expect(elapsed < .seconds(1))
    #expect(try await MD.labels(b) == ["a"])
  }

  /// `10` §6.3 rule 2: every statement of the body sees the snapshot of its first read (WAL).
  @Test func readSeesOneSnapshot() async throws {
    let url = Support.temporaryURL()
    defer { Support.removeDirectory(of: url) }
    try await MD.makeFile(at: url, journalMode: .wal, rows: 1)
    let db = try await Database.open(url: url, configuration: MD.configuration())
    let other = try await Database.open(url: url, configuration: MD.configuration())
    defer {
      db.close()
      other.close()
    }

    let (before, after) = try await db.read { db in
      let before = try await MD.rowCount(db)
      // An autocommit insert of the second connection, committed while this body is open.
      try await MD.insert("other", on: other)
      #expect(try await MD.rowCount(other) == 2)
      return (before, try await MD.rowCount(db))
    }
    #expect(before == 1)
    #expect(after == 1)
    #expect(try await MD.rowCount(db) == 2)
  }

  // MARK: Cancellation

  /// `10` §6.4 rule 5, §6.7 rule 6: a task cancelled mid-statement has its statement interrupted; the scope
  /// throws `CancellationError`, and nothing the body wrote is committed.
  @Test func cancellationMidWriteThrowsCancellationErrorAndLeavesNoRows() async throws {
    let db = try await MD.memoryWithRows()
    defer { db.close() }
    let entered = MDSignal()

    let writer = Task {
      try await db.write { db in
        try await MD.insert("before", on: db)
        entered.fire()
        // A write that does not end by itself in any reasonable time.
        try await db.exec(
          raw: """
            WITH RECURSIVE "n"("x") AS (SELECT 1 UNION ALL SELECT "x" + 1 FROM "n" WHERE "x" < 100000000000) \
            INSERT INTO "md_row" ("label") SELECT 'n' || "x" FROM "n" WHERE "x" % 1000000 = 0
            """
        )
      }
    }
    // The statement holds `DatabaseActor` while it runs, so the cancellation comes from outside it.
    let canceller = Task.detached {
      await entered.wait()
      try await Task.sleep(for: .milliseconds(50))
      writer.cancel()
    }
    let error = await Support.error { try await writer.value }
    try await canceller.value
    #expect(error is CancellationError)
    // LoomCore keeps the connection open.
    #expect(try await MD.labels(db).isEmpty)
    #expect(!db.isInTransaction)
    try await db.write { db in try await MD.insert("later", on: db) }
    #expect(try await MD.labels(db) == ["later"])
  }

  /// The same for a body that is suspended between two statements when its task is cancelled.
  @Test func cancellationOfASuspendedWriteRollsBack() async throws {
    let db = try await MD.memoryWithRows()
    defer { db.close() }
    let entered = MDSignal()

    let (error, statements) = await db.recordingExecutedSQL {
      let writer = Task {
        try await db.write { db in
          try await MD.insert("before", on: db)
          entered.fire()
          try await Task.sleep(for: .seconds(30))
          try await MD.insert("never", on: db)
        }
      }
      await entered.wait()
      writer.cancel()
      return await Support.error { try await writer.value }
    }
    #expect(error is CancellationError)
    #expect(statements == ["BEGIN IMMEDIATE TRANSACTION", MD.insertSQL, "ROLLBACK TRANSACTION"])
    #expect(try await MD.labels(db).isEmpty)
  }
}
