import Foundation
import LoomCore

// The algorithm of `09-schema-and-migrations.md` §6.2, §6.3 and §6.11 to §6.14.

/// What the three reads of §6.2 rule 10 say about a database.
struct DatabaseClassification: Sendable, Equatable {
  enum State: Sendable, Equatable {
    /// No log rows and no other object.
    case fresh
    /// The log has at least one row. The names are the log's without the baseline row, in
    /// the order of `position`.
    case managed([String])
    /// No log rows, but other objects: Loom did not create this database.
    case unmanaged
  }

  var state: State
}

extension Migrator {
  /// Whether a step did its work or found that another connection changed what its plan
  /// rests on (§6.13 rule 46).
  enum StepFlow: Sendable {
    case done
    case restart
  }

  static let createLogSQL = """
    CREATE TABLE IF NOT EXISTS "_loom_migrations" (
      "name" TEXT PRIMARY KEY NOT NULL,
      "position" INTEGER NOT NULL,
      "applied_at" REAL NOT NULL
    ) STRICT
    """
  static let insertLogSQL =
    #"INSERT INTO "_loom_migrations" ("name", "position", "applied_at") VALUES (?, ?, ?)"#
  static let insertBaselineSQL =
    #"INSERT INTO "_loom_migrations" ("name", "position", "applied_at") VALUES ('_loom_baseline', -1, ?)"#
  static let viewsAndTriggersSQL = """
    SELECT "type", "name", "tbl_name", "sql" FROM "sqlite_schema" \
    WHERE "type" = 'view' OR ("type" = 'trigger' AND "tbl_name" COLLATE NOCASE IN \
    (SELECT "name" FROM "sqlite_schema" WHERE "type" = 'view')) ORDER BY "rowid"
    """

  // MARK: Classification

  /// The names in the log in the order of `position`, the baseline row included, or `nil`
  /// when the log table does not exist. Never creates the table.
  @DatabaseActor
  static func readLog(_ db: Database) async throws -> [String]? {
    try await db.cached {
      let tables = try await db.query(
        raw: #"SELECT count(*) FROM "sqlite_schema" WHERE "type" = 'table' AND "name" = '_loom_migrations'"#
      ) { stmt, index, _ in try Int.column(of: stmt, at: &index) }
      guard tables.first ?? 0 > 0 else { return nil }
      return try await readLogRows(db)
    }
  }

  @DatabaseActor
  private static func readLogRows(_ db: Database) async throws -> [String] {
    try await db.cached {
      try await db.query(raw: #"SELECT "name", "position" FROM "_loom_migrations" ORDER BY "position""#) {
        stmt,
        index,
        _ in
        try String.column(of: stmt, at: &index)
      }
    }
  }

  /// The classification of §6.2 rule 10: three reads inside one `read {}`. Nothing is written.
  @DatabaseActor
  static func classify(_ db: Database) async throws -> DatabaseClassification {
    try await db.read { db in
      let objects = try await db.cached {
        try await db.query(
          raw: #"""
            SELECT count(*) FROM "sqlite_schema" WHERE "name" NOT LIKE 'sqlite\_%' ESCAPE '\' \#
            AND "name" NOT LIKE '\_loom\_%' ESCAPE '\'
            """#
        ) { stmt, index, _ in try Int.column(of: stmt, at: &index) }
      }
      let log = try await readLog(db) ?? []
      if !log.isEmpty {
        return DatabaseClassification(state: .managed(log.filter { $0 != baselineName }))
      }
      return DatabaseClassification(state: objects.first ?? 0 == 0 ? .fresh : .unmanaged)
    }
  }

  /// The pending part of `migrations` for a log (rule 16).
  func pendingMigrations(after log: [String]) throws -> Range<Int> {
    let names = migrations.map(\.name)
    for position in 0..<min(log.count, names.count) where log[position] != names[position] {
      throw LoomORMError.migrationHistoryMismatch(expected: names[position], found: log[position])
    }
    if log.count > names.count {
      throw LoomORMError.unknownMigrations(Array(log[names.count...]))
    }
    return log.count..<names.count
  }

  // MARK: The run

  /// `migrate(_:)`, reporting what the run did also when it failed.
  @DatabaseActor
  func migrateReportingOutcome(_ db: Database) async -> MigrationOutcome {
    await performRun(on: db) { run in
      while try await migrateOnce(run) == .restart {}
      #if DEBUG
      if validateInDebug {
        for warning in try await validateSchema(run.db) {
          LoomLog.warning("schema validation: \(warning.line)")
        }
      }
      #endif
    }
  }

  /// Runs `body` with the settings of a run (§6.11): reads them, sets what the run needs, and
  /// restores what the run changed when it ends, whether it succeeded, failed or was cancelled.
  @DatabaseActor
  func performRun(
    on db: Database,
    _ body: @DatabaseActor (MigrationRun) async throws -> Void
  ) async -> MigrationOutcome {
    var outcome = MigrationOutcome()
    let run: MigrationRun
    do {
      if db.isInTransaction {
        throw LoomORMError.unsupported("migrate must not run inside a transaction")
      }
      if try db.isReadOnly {
        throw LoomORMError.unsupported("migrate on a read-only database")
      }
      Self.checkNames(migrations)
      run = try await MigrationRun(db, hooks: hooks)
    } catch {
      outcome.error = error
      return outcome
    }

    var failure: (any Error)?
    do {
      try await run.applySettings()
      try await body(run)
      try await hooks.beforeRestore?(db)
    } catch {
      failure = error
    }
    outcome.createdOrMigrated = run.createdOrMigrated

    // DDL changed and the run's own statements are one-off (rule 18).
    if run.committedStep {
      db.clearStatementCache()
    }
    if run.changedSettings {
      // LoomCore's statement path starts with `Task.checkCancellation()`. An unstructured
      // task does not inherit the cancellation of this one (rule 42).
      let restoreFailure = await Task { await run.restoreSettings() }.value
      if let restoreFailure {
        if failure == nil {
          failure = restoreFailure
        } else {
          LoomLog.warning(
            "connection settings could not be restored after migrate: \(LoomLog.text(of: restoreFailure))"
          )
        }
      }
    }
    outcome.error = failure
    return outcome
  }

  /// One pass from classification to the view step.
  @DatabaseActor
  private func migrateOnce(_ run: MigrationRun) async throws -> StepFlow {
    let db = run.db
    let classification = try await Self.classify(db)
    try await hooks.afterClassification?(db)
    switch classification.state {
    case .unmanaged:
      throw LoomORMError.unmanagedDatabase
    case .fresh:
      // An `.unsupported` of the rendering propagates unchanged; nothing has been started.
      let statements = try schema.createStatements()
      if try await installFresh(statements, run: run) == .restart {
        return .restart
      }
    case .managed(let log):
      let pending = try pendingMigrations(after: log)
      // A view definition that cannot be rendered fails before any step starts.
      _ = try schema.createViewStatements()
      if try await apply(pending, run: run, comparingWithSchema: true) == .restart {
        return .restart
      }
    }
    return try await replaceViews(run)
  }

  /// One exclusive transaction. Its error leaves as `.migrationFailed`, except cancellation
  /// (§6.14 rule 48).
  @DatabaseActor
  private func step<T: Sendable>(
    _ name: String,
    on db: Database,
    _ body: @DatabaseActor (Database) async throws -> T
  ) async throws -> T {
    do {
      return try await db.transaction(kind: .exclusive, body)
    } catch is CancellationError {
      throw CancellationError()
    } catch {
      // A wait that cancellation does not end reports `.busy` late; it is the cancellation
      // taking effect, not a migration that failed.
      if Task.isCancelled {
        throw CancellationError()
      }
      throw LoomORMError.migrationFailed(name: name, underlying: error)
    }
  }

  // MARK: Fresh install (rule 15)

  @DatabaseActor
  private func installFresh(_ statements: [String], run: MigrationRun) async throws -> StepFlow {
    let flow = try await step(Self.baselineName, on: run.db) { db -> StepFlow in
      guard try await Self.classify(db).state == .fresh else { return .restart }
      try await db.exec(raw: Self.createLogSQL)
      for statement in statements {
        try await db.exec(raw: statement)
      }
      if let seed {
        try await seed(db)
        if foreignKeyCheck {
          try await Self.checkForeignKeys(db)
        }
      }
      let now = Date().timeIntervalSince1970
      try await db.exec(raw: Self.insertBaselineSQL, binding: now)
      for (position, migration) in migrations.enumerated() {
        try await db.exec(raw: Self.insertLogSQL, binding: migration.name, position, now)
      }
      try await db.setUserVersion(Int32(migrations.count))
      return .done
    }
    if flow == .done {
      run.committedStep = true
      run.createdOrMigrated = true
    }
    return flow
  }

  // MARK: Pending migrations (rule 17)

  /// Applies `migrations[range]`, each in its own exclusive transaction. `comparingWithSchema`
  /// is the DEBUG comparison inside the last pending migration (rule 21), which
  /// `MigrationTesting` leaves out.
  @DatabaseActor
  func apply(_ range: Range<Int>, run: MigrationRun, comparingWithSchema: Bool) async throws -> StepFlow {
    guard !range.isEmpty else { return .done }
    try await run.disableForeignKeys()
    let names = migrations.map(\.name)
    for position in range {
      let migration = migrations[position]
      let flow = try await step(migration.name, on: run.db) { db -> StepFlow in
        // What the plan was made on must still hold under the lock.
        guard let log = try await Self.readLog(db),
          log.filter({ $0 != Self.baselineName }) == Array(names[..<position])
        else { return .restart }

        let state = MigrationStepState()
        try await Self.setViewsAside(db, state: state)
        try await migration.body(MigrationContext(database: db, state: state, run: run))
        try await Self.putViewsBack(db, state: state)
        if foreignKeyCheck {
          try await Self.checkForeignKeys(db)
        }
        #if DEBUG
        if comparingWithSchema, validateInDebug, position == migrations.count - 1 {
          let differences = try await SchemaComparison.differences(
            between: schema,
            and: db,
            includingViews: false
          ).filter { !$0.isWarning }
          if !differences.isEmpty {
            let committed = run.committedMigrations
            throw LoomORMError.schemaMismatch(
              committed.isEmpty ? differences : [.committedMigrations(committed)] + differences
            )
          }
        }
        #endif
        try await db.exec(
          raw: Self.insertLogSQL,
          binding: migration.name,
          position,
          Date().timeIntervalSince1970
        )
        try await db.setUserVersion(Int32(position + 1))
        return .done
      }
      if flow == .restart {
        return .restart
      }
      run.committedStep = true
      run.createdOrMigrated = true
      run.committedMigrations.append(migration.name)
    }
    return .done
  }

  /// The foreign-key check of rule 17, step 5.
  @DatabaseActor
  static func checkForeignKeys(_ db: Database) async throws {
    let rows = try await db.foreignKeyCheck()
    guard !rows.isEmpty else { return }
    let triples = rows.prefix(10).map { row in
      "(\(row.table), \(row.rowID.map { String($0) } ?? "-"), \(row.parent))"
    }.joined(separator: ", ")
    throw LoomORMError.foreignKeyViolation(
      message: "foreign key check failed: \(rows.count) row\(rows.count == 1 ? "" : "s"); \(triples)"
        + (rows.count > 10 ? ", …" : "")
    )
  }

  // MARK: Views (§6.12, rule 19)

  struct StoredViews {
    var views: [(name: String, sql: String)] = []
    var triggers: [(name: String, view: String, sql: String)] = []

    func view(named name: String) -> (name: String, sql: String)? {
      views.first { SQLName.equal($0.name, name) }
    }

    func triggers(ofViewNamed name: String) -> [(name: String, sql: String)] {
      triggers.filter { SQLName.equal($0.view, name) }.map { ($0.name, $0.sql) }
    }
  }

  /// Every view of `main` and every trigger attached to a view, in `sqlite_schema` order.
  @DatabaseActor
  static func readViews(_ db: Database) async throws -> StoredViews {
    let rows = try await db.cached {
      try await db.query(raw: viewsAndTriggersSQL) { stmt, index, _ in
        (
          type: try String.column(of: stmt, at: &index),
          name: try String.column(of: stmt, at: &index),
          table: try String.column(of: stmt, at: &index),
          sql: try String?.column(of: stmt, at: &index)
        )
      }
    }
    var stored = StoredViews()
    for row in rows {
      guard let sql = row.sql else { continue }
      if row.type == "view" {
        stored.views.append((row.name, sql))
      } else {
        stored.triggers.append((row.name, row.table, sql))
      }
    }
    return stored
  }

  @DatabaseActor
  static func objectExists(named name: String, on db: Database) async throws -> Bool {
    let count = try await db.query(
      raw: #"SELECT count(*) FROM "sqlite_schema" WHERE "name" = ? COLLATE NOCASE"#,
      binding: name
    ) { stmt, index, _ in try Int.column(of: stmt, at: &index) }
    return count.first ?? 0 > 0
  }

  /// Removes all views for the time a body runs (rule 43). Their triggers go with them.
  @DatabaseActor
  static func setViewsAside(_ db: Database, state: MigrationStepState) async throws {
    let stored = try await readViews(db)
    for view in stored.views {
      state.views.append(
        MigrationStepState.SetAsideView(
          name: view.name,
          sql: view.sql,
          triggers: stored.triggers(ofViewNamed: view.name)
        )
      )
      try await db.exec(raw: "DROP VIEW \(quotedSQLIdentifier(view.name))")
    }
  }

  /// Re-creates each view that was set aside, with its triggers, unless the body dropped it
  /// or an object of that name exists now (rule 44).
  @DatabaseActor
  static func putViewsBack(_ db: Database, state: MigrationStepState) async throws {
    for view in state.views where !view.dropped {
      if try await objectExists(named: view.name, on: db) { continue }
      try await db.exec(raw: view.sql)
      for trigger in view.triggers where try await !objectExists(named: trigger.name, on: db) {
        try await db.exec(raw: trigger.sql)
      }
    }
  }

  /// The view step: every view of `Schema` gets its current definition; a view whose stored
  /// text equals the rendered one is left untouched (rule 19).
  @DatabaseActor
  func replaceViews(_ run: MigrationRun) async throws -> StepFlow {
    let db = run.db
    let targets = try schema.createViewStatements()
    let stored = try await Self.readViews(db)
    guard targets.contains(where: { stored.view(named: $0.name)?.sql != $0.sql }) else { return .done }
    try await hooks.beforeViewStepTransaction?(db)

    let expectedLog = [Self.baselineName] + migrations.map(\.name)
    let (flow, wrote) = try await step(Self.viewsName, on: db) { db -> (StepFlow, Bool) in
      // A newer build may have migrated the file meanwhile; its views must not be replaced.
      guard try await Self.readLog(db) == expectedLog else { return (.restart, false) }
      // The step works from what it reads under its lock.
      let stored = try await Self.readViews(db)
      var wrote = false
      for target in targets {
        let existing = stored.view(named: target.name)
        if existing?.sql == target.sql { continue }
        let triggers = existing.map { stored.triggers(ofViewNamed: $0.name) } ?? []
        try await db.exec(raw: "DROP VIEW IF EXISTS \(quotedSQLIdentifier(target.name))")
        try await db.exec(raw: target.sql)
        for trigger in triggers {
          try await db.exec(raw: trigger.sql)
        }
        wrote = true
      }
      return (.done, wrote)
    }
    if wrote {
      run.committedStep = true
    }
    return flow
  }
}
