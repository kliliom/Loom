import LoomCore

/// Settings applied by ``Database/open(url:configuration:)`` and
/// ``Database/openInMemory(configuration:)`` before the migrator runs.
///
/// Every field has a safe default. Construct it, change what you need, and pass it once:
///
/// ```swift
/// let url = URL.documentsDirectory.appending(path: "app.sqlite")
/// var config = DatabaseConfiguration()
/// config.migrator = Migrator(migrations: [], schema: Schema(tables: [User.self]))
/// let db = try await Database.open(url: url, configuration: config)
/// ```
public struct DatabaseConfiguration: Sendable {
  /// Journal mode applied with `PRAGMA journal_mode`. Default `.wal`.
  ///
  /// WAL lets other connections (another process, a second `Database` on the same file) read while
  /// Loom writes, and makes `synchronous = NORMAL` crash-safe. Ignored for in-memory databases, which
  /// always report `MEMORY`. When the mode SQLite actually applies differs from this value — WAL is
  /// unavailable on some network filesystems — `open` throws ``LoomORMError/unsupported(_:)``.
  /// The mode is stored in the file, so every connection to one file should ask for the same
  /// mode. Switching a file to WAL needs a moment in which no other connection reads or writes
  /// it, and switching it away from WAL needs every other connection closed; `open` waits for
  /// that for up to `busyTimeout` and then throws `SQLiteResultCode.busy`.
  public var journalMode: Database.JournalMode = .wal

  /// Synchronous mode applied with `PRAGMA synchronous`. Default `.normal`.
  ///
  /// `NORMAL` syncs the WAL at checkpoints only: a power loss can lose the last transactions but
  /// cannot corrupt the file. Pair `.full` with a rollback-journal mode if you change `journalMode`.
  public var synchronous: Database.SynchronousMode = .normal

  /// Whether `PRAGMA foreign_keys = ON` is applied. Default `true`.
  ///
  /// SQLite leaves foreign keys off per connection for backwards compatibility; Loom generates
  /// `REFERENCES` clauses and relies on them being enforced. The migrator turns enforcement off
  /// for the pending migrations of a run and restores it when the run ends. With `false`,
  /// `Migrator.foreignKeyCheck` still verifies each migration and the seed.
  public var foreignKeys: Bool = true

  /// Busy timeout applied with `PRAGMA busy_timeout`. Default 5 seconds.
  ///
  /// While another connection holds a conflicting lock, SQLite retries inside `sqlite3_step` for
  /// up to this long before failing with `SQLiteResultCode.busy`.
  ///
  /// - Warning: The retry loop sleeps while holding the global `DatabaseActor`, so a busy wait
  ///   stalls every `Database` in the process. Lower this for apps that share a file with an
  ///   extension or a second process and tolerate `busy` errors instead. Whether cancelling the
  ///   waiting task ends the wait depends on the LoomCore version: with its cancellable busy
  ///   handler it does; without it the statement returns only when the timeout expires.
  public var busyTimeout: Duration = .seconds(5)

  /// Capacity of LoomCore's LRU prepared-statement cache. Default 256.
  ///
  /// Larger than LoomCore's default of 128 because the ORM alone holds seven static statements per
  /// table plus one entry per distinct query shape, relationship batch size, and `Patch` column
  /// combination. 256 keeps a schema of a few dozen tables resident without churn.
  /// Must be positive.
  public var statementCacheCapacity: Int = 256

  /// Migrator run at the end of `open`. Default `nil` (no schema management).
  ///
  /// Required for any app that declares `@Table` types; without it Loom neither creates nor
  /// validates tables.
  public var migrator: Migrator? = nil

  /// Interval at which Loom polls `PRAGMA data_version` to detect writes by other connections.
  /// Default `nil` (no polling).
  ///
  /// Loom's own writes are observed through connection hooks and need no polling. Set this only
  /// when another process or a second `Database` on the same file writes rows this one observes.
  /// A change bumps every observer and live object on the database.
  public var pollExternalChanges: Duration? = nil

  /// Opens the file with `SQLITE_OPEN_READONLY`. Default `false`.
  ///
  /// Use for databases shipped in the app bundle. The journal mode is left as the file has it
  /// (changing it is a write), `synchronous` is not set (it only matters for writes), and the
  /// migrator only validates (DEBUG) instead of migrating. Every statement that writes fails
  /// with `SQLiteResultCode.readOnly`, also one that would change no row. `write {}` itself
  /// does not fail: `BEGIN IMMEDIATE` succeeds on a read-only connection, and a body that only
  /// reads commits. `open` reads the file once, so a file SQLite cannot read fails there.
  ///
  /// Without this flag, a file that SQLite can open only read-only, because the process may
  /// not write to it, is refused with ``LoomORMError/unsupported(_:)``. Ignored for in-memory
  /// databases.
  ///
  /// - Important: Ship bundled databases in a rollback-journal mode (run
  ///   `PRAGMA journal_mode = DELETE` on the file before adding it to the bundle). A WAL-mode
  ///   file can be opened read-only only when its `-wal` file is next to it, an empty one
  ///   included, and in a directory the process cannot write to its `-shm` file as well.
  ///   Otherwise `open` throws `SQLiteResultCode.cantOpen`.
  public var readOnly: Bool = false

  /// Creates a configuration with the default of every field: WAL, `synchronous = NORMAL`,
  /// foreign keys on, a busy timeout of 5 seconds, 256 cached statements, no migrator, no
  /// polling, read-write.
  public init() {}

  /// `busyTimeout` in whole milliseconds, rounded up and clamped to `0...Int32.max`.
  var busyTimeoutMilliseconds: Int32 {
    let (seconds, attoseconds) = busyTimeout.components
    guard seconds >= 0, attoseconds >= 0 else { return 0 }
    let (wholeMilliseconds, overflow) = seconds.multipliedReportingOverflow(by: 1000)
    if overflow { return .max }
    let attosecondsPerMillisecond: Int64 = 1_000_000_000_000_000
    let fraction = (attoseconds + attosecondsPerMillisecond - 1) / attosecondsPerMillisecond
    let (total, overflowed) = wholeMilliseconds.addingReportingOverflow(fraction)
    if overflowed || total > Int64(Int32.max) { return .max }
    return Int32(total)
  }
}

/// Holds the configuration a database was opened with (`10` §3). It does not opt in to change
/// tracking, so registering it installs no hook and no authorizer.
final class ConfigurationService: Database.Service {
  var configuration: DatabaseConfiguration?
}

extension Database {
  /// The configuration this database was opened with, or `nil` for a database opened through
  /// LoomCore directly and for a closed database.
  public var configuration: DatabaseConfiguration? {
    service(ConfigurationService.self)?.configuration
  }
}
