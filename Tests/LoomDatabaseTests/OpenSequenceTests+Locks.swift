import Foundation
@_spi(Testing) import LoomCore
import Testing

@testable import Loom

// `open` against other connections (`10-database-and-configuration.md` §6.1 step 2.2, §8).
//
// The other connection is a LoomCore connection that the case itself drives with raw `BEGIN …` and `COMMIT`
// statements, so that no transaction scope holds LoomCore's gate. Where `open` waits inside SQLite, through the
// busy handler, it holds `DatabaseActor`, and only a connection outside the actor can end its transaction
// meanwhile: those cases use `MDOutsideConnection`.

extension OpenSequenceTests {
  // MARK: Changing the journal mode

  /// To WAL against a writer that has not begun to commit: SQLite fails at once and does not consult the busy
  /// handler, so `open` retries, and its sleeps leave the actor to the writer.
  @Test func journalModeChangeWaitsForAWriter() async throws {
    let url = Support.temporaryURL()
    defer { Support.removeDirectory(of: url) }
    try await MD.makeFile(at: url, journalMode: .delete)
    let a = try Database.open(url: url)
    defer { a.close() }
    try await a.exec(raw: "BEGIN IMMEDIATE")
    try await MD.insert("a", on: a)
    let committed = MDEvents()
    let commit = Task {
      try await Task.sleep(for: .milliseconds(100))
      try await a.exec(raw: "COMMIT")
      committed.append("commit")
    }

    let clock = ContinuousClock()
    let start = clock.now
    // The timeout is only an upper bound for the retries. It is generous because every suite shares
    // `DatabaseActor`: under a full run the writer's task can wait seconds for the actor before it commits.
    let b = try await Database.open(url: url, configuration: MD.configuration(busyTimeout: .seconds(30)))
    defer { b.close() }
    // `open` returned after the writer committed, and not before.
    #expect(committed.all == ["commit"])
    #expect(clock.now - start >= .milliseconds(90))
    try await commit.value
    #expect(try await b.getJournalMode() == .wal)
    #expect(try await MD.rowCount(b) == 2)
  }

  @Test func journalModeChangeAgainstAWriterIsBusyAfterTheTimeout() async throws {
    let url = Support.temporaryURL()
    defer { Support.removeDirectory(of: url) }
    try await MD.makeFile(at: url, journalMode: .delete)
    let a = try Database.open(url: url)
    defer { a.close() }
    try await a.exec(raw: "BEGIN IMMEDIATE")
    try await MD.insert("a", on: a)

    let error = await MD.loomError {
      try await MD.openAndClose(url, MD.configuration(busyTimeout: .milliseconds(20)))
    }
    #expect(error?.sqlite == .busy)
    #expect(error.map(LoomORMError.isBusy) == true)
    try await a.exec(raw: "COMMIT")
    // Nothing was changed.
    #expect(try MD.formatVersions(url) == [1, 1])

    // B's connection is closed: a file leaves WAL mode only when no other connection has it open, an idle one
    // included (§6.1 step 2.2), and A can take it there and back.
    #expect(try await a.setJournalMode(.wal) == .wal)
    #expect(try await a.setJournalMode(.delete) == .delete)
  }

  /// To WAL against a reader: SQLite waits through the busy handler, so the timeout of step 2.1 applies. The
  /// wait holds `DatabaseActor`; the reader is a connection outside it.
  @Test func journalModeChangeWaitsForAReader() async throws {
    let url = Support.temporaryURL()
    defer { Support.removeDirectory(of: url) }
    try await MD.makeFile(at: url, journalMode: .delete)
    let a = try MDOutsideConnection(url)
    defer { a.close() }
    try a.exec("BEGIN")
    try a.exec(MD.countSQL)
    a.exec("COMMIT", after: .milliseconds(100))

    let clock = ContinuousClock()
    let start = clock.now
    let b = try await Database.open(url: url, configuration: MD.configuration(busyTimeout: .seconds(2)))
    defer { b.close() }
    #expect(clock.now - start >= .milliseconds(90))
    #expect(try await b.getJournalMode() == .wal)
  }

  @Test func journalModeChangeAgainstAReaderIsBusyAfterTheTimeout() async throws {
    let url = Support.temporaryURL()
    defer { Support.removeDirectory(of: url) }
    try await MD.makeFile(at: url, journalMode: .delete)
    let a = try Database.open(url: url)
    defer { a.close() }
    try await a.exec(raw: "BEGIN")
    #expect(try await MD.rowCount(a) == 1)

    let error = await MD.loomError {
      try await MD.openAndClose(url, MD.configuration(busyTimeout: .milliseconds(20)))
    }
    #expect(error?.sqlite == .busy)
    try await a.exec(raw: "COMMIT")
    #expect(try MD.formatVersions(url) == [1, 1])
  }

  /// A WAL file asked for WAL: the statement takes no lock, and the migrator of an up-to-date database only reads
  /// (§6.1 step 4), so `open` succeeds while another connection writes.
  @Test func openOfAnUpToDateWALFileSucceedsWhileAnotherConnectionWrites() async throws {
    let url = Support.temporaryURL()
    defer { Support.removeDirectory(of: url) }
    try await MD.makeManagedFile(at: url, journalMode: .wal)
    let a = try Database.open(url: url)
    defer { a.close() }
    let schemaVersion = try await Support.schemaVersion(a)
    let log = try await Support.log(a)
    try await a.exec(raw: "BEGIN IMMEDIATE")
    try await a.exec(raw: #"INSERT INTO "user" ("name") VALUES ('grace')"#)

    let configuration = MD.configuration(busyTimeout: .milliseconds(50), migrator: Support.runningMigrator())
    let b = try await Database.open(url: url, configuration: configuration)
    defer { b.close() }
    #expect(try await b.getJournalMode() == .wal)
    #expect(try await Support.schemaVersion(b) == schemaVersion)
    #expect(try await Support.log(b) == log)
    // A's insert is not committed.
    #expect(try await Support.count("user", on: b) == 1)
    #expect(try await Support.count("file", on: b) == 0)
    try await a.exec(raw: "COMMIT")
    #expect(try await Support.count("user", on: b) == 2)
    #expect(try await Support.schemaVersion(b) == schemaVersion)
  }

  /// Away from WAL: needs every other connection closed, an idle one too.
  @Test func leavingWALNeedsEveryOtherConnectionClosed() async throws {
    let url = Support.temporaryURL()
    defer { Support.removeDirectory(of: url) }
    try await MD.makeFile(at: url, journalMode: .wal)
    let idle = try Database.open(url: url)
    // Idle, but connected: it has read the file once.
    #expect(try await MD.rowCount(idle) == 1)

    var configuration = MD.configuration(journalMode: .delete, busyTimeout: .milliseconds(50))
    configuration.synchronous = .full
    let error = await MD.loomError { try await MD.openAndClose(url, configuration) }
    #expect(error?.sqlite == .busy)
    #expect(try MD.formatVersions(url) == [2, 2])

    idle.close()
    let db = try await Database.open(url: url, configuration: configuration)
    defer { db.close() }
    #expect(try await db.getJournalMode() == .delete)
    #expect(try await db.getSynchronous() == .full)
    #expect(try MD.formatVersions(url) == [1, 1])
  }

  // MARK: The mode the file has

  /// A rollback-journal file asked for its own mode: the statement reads the file, and waits while another
  /// connection holds it exclusively.
  @Test func openOfARollbackJournalFileWaitsForAnExclusiveHolder() async throws {
    let url = Support.temporaryURL()
    defer { Support.removeDirectory(of: url) }
    try await MD.makeFile(at: url, journalMode: .delete)
    let a = try Database.open(url: url)
    defer { a.close() }
    let configuration = MD.configuration(journalMode: .delete, busyTimeout: .milliseconds(50))

    try await a.exec(raw: "BEGIN EXCLUSIVE")
    let clock = ContinuousClock()
    let start = clock.now
    let error = await MD.loomError { try await MD.openAndClose(url, configuration) }
    #expect(error?.sqlite == .busy)
    #expect(clock.now - start >= .milliseconds(40))
    try await a.exec(raw: "COMMIT")

    let db = try await Database.open(url: url, configuration: configuration)
    #expect(try await db.getJournalMode() == .delete)
    db.close()
  }

  /// It succeeds while another connection reads, and while one is inside a write transaction that has not begun
  /// to commit.
  @Test func openOfARollbackJournalFileSucceedsBesideAReaderAndAWriter() async throws {
    let url = Support.temporaryURL()
    defer { Support.removeDirectory(of: url) }
    try await MD.makeFile(at: url, journalMode: .delete)
    let a = try Database.open(url: url)
    defer { a.close() }
    let configuration = MD.configuration(journalMode: .delete, busyTimeout: .milliseconds(50))

    try await a.exec(raw: "BEGIN")
    #expect(try await MD.rowCount(a) == 1)
    let besideReader = try await Database.open(url: url, configuration: configuration)
    #expect(try await besideReader.getJournalMode() == .delete)
    #expect(try await MD.rowCount(besideReader) == 1)
    besideReader.close()
    try await a.exec(raw: "COMMIT")

    try await a.exec(raw: "BEGIN IMMEDIATE")
    try await MD.insert("a", on: a)
    let besideWriter = try await Database.open(url: url, configuration: configuration)
    #expect(try await besideWriter.getJournalMode() == .delete)
    #expect(try await MD.rowCount(besideWriter) == 1)
    besideWriter.close()
    try await a.exec(raw: "COMMIT")
    #expect(try MD.formatVersions(url) == [1, 1])
  }

  /// A WAL file asked for WAL: no lock is taken, whatever other connections are doing.
  @Test func openOfAWALFileSucceedsBesideAnExclusiveHolder() async throws {
    let url = Support.temporaryURL()
    defer { Support.removeDirectory(of: url) }
    try await MD.makeFile(at: url, journalMode: .wal)
    let a = try Database.open(url: url)
    defer { a.close() }
    try await a.exec(raw: "BEGIN EXCLUSIVE")
    try await MD.insert("a", on: a)

    let db = try await Database.open(url: url, configuration: MD.configuration(busyTimeout: .milliseconds(50)))
    defer { db.close() }
    #expect(try await db.getJournalMode() == .wal)
    #expect(try await MD.rowCount(db) == 1)
    try await a.exec(raw: "COMMIT")
    #expect(try await MD.rowCount(db) == 2)
  }

  // MARK: Busy shapes

  /// `10` §8: in a rollback-journal mode a read of `open` waits for an exclusive holder, and its `.busy` leaves
  /// `open` as a bare `LoomError`.
  @Test func aBusyReadOfOpenIsABareLoomError() async throws {
    let url = Support.temporaryURL()
    defer { Support.removeDirectory(of: url) }
    try await MD.makeManagedFile(at: url, journalMode: .delete)
    let a = try Database.open(url: url)
    defer { a.close() }
    try await a.exec(raw: "BEGIN EXCLUSIVE")
    try await a.exec(raw: #"INSERT INTO "user" ("name") VALUES ('grace')"#)

    let configuration = MD.configuration(
      journalMode: .delete,
      busyTimeout: .milliseconds(50),
      migrator: Support.runningMigrator()
    )
    let thrown = await Support.error { try await MD.openAndClose(url, configuration) }
    // Not wrapped in `.migrationFailed`.
    let error = try #require(thrown as? LoomError)
    #expect(error.sqlite == .busy)
    #expect(error.sqliteExtended?.rawValue == 5)
    #expect(LoomORMError.isBusy(error))

    // Nothing was written, and a later `open` succeeds.
    try await a.exec(raw: "COMMIT")
    let db = try await Database.open(url: url, configuration: configuration)
    defer { db.close() }
    #expect(try await Support.count("user", on: db) == 2)
  }
}
