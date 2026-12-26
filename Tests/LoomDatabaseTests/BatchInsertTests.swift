import Foundation
@_spi(Testing) import LoomCore
import LoomTesting
import Testing

@testable import Loom

/// Counts the physical transactions LoomCore begins on its database.
private final class CfBeginCounter: Database.Service {
  var begins = 0

  override func transactionWillBegin() {
    begins += 1
  }
}

/// Cancels the task that is writing, from inside its statement, when the `threshold`-th row change of the
/// connection is reported. The update hook runs synchronously in the task that steps the statement.
private final class CfCancelAfterRows: Database.Service {
  var threshold = Int.max
  var changes = 0

  override class var usesChangeTracking: Bool { true }

  override func rowDidChange(_ change: Database.RowChange) {
    changes += 1
    if changes == threshold {
      withUnsafeCurrentTask { $0?.cancel() }
    }
  }
}

/// `04-writes.md` §11, `BatchInsertTests`: `insert(contentsOf:)` (§6.2 rule 6, §6.10, §6.11).
@DatabaseActor
@Suite struct BatchInsertTests {
  static let schema = Schema(tables: [User.self, File.self, UserFile.self])
  static let begin = "BEGIN IMMEDIATE TRANSACTION"
  static let commit = "COMMIT TRANSACTION"
  static let rollback = "ROLLBACK TRANSACTION"

  static func database() async throws -> Database {
    try await Support.memory(Migrator(migrations: [], schema: schema))
  }

  static func users(_ count: Int) -> [User.Draft] {
    (1...count).map { User.Draft(name: "user \($0)") }
  }

  /// `04` §6.2 rule 6: the guard returns before `write {}` and before `cached {}`.
  @Test func emptyArrayNoStatementNoTransaction() async throws {
    let db = try await Self.database()
    defer { db.close() }
    let counter = db.getService(CfBeginCounter.self)
    let before = db.statementStatistics

    let (rows, statements) = try await db.recordingExecutedSQL {
      try await db.insert(contentsOf: [User.Draft]())
    }
    #expect(rows == [])
    #expect(statements == [])
    #expect(db.statementStatistics == before)
    #expect(counter.begins == 0)
    #expect(try await Support.count("user", on: db) == 0)
  }

  /// `04` §6.2 rule 6: one statement per draft keeps the result index aligned with the input.
  @Test func returnsRowsInInputOrder() async throws {
    let db = try await Self.database()
    defer { db.close() }
    let user = try await db.insert(User.Draft(name: "ada"))
    let file = try await db.insert(File.Draft(path: "/a"))
    // 50 distinct sizes in an order that is neither ascending nor descending.
    let sizes = (0..<50).map { ($0 * 37 + 11) % 50 }
    #expect(Set(sizes).count == 50)
    let input = sizes.map { UserFile.Draft(userID: user.id, fileID: file.id, size: $0, count: 1) }

    let result = try await db.insert(contentsOf: input)
    #expect(result.map(\.size) == input.map(\.size))
    #expect(result.map(\.id) == input.map(\.id))
    #expect(try await Support.count("user_file", on: db) == 50)
  }

  /// `04` §6.2 rules 1 and 6: each draft binds `NULL` and gets `max(rowid) + 1`.
  @Test func rowidKeysAssignedSequentially() async throws {
    let db = try await Self.database()
    defer { db.close() }
    let drafts = Self.users(10)
    let result = try await db.insert(contentsOf: drafts)
    #expect(result.map(\.id) == (1...10).map { User.ID($0) })
    #expect(result.map(\.name) == drafts.map(\.name))
  }

  /// `04` §6.10: the batch opens `write {}`, one physical transaction.
  @Test func oneImmediateTransaction() async throws {
    let db = try await Self.database()
    defer { db.close() }
    let counter = db.getService(CfBeginCounter.self)
    #expect(counter.begins == 0)

    let (rows, statements) = try await db.recordingExecutedSQL {
      try await db.insert(contentsOf: Self.users(4))
    }
    #expect(rows.count == 4)
    #expect(statements == [Self.begin] + Array(repeating: User.insertSQL, count: 4) + [Self.commit])
    #expect(counter.begins == 1)
  }

  /// `04` §6.11 rules 1, 2 and 5: one cache entry serves the whole batch; the transaction statements are
  /// LoomCore's, uncached and not counted.
  @Test func oneStatementPerDraftOneCacheEntry() async throws {
    let db = try await Self.database()
    defer { db.close() }
    let before = db.statementStatistics

    let (rows, statements) = try await db.recordingExecutedSQL {
      try await db.insert(contentsOf: Self.users(100))
    }
    #expect(rows.count == 100)
    #expect(statements.filter { $0 == User.insertSQL }.count == 100)
    #expect(statements.count == 102)
    let after = db.statementStatistics
    #expect(after.prepares == before.prepares + 1)
    #expect(after.cacheHits == before.cacheHits + 99)
  }

  /// `04` §6.2 rule 6, §6.6: any failure rolls the whole batch back, and the error is mapped after that.
  @Test func failureRollsBackAll() async throws {
    let db = try await Self.database()
    defer { db.close() }
    var drafts = Self.users(10)
    // The 7th draft asks for the key the 1st was given.
    drafts[6] = User.Draft(id: 1, name: "duplicate")

    let (error, statements) = await db.recordingExecutedSQL {
      await Support.error { _ = try await db.insert(contentsOf: drafts) }
    }
    #expect(error as? LoomORMError == .uniqueViolation(table: "user", columns: ["id"]))
    #expect(try await Support.count("user", on: db) == 0)
    #expect(statements.first == Self.begin)
    #expect(statements.last == Self.rollback)
    #expect(!statements.contains(Self.commit))
    // The six that succeeded and the one that failed; no draft after it was tried.
    #expect(statements.filter { $0 == User.insertSQL }.count == 7)
    #expect(statements.count == 9)
  }

  /// `04` §6.2 rule 6, §6.10 rule 1: inside a caller's transaction the batch is a savepoint.
  @Test func savepointWhenNested() async throws {
    let db = try await Self.database()
    defer { db.close() }
    let counter = db.getService(CfBeginCounter.self)
    let a = User(id: 1, name: "a")
    let b = User(id: 20, name: "b")

    let (failure, statements) = try await db.recordingExecutedSQL {
      try await db.write { db in
        _ = try await db.insert(a)
        let failure = await Support.error {
          _ = try await db.insert(contentsOf: [User.Draft(name: "ok"), User.Draft(id: 1, name: "bad")])
        }
        #expect(db.isInTransaction)
        _ = try await db.insert(b)
        return failure as? LoomORMError
      }
    }
    #expect(failure == .uniqueViolation(table: "user", columns: ["id"]))
    #expect(try await Support.strings(#"SELECT "name" FROM "user" ORDER BY "id""#, on: db) == ["a", "b"])
    #expect(counter.begins == 1)

    #expect(statements.filter { $0 == Self.begin }.count == 1)
    #expect(statements.first == Self.begin)
    #expect(!statements.contains { $0.hasPrefix("BEGIN") && $0 != Self.begin })
    let savepoints = statements.indices.filter { statements[$0].hasPrefix("SAVEPOINT ") }
    #expect(savepoints.count == 1)
    let savepoint = try #require(savepoints.first)
    let name = String(statements[savepoint].dropFirst("SAVEPOINT ".count))
    #expect(!name.isEmpty)
    let rollbacks = statements.indices.filter { statements[$0].hasPrefix("ROLLBACK TO SAVEPOINT ") }
    let releases = statements.indices.filter { statements[$0].hasPrefix("RELEASE SAVEPOINT ") }
    #expect(rollbacks.map { statements[$0] } == ["ROLLBACK TO SAVEPOINT \(name)"])
    #expect(releases.map { statements[$0] } == ["RELEASE SAVEPOINT \(name)"])
    if let rolledBack = rollbacks.first, let released = releases.first {
      #expect(savepoint < rolledBack)
      #expect(rolledBack < released)
    }
    #expect(statements.filter { $0 == Self.commit }.count == 1)
    #expect(statements.last == Self.commit)
    #expect(!statements.contains(Self.rollback))
    #expect(
      statements == [
        Self.begin, User.insertSQL, "SAVEPOINT \(name)", User.insertSQL, User.insertSQL,
        "ROLLBACK TO SAVEPOINT \(name)", "RELEASE SAVEPOINT \(name)", User.insertSQL, Self.commit,
      ]
    )
  }

  /// `04` §6.2 rule 6, §6.13 rule 3: a cancelled batch throws `CancellationError` and keeps no row.
  ///
  /// The spec's "a draft whose insert awaits a gate" has no literal form: binding a draft is synchronous and
  /// the batch awaits nothing but its own statements. A second task that cancels the batch from outside would
  /// race those statements. The cancellation here comes from inside the batch instead, which is exact: a
  /// `Database.Service` cancels the running task in the update hook of the third row, that is, while the
  /// third of ten statements is being stepped. A second batch is cancelled before it starts, which is the
  /// state of a task cancelled while it waits for LoomCore's gate.
  @Test func cancellationLeavesNothing() async throws {
    let db = try await Self.database()
    defer { db.close() }
    let canceller = db.getService(CfCancelAfterRows.self)
    canceller.threshold = 3

    let midBatch = Task {
      await db.recordingExecutedSQL {
        await Support.error { _ = try await db.insert(contentsOf: Self.users(10)) }
      }
    }
    let (error, statements) = await midBatch.value
    #expect(error is CancellationError)
    #expect(try await Support.count("user", on: db) == 0)
    #expect(db.isInTransaction == false)
    // Three rows were written before the cancellation, and none after it.
    #expect(canceller.changes == 3)
    #expect(statements.first == Self.begin)
    #expect(!statements.contains(Self.commit))
    // Measured on SQLite 3.54: the interrupt ends the third statement itself, SQLite rolls the physical
    // transaction back (§6.13 rule 3) and LoomCore has no `ROLLBACK` left to issue. A build of SQLite that lets
    // the third statement finish fails the batch before the fourth, and LoomCore's `ROLLBACK` follows.
    let attempted = [Self.begin] + Array(repeating: User.insertSQL, count: 3)
    #expect(statements == attempted || statements == attempted + [Self.rollback])

    canceller.threshold = .max
    canceller.changes = 0
    let beforeItStarts = Task {
      withUnsafeCurrentTask { $0?.cancel() }
      return await db.recordingExecutedSQL {
        await Support.error { _ = try await db.insert(contentsOf: Self.users(10)) }
      }
    }
    let (early, earlyStatements) = await beforeItStarts.value
    #expect(early is CancellationError)
    #expect(earlyStatements == [])
    #expect(canceller.changes == 0)
    #expect(try await Support.count("user", on: db) == 0)

    // The connection is usable, and the same batch goes through.
    #expect(try await db.insert(contentsOf: Self.users(10)).count == 10)
  }

  /// `04` §3.2, §6.2 rule 6: there is no chunking; one draft is one statement, whatever the size of the batch.
  @Test func largeBatchNoChunking() async throws {
    let db = try await Self.database()
    defer { db.close() }
    let counter = db.getService(CfBeginCounter.self)

    let (rows, statements) = try await db.recordingExecutedSQL {
      try await db.insert(contentsOf: Self.users(5_000))
    }
    #expect(rows.count == 5_000)
    #expect(rows.last?.id == 5_000)
    #expect(try await Support.count("user", on: db) == 5_000)
    #expect(counter.begins == 1)
    #expect(statements.count == 5_002)
    #expect(statements.first == Self.begin)
    #expect(statements.last == Self.commit)
    #expect(Set(statements) == [Self.begin, User.insertSQL, Self.commit])
    // The one statement text has one row of values and no `IN` list.
    #expect(User.insertSQL == #"INSERT INTO "user" ("id", "name") VALUES (?, ?) RETURNING "user"."id", "user"."name""#)
    #expect(!statements.contains { $0.contains(" IN ") || $0.contains("), (") })
  }

  /// `04` §6.10 rule 4: `BEGIN IMMEDIATE` fails after the busy timeout, before any draft is inserted.
  @Test func busyAtBeginThrowsBeforeAnyInsert() async throws {
    let url = Support.temporaryURL()
    defer { Support.removeDirectory(of: url) }
    var configuration = Support.configuration(Migrator(migrations: [], schema: Self.schema))
    configuration.busyTimeout = .milliseconds(50)
    let db = try await Database.open(url: url, configuration: configuration)
    defer { db.close() }
    let holder = try Database.open(url: url)
    defer { holder.close() }
    try await holder.exec(raw: "BEGIN IMMEDIATE")
    let before = db.statementStatistics

    let clock = ContinuousClock()
    let start = clock.now
    let (error, statements) = await db.recordingExecutedSQL {
      await Support.error { _ = try await db.insert(contentsOf: Self.users(3)) }
    }
    let elapsed = clock.now - start
    #expect(!(error is LoomORMError))
    #expect((error as? LoomError)?.sqlite == .busy)
    #expect(LoomORMError.isBusy(try #require(error)))
    // No draft statement was prepared or stepped.
    #expect(db.statementStatistics == before)
    #expect(!statements.contains(User.insertSQL))
    #expect(!statements.contains { $0.hasPrefix("INSERT") })
    #expect(!statements.contains(Self.commit))
    #expect(db.isInTransaction == false)
    // The wait was the busy timeout (a lower bound; SQLite's back-off steps make the total a little uneven).
    #expect(elapsed >= .milliseconds(40))

    try await holder.exec(raw: "ROLLBACK")
    #expect(try await Support.count("user", on: db) == 0)
    #expect(try await db.insert(contentsOf: Self.users(3)).map(\.id) == [1, 2, 3])
  }
}
