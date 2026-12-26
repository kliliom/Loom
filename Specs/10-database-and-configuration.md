# 10 — Database and configuration

## 1. Purpose

Loom does not wrap `LoomCore.Database`; it extends it. This spec defines `DatabaseConfiguration`, the `Database.open(url:configuration:)` / `openInMemory(configuration:)` sequence, the `read {}` / `write {}` transaction entry points, the statement-caching policy, the actor model every other spec relies on, closing semantics, and the SwiftUI environment hook. It also fixes which SQLite settings Loom owns and which it never touches.

## 2. Requirements

1. `DatabaseConfiguration` MUST be a `Sendable` value with a zero-argument `init()` whose defaults are: WAL journal, `synchronous = NORMAL`, `foreign_keys = ON`, 5 s busy timeout, 256-statement cache, no migrator, no external-change polling, read-write.
2. `Database.open(url:configuration:)` MUST apply the settings in the order busy timeout, journal mode, synchronous, foreign keys, `legacy_alter_table` off, double-quoted string literals off, then run the migrator. Requirement 16 places one read between the busy timeout and the journal mode. The busy timeout comes first so that a change of journal mode waits for a reader that is in the way; SQLite does not wait for a writer, so `open` MUST retry the change for up to the busy timeout (§6.1 step 2). `open` MUST NOT install change tracking (hooks, authorizer); that happens with the first observer or live object (`07-observation.md` Requirement 20).
3. `open` MUST throw if the applied journal mode differs from the requested one on a file database; it MUST skip the journal-mode pragma for in-memory databases.
4. `open` MUST NOT run `migrate` on a read-only database; in DEBUG builds it MUST still run schema validation when a migrator with `validateInDebug` is configured.
5. `read {}` MUST open a `BEGIN DEFERRED` transaction when the calling task is in none, and MUST run its body directly, without a savepoint, when it is in one. `write {}` MUST open `BEGIN IMMEDIATE` when the calling task is in no transaction and a savepoint otherwise.
6. Every statement an ORM entry point executes MUST run inside `db.cached {}`. Raw statements handed to `db.fetch(_:as:)` MUST NOT be cached unless the caller wraps the call in `db.cached {}`.
7. Every ORM entry point that executes SQL MUST be `async`, MUST do its database work on `DatabaseActor`, and MUST return `Sendable` values. The members that are not isolated to `DatabaseActor` are listed in §6.7; `Live<Entity>`, `Fetch` and `FetchOne` are the only `@MainActor` types Loom exposes.
8. Closing a database MUST end every `ValueObservation` on it normally and stop every `Live` object from refreshing; it MUST NOT crash observers or live objects that outlive the connection.
9. Loom MUST NOT issue `ATTACH`, MUST NOT change any pragma or connection option outside the list in §7, and MUST NOT change `user_version` outside the migrator.
10. `EnvironmentValues.loomDatabase` MUST exist for SwiftUI and default to `nil`.
11. Loom MAY poll `PRAGMA data_version` when `pollExternalChanges` is set; it MUST NOT poll otherwise.
12. Loom's `open` and `openInMemory` MUST take `configuration` without a default value, so that a call can never resolve to LoomCore's unconfigured `open(url:)` or to Loom's depending on whether the caller is `async` (§6.1).
13. Loom MUST NOT call `sqlite3_extended_result_codes`; extended codes are read per failure (`12-loomcore-changes.md` §3.3).
14. In DEBUG builds, `open` MUST honour `Migrator.eraseDatabaseOnSchemaChange` as specified in §6.1 step 5: for the errors listed there only, never for a database Loom did not create, and never when the same `open` created the schema or applied a migration. Release builds MUST ignore the flag.
15. Every connection that `open` or `openInMemory` returns, read-only ones included, MUST have `legacy_alter_table` off and double-quoted string literals off for DML and DDL. SQLite's defaults for the three differ between builds, and Apple's build has all of them on: a misspelt quoted column name is then read as a text constant, and renaming a table leaves the foreign keys of its children pointing at the old name (`09` §6.11).
16. When a migrator is configured and the database is a file that is not opened read-only, `open` MUST find out whether the database is unmanaged (09 §6.2) before it writes anything to the file, the journal mode included. When it throws `.unmanagedDatabase`, the database file MUST be byte-for-byte what it was, apart from what SQLite does on its own account for any reader of a file a crashed or still-open writer left behind (§6.1 step 2.2).
17. `open` MUST throw `LoomORMError.unsupported` when SQLite could open the file only read-only and `configuration.readOnly` is `false` (§6.1 step 1).
18. A read-only `open` MUST read the file before it returns, so that a file SQLite cannot read fails in `open` and not at the first query (§6.1 step 2.2).
19. Loom's own types and functions that execute SQL (`MigrationContext`, `AlterTable`, the methods of `Migrator`, `MigrationTesting`) MUST be isolated to `DatabaseActor` (§6.7 rule 8).

## 3. Public API

```swift
import LoomCore

/// Settings applied by ``Database/open(url:configuration:)`` and
/// ``Database/openInMemory(configuration:)`` before the migrator runs.
///
/// Every field has a safe default. Construct it, change what you need, and pass it once:
///
/// ```swift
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
  /// for the pending migrations of a run and restores it when the run ends (09 §6.11). With
  /// `false`, `Migrator.foreignKeyCheck` still verifies each migration and the seed (09 §6.9).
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
  ///   handler (12 §3.16) it does; without it the statement returns only when the timeout expires.
  public var busyTimeout: Duration = .seconds(5)

  /// Capacity of LoomCore's LRU prepared-statement cache. Default 256.
  ///
  /// Larger than LoomCore's default of 128 because the ORM alone holds seven static statements per
  /// table (04 §5) plus one entry per distinct query shape, relationship batch size, and
  /// `Patch` column combination. 256 keeps a schema of a few dozen tables resident without churn.
  /// Must be positive.
  public var statementCacheCapacity: Int = 256

  /// Migrator run at the end of `open`. Default `nil` (no schema management).
  ///
  /// Required for any app that declares `@Table` types; without it Loom neither creates nor
  /// validates tables. See 09 §3.
  public var migrator: Migrator? = nil

  /// Interval at which Loom polls `PRAGMA data_version` to detect writes by other connections.
  /// Default `nil` (no polling).
  ///
  /// Loom's own writes are observed through connection hooks and need no polling. Set this only
  /// when another process or a second `Database` on the same file writes rows this one observes.
  /// A change bumps every observer and live object on the database (07 §6).
  public var pollExternalChanges: Duration? = nil

  /// Opens the file with `SQLITE_OPEN_READONLY`. Default `false`.
  ///
  /// Use for databases shipped in the app bundle. The journal mode is left as the file has it
  /// (changing it is a write), `synchronous` is not set (it only matters for writes), and the
  /// migrator only validates (DEBUG) instead of migrating. Every statement that writes fails
  /// with `SQLiteResultCode.readOnly`, also one that would change no row. `write {}` itself
  /// does not fail: `BEGIN IMMEDIATE` succeeds on a read-only connection, and a body that only
  /// reads commits. One write call does not write: `update(row)` on a type with nothing to
  /// update executes a `SELECT` and succeeds (04 §6.3 rule 7). `open` reads the file once, so
  /// a file SQLite cannot read fails there (§6.1 step 2.2). Requires the LoomCore `readOnly`
  /// open flag (12 §3.9).
  ///
  /// Without this flag, a file that SQLite can open only read-only, because the process may
  /// not write to it, is refused with ``LoomORMError/unsupported(_:)`` (§6.1 step 1).
  ///
  /// - Important: Ship bundled databases in a rollback-journal mode (run
  ///   `PRAGMA journal_mode = DELETE` on the file before adding it to the bundle). A WAL-mode
  ///   file can be opened read-only only when its `-wal` file is next to it, an empty one
  ///   included, and in a directory the process cannot write to its `-shm` file as well.
  ///   Otherwise `open` throws `SQLiteResultCode.cantOpen`.
  public var readOnly: Bool = false

  public init() {}
}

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
  ///   not create, and the migrator's errors (09 §8). Lock contention arrives as a bare
  ///   `LoomError` or inside `.migrationFailed`; `LoomORMError.isBusy(_:)` is `true` for both
  ///   (11 §3).
  public static func open(url: URL, configuration: DatabaseConfiguration) async throws -> Database

  /// Opens a private in-memory database, applies `configuration`, and runs its migrator.
  ///
  /// `journalMode` is ignored; everything else applies. Intended for tests and scratch work.
  public static func openInMemory(configuration: DatabaseConfiguration) async throws -> Database

  /// Runs `body` inside a deferred transaction, giving it one consistent snapshot of the database.
  ///
  /// When the calling task is already inside a transaction the body runs in it as it is: no
  /// savepoint is opened, because a read has nothing to roll back. Other tasks' statements wait
  /// at LoomCore's transaction gate until `body` returns, so keep bodies short and never await
  /// non-database work inside them. Use ``write(_:)`` for a body that writes.
  public func read<T: Sendable>(_ body: @DatabaseActor (Database) async throws -> T) async throws -> T

  /// Runs `body` inside an immediate transaction, failing at `BEGIN` if another connection holds
  /// the write lock for longer than `busyTimeout`.
  ///
  /// When the calling task is already inside a transaction the call opens a savepoint instead.
  /// Returning commits; throwing rolls the scope back and rethrows. In WAL mode a `write {}`
  /// that got past `BEGIN` cannot fail on another connection's lock. In a rollback-journal
  /// mode `COMMIT` also waits for other connections' readers and can fail with `.busy` after
  /// the body ran; the transaction is then rolled back (§6.4 rule 2).
  public func write<T: Sendable>(_ body: @DatabaseActor (Database) async throws -> T) async throws -> T

  /// The configuration this database was opened with, or `nil` for a database opened through
  /// LoomCore directly and for a closed database.
  public var configuration: DatabaseConfiguration? { get }
}

extension EnvironmentValues {
  /// The database SwiftUI views read from through `@Fetch`, `@FetchOne`, and `db.live(...)`.
  /// `nil` until the app provides one; the wrappers stay in `.loading` meanwhile (07 §6.11).
  @Entry public var loomDatabase: Database? = nil
}

extension View {
  /// Injects `database` for `@Fetch`, `@FetchOne`, and view code that reads `\.loomDatabase`.
  /// Accepts `nil`, so a root view can pass a database that is still being opened.
  public func loomDatabase(_ database: Database?) -> some View
}
```

`configuration` is stored in a `ConfigurationService: Database.Service` registered by `open`; a database opened through LoomCore's own factories has none. The service does not opt in to change tracking (`usesChangeTracking` is `false`), so registering it installs no hook and no authorizer (12 §6.1 rule 1). The `configuration` getter uses LoomCore's non-creating `service(_:)` lookup (12 §3.10): reading it never registers a service, and it works on a closed database.

## 4. Macro expansion

None.

## 5. Generated SQL

The open sequence for the running example (`Database.open(url:configuration:)`, file database, defaults):

```sql
PRAGMA busy_timeout = 5000;       -- via setBusyTimeout(milliseconds: 5000); a busy handler with 12 §3.16
-- With a migrator: the classification of 09 §6.2 in one read {} (BEGIN DEFERRED, the three SELECTs of 09 §5.2,
-- COMMIT). An unmanaged database is refused here; nothing has been written to the file so far.
PRAGMA journal_mode = WAL;        -- via setJournalMode(.wal); result row must read "wal". The first write to the file
PRAGMA synchronous = 1;           -- via setSynchronous(.normal)
PRAGMA foreign_keys = 1;          -- via setForeignKeys(true)
PRAGMA legacy_alter_table = 0;    -- via setLegacyAlterTable(false)
-- setDoubleQuotedStringLiterals(dml: false, ddl: false): two sqlite3_db_config calls, no statement (12 §3.18)
-- Migrator.migrate (09 §5.2). Up to date: reads only. Fresh: one exclusive transaction with the log table,
-- the schema DDL, the views, the seed, the log rows and user_version. Otherwise one exclusive transaction per
-- pending migration, then the views.
```

`openInMemory` omits the classification and the journal-mode statement. A read-only open omits the classification and the synchronous statement, issues the query `PRAGMA journal_mode;` (`getJournalMode()`) where the journal mode would be set, which changes nothing and is its first read of the file, and keeps the other four settings.

`read {}` and `write {}` render through LoomCore's machinery (uncached, per-scope savepoint names):

```sql
BEGIN DEFERRED TRANSACTION;  … COMMIT TRANSACTION;    -- read {} at depth 1
BEGIN IMMEDIATE TRANSACTION; … COMMIT TRANSACTION;    -- write {} at depth 1
SAVEPOINT loom_sp_3; … RELEASE SAVEPOINT loom_sp_3;   -- write {} when nested
                                                      -- read {} when nested: nothing
```

External-change polling:

```sql
PRAGMA data_version;              -- every `pollExternalChanges`, compared with the previous value
```

## 6. Semantics and edge cases

### 6.1 Open sequence

`open(url:configuration:)` performs these steps in order, on `DatabaseActor`, before returning the database:

1. **Open.** `LoomCore.Database.open(url:readOnly:statementCacheCapacity:)` (12 §3.9) with `configuration.readOnly` and `configuration.statementCacheCapacity`. Non-file URLs throw `LoomError.core(.invalidDatabasePath)` from LoomCore.

   **Write-protected file.** SQLite opens a file the process may not write to without an error and makes the connection read-only. Right after opening, `open` therefore reads `isReadOnly` (12 §3.9, `sqlite3_db_readonly`; a call, no statement). When it is `true` and `configuration.readOnly` is `false`, `open` closes the connection and throws `LoomORMError.unsupported("database file is write-protected; open it with readOnly: true")`. Without the check the outcome would depend on the file: where the journal mode has to change, the journal-mode statement fails with `SQLITE_READONLY` (`attempt to write a readonly database`); where it does not, the settings can all succeed (`BEGIN IMMEDIATE` succeeds too), and the first statement that writes fails. The check sees the file's own permission only. A writable file in a directory the process cannot write to opens read-write (`isReadOnly` is `false`), can be read, and fails at the first statement that needs a journal: the journal-mode statement or a write throws `LoomError` with `sqlite == .readOnly` and `sqliteExtended == .readOnlyDirectory`.
2. **Settings**, each through the LoomCore helper of the same name:
   1. `setBusyTimeout(milliseconds:)` with the duration rounded up to whole milliseconds, clamped to `Int32.max`. First, because the next step may need a lock.
   2. `setJournalMode(configuration.journalMode)` — skipped for in-memory and read-only databases. Before the statement, or in its place, `open` reads the file:
      - **Unmanaged check.** For a file database that is not read-only and has a migrator, `open` first classifies the database as 09 §6.2 rule 10 says, with the same three reads in one `read {}`, and throws `LoomORMError.unmanagedDatabase` when the state is unmanaged. Every other state is left to `migrate` (step 4), which classifies again. Up to here `open` has written nothing to the file: the busy timeout belongs to the connection, and the journal-mode statement that follows is the first write, since switching a file to WAL changes its header: bytes 18 and 19, the two format versions, and the change counter and the version-valid-for number, which each grow by one (bytes 27 and 95 in the measurement). The statement alone creates neither a `-wal` nor a `-shm` file; both appear at the next statement that reads the file (measured on Apple's SQLite 3.54.0 and 3.43.2). A refused database file is therefore byte-for-byte what it was (Requirement 16), with the one reservation of the third item below.
        - The three statements name columns of `sqlite_schema` and of Loom's own log table only, and those exist whenever the table does. The reading of a double-quoted name therefore does not depend on the setting of step 2.6, which comes later.
        - In a rollback-journal mode the read waits while another connection holds the file exclusively and fails with `LoomError` `.busy` after `busyTimeout`; in WAL mode it does not wait.
        - What SQLite does on its own account when a file is first read is not prevented, and is the same for every reader: it rolls back a hot journal that a crashed writer left, and for a file in WAL mode it creates the `-wal` and `-shm` files and, when the connection closes, checkpoints frames another connection left in the `-wal`. None of this changes what is committed in the database.
        - The cost is one `read {}` with three statements per `open` with a migrator.
      - **Read-only databases.** A read-only file database gets `getJournalMode()` in place of the statement. The call changes nothing and is the first statement that reads the file, so a file SQLite cannot read fails in `open`: a WAL-mode file without its `-wal` with `.cantOpen` (`unable to open database file`), a file that is not a database with `.notADatabase`. The settings before and after it succeed on such files, because they do not touch the file. No unmanaged check runs: a read-only database is not migrated (step 4).

      On a file that already has the requested mode the statement changes nothing; that is every open but the first. Whether it waits depends on the mode (measured on Apple's SQLite 3.54.0 and 3.43.2):
      - a WAL file asked for WAL: the statement takes no lock and succeeds whatever other connections are doing, a writer and the holder of an exclusive transaction included;
      - a rollback-journal file asked for its own mode: the statement reads the file. It succeeds while another connection reads and while another connection is inside a write transaction that has not begun to commit. While another connection holds the file exclusively, as a writer does while it commits and as a migration step of another connection does from `BEGIN EXCLUSIVE` to `COMMIT` (09 §6.13 rule 47), SQLite waits through the busy handler and then fails with `SQLITE_BUSY`. The `synchronous` statement of step 2.3 reads a rollback-journal file in the same way and waits in the same way; it is not retried, and its `.busy` propagates (measured on 3.54.0).

      Changing the mode of a file needs the file to itself:
      - to WAL, while another connection reads or holds the file exclusively: SQLite waits through the busy handler, so the timeout of step 2.1 applies;
      - to WAL, while another connection is inside a write transaction that has not begun to commit: SQLite fails at once with `SQLITE_BUSY` and does not consult the busy handler;
      - away from WAL, while any other connection has the file open, even an idle one: the same immediate `SQLITE_BUSY`.

      `open` therefore retries. On a `LoomError` with `sqlite == .busy` it sleeps (`Task.sleep`, starting at 10 ms and doubling up to 200 ms; the sleep does not hold `DatabaseActor`) and issues the statement again, until `busyTimeout` has passed since the first attempt. Then the last `.busy` propagates. One attempt can itself wait for the busy timeout, so the step takes at most twice `busyTimeout`. Cancelling the task ends the wait with `CancellationError`.

      If the returned mode differs from the requested one, `open` closes the connection and throws `LoomORMError.unsupported("journal_mode \(requested.rawValue) unavailable; SQLite applied \(applied.rawValue)")`, which reads `journal_mode WAL unavailable; SQLite applied DELETE` for a file that stayed in `DELETE` mode. A user who needs a rollback journal sets `journalMode = .delete` and `synchronous = .full` explicitly.
   3. `setSynchronous(configuration.synchronous)` — skipped for read-only databases.
   4. `setForeignKeys(configuration.foreignKeys)`.
   5. `setLegacyAlterTable(false)` (12 §3.4).
   6. `setDoubleQuotedStringLiterals(dml: false, ddl: false)` (12 §3.18). Changing a flag expires every prepared statement of the connection, and each is compiled again under the new setting at its next step (12 §6.10 rule 48). No statement prepared earlier in the sequence, cached or not, therefore keeps the lenient reading.

   Steps 5 and 6 are not configurable and apply to read-only and in-memory connections too. What they are for is in 09 §6.11. Code that needs SQLite's lenient behaviour for a statement of its own switches it with the same LoomCore helpers after `open` returns; a schema written elsewhere that relies on double-quoted string literals fails where SQLite compiles the definition again, with a message that contains `no such column`; the words before and after it depend on the statement and on the SQLite version (09 §6.11 rule 41). That happens to a view when it is read, and to a table with such a `CHECK` when a rename or a `DROP COLUMN` compiles its definition again. `ADD COLUMN` does not compile it again, and writes to that table keep working, because SQLite reads a stored schema leniently (measured on Apple's SQLite 3.54.0 and 3.43.2).
3. **Configuration service.** `getService(ConfigurationService.self)` stores the configuration. No hook is installed (§3).
4. **Migrator.** If `configuration.migrator` is non-nil: `migrate(db)` when `configuration.readOnly` is `false` (09 §6.3). A database that is up to date is only read: no write lock is taken, so this step succeeds while another connection writes to a WAL file (09 §6.3 rule 22). With `configuration.readOnly` set, `migrate` is not called (it would throw `.unsupported`, 09 §6.3 rule 13); in DEBUG builds with `validateInDebug`, `validateSchema(db)` runs and its non-warning differences throw `.schemaMismatch`. A write-protected file opened without `readOnly` never reaches this step (step 1), and an unmanaged database does not either (step 2.2) unless it became one after that check; `migrate` then throws the same `.unmanagedDatabase` and has written no table or row. Errors propagate unchanged after the connection is closed, except as step 5 says.
5. **Erase on schema change** (`#if DEBUG` only, `configuration.readOnly == false`, `migrator.eraseDatabaseOnSchemaChange == true`). `open` erases and starts over when both of the following hold.
   - The error of step 4 is one of these cases of `LoomORMError`, thrown by the migrator itself and not wrapped in `.migrationFailed`: `.unknownMigrations`; `.migrationHistoryMismatch`; or `.schemaMismatch` in which at least one difference that is not a warning concerns a table, that is, any case other than `.missingView`, `.viewColumns` and `.invalidView`. (`.trigger`, `.virtualTable` and `.committedMigrations` do not occur in an unwrapped `.schemaMismatch`, 09 §3.1.) `open` matches the case, never the text of a message.
   - The migrator had, in this attempt, neither created the schema nor applied a migration. The migrator reports that to `open` through an internal result that is also available when it throws; replacing a view does not count.

   Erasing means: close the connection, delete the database file together with its `-wal`, `-shm` and `-journal` siblings, log a warning that names the reason, and run the sequence again from step 1. This happens once; an error from the second attempt propagates.

   Nothing else is erased:
   - `.migrationFailed`, whatever it wraps. That covers a migration body that throws, a failed foreign-key check, and, in DEBUG, a new migration that leaves the tables different from the models (`underlying` is `.schemaMismatch`, 09 §6.3 rule 21). In each the migration was rolled back and the rows are as they were; a bug in a new migration must not destroy the developer's data. That holds also when the mismatch names migrations the same run had committed (`.committedMigrations`): the database is then left as those migrations made it, for the developer to restore, repair or delete (09 §6.3 rule 21).
   - `.unmanagedDatabase`. A file Loom did not create is never deleted, and never written to (step 2.2).
   - A `.schemaMismatch` made of view differences only. Views are created from the models on every open, so a new file would fail in the same way.
   - A `.schemaMismatch` after this attempt created the schema or migrated: the code cannot validate against its own output, and a new file would not either.
   - `.unsupported`, the relationship errors, `LoomError`, `CancellationError`.

   For an in-memory database "erase" is opening a new one. Release builds skip this step entirely, whatever the flag says. Other connections to the same file, in this or another process, are not coordinated with; the flag is for development on a single connection.
6. **Polling.** Nothing starts here. If `pollExternalChanges` is set, `ChangeTracker` (07 §6.8) starts its polling task when the first observer or live object appears. The first reading after polling starts counts as a change, so nothing committed by another connection before that reading is missed (07 §6.8 rule 32).

A failure at any step closes the connection before the error leaves `open`, so a failed open never leaks a handle or a half-configured database.

`openInMemory(configuration:)` runs the same sequence with step 2.2 skipped. `readOnly` is accepted and ignored for in-memory databases.

Extended result codes need no step: LoomCore reads `sqlite3_extended_errcode` whenever a call fails (12 §3.3, §6.4). Loom never calls `sqlite3_extended_result_codes`, neither directly nor through `directAccess`; enabling that flag would change what `LoomError.sqlite` reports to existing LoomCore code.

**Databases opened without Loom.** `LoomCore.Database.open(url:)` and `openInMemory()` remain available and return a connection Loom did not configure: `db.configuration` is `nil`, foreign keys are off, the journal mode is SQLite's default, `legacy_alter_table` and double-quoted string literals are whatever the SQLite build defaults to (on, in Apple's), and no migrator ran. Loom's ORM calls work on such a database, since Loom only extends `Database`. Its generated statements qualify every column they read (01 §5 rule 1), so a model whose table lacks a column fails at prepare with `no such column` there as well; a raw statement with a misspelt double-quoted name does not fail, it reads the name as text. `Migrator.migrate` called on one sets what it needs for its own run and restores it (09 §6.11). Because the mistake is easy to make and silent, DEBUG builds log one warning per database when the first ORM statement runs on a connection without `ConfigurationService`: `database opened without DatabaseConfiguration: foreign keys, journal mode and migrations are not managed by Loom`. The check is one `service(_:)` lookup and is compiled out of release builds.

### 6.2 In-memory databases

- `PRAGMA journal_mode` on `:memory:` always answers `memory`; Loom does not issue it.
- `synchronous`, `foreign_keys`, `busy_timeout` apply as configured; the busy timeout is irrelevant (no second connection can open the same private memory database) but harmless. `legacy_alter_table` and double-quoted string literals are off, as for a file.
- Each `openInMemory` call is an independent database. Tests that need two connections to one database use a temporary file.

### 6.3 `read {}`

1. When the calling task is in no transaction of this database (`isInTransaction` is `false`, 12 §3.8), `read {}` delegates to `LoomCore.Database.transaction(kind: .deferred, body)`.
2. At depth 1 SQLite starts the read snapshot at the body's first statement; every later statement in the body sees that snapshot (WAL guarantees this; in rollback-journal modes a shared lock is held for the duration).
3. When the calling task is already inside a transaction scope (`read`, `write`, `transaction`, a migration body), `read {}` calls `body(self)` and nothing else. No savepoint is opened: the enclosing transaction already provides the snapshot, and a read has nothing to roll back. Every implicit read transaction of the ORM (§6.5) goes through `read {}` and inherits this rule.
4. While the body runs — including while it is suspended — every statement from tasks outside its task tree waits at LoomCore's gate. A `read {}` that awaits a network call stalls the whole database. Bodies must only await database work, and must not await a `ValueObservation` of the same database (07 §6.6 rule 29).
5. A body that writes is not rejected, but `read {}` gives it nothing: no fail-fast lock at `BEGIN`, no savepoint when nested (a throwing nested `read {}` leaves its writes in the enclosing transaction), and the upgrade from reader to writer does not wait. In WAL mode it fails at once with `SQLITE_BUSY_SNAPSHOT` (`sqliteExtended == .busySnapshot`) when another connection committed after the body's first read, and at once with plain `SQLITE_BUSY` (no extended code beyond the primary one) while another connection holds the write lock. SQLite does not consult the busy handler in either case, so the busy timeout does not apply. Use `write {}` for anything that writes.
6. Cancellation of the body's task mid-statement interrupts the statement and throws `CancellationError`; the scope rolls back.

### 6.4 `write {}`

1. Delegates to `LoomCore.Database.transaction(kind: .immediate, body)`.
2. At depth 1 `BEGIN IMMEDIATE` acquires the write lock up front. If another connection holds it, SQLite retries for `busyTimeout`, then `BEGIN` fails with `LoomError` `.busy` and the body never runs.
   - **WAL mode.** That is the only lock wait of a `write {}`. Once `BEGIN` has succeeded no other connection can make a statement or the commit fail on a lock. This is the "fail-fast on contention" guarantee: no partial work, nothing to roll back.
   - **Rollback-journal modes** (`journalMode` other than `.wal`). The lock `BEGIN IMMEDIATE` takes does not shut out readers, and the commit needs the file to itself. While another connection is inside a read transaction, `BEGIN IMMEDIATE` and the body's statements succeed, and `COMMIT` waits for `busyTimeout` and then fails with `.busy`. LoomCore rolls the transaction back and rethrows, so nothing is committed, but the body has run. A body with effects outside the database has to allow for that.

   A wait holds `DatabaseActor`. With LoomCore's cancellable busy handler (12 §3.16, §6.8 rule 40) cancelling the task ends it; without that handler the wait lasts until the timeout whatever happens to the task (12 §6.8 rule 41). A caller that retries tests `LoomORMError.isBusy(_:)` (11 §3).
3. Nested calls open a savepoint. A throw from a nested body rolls back to its savepoint and leaves the enclosing scope's work intact.
4. Returning normally commits (or releases the savepoint). At a physical commit LoomCore fires `connectionWillCommit`, from SQLite's commit hook, and then `transactionDidCommit` (12 §6.1 rule 5); Loom's observers and live objects refresh once per physical commit (07 §6.3, 08 §6.3).
5. An interrupted write (task cancellation, `interrupt()`) makes SQLite roll the physical transaction back; the scope throws `LoomError.core(.transactionScopeLost)` or `CancellationError` and LoomCore keeps the connection open.

### 6.5 Implicit transactions opened by the ORM

The ORM opens transactions only where a single statement cannot do the job. Everything else runs in autocommit mode, one statement per call.

| Operation (spec) | Scope opened |
|---|---|
| `fetch` / `fetchOne` / `find` / `require` on a record type whose relationships load (03 §6.3 rule 19, 05 §6.6) | `read {}` around the main select and the relationship batches |
| `find(ids:)` over several chunks (02 §6.7) | `read {}` |
| Projection fetches, `fetchCount`, `exists`, `excludingRelationships()` fetches, fetches of types without relationships (03 §6.3) | none |
| `insert(draft)`, `insert(row)`, `insertIfAbsent`, `upsert`, `save`, `delete(id)`, `delete(row)` (04 §6) | none — single `… RETURNING` statement. One of them can be followed by a second: for a type whose `upsertSQL` ends in `DO NOTHING` (`upsertUpdatesOnConflict == false`), `upsert` and `save` execute `selectByIDSQL` when the first statement returned no row (04 §6.7 rule 4). It is a second autocommit statement unless the caller is inside `read {}` or `write {}`; between the two another task or connection can delete the row, and the call then throws `.notFound` |
| `update(row)` and the patch forms (04 §6.4) | none. After an empty `RETURNING` of an update that carried a version check, the `existsByIDSQL` probe runs as a second autocommit statement and classifies best-effort; without a version check there is no probe |
| Bulk `Query.update` / `Query.delete` (03 §6.4) | none — one statement each |
| `insert(contentsOf:)`, `delete(ids:)` with more than one chunk (04 §6, 02 §6.7) | `write {}` |
| Relationship loading inside a parent fetch (05 §6.6) | the parent's `read {}` |
| `Migrator.migrate` (09 §6.3) | up to date: one `read {}` for the classification, no write; `open` runs one more for its unmanaged check (§6.1 step 2.2). Otherwise `transaction(kind: .exclusive)`: one for a fresh install, one per pending migration, one for the views when a definition changed |
| `ValueObservation` fetch, `LiveRegistry` refresh pass (07 §6.1, 08 §6.3) | `read {}`, always at depth 1: these run in detached tasks |
| Creating fetch of `live(T.self, id:)` / `live(T.self, ids:)` (08 §6.1 rule 1) | `read {}` around the by-id fetch, its relationship batches and the completion of the recorded region; joins the caller's transaction when there is one |

`read {}` is a deferred transaction at depth 1 and nothing at all inside a transaction; `write {}` is an immediate transaction at depth 1 and a savepoint inside one (§6.3, §6.4). A caller who wraps several ORM calls in `write {}` therefore gets one physical transaction in which the ORM's own write scopes are savepoints and its read scopes add no statement.

### 6.6 `cached {}` policy

1. Every statement issued by an ORM entry point — generated CRUD SQL, rendered `Query` SQL, relationship batches, migration-log statements, observation refetches — executes inside `db.cached {}`. Nested `cached` calls share the scope (LoomCore), so wrapping a whole `write {}` in `cached {}` costs nothing extra.
2. The DSL renders cache-friendly SQL: the counts given to `limit(_:)` and `offset(_:)` are bound, not inlined, and `fetchOne` renders the literal `LIMIT 1` (03 §6.2 rule 9); `IN` lists are chunked to fixed sizes (03 §6, 05 §6). The number of distinct statement texts per table is therefore bounded, and every page of a query is one text, one cache entry and one count in `statementStatistics.prepares`. That is a statement about LoomCore's cache and not about SQLite's compile work: SQLite 3.54.0 compiles a statement with a bound `LIMIT` again inside `sqlite3_step` on every execution that follows a bind, and SQLite 3.43.2 does not (03 §6.2 rule 9).
3. `db.fetch(_:as:)` and LoomCore's `query`/`exec` do not enable caching. A caller with a hot raw statement opts in with `db.cached { try await db.fetch(stmt, as: Row.self) }`. Statements with a dynamic shape (ad-hoc `IN` lists built by hand, interpolated identifiers) should stay uncached.
4. `clearStatementCache()` (LoomCore) remains available; the ORM repopulates on next use. The migrator calls it once, at the end of a `migrate` in which a step committed and immediately before it restores the connection settings, so that DDL and one-off statements do not occupy slots; a run that changed nothing does not call it (09 §6.3 rule 18).
5. Cached statements keep the read region recorded for them and record it again only after SQLite re-prepared them (12 §6.3 rules 20–21); the observation layer depends on this to avoid preparing per refetch.

### 6.7 Actor model

1. `Database` is `@DatabaseActor`-isolated and Loom's extensions inherit that isolation unless they say otherwise. Every entry point that executes SQL is `async`; calling one from another actor hops to `DatabaseActor` and back. The members with another isolation are:

   | Member | Isolation | Why |
   |---|---|---|
   | `db.from(_:)`, `T.all()`, every clause method of the query types, `statement()` (03 §3) | nonisolated, synchronous | they build values and touch no connection |
   | `db.observe(…)`, `QueryProtocol.observe(on:)`, repository `observe…` (07 §3.3, 06 §3) | nonisolated, synchronous | they create a cold `ValueObservation`; work starts in `makeAsyncIterator()` |
   | closure-form `db.update(id) { … }` and its repository forward (04 §3.2, 06 §3.5) | the caller's (`isolation: #isolation`) until the patch is built, then `DatabaseActor` | the closure may read the caller's actor state |
   | `db.live(…)`, repository `live(…)` (08 §3) | `@MainActor`, `async` | they construct a `@MainActor` object; the fetch inside hops to `DatabaseActor` |
   | `Fetch`, `FetchOne` (07 §3.5) | `@MainActor` | SwiftUI dynamic properties |
   | `Repository` methods (06 §6.6) | nonisolated, `async` | they forward to the members above |

2. Results are `Sendable` values: records are structs, tuples of `Bindable`s, `[Row]`. Nothing returned retains a `StatementHandle`.
3. `Live<Entity>` is `@MainActor @Observable`; the registry delivers snapshots with one `MainActor` hop per refresh pass (08 §6.3).
4. Repositories are `Sendable` objects holding a `Database` (06 §6).
5. There is one global `DatabaseActor` for every `Database` in the process. Consequences: two databases never execute statements concurrently; a long statement, a busy wait, or a long `read {}` body on one database delays all others; true read parallelism is not available in 1.0. Apps with heavy background work keep statements short and avoid `read {}` around non-database awaits.
6. Cancellation is LoomCore's: a task cancelled while waiting at the gate throws `CancellationError`; a task cancelled mid-statement has its statement interrupted and throws `CancellationError`. Loom never swallows either. `ValueObservation` consumers cancel by breaking out of the `for try await` loop; the sequence's `onTermination` unregisters the observer (07 §6.1).
7. Loom's own background tasks (observation registration, fetches and unregistration, live refresh passes, polling) are `Task.detached` tasks whose first action is a call into `DatabaseActor`. They are detached, not plain `Task {}`, so that they never inherit the task-locals of the code that happened to trigger them — LoomCore's transaction token above all (07 §6.1 rule 4). The task behind `@Fetch` and `@FetchOne` is detached for the same reason; it iterates the observation off the main actor and calls its `@MainActor` box for each element (07 §6.11 rule 45). The closure is nonisolated and awaits a `@DatabaseActor` function; the form `Task.detached { @DatabaseActor in … }` is not used, because the Swift 6.4 compiler rejects it inside a function body ("pattern that the region-based isolation checker does not understand"). Two such tasks may therefore reach the actor in either order, and no rule depends on that order (07 §6.1 rule 5). Fetch tasks, refresh passes and the polling task are owned by their service and cancelled in `shutdown()`.
8. Loom's own types and functions that execute SQL are isolated to `DatabaseActor` too, although they are not members of `Database`: the types `MigrationContext` and `AlterTable`; `Migrator.migrate`, `validateSchema` and `hasCompletedMigrations`; and the four functions of `MigrationTesting` (09 §3.2 to §3.4). `Migration.Body` and `Migrator.Seed` are `@DatabaseActor` closures. A call from a body into the DSL therefore never leaves the actor, and a migration step whose body awaits nothing else runs from `BEGIN` to `COMMIT` without a suspension (09 §6.13 rule 47). The types that only describe are nonisolated and `Sendable`: `Migration`, `Migrator` as a value, `Schema`, `TableBuilder`, `ColumnCopy`, `DatabaseConfiguration`; a migrator is built anywhere and handed to `open`. Without the isolation on `MigrationContext` and `AlterTable` the worked migrations of 09 §5.3 do not compile in Swift 6 language mode (`sending value of non-Sendable type '(inout TableBuilder) -> Void' risks causing data races`); with it they do (full build, Swift 6.4.2, against LoomCore).

### 6.8 Closing

LoomCore's `close()` is synchronous and ungated. It calls `shutdown()` on every registered service and empties the registry (12 §6.5 rule 28), then uninstalls change tracking and closes the handle (12 §6.1 rule 3). Loom's services react as follows:

1. `ObservationService.shutdown()` ends every `ValueObservation` on the database normally: iterators receive end-of-sequence, not an error. A fetch in flight that then fails with `LoomError.core(.databaseClosed)` or `CancellationError` is dropped (07 §6.5 rule 25). A subscription started after `close()`, or one whose registration reaches the actor after it, ends the same way, without a value and without an error; the registration removes the services it created on the closed database (07 §6.5 rule 26).
2. `LiveRegistry.shutdown()` detaches every `Live` object: `value` and `isDeleted` keep their last state and never change again. No `MainActor` hop is made (08 §6.2 rule 9). Callers suspended in a `live(…)` call that waits for an object's verification are resumed with `LoomError.core(.databaseClosed)` (08 §6.10 rule 34).
3. `ChangeTracker.shutdown()` stops polling and releases its consumers.
4. `ConfigurationService` is removed with the others; `db.configuration` is `nil` afterwards.
5. Any ORM call after `close()` throws `LoomError.core(.databaseClosed)` from LoomCore, unchanged (11 §6.3), with one exception: subscribing to a `ValueObservation` ends normally (item 1). A `live(…)` call throws and leaves no service registered (08 §6.1 rule 5).
6. A `Database` that is deallocated without `close()` is cleaned up by LoomCore's `DatabaseHandle.deinit`. That cannot happen while it is in use by Loom: an active observation holds the database strongly through its fetch closure, and every `Live` object holds it strongly (08 §6.2 rule 8). Dropping the last iterator and the last live object releases it (07 §6.15 rule 55).
7. `close()` waits for nothing. A `read {}`, a `write {}` or a migration step that is suspended when another task closes the database loses its transaction: the body's next statement throws `LoomError.core(.databaseClosed)`, the scope rethrows it without a rollback statement (LoomCore logs `Transaction scope lost the connection before rollback; ROLLBACK skipped.`), and what was not committed is gone when the file is opened again. Statements of other tasks that waited at the gate fail with `.databaseClosed` as well. Close a database when its work is done, not to stop work.
8. Calling `close()` a second time does nothing.
9. The files stay. After `close()` a WAL-mode database on Apple's SQLite still has its `-wal` file (empty after the last connection closed) and its `-shm` file beside it. Code that deletes, moves or copies a database handles the three files together, as step 5 of §6.1 does.

### 6.9 Multiple databases

- `ATTACH DATABASE` is not supported in 1.0. Generated SQL never schema-qualifies identifiers, the migrator manages `main` only, and observation ignores `RowChange` values whose `database != "main"` (07 §6.2 rule 7).
- Two `Database` instances on the same file are supported (WAL makes them coexist). Each has its own observation state; writes made through one are invisible to the other's observers unless `pollExternalChanges` is set or the writer calls `notifyChanges(tables:)` on the other.
- Two `Database` instances in one process still share `DatabaseActor` (§6.7 rule 5). They are two SQLite connections, and LoomCore's transaction gate belongs to one instance: a statement of instance B does not wait at the gate for a transaction of instance A, it meets A's lock inside SQLite. What follows depends on whether A's transaction body is suspended.
  - A body that awaits only `@DatabaseActor` functions (the members Loom adds to `Database`, the migration DSL) never gives up the actor between `BEGIN` and `COMMIT`. B runs before the transaction or after it and finds the lock free. Measured: 200 inserts in an immediate transaction of A and one insert in one of B, started together, both committed within 2 ms, in either order.
  - A body that awaits anything else has given the actor up with its lock held: non-database work (a network call, `Task.sleep`), a function of another actor such as `db.live` (§6.7 rule 1), and any nonisolated `async` function, which Swift runs off the caller's actor even when all it does is call the database. `Repository` methods are of that last kind (§6.7 rule 1), and so is a helper function of the application that is not marked `@DatabaseActor`. The exception is a function that Swift runs on its caller's actor: one declared `nonisolated(nonsending)`, and every nonisolated `async` function of a module built with the upcoming feature `NonisolatedNonsendingByDefault`. Such a function belongs to the first kind (measured for both: the 200 inserts and B's insert committed within 2 ms). When B then begins a write (`write {}`, an autocommit write, a migration step), SQLite's busy wait runs on the actor, A cannot resume to commit, and the wait can only end in `.busy` after the whole `busyTimeout`, during which no `Database` in the process executes a statement. Measured with a busy timeout of 1.5 s: against a body suspended for 200 ms B failed after 1.74 s, and against a body that calls a nonisolated `async` function for each of 200 inserts B failed after 1.64 s; in both runs A resumed and committed only then. In a rollback-journal mode B's reads wait in the same way while A holds an exclusive transaction.
  - Hence, for a process with two instances on one file: a transaction body awaits only functions that run on `DatabaseActor`, which is stricter than §6.3 rule 4. With one instance a body that leaves the actor only makes other tasks wait at the gate; with two it can stall the process for `busyTimeout` and fail the other instance's write.
- In a rollback-journal mode readers and the committing writer shut each other out across connections, so a `read {}` on one instance can make a `write {}` on another fail at `COMMIT` (§6.4 rule 2). WAL is the default for that reason.

### 6.10 SwiftUI

`EnvironmentValues.loomDatabase` is declared with `@Entry`, which back-deploys: the declaration of §3 type-checks with iOS 17 and macOS 14 as deployment targets. `@Fetch` and `@FetchOne` (07 §3.5) read it. While it is `nil` they stay in `FetchState.loading` and subscribe as soon as a database appears, so a root view can render before the asynchronous `open` has returned (07 §6.11 rule 46). `view.loomDatabase(db)` is sugar for `.environment(\.loomDatabase, db)` and takes an optional for the same reason.

### 6.11 Logging and tracing

Loom emits warnings through `os.Logger(subsystem: "Loom", category: "database")` and calls LoomCore's public `breakOnWarning()` so one symbolic breakpoint catches both libraries' warnings. Tests read the executed SQL through LoomCore's `recordingExecutedSQL` and the cache counters through `statementStatistics` (12 §3.15). A public trace callback (`sqlite3_trace_v2` with `SQLITE_TRACE_STMT`/`SQLITE_TRACE_PROFILE`) is roadmap (§12).

## 7. Safety defaults

| Setting | Loom | Why |
|---|---|---|
| `journal_mode` | `WAL` | Readers do not block the writer; pairs with `synchronous = NORMAL` safely |
| `synchronous` | `NORMAL` (1) | Crash-safe in WAL; `FULL` costs an fsync per commit for no integrity gain |
| `foreign_keys` | `ON` | Generated schemas carry `REFERENCES`; off would silently ignore them |
| `busy_timeout` | 5000 ms | Survives a sibling process's checkpoint or short transaction; documented actor stall |
| `legacy_alter_table` | `OFF`, not configurable | `ALTER TABLE … RENAME` rewrites the foreign keys and triggers that name the table, as documented; Apple's build defaults to `ON` |
| Double-quoted string literals (`SQLITE_DBCONFIG_DQS_DML`, `_DDL`) | `OFF`, not configurable | Loom quotes identifiers with double quotes; a misspelt one must be an error, not a text constant. SQLite's default is `ON` |
| Statement cache | 256 | Bounded, LRU; see `statementCacheCapacity` |
| Extended result codes | read per failure; the connection flag is never set | 11 §6 constraint mapping needs the code; setting the flag would change `LoomError.sqlite` for existing code |
| Read-only | off | Opt-in for bundled databases. A read-only open reads the file once, so a file SQLite cannot read fails in `open` |
| Write-protected file without `readOnly` | refused with `.unsupported` | SQLite would open it read-only without saying so; the open would then succeed or fail depending on the file's journal mode |
| Database Loom did not create, with a migrator | refused with `.unmanagedDatabase` before the first write, the journal mode included | The file stays byte-for-byte as it was, in its own journal mode |
| `ATTACH` | never | Out of scope for 1.0 |
| Change tracking (hooks, authorizer) | installed with the first observer or live object | No cost until something observes; the truncate optimisation stays on until then |
| `open` without configuration | not offered; `configuration:` is required | A missing argument must not select LoomCore's unconfigured `open` |
| Erase on schema change | off; DEBUG only when on | Never deletes data in release builds, a database Loom did not create, or one a migration of the same launch touched |
| `data_version` polling | off | Only for external writers |

Pragmas Loom never issues, and which stay at SQLite's or the user's values: `cache_size`, `temp_store`, `mmap_size`, `page_size`, `auto_vacuum`, `locking_mode`, `secure_delete`, `journal_size_limit`, `wal_autocheckpoint`, `recursive_triggers`, `defer_foreign_keys`, `query_only`, `encoding`, `application_id`, `trusted_schema`, `cell_size_check`. Users set these through LoomCore's helpers or `exec` after `open` returns. `user_version` is written by the migrator only (09 §6) and must not be set by user code. The migrator turns `foreign_keys` off for the length of a migration run and `legacy_alter_table` on for the one rename inside `rebuildTable`, and restores both (09 §6.11, §6.5); nothing else in Loom changes a setting after `open`.

## 8. Errors

| Situation | Error |
|---|---|
| URL is not a file URL | `LoomError.core(.invalidDatabasePath)` (LoomCore) |
| SQLite cannot open the file | `LoomError.sqlite(...)` (LoomCore, e.g. `.cantOpen`) |
| Read-only open of a file SQLite cannot read: a WAL-mode file without its `-wal`, a file that is not a database (§6.1 step 2.2) | `LoomError` with `sqlite == .cantOpen`, or `.notADatabase` — from `open`, connection closed first |
| The file is write-protected and `readOnly` is `false` (§6.1 step 1) | `LoomORMError.unsupported("database file is write-protected; open it with readOnly: true")` — connection closed first |
| A writable file in a directory the process cannot write to, `readOnly` `false` | `LoomError` with `sqlite == .readOnly` and `sqliteExtended == .readOnlyDirectory`, from the journal-mode statement or the first write |
| The database holds objects and no migration-log rows, and a migrator is configured (§6.1 step 2.2; 09 §6.2 rule 10) | `LoomORMError.unmanagedDatabase` — before anything is written to the file; connection closed first |
| Requested journal mode not applied | `LoomORMError.unsupported("journal_mode WAL unavailable; SQLite applied DELETE")` |
| Another connection kept the journal mode from changing for `busyTimeout` (§6.1 step 2.2) | `LoomError` with `sqlite == .busy` — connection closed first |
| Rollback-journal mode: another connection holds the file exclusively for longer than `busyTimeout` while `open` reads it (the unmanaged check, the migrator's classification and view read, DEBUG validation) | `LoomError` with `sqlite == .busy`, not wrapped — connection closed first |
| Migrator fails | the error 09 §8 gives for the condition, unchanged — connection closed first; in DEBUG with `eraseDatabaseOnSchemaChange`, the cases of §6.1 step 5 erase and retry once instead |
| Another connection is migrating the same file for longer than `busyTimeout` | `.migrationFailed(name:underlying:)` whose `underlying` is a `LoomError` with `sqlite == .busy`, when a step's `BEGIN EXCLUSIVE` waited (the WAL case); the bare `LoomError` of the rollback-journal row above when a read waited (09 §6.13 rule 47). `LoomORMError.isBusy(_:)` is `true` for both (11 §3). Nothing was written, and a later `open` succeeds |
| `write {}` cannot get the write lock within `busyTimeout` | `LoomError` with `sqlite == .busy`, from `BEGIN`; the body did not run. `sqliteExtended` is the primary code itself (raw value 5): SQLite reported `.busyTimeout` in no timeout measured on 3.54.0 or 3.43.2 |
| Rollback-journal mode: `write {}` cannot commit within `busyTimeout` because another connection is reading (§6.4 rule 2) | `LoomError` with `sqlite == .busy`, from `COMMIT`; the body ran and the transaction is rolled back |
| A write inside `read {}` after another connection committed (WAL) | `LoomError` with `sqlite == .busy`, `sqliteExtended == .busySnapshot`; not retried by the busy timeout |
| A write inside `read {}` while another connection holds the write lock | `LoomError` with `sqlite == .busy`, at once; not retried by the busy timeout |
| A quoted name that matches no column, in any statement | `LoomError` with `sqlite == .error` and a message that starts `no such column`; the rest of the message differs between SQLite versions (09 §6.11 rule 41). Never read as text (§6.1 step 2.6) |
| `migrate` called by hand on a read-only connection | `LoomORMError.unsupported("migrate on a read-only database")` (09 §6.3 rule 13). `open` never calls it on one: with `readOnly == true` it skips `migrate`, and a write-protected file is refused in step 1 |
| Write on a read-only database | `LoomError` with `sqlite == .readOnly`, from the statement that writes, also when it would change no row; `write {}` itself begins and commits |
| Statement interrupted by cancellation | `CancellationError`; inside a scope the scope reports `transactionScopeLost` to LoomCore's machinery and rethrows |
| Any call after `close()`, except subscribing to an observation, which ends normally (07 §6.5 rule 26) | `LoomError.core(.databaseClosed)` |
| `close()` while a transaction of another task is suspended (§6.8 rule 7) | that task's next statement and every statement waiting at the gate throw `LoomError.core(.databaseClosed)`; what was not committed is lost |
| `statementCacheCapacity <= 0` | LoomCore precondition failure at open (programmer error) |

`open` throws two `LoomORMError` cases of its own: `.unsupported`, with the two messages above (the write-protected file, the journal mode), and `.unmanagedDatabase`, which `migrate` also throws (09 §8). This spec introduces no case.

## 9. Interaction with other specs

- `03-query-dsl.md` §6 — execution inside `cached {}`, the bound counts of `limit(_:)` and `offset(_:)` and the literal `LIMIT 1` of `fetchOne` (§6.2 rule 9), `read {}` around relationship-loading fetches (§6.3 rule 19), single-statement bulk writes (§6.4).
- `04-writes.md` §6 — which writes open `write {}`; `.notFound` / `.staleEntity` probe runs outside a transaction; the fallback select of a `DO NOTHING` upsert (§6.7 rule 4).
- `05-relationships.md` §6 — batches run in the parent fetch's `read {}`.
- `06-repositories.md` §6 — repositories hold a `Database` and are `Sendable`.
- `07-observation.md` — `ChangeTracker` and lazy change tracking (§3.4, Requirement 20), `ObservationService`, `pollExternalChanges`, `notifyChanges(tables:)`, the SwiftUI wrappers (§3.5, §6.11), behaviour on close (§6.5).
- `08-live-objects.md` §6 — `LiveRegistry`, `MainActor` delivery, behaviour on close.
- `09-schema-and-migrations.md` §5–§6 — the migrator step of `open`, the classification `open` runs for its unmanaged check (§6.2 rule 10), `user_version`, foreign-key toggling, `clearStatementCache()` at the end of a run that committed (§6.3 rule 18), `eraseDatabaseOnSchemaChange` (§6.3 rule 21), `migrate` refusing read-only databases (§6.3 rule 13), what `legacy_alter_table` and the double-quoted-string setting are for (§6.11), two connections opening one file and two instances in one process (§6.13 rule 47), the isolation of the migration types (§3.2 to §3.4).
- `11-errors.md` §6 — which errors propagate unchanged; `LoomORMError.isBusy(_:)` (§3) for lock contention in either shape; the `.unsupported` messages of `open` (§6.8).
- `12-loomcore-changes.md` — `readOnly` open and `isReadOnly` (§3.9), opt-in hooks (§3.1, §6.1), `service(_:)` and `close()` shutting services down (§3.10, §6.5), extended result codes (§3.3, §6.4), `setLegacyAlterTable` (§3.4), `isInTransaction` (§3.8), test support (§3.15), cancellable busy wait (§3.16), `setDoubleQuotedStringLiterals` (§3.18).

## 10. Prior art and rationale

- **GRDB `Configuration` / `DatabasePool` vs `DatabaseQueue`.** GRDB separates a WAL-only pool (one writer, N readers) from a serial queue. Loom has one connection per `Database` on one actor, so it offers one factory with a configuration value instead; `foreignKeysEnabled`, `busyMode`, `readonly`, and `prepareDatabase` map to `foreignKeys`, `busyTimeout`, `readOnly`, and "run LoomCore helpers after `open`". GRDB's reader pool is the one thing deliberately not reproduced (00 non-goals).
- **Blackbird.** Opens with WAL and `synchronous = NORMAL` — the same defaults — but does not enable foreign keys. Loom generates `REFERENCES`, so leaving them off would make the schema lie.
- **Drift `beforeOpen`.** A callback for pragmas before migrations run. Loom's fixed, ordered pragma list is less flexible but reviewable; everything Drift users do in `beforeOpen` is reachable through LoomCore helpers after `open`.
- **SQLite.swift.** One serial `DispatchQueue` per connection. Loom inherits LoomCore's global actor instead: the same serialization, expressed in the type system, with the documented cost that all databases share one executor.
- **Fixed `legacy_alter_table` and double-quoted-string settings.** Both are compile-time defaults of the SQLite library. Apple's build has `legacy_alter_table` on, which is not what the SQLite documentation describes as normal, and double-quoted string literals are on in SQLite's own default configuration. A library that quotes every identifier and migrates schemas cannot leave either to the build. They are not fields of `DatabaseConfiguration`: no value other than off is safe for generated SQL, and code with a special need changes them through LoomCore after `open`. GRDB makes the same choice for double-quoted strings (off unless `acceptsDoubleQuotedStringLiterals` is set).
- **Retrying the journal-mode change.** SQLite reports a writer in the way of a mode change without calling the busy handler, so a timeout alone does not cover an app and its extension creating the same file at the same moment. The retry is bounded by the same `busyTimeout`, which keeps one number in charge of how long `open` may wait.
- **Classifying before the journal mode.** `PRAGMA journal_mode = WAL` is a write: it changes the header of a rollback-journal file and leaves the file in WAL mode for good. Issued before the database is classified, it converts a file that `open` then refuses as not Loom's, and every other program that uses that file needs WAL support and a writable directory from then on. Reading first costs one short read transaction per open. Rejected: promising only that no table or row is written; handing `open`'s classification to `migrate` in place of its own (the file can change between the two, and `migrate` is public).
- **Refusing a write-protected file.** SQLite's fallback to read-only is silent, and what happens next depends on the journal mode the file happens to have. `open` cannot know that read-only access was meant; asking for it costs the caller one field. Rejected: treating the file as `readOnly` automatically (a database that silently never migrates and never saves).
- **Two instances on one file share an actor, not a gate.** LoomCore's gate is what lets a transaction body suspend safely, and it is per `Database`. Loom does not add a gate across instances; it states which bodies keep the actor (§6.9) and isolates its own SQL-executing types so that the bodies Loom's own design produces, migration steps above all, are among them.
- **Rejected:** a `Database` wrapper class (would hide LoomCore's API and duplicate every method); installing change tracking at `open` time (costs every database, even those that never observe); a default value for `configuration` (two `open(url:)` overloads told apart by `async`); a savepoint for nested `read {}` (two statements per nested fetch for nothing); per-database executors (LoomCore's design decision, out of scope).

## 11. Test plan

All suites use Swift Testing, `@DatabaseActor`, and temporary file URLs where a file is needed. Executed SQL is read through `recordingExecutedSQL` (12 §3.15). A recording holds the transaction statements LoomCore issues itself, under LoomCore's texts: `BEGIN DEFERRED TRANSACTION`, `BEGIN IMMEDIATE TRANSACTION`, `BEGIN EXCLUSIVE TRANSACTION`, `COMMIT TRANSACTION`, `ROLLBACK TRANSACTION`, `SAVEPOINT <name>`, `RELEASE SAVEPOINT <name>` and `ROLLBACK TO SAVEPOINT <name>`; a case matches the three savepoint statements by their first words, because the name is LoomCore's. By default a recording holds the statements of the calling task and of the tasks that inherit its task-locals (child tasks, and an unstructured `Task {}` created inside the recorded body), and none of a detached task. A case that reads what Loom's own detached tasks execute on the database records with `allTasks: true`.

- **`ConfigurationTests`**
  - Default values match §3 field by field.
  - `init()` is zero-argument; the struct is `Sendable` (compile-time).
  - `EnvironmentValues().loomDatabase` is `nil`; after `values.loomDatabase = db` the getter returns that instance (Requirement 10).
  - `busyTimeout` conversion: `.milliseconds(1500)` → 1500; sub-millisecond rounds up; overflow clamps.
- **`OpenSequenceTests`**
  - File open with defaults: `getJournalMode() == .wal`, `getSynchronous() == .normal`, `getForeignKeys() == true`, `getBusyTimeout() == 5000`, `getLegacyAlterTable() == false`, `getDoubleQuotedStringLiterals() == (false, false)`. The last two also for `openInMemory` and for a read-only open.
  - Journal-mode change against a writer: a file in `DELETE` mode; connection A (LoomCore) holds `BEGIN IMMEDIATE` with one insert for 100 ms; B's `open` with `journalMode = .wal` and `busyTimeout = .seconds(2)` succeeds after A commits and reports `.wal`; with `busyTimeout = .milliseconds(20)` it throws `LoomError` `.busy` and B's connection is closed.
  - Journal-mode change against a reader: the same file; A holds an open read transaction for 100 ms; B's `open` with 2 s succeeds, with 20 ms throws `.busy`.
  - A file already in WAL mode: B's `open` succeeds while A holds the write lock, and `PRAGMA schema_version` and the row counts are unchanged afterwards (up-to-date database).
  - Away from WAL: a WAL file with an idle second connection; `open` with `journalMode = .delete` and `busyTimeout = .milliseconds(50)` throws `.busy`; after the other connection is closed it succeeds and reports `.delete`.
  - The mode the file has, rollback journal: a file in `DELETE` mode; connection A (LoomCore) holds `BEGIN EXCLUSIVE`; B's `open` with `journalMode = .delete`, no migrator and `busyTimeout = .milliseconds(50)` throws `LoomError` `.busy`, and succeeds after A commits. While A holds an open read transaction, and while A holds `BEGIN IMMEDIATE` with one insert, the same `open` succeeds and reports `.delete`.
  - The mode the file has, WAL: B's `open` with `journalMode = .wal` and no migrator succeeds while A holds `BEGIN EXCLUSIVE` on the WAL file.
  - Pinned SQLite behaviour behind the order of step 2: on a LoomCore connection to a `DELETE`-mode file, `setJournalMode(.wal)` changes the file in three places and nowhere else: bytes 18 and 19 read `02 02` where they read `01 01`, and the change counter (bytes 24 to 27) and the version-valid-for number (bytes 92 to 95) are each one higher. No `-wal` and no `-shm` file exists after the statement; both exist after the next `SELECT` from a table.
  - Double-quoted strings: on an opened database the statement `SELECT "nope" FROM "user"` throws a `LoomError` whose message starts `no such column`; the same statement on a LoomCore-opened connection returns the text `nope` (pins the default the setting guards against; skipped when the SQLite build has the default off). The case runs the statement through `db.fetch(_:as:)` (03 §3.7), which exists from Phase 4 of 13; until then it runs the same text through LoomCore's `query`.
  - A flag change reaches prepared statements: on a LoomCore-opened connection the same statement is executed once inside `db.cached {}` and returns `nope`; after `setDoubleQuotedStringLiterals(dml: false, ddl: false)` its next execution inside `db.cached {}` throws a `LoomError` whose message starts `no such column` (skipped under the same condition). Neither case compares the message beyond those three words.
  - `legacy_alter_table`: on an opened database with `foreign_keys` set off by hand, `ALTER TABLE "user" RENAME TO "account"` changes the `REFERENCES` text of `user_file`.
  - Custom values are applied; `journalMode = .delete`, `synchronous = .full` round-trips.
  - In-memory open: journal mode reported as `.memory`; other pragmas applied.
  - Migrator ran: `_loom_migrations` exists; `user_version` equals the applied count; `validateSchema` passes.
  - Migrator failure closes the connection: a subsequent statement on the (captured) database throws `.databaseClosed`.
  - `db.configuration` equals the value passed; a LoomCore-opened database reports `nil`, and reading the property registers no service (`service(ConfigurationService.self) == nil` afterwards).
  - No change tracking after `open`, a migration and CRUD calls: `isChangeTrackingInstalled == false`.
  - Read-only open of a rollback-journal file: a statement that writes throws `.readOnly`, also an `UPDATE` whose `WHERE` matches no row; `write {}` with a body that only reads returns normally; `migrate` was not called; DEBUG validation ran (a file with a missing table throws `.schemaMismatch`); the file's bytes and its journal mode are as before.
  - Read-only open of files SQLite cannot read, each with and without a migrator, each failing in `open`: a WAL-mode file copied without its `-wal` → `LoomError` `.cantOpen`, and with an empty `-wal` beside it the open succeeds; the same file in a directory without write permission with its `-wal` and without its `-shm` → `.cantOpen`, with both → succeeds; 8 KB of random bytes → `.notADatabase`.
  - Write-protected file: a rollback-journal file with mode `0444` and `readOnly == false` → `.unsupported("database file is write-protected; open it with readOnly: true")`, for `journalMode` `.wal` and `.delete`, with and without a migrator, and the file's bytes are unchanged; with `readOnly == true` it opens. A writable file in a directory with mode `0555`, `journalMode = .wal` → `LoomError` with `sqlite == .readOnly` and `sqliteExtended == .readOnlyDirectory` (pins the case the check cannot see).
  - Unmanaged database (release and DEBUG; a migrator; the default `journalMode = .wal`): a file created through LoomCore in `DELETE` mode with one user table and a row → `.unmanagedDatabase`; the file's bytes equal a copy made before the `open`, and no `-wal`, `-shm` or `-journal` file exists beside it. The case fails when the journal mode is set before the database is classified: bytes 18 and 19 of the file then read `02 02` instead of `01 01`. For a file already in WAL mode that its last connection closed, the database file's bytes are equal. Without a migrator the first file opens and is in WAL mode afterwards.
  - Busy shapes, file in `DELETE` mode: a second connection holds `BEGIN EXCLUSIVE` with one insert; `open` with a migrator and `busyTimeout = .milliseconds(50)` throws a `LoomError` with `sqlite == .busy` that is not wrapped, `sqliteExtended?.rawValue == 5`, and `LoomORMError.isBusy` is `true` for it.
  - Journal-mode mismatch: the comparison is tested through its internal seam (requested `.wal`, applied `.delete` → `.unsupported` with both names, connection closed), because no portable fixture makes SQLite refuse WAL on a local file.
  - Extended codes without the connection flag: a unique violation reports `sqlite == .constraint` and `sqliteExtended == .constraintUnique`.
  - Overload resolution: `Database.openInMemory()` and `Database.open(url:)` without `configuration:` are LoomCore's factories from an `async` caller and from a synchronous `@DatabaseActor` caller alike: `configuration == nil` and `getForeignKeys() == false` in both; the first ORM statement on such a database logs the DEBUG warning once.
- **`EraseOnSchemaChangeTests`** (DEBUG only; file databases)
  - `.schemaMismatch` (a column added to the model without a migration) with the flag on → the file and its `-wal`/`-shm` siblings are replaced, `open` succeeds, the tables are empty, one warning is logged.
  - `.unknownMigrations` (the last migration removed from the list) and `.migrationHistoryMismatch` (a migration renamed) → same.
  - A migration body that throws → `.migrationFailed` propagates, the file and its rows are untouched.
  - A new migration that leaves the tables different from the models (it omits a column the model has), on a database with rows → `.migrationFailed` whose `underlying` is `.schemaMismatch`; the file, its rows and its log are as before the `open`; no erase.
  - A mismatch made of view differences only (a `ViewRecord` whose `columnNames` disagree with its definition) → `.schemaMismatch` propagates; no erase.
  - A table difference together with a view difference caused by it (a column added to a model and to a view, without a migration) → erased, and `open` succeeds.
  - A database Loom did not create (a user table, no log) → `.unmanagedDatabase` propagates; nothing is erased, and the file is byte-for-byte unchanged (the fixture and the reason are those of the unmanaged case in `OpenSequenceTests`).
  - A mismatch that persists after erasing (a model that can never validate) → the second attempt's error propagates; exactly one erase happened.
  - Flag off → the error propagates and the file is untouched.
  - Read-only database → never erased.
  - Release configuration (a CI job that builds and runs this one suite with `-c release`): flag on and a mismatching file → `open` succeeds without validating, and the file's rows are still there.
- **`ReadWriteTests`**
  - `read {}` at depth 1 records `BEGIN DEFERRED TRANSACTION … COMMIT TRANSACTION`; `write {}` records `BEGIN IMMEDIATE TRANSACTION … COMMIT TRANSACTION`.
  - Nesting: `write { read { … } }` and `read { read { … } }` record no statement that starts with `SAVEPOINT`; `write { write { … } }` and `read { write { … } }` record one, and one that starts with `RELEASE SAVEPOINT`; a throwing inner `write` records `ROLLBACK TO SAVEPOINT` and leaves the outer's rows committed.
  - `find` of a type with relationships inside `write {}`: a recording taken around the `find` alone holds no statement that starts with `BEGIN` or `SAVEPOINT`.
  - Another task's transaction does not count: while task A is suspended inside `write {}`, task B's `read {}` waits at the gate and then records its own `BEGIN DEFERRED TRANSACTION`.
  - Contention: two file databases; A holds `write {}` suspended on a continuation; B's `write {}` with `busyTimeout = .milliseconds(50)` throws `.busy` at `BEGIN` without running its body; `sqliteExtended?.rawValue == 5` and `LoomORMError.isBusy` is `true`.
  - Rollback-journal commit: two connections to a file in `DELETE` mode; A is suspended inside `read {}` after its first read; B's `write {}` with `busyTimeout = .milliseconds(50)` runs its body and throws `.busy` from `COMMIT`; B's row is not in the file afterwards.
  - Two instances, bodies on the actor: A and B, two `Database` instances on one WAL file, each run a `write {}` of 200 `db.insert` calls, started together with the default busy timeout → both commit, and the test takes far less than the timeout.
  - Snapshot upgrade: B reads inside `read {}`, A commits a write, B writes inside the same `read {}` → `.busy` with `sqliteExtended == .busySnapshot`, immediately.
  - Upgrade against a writer: A holds `write {}` suspended on a continuation; B reads and then writes inside one `read {}` with `busyTimeout = .seconds(2)` → `.busy` in well under the timeout, and `sqliteExtended` is not `.busySnapshot`.
  - Gate: a statement from a detached task waits until `read {}` returns.
  - Snapshot: inside `read {}`, a second connection's committed insert is not visible to a later statement in the same body (WAL file database).
  - Cancellation mid-`write {}` throws `CancellationError` and leaves no rows.
- **`OwnedSettingsTests`** (Requirement 9). One scenario runs inside `recordingExecutedSQL(allTasks: true)` on an opened database: a pending migration with a `rebuildTable`, CRUD on every write entry point, a relationship fetch, an observation with one refetch, a live object with one refresh, and one polling tick. It records every task, because the refetch, the refresh pass and the polling tick run in detached tasks of their own (§6.5); a recording in the default form would hold none of their statements, and the assertions that follow would pass without having looked at them. The case first asserts that the recording holds a `PRAGMA data_version`, which only the polling task executes. No recorded statement starts with `ATTACH`; every recorded `PRAGMA` is one of `foreign_keys`, `legacy_alter_table`, `user_version`, `data_version` or a read-only table-valued pragma function (LoomCore's `pragma_table_info`, `pragma_table_list`, `pragma_index_list`, `pragma_index_xinfo` and `pragma_foreign_key_list`, and `pragma_foreign_key_check` of 12 §3.4). The same scenario without the polling tick, on a database opened with `pollExternalChanges == nil`, records no `PRAGMA data_version` (Requirement 11). The statements of `open` itself are not recorded this way (`recordingExecutedSQL` needs the `Database`); they are covered by reading each setting back in `OpenSequenceTests`.
- **`CloseTests`**
  - `close()` ends an active `ValueObservation` (iterator returns `nil`).
  - `close()` freezes a `Live` object: a later write through a second connection does not change it.
  - Calls after `close()` throw `.databaseClosed`; a subscription started after `close()` ends normally without a value and leaves no service registered (07 §11); `db.configuration` is `nil`; `isChangeTrackingInstalled` is `false`.
  - Closing with a refetch in flight does not crash and the sequence ends.
  - `close()` while another task is suspended inside `write {}` after an insert, with a third task's statement waiting at the gate: the waiting statement and the suspended task's next statement throw `.databaseClosed`, and after the file is opened again the insert is not there. A second `close()` does nothing.
  - After `close()` of a WAL-mode database its `-wal` and `-shm` files may still exist (they do on Apple's SQLite); deleting the three files and opening the URL again gives an empty database.
  - A database referenced only by an active observation or a `Live` object is not deallocated; after the iterator and the object are released it is.
- **`StatementCacheTests`** (Requirement 6; counters from `statementStatistics`, 12 §3.15)
  - After one round of `find`, `insert`, `update`, `delete`, a `Query` fetch and a fetch that loads a relationship, a second identical round adds nothing to `prepares`. The relationship fetch opens a `read {}` in both rounds; LoomCore's own transaction statements are never cached and are not counted in `prepares` (12 §3.15), so they do not disturb the count.
  - Two `Query` fetches that differ only in the count given to `limit(_:)` share one cache entry: the second adds nothing to `prepares`. The case reads LoomCore's counter and not SQLite's `SQLITE_STMTSTATUS_REPREPARE`, which 3.54.0 raises at each execution of a statement with a bound `LIMIT` (§6.6 rule 2).
  - `db.fetch(_:as:)` with a raw statement adds one to `prepares` on every call; inside `db.cached {}` only the first call does.
- **`IsolationTests`** (compile-time, full build in Swift 6 language mode; Requirements 7 and 19)
  - A nonisolated synchronous function builds a query with `db.from(_:)` and clause methods and creates an observation with `db.observe`.
  - A nonisolated `async` function awaits `db.find`, `db.write {}`, `migrator.migrate(db)`, `migrator.validateSchema(db)` and `MigrationTesting.database(migrator:initialSchema:applying:)`, and uses their results after the call (`Sendable`).
  - A `@MainActor` function awaits `db.live`.
  - The worked migrations of 09 §5.3 compile as written. Their bodies hand `(inout TableBuilder) -> Void` closures to `createTable` and `rebuildTable`; with `MigrationContext` or `AlterTable` not isolated the build fails with `sending value of non-Sendable type '(inout TableBuilder) -> Void' risks causing data races`.
  - A function declared `@DatabaseActor` that takes a `MigrationContext` calls `m.execute` and `m.alterTable` and is called from a body; so is one declared `nonisolated(nonsending)`.

## 12. Open questions

1. **Journal-mode mismatch: throw or degrade?** Decided (project owner, 2026-12-24): throw `.unsupported` (§6.1); a silent fall-back to `DELETE` with `synchronous = NORMAL` would be unsafe, and a silent switch to `FULL` would hide a deployment problem.
2. **Busy timeout stalls every database in the process.** A busy wait holds the global `DatabaseActor` (§6.7 rule 5). Proposed default: keep 5 s and the warning; adopt LoomCore's cancellable handler (12 §3.16) as soon as it ships; revisit if LoomCore gains per-connection executors.
3. **Statement tracing.** A public `DatabaseConfiguration.trace: (@Sendable (TraceEvent) -> Void)?` with `TraceEvent.statement(sql:)` and `.profile(sql:nanoseconds:)`. LoomCore's `recordingExecutedSQL` (12 §3.15) covers tests only. Proposed default: roadmap.
4. **Should `legacy_alter_table` and the double-quoted-string setting be fields of `DatabaseConfiguration`?** An app that opens a schema written elsewhere with double-quoted string literals cannot read the affected views or alter the affected tables through a Loom connection (§6.1 step 2). Decided (project owner, 2026-12-24): not configurable; such an app calls `setDoubleQuotedStringLiterals(dml: true, ddl: true)` after `open` and accepts the lenient reading for its own statements.
5. **Should `openInMemory` honour `readOnly`?** Proposed default: ignore it (a read-only empty database is useless).
6. **A distinct name instead of a required argument.** `Database.open(url:configuration:)` differs from LoomCore's `open(url:)` only by its second argument. `Database.openManaged(url:configuration:)` would make the two impossible to confuse when reading code. Decided (project owner, 2026-12-24): keep the shared name with the required argument and the DEBUG warning of §6.1.
7. **Erasing a file other connections use.** `eraseDatabaseOnSchemaChange` deletes the file under any other connection (an app extension in the simulator, a second `Database`). Proposed default: document it as a single-connection development aid; no coordination.
8. **Two instances on one file in one process.** A transaction body that leaves `DatabaseActor` while the other instance begins a write stalls every database in the process for `busyTimeout` and fails that write (§6.9). `Repository` methods are nonisolated and leave the actor at every call (§6.7 rule 1). Decided (project owner, 2026-12-24): document it; an app that opens one file twice in a process calls the `Database` members directly inside transaction bodies. Alternatives, not taken for 1.0: declare the `Repository` methods `nonisolated(nonsending)`, so that they run on their caller's actor and a transaction body may call them (06; measured for a function of that shape, §6.9), which needs Swift 6.2, above the 6.0 tools floor of `00`; isolate them to `DatabaseActor`; or one gate in LoomCore for all instances on a file.

Resolved since the first draft:

- **`@Entry` on the iOS 17 floor.** `@Entry public var loomDatabase: Database? = nil` type-checks for iOS 17 and macOS 14 (§6.10).
- **Pragma order.** Busy timeout first (§6.1 step 2).
- **Hooks at `open`.** None; `ConfigurationService` does not opt in (§3).
- **Extended result codes.** The connection flag is never set (§6.1).
- **Nested `read {}`.** No savepoint (§6.3 rule 3).
- **`@Fetch` without a database.** `.loading`, not `.failed` (§6.10).
- **Read-only databases.** In 1.0; `open` validates and never migrates them (§6.1 step 4).
- **Write-protected files.** Refused unless `readOnly` is set; before, such an open ended in an error that depended on the file's journal mode (§6.1 step 1).
- **Unmanaged databases.** Refused before the journal mode is set; before, the file had been switched to WAL by the time it was refused (§6.1 step 2.2).
