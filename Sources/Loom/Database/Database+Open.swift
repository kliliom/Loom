import Foundation
import LoomCore

extension Database {
  /// Opens a file database, applies `configuration`, and runs its migrator.
  ///
  /// `configuration` has no default on purpose. LoomCore declares `open(url:)`, which returns a
  /// connection with SQLite's defaults: no WAL, foreign keys off, no migrator. If this method
  /// accepted `open(url:)` too, the compiler would choose between the two by whether the caller
  /// is `async`. Pass `DatabaseConfiguration()` for the defaults.
  ///
  /// - Throws: `LoomError` from LoomCore for open and pragma failures (`.busy` when another
  ///   connection kept a read or the change of journal mode waiting for longer than
  ///   `busyTimeout`), ``LoomORMError/unsupported(_:)`` when the file is write-protected and
  ///   `readOnly` is `false` or when the requested journal mode cannot be applied,
  ///   ``LoomORMError/unmanagedDatabase`` before anything is written to a database Loom did
  ///   not create, and the migrator's errors. Lock contention arrives as a bare `LoomError` or
  ///   inside `.migrationFailed`; `LoomORMError.isBusy(_:)` is `true` for both.
  public static func open(url: URL, configuration: DatabaseConfiguration) async throws -> Database {
    try await open(location: .file(url), configuration: configuration)
  }

  /// Opens a private in-memory database, applies `configuration`, and runs its migrator.
  ///
  /// `journalMode` and `readOnly` are ignored; everything else applies. Intended for tests and
  /// scratch work.
  public static func openInMemory(configuration: DatabaseConfiguration) async throws -> Database {
    try await open(location: .memory, configuration: configuration)
  }
}

/// Where `open` connects to.
enum DatabaseLocation: Sendable {
  case file(URL)
  case memory
}

extension Database {
  /// The open sequence of `10-database-and-configuration.md` §6.1, with the one retry of step 5.
  static func open(location: DatabaseLocation, configuration: DatabaseConfiguration) async throws -> Database {
    var hasErased = false
    while true {
      let db: Database
      switch location {
      case .file(let url):
        db = try Database.open(
          url: url,
          readOnly: configuration.readOnly,
          statementCacheCapacity: configuration.statementCacheCapacity
        )
      case .memory:
        db = try Database.openInMemory(statementCacheCapacity: configuration.statementCacheCapacity)
      }

      var outcome = MigrationOutcome()
      do {
        try await db.configure(location: location, configuration: configuration, outcome: &outcome)
        return db
      } catch {
        // A failed open never leaks a handle or a half-configured database.
        db.close()
        #if DEBUG
        if !hasErased, Self.erases(error, location: location, configuration: configuration, outcome: outcome) {
          hasErased = true
          if case .file(let url) = location {
            Self.removeDatabaseFiles(at: url)
          }
          LoomLog.warning("database erased by eraseDatabaseOnSchemaChange: \(Self.eraseReason(error))")
          continue
        }
        #endif
        throw error
      }
    }
  }

  /// Steps 1 to 4 of the open sequence, on a connection LoomCore has just opened.
  private func configure(
    location: DatabaseLocation,
    configuration: DatabaseConfiguration,
    outcome: inout MigrationOutcome
  ) async throws {
    let isFile: Bool
    if case .file = location { isFile = true } else { isFile = false }
    // `readOnly` is accepted and ignored for in-memory databases.
    let readOnly = isFile && configuration.readOnly

    // Step 1: SQLite opens a write-protected file without an error, read-only.
    if isFile, !configuration.readOnly, try isReadOnly {
      throw LoomORMError.unsupported("database file is write-protected; open it with readOnly: true")
    }

    // Step 2.1: first, because the next step may need a lock.
    _ = try await setBusyTimeout(milliseconds: configuration.busyTimeoutMilliseconds)

    // Step 2.2.
    if isFile {
      if readOnly {
        // Changes nothing and is the first statement that reads the file.
        _ = try await getJournalMode()
      } else {
        if configuration.migrator != nil {
          // Nothing has been written to the file so far; an unmanaged one stays as it was.
          if try await Migrator.classify(self).state == .unmanaged {
            throw LoomORMError.unmanagedDatabase
          }
        }
        let applied = try await setJournalModeRetrying(configuration.journalMode, for: configuration.busyTimeout)
        try Self.checkJournalMode(requested: configuration.journalMode, applied: applied)
      }
    }

    // Steps 2.3 to 2.6.
    if !readOnly {
      try await setSynchronous(configuration.synchronous)
    }
    try await setForeignKeys(configuration.foreignKeys)
    try await setLegacyAlterTable(false)
    try await setDoubleQuotedStringLiterals(dml: false, ddl: false)

    // Step 3.
    getService(ConfigurationService.self).configuration = configuration

    // Step 4.
    guard let migrator = configuration.migrator else { return }
    if readOnly {
      #if DEBUG
      if migrator.validateInDebug {
        for warning in try await migrator.validateSchema(self) {
          LoomLog.warning("schema validation: \(warning.line)")
        }
      }
      #endif
    } else {
      outcome = await migrator.migrateReportingOutcome(self)
      if let error = outcome.error {
        throw error
      }
    }
  }

  /// SQLite reports a writer in the way of a journal-mode change without consulting the busy
  /// handler, so the statement is issued again until `timeout` has passed since the first
  /// attempt (`10` §6.1 step 2.2).
  private func setJournalModeRetrying(_ mode: JournalMode, for timeout: Duration) async throws -> JournalMode {
    let clock = ContinuousClock()
    let start = clock.now
    var delay: Duration = .milliseconds(10)
    while true {
      do {
        return try await setJournalMode(mode)
      } catch let error as LoomError where error.sqlite == .busy {
        if clock.now - start >= timeout {
          throw error
        }
        try await Task.sleep(for: delay)
        delay = min(delay * 2, .milliseconds(200))
      }
    }
  }

  /// Throws when SQLite applied another journal mode than the one asked for.
  static func checkJournalMode(requested: JournalMode, applied: JournalMode) throws {
    guard requested != applied else { return }
    throw LoomORMError.unsupported(
      "journal_mode \(requested.rawValue) unavailable; SQLite applied \(applied.rawValue)"
    )
  }

  #if DEBUG
  /// Whether step 5 erases the database for `error` (`10` §6.1 step 5).
  private static func erases(
    _ error: any Error,
    location: DatabaseLocation,
    configuration: DatabaseConfiguration,
    outcome: MigrationOutcome
  ) -> Bool {
    guard let migrator = configuration.migrator, migrator.eraseDatabaseOnSchemaChange else { return false }
    if case .file = location, configuration.readOnly { return false }
    // The code cannot validate against its own output, and a new file would not either.
    guard !outcome.createdOrMigrated, let error = error as? LoomORMError else { return false }
    switch error {
    case .unknownMigrations, .migrationHistoryMismatch:
      return true
    case .schemaMismatch(let differences):
      return differences.contains { difference in
        switch difference {
        case .missingView, .viewColumns, .invalidView: return false
        default: return !difference.isWarning
        }
      }
    default:
      return false
    }
  }

  private static func eraseReason(_ error: any Error) -> String {
    switch error as? LoomORMError {
    case .unknownMigrations: return "the migration log continues past the declared migrations"
    case .migrationHistoryMismatch: return "the migration log differs from the declared migrations"
    default: return "the tables differ from the declared models"
    }
  }

  /// Deletes a database file together with its `-wal`, `-shm` and `-journal` siblings.
  private static func removeDatabaseFiles(at url: URL) {
    let path = url.path(percentEncoded: false)
    for suffix in ["", "-wal", "-shm", "-journal"] {
      try? FileManager.default.removeItem(atPath: path + suffix)
    }
  }
  #endif
}
