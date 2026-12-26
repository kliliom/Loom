import LoomCore

/// Brings a database to the current schema.
public struct Migrator: Sendable {
  /// What `seed` runs: a closure on the database, inside the creating transaction.
  public typealias Seed = @DatabaseActor @Sendable (Database) async throws -> Void

  /// `"_loom_baseline"`: the name of the baseline log row, and the `name` of
  /// `.migrationFailed` when creating a fresh database fails.
  public static let baselineName: String = "_loom_baseline"
  /// `"_loom_views"`: the `name` of `.migrationFailed` when the view step fails.
  public static let viewsName: String = "_loom_views"

  /// Append-only. Never reorder, rename or edit an entry that has shipped. Names must be
  /// unique; `migrate` checks this again because the array can be changed after `init`.
  public var migrations: [Migration]
  /// The current schema, used for fresh installs, views and validation.
  public var schema: Schema
  /// Runs once, on a fresh install, inside the transaction that creates the schema and after
  /// its tables, indexes and views exist. For what every installation needs and `Schema` does
  /// not create: rows (reference data, a default account) and schema objects `Schema` cannot
  /// describe (a virtual table such as an FTS5 index, a trigger). It sees the current schema,
  /// so it uses `@Table` types like any other code. Migration bodies do not run on fresh
  /// installs, so what they insert or create is not there: whatever `seed` provides, one
  /// migration provides for the databases that already exist.
  public var seed: Seed? = nil
  /// Run `PRAGMA foreign_key_check` after each migration body and after `seed`. Default `true`.
  public var foreignKeyCheck: Bool = true
  /// Validate the live schema while and after migrating, in DEBUG builds only. Default `true`.
  ///
  /// Two checks. Inside the transaction of the last pending migration the tables it leaves are
  /// compared with `schema`; a difference that is not a warning rolls that migration back and
  /// leaves `migrate` as `.migrationFailed` with `.schemaMismatch` as `underlying`. After the
  /// view step the whole of ``validateSchema(_:)`` runs; it throws `.schemaMismatch` unwrapped,
  /// and its warnings are logged. Release builds run neither.
  public var validateInDebug: Bool = true
  /// In DEBUG builds, lets `Database.open` delete and recreate a database whose tables do not
  /// validate or whose log does not match `migrations`, provided this `open` migrated nothing.
  /// Default `false`. Ignored in release builds, and by `migrate(_:)` called directly.
  public var eraseDatabaseOnSchemaChange: Bool = false

  /// Test seams. Nothing sets them outside the test suites.
  var hooks = MigratorHooks()

  /// Precondition: the names in `migrations` are unique.
  public init(migrations: [Migration], schema: Schema) {
    self.migrations = migrations
    self.schema = schema
    Self.checkNames(migrations)
  }

  /// Brings `db` to the current schema. Loom's `Database.open` calls it when the configuration
  /// has a migrator; call it by hand only on a database no other task uses yet.
  ///
  /// - A database without any object is created from `schema`: the log table, every table with
  ///   its indexes, the views, then `seed`, all in one exclusive transaction. Every migration is
  ///   logged as applied and no body runs.
  /// - A database with a migration log gets the migrations its log does not hold, in order,
  ///   each in its own exclusive transaction: the views are set aside, the body runs, the views
  ///   are put back, `PRAGMA foreign_key_check` runs when `foreignKeyCheck` is set, and the log
  ///   row is written. Foreign-key enforcement is off from the first pending migration on and
  ///   is restored when `migrate` ends, as are the other connection settings the run changes.
  /// - Then the views of `schema` whose stored text differs from the rendered definition are
  ///   replaced, in one transaction. A database that is up to date is not written at all.
  /// - In DEBUG builds the result is validated as `validateInDebug` describes.
  ///
  /// A failed step is rolled back and leaves the log unchanged; steps the run committed before
  /// it stay committed.
  ///
  /// - Throws: `LoomORMError.unsupported` when called inside a transaction or on a read-only
  ///   database; `.unmanagedDatabase` when the database has objects but no log;
  ///   `.unknownMigrations` when the log continues past `migrations`;
  ///   `.migrationHistoryMismatch` when log and list differ earlier;
  ///   `.migrationFailed(name:underlying:)` for an error of a step; in DEBUG `.schemaMismatch`
  ///   from the validation after the view step; `CancellationError`, never wrapped; and a
  ///   `LoomError` from a statement outside a step, `.busy` on a lock included.
  @DatabaseActor
  public func migrate(_ db: Database) async throws {
    if let error = await migrateReportingOutcome(db).error {
      throw error
    }
  }

  /// Compares the live schema with `schema`. Throws `.schemaMismatch` with every non-warning
  /// difference; warnings are returned. Reads only.
  @DatabaseActor @discardableResult
  public func validateSchema(_ db: Database) async throws -> [SchemaDifference] {
    let schema = self.schema
    let differences = try await db.read { db in
      try await SchemaComparison.differences(between: schema, and: db, includingViews: true)
    }
    let failures = differences.filter { !$0.isWarning }
    if !failures.isEmpty {
      throw LoomORMError.schemaMismatch(failures)
    }
    // Unresolved or ambiguous inverses surface at startup (rule 29).
    try await RelationshipLoader.validate(schema, on: db)
    return differences
  }

  /// `true` when the log, without its baseline row, lists exactly the names of `migrations`
  /// in order. `false` in every other case: no log table, no rows, fewer rows, other names.
  /// Reads only, so it works on a read-only database, and it never creates the log table.
  @DatabaseActor
  public func hasCompletedMigrations(_ db: Database) async throws -> Bool {
    let log = try await db.read { db in try await Self.readLog(db) }
    guard let log, !log.isEmpty else { return false }
    return log.filter { $0 != Self.baselineName } == migrations.map(\.name)
  }

  /// Names are non-empty, unique, and do not start with `_loom_` (Requirement 22).
  static func checkNames(_ migrations: [Migration]) {
    var seen = Set<String>()
    for migration in migrations {
      precondition(!migration.name.isEmpty, "A migration name must not be empty.")
      precondition(!migration.name.hasPrefix("_loom_"), "A migration name must not start with \"_loom_\".")
      precondition(seen.insert(migration.name).inserted, "Migration names must be unique.")
    }
  }
}

/// Test seams of `Migrator` (`09` §11): points of a run at which a suite lets another
/// connection act, and the restoring call it makes fail.
struct MigratorHooks: Sendable {
  typealias Hook = @DatabaseActor @Sendable (Database) async throws -> Void
  /// After each classification, before the run acts on it.
  var afterClassification: Hook?
  /// In the view step, between the first read of the views and `BEGIN`.
  var beforeViewStepTransaction: Hook?
  /// After the last step and the DEBUG validation, before the settings are restored.
  var beforeRestore: Hook?
  /// Replaces `setLegacyAlterTable` in the restore.
  var restoreLegacyAlterTable: (@DatabaseActor @Sendable (Database, Bool) async throws -> Void)?
}

/// What a run of `migrate` reports to `Database.open`, also when it failed (`10` §6.1 step 5).
struct MigrationOutcome: Sendable {
  /// The run created the schema or applied a migration. Replacing a view does not count.
  var createdOrMigrated = false
  var error: (any Error)?
}
