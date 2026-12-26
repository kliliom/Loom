import Foundation
@_spi(Testing) import LoomCore
import Testing

@testable import Loom

// Files `open` must not change, cannot read or may not write (`10-database-and-configuration.md` §6.1 steps 1
// and 2.2; Requirements 4 and 16 to 18).

extension OpenSequenceTests {
  // MARK: Pinned SQLite behaviour

  /// Why the database is classified before the journal mode is set (§6.1 step 2.2): `PRAGMA journal_mode = WAL`
  /// is a write. It changes the header in three places and nowhere else, and creates no file.
  @Test func settingWALChangesTheHeaderInThreePlaces() async throws {
    let url = Support.temporaryURL()
    defer { Support.removeDirectory(of: url) }
    try await MD.makeFile(at: url, journalMode: .delete)
    let before = try MD.bytes(url)
    #expect(Array(before[18...19]) == [1, 1])

    let db = try Database.open(url: url)
    defer { db.close() }
    #expect(try await db.setJournalMode(.wal) == .wal)
    let after = try MD.bytes(url)

    // The two format versions, the change counter and the version-valid-for number.
    var expected = before
    expected[18] = 2
    expected[19] = 2
    for offset in [24, 92] {
      let number = MD.headerNumber(before, at: offset) + 1
      for byte in 0..<4 {
        expected[offset + byte] = UInt8(truncatingIfNeeded: number >> UInt32(8 * (3 - byte)))
      }
    }
    #expect(MD.headerNumber(after, at: 24) == MD.headerNumber(before, at: 24) + 1)
    #expect(MD.headerNumber(after, at: 92) == MD.headerNumber(before, at: 92) + 1)
    #expect(after == expected)
    let changed = zip(before, after).enumerated().filter { $0.element.0 != $0.element.1 }.map(\.offset)
    #expect(changed.allSatisfy { [18, 19].contains($0) || (24...27).contains($0) || (92...95).contains($0) })

    // The statement alone creates neither file; the next statement that reads the file creates both.
    #expect(!MD.exists(url, "-wal"))
    #expect(!MD.exists(url, "-shm"))
    #expect(try await MD.rowCount(db) == 1)
    #expect(MD.exists(url, "-wal"))
    #expect(MD.exists(url, "-shm"))
  }

  // MARK: Unmanaged databases

  /// `10` Requirement 16: refused before anything is written, the journal mode included. The case fails when the
  /// journal mode is set before the database is classified: bytes 18 and 19 then read `02 02`.
  @Test func anUnmanagedDatabaseIsRefusedByteForByteUnchanged() async throws {
    let url = Support.temporaryURL()
    defer { Support.removeDirectory(of: url) }
    try await MD.makeFile(at: url, journalMode: .delete)
    let before = try MD.bytes(url)

    // The default `journalMode = .wal`.
    let error = await MD.ormError {
      try await MD.openAndClose(url, Support.configuration(Support.runningMigrator()))
    }
    guard case .unmanagedDatabase? = error else {
      Issue.record("unexpected \(String(describing: error))")
      return
    }
    let after = try MD.bytes(url)
    #expect(Array(after[18...19]) == [1, 1])
    #expect(after == before)
    for suffix in ["-wal", "-shm", "-journal"] {
      #expect(!MD.exists(url, suffix))
    }

    // Without a migrator the same file opens, and is in WAL mode afterwards.
    let db = try await Database.open(url: url, configuration: DatabaseConfiguration())
    #expect(try await db.getJournalMode() == .wal)
    #expect(try await MD.rowCount(db) == 1)
    db.close()
    #expect(try MD.formatVersions(url) == [2, 2])
  }

  /// The same for a file already in WAL mode that its last connection closed: the database file's bytes are
  /// equal. (What SQLite does to the `-wal` and `-shm` files of any reader is not prevented, §6.1 step 2.2.)
  @Test func anUnmanagedWALDatabaseIsRefusedWithItsBytesUnchanged() async throws {
    let url = Support.temporaryURL()
    defer { Support.removeDirectory(of: url) }
    try await MD.makeFile(at: url, journalMode: .wal)
    let before = try MD.bytes(url)
    #expect(Array(before[18...19]) == [2, 2])

    for journalMode in [Database.JournalMode.wal, .delete] {
      let error = await MD.ormError {
        try await MD.openAndClose(url, MD.configuration(journalMode: journalMode, migrator: Support.runningMigrator()))
      }
      guard case .unmanagedDatabase? = error else {
        Issue.record("unexpected \(String(describing: error))")
        return
      }
      #expect(try MD.bytes(url) == before)
    }
  }

  // MARK: Read-only

  /// `10` Requirement 4, §3 `readOnly`.
  @Test func readOnlyOpenOfARollbackJournalFile() async throws {
    let url = Support.temporaryURL()
    defer { Support.removeDirectory(of: url) }
    try await MD.makeManagedFile(at: url, journalMode: .delete)
    let before = try MD.bytes(url)

    // A pending migration: `migrate` would run it. Its statement changes no table, so the schema validates.
    let ran = MDEvents()
    var migrator = Support.runningMigrator()
    migrator.migrations.append(
      Migration("003-pending") { m in
        ran.append("003-pending")
        try await m.execute(#"UPDATE "user" SET "name" = upper("name")"#)
      }
    )
    let db = try await Database.open(url: url, configuration: MD.configuration(migrator: migrator, readOnly: true))
    #expect(try db.isReadOnly)
    #expect(db.configuration?.readOnly == true)

    // `migrate` was not called.
    #expect(ran.all.isEmpty)
    #expect(try await Support.log(db) == ["_loom_baseline", "001-create-attributes", "002-lowercase-attribute-keys"])
    #expect(try await migrator.hasCompletedMigrations(db) == false)
    #expect(try await db.getUserVersion() == 2)
    #expect(try await Support.strings(#"SELECT "name" FROM "user""#, on: db) == ["ada"])
    // Called by hand it refuses (`09` §6.3 rule 13).
    let refused = await MD.ormError { try await migrator.migrate(db) }
    #expect(refused?.unsupportedMessage == "migrate on a read-only database")

    // Every statement that writes fails, also one that would change no row.
    let insert = await MD.loomError { try await db.exec(raw: #"INSERT INTO "user" ("name") VALUES ('grace')"#) }
    #expect(insert?.sqlite == .readOnly)
    let update = await MD.loomError {
      try await db.exec(raw: #"UPDATE "user" SET "name" = 'x' WHERE "id" = -1"#)
    }
    #expect(update?.sqlite == .readOnly)

    // `write {}` itself begins and commits.
    let (count, statements) = try await db.recordingExecutedSQL {
      try await db.write { db in try await Support.count("user", on: db) }
    }
    #expect(count == 1)
    #expect(statements.first == "BEGIN IMMEDIATE TRANSACTION")
    #expect(statements.last == "COMMIT TRANSACTION")
    // A write inside it fails where it is executed, and the scope rolls back.
    let inWrite = await MD.loomError {
      try await db.write { db in try await db.exec(raw: #"DELETE FROM "user""#) }
    }
    #expect(inWrite?.sqlite == .readOnly)

    // The journal mode is the file's, and the file is what it was.
    #expect(try await db.getJournalMode() == .delete)
    db.close()
    #expect(try MD.bytes(url) == before)
    for suffix in ["-wal", "-shm", "-journal"] {
      #expect(!MD.exists(url, suffix))
    }
  }

  /// `10` Requirement 4: a read-only database is validated in DEBUG builds, and only there.
  @Test func readOnlyOpenValidatesInDebug() async throws {
    let url = Support.temporaryURL()
    defer { Support.removeDirectory(of: url) }
    // Release 1 has no `attributes` table.
    try await MD.makeManagedFile(at: url, journalMode: .delete, migrator: Support.release1Migrator())
    let before = try MD.bytes(url)
    var configuration = MD.configuration(migrator: Support.runningMigrator(), readOnly: true)

    #if DEBUG
    let error = await MD.ormError { try await MD.openAndClose(url, configuration) }
    let differences = try #require(error?.schemaDifferences)
    #expect(
      differences.contains {
        if case .missingTable("attributes", presentAs: nil) = $0 { return true }
        return false
      }
    )
    // Never erased, whatever the flag says (§6.1 step 5).
    configuration.migrator?.eraseDatabaseOnSchemaChange = true
    let again = await MD.ormError { try await MD.openAndClose(url, configuration) }
    #expect(again?.schemaDifferences != nil)
    #else
    try await MD.openAndClose(url, configuration)
    #endif
    #expect(try MD.bytes(url) == before)

    // Without `validateInDebug` nothing is compared.
    configuration.migrator?.validateInDebug = false
    let db = try await Database.open(url: url, configuration: configuration)
    #expect(try await Support.log(db) == ["_loom_baseline"])
    db.close()
    #expect(try MD.bytes(url) == before)
  }

  /// `10` Requirement 18, §8: a read-only `open` reads the file before it returns.
  @Test(arguments: [false, true])
  func readOnlyOpenOfAFileSQLiteCannotReadFailsInOpen(withMigrator: Bool) async throws {
    let source = Support.temporaryURL()
    defer { Support.removeDirectory(of: source) }
    try await MD.makeManagedFile(at: source, journalMode: .wal)
    let configuration = MD.configuration(migrator: withMigrator ? Support.runningMigrator() : nil, readOnly: true)
    let fileManager = FileManager.default

    // A WAL-mode file copied without its `-wal`.
    let copy = Support.temporaryURL()
    defer { Support.removeDirectory(of: copy) }
    try fileManager.copyItem(at: source, to: copy)
    #expect(try MD.formatVersions(copy) == [2, 2])
    let alone = await MD.loomError { try await MD.openAndClose(copy, configuration) }
    #expect(alone?.sqlite == .cantOpen)
    // With an empty `-wal` beside it the open succeeds.
    #expect(fileManager.createFile(atPath: MD.sibling(copy, "-wal").path(percentEncoded: false), contents: Data()))
    let db = try await Database.open(url: copy, configuration: configuration)
    #expect(try await db.getJournalMode() == .wal)
    #expect(try await Support.count("user", on: db) == 1)
    db.close()

    // The same file in a directory without write permission: SQLite cannot create the `-shm` there.
    let locked = Support.temporaryURL()
    let directory = locked.deletingLastPathComponent()
    defer {
      try? MD.setPermissions(0o755, of: directory)
      Support.removeDirectory(of: locked)
    }
    try fileManager.copyItem(at: source, to: locked)
    #expect(fileManager.createFile(atPath: MD.sibling(locked, "-wal").path(percentEncoded: false), contents: Data()))
    try MD.setPermissions(0o555, of: directory)
    let withoutSHM = await MD.loomError { try await MD.openAndClose(locked, configuration) }
    #expect(withoutSHM?.sqlite == .cantOpen)
    // With both files it succeeds.
    try MD.setPermissions(0o755, of: directory)
    #expect(fileManager.createFile(atPath: MD.sibling(locked, "-shm").path(percentEncoded: false), contents: Data()))
    try MD.setPermissions(0o555, of: directory)
    let inLocked = try await Database.open(url: locked, configuration: configuration)
    #expect(try await Support.count("user", on: inLocked) == 1)
    inLocked.close()

    // 8 KB of random bytes.
    let noise = Support.temporaryURL()
    defer { Support.removeDirectory(of: noise) }
    var generator = SystemRandomNumberGenerator()
    try Data((0..<8192).map { _ in UInt8.random(in: 0...255, using: &generator) }).write(to: noise)
    let notADatabase = await MD.loomError { try await MD.openAndClose(noise, configuration) }
    #expect(notADatabase?.sqlite == .notADatabase)
  }

  // MARK: Write-protected files

  /// `10` Requirement 17, §6.1 step 1: SQLite opens such a file read-only without saying so.
  @Test(arguments: [Database.JournalMode.wal, .delete], [false, true])
  func aWriteProtectedFileIsRefused(journalMode: Database.JournalMode, withMigrator: Bool) async throws {
    let url = Support.temporaryURL()
    defer { Support.removeDirectory(of: url) }
    try await MD.makeManagedFile(at: url, journalMode: .delete)
    try MD.setPermissions(0o444, of: url)
    let before = try MD.bytes(url)
    let migrator = withMigrator ? Support.runningMigrator() : nil

    let error = await MD.ormError {
      try await MD.openAndClose(url, MD.configuration(journalMode: journalMode, migrator: migrator))
    }
    #expect(error?.unsupportedMessage == "database file is write-protected; open it with readOnly: true")
    #expect(try MD.bytes(url) == before)
    for suffix in ["-wal", "-shm", "-journal"] {
      #expect(!MD.exists(url, suffix))
    }

    // With `readOnly` it opens.
    let db = try await Database.open(
      url: url,
      configuration: MD.configuration(journalMode: journalMode, migrator: migrator, readOnly: true)
    )
    #expect(try await db.getJournalMode() == .delete)
    #expect(try await Support.count("user", on: db) == 1)
    db.close()
    #expect(try MD.bytes(url) == before)
  }

  /// The case the check of step 1 cannot see: the file is writable and its directory is not, so the first
  /// statement that needs a journal fails.
  @Test func aWritableFileInAWriteProtectedDirectoryFailsAtTheJournalMode() async throws {
    let url = Support.temporaryURL()
    let directory = url.deletingLastPathComponent()
    defer {
      try? MD.setPermissions(0o755, of: directory)
      Support.removeDirectory(of: url)
    }
    try await MD.makeFile(at: url, journalMode: .delete)
    try MD.setPermissions(0o555, of: directory)

    let error = await MD.loomError { try await MD.openAndClose(url, MD.configuration(journalMode: .wal)) }
    #expect(error?.sqlite == .readOnly)
    #expect(error?.sqliteExtended == .readOnlyDirectory)
    #expect(try MD.formatVersions(url) == [1, 1])
  }
}
