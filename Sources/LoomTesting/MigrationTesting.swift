import Foundation
import Loom
import Testing

/// Helpers for test targets that keep migrations and models in step: build a database as an
/// earlier release left it, apply single migrations to it, and compare what the migrations
/// produce with what a fresh install creates. All of them are isolated to `DatabaseActor`.
public enum MigrationTesting {
  /// A fresh in-memory database in the state a device is in after migrations `0..<count`:
  /// `initialSchema` executed as a script, the log with its baseline row, then each of those
  /// migrations applied by the migrator's own step. Never the fresh-install
  /// fast path, no view step, no validation, no `seed`. Insert the rows migration `count`
  /// should transform, then call ``applyNext(_:of:to:)``.
  ///
  /// Precondition: `count` does not exceed `migrator.migrations.count`. Throws what the script
  /// or a migration step throws; the database is closed first.
  @DatabaseActor
  public static func database(
    migrator: Migrator,
    initialSchema: String,
    applying count: Int
  ) async throws -> Database {
    precondition(count <= migrator.migrations.count, "count must not exceed migrations.count")
    let db = try await replayStart(migrator: migrator, schema: initialSchema, recorded: 0)
    do {
      try await migrator._applyPending(count, replacingViews: false, to: db)
    } catch {
      db.close()
      throw error
    }
    return db
  }

  /// Applies the next `count` migrations that `db`'s log does not hold, with the migrator's own
  /// step and nothing else: no view step, no validation. A failing migration throws
  /// `LoomORMError.migrationFailed(name:underlying:)` and is rolled back.
  @DatabaseActor
  public static func applyNext(_ count: Int = 1, of migrator: Migrator, to db: Database) async throws {
    try await migrator._applyPending(count, replacingViews: false, to: db)
  }

  /// Builds one database by replay (`initialSchema`, every migration, the view step) and one
  /// by a fresh install of `migrator.schema`, and compares the two strictly.
  /// Fails the test with the list of `SchemaDifference`s; extra tables, columns, indexes, views,
  /// triggers and virtual tables are failures too. `seed` runs on the fresh database, so what it
  /// creates must also come out of the replay.
  ///
  /// `laterSchemas` adds starting points: the DDL snapshot of a later release, keyed by the
  /// number of migrations that release declared. Each is replayed from as well, which covers
  /// databases that release created by its own fresh-install path.
  @DatabaseActor
  public static func assertMigratedSchemaMatchesFresh(
    _ migrator: Migrator,
    initialSchema: String,
    laterSchemas: [Int: String] = [:],
    sourceLocation: SourceLocation = #_sourceLocation
  ) async throws {
    for (start, differences) in try await migratedSchemaDifferences(
      migrator,
      initialSchema: initialSchema,
      laterSchemas: laterSchemas
    ) where !differences.isEmpty {
      let lines = differences.map { "  \(String(describing: $0))" }.joined(separator: "\n")
      Issue.record(
        """
        The schema replayed from \(start == 0 ? "initialSchema" : "laterSchemas[\(start)]") differs from \
        a fresh install (\(differences.count) difference(s), the fresh install is "expected"):
        \(lines)
        """,
        sourceLocation: sourceLocation
      )
    }
  }

  /// What ``assertMigratedSchemaMatchesFresh(_:initialSchema:laterSchemas:sourceLocation:)``
  /// compares: for each starting point, in ascending order of its number of recorded
  /// migrations, the differences of its replay from the fresh install.
  @DatabaseActor
  package static func migratedSchemaDifferences(
    _ migrator: Migrator,
    initialSchema: String,
    laterSchemas: [Int: String] = [:]
  ) async throws -> [(start: Int, differences: [SchemaDifference])] {
    let fresh = try await Database.openInMemory(configuration: DatabaseConfiguration())
    defer { fresh.close() }
    try await migrator.migrate(fresh)

    var starts = [(0, initialSchema)]
    starts += laterSchemas.sorted { $0.key < $1.key }.map { ($0.key, $0.value) }
    var result: [(start: Int, differences: [SchemaDifference])] = []
    for (recorded, schema) in starts {
      let replayed = try await replayStart(migrator: migrator, schema: schema, recorded: recorded)
      defer { replayed.close() }
      try await migrator._applyPending(nil, replacingViews: true, to: replayed)
      result.append(
        (recorded, try await Migrator._strictSchemaDifferences(expected: fresh, actual: replayed))
      )
    }
    return result
  }

  /// Compares `migrator.schema.renderDDL()` with the text in `snapshotURL`. Fails when they
  /// differ, printing a diff; with `LOOM_UPDATE_SNAPSHOTS=1` rewrites the file instead.
  @DatabaseActor
  public static func assertNoPendingModelChanges(
    _ migrator: Migrator,
    snapshot snapshotURL: URL,
    sourceLocation: SourceLocation = #_sourceLocation
  ) async throws {
    let current = try migrator.schema.renderDDL()
    if ProcessInfo.processInfo.environment["LOOM_UPDATE_SNAPSHOTS"] == "1" {
      try Data(current.utf8).write(to: snapshotURL, options: .atomic)
      return
    }
    guard let data = try? Data(contentsOf: snapshotURL) else {
      Issue.record(
        """
        No schema snapshot at \(snapshotURL.path(percentEncoded: false)). Run the test with \
        LOOM_UPDATE_SNAPSHOTS=1 to write it. The current DDL:
        \(current)
        """,
        sourceLocation: sourceLocation
      )
      return
    }
    let snapshot = String(decoding: data, as: UTF8.self)
    guard snapshot != current else { return }
    Issue.record(
      """
      The models changed without a migration: the rendered DDL differs from the snapshot \
      (- snapshot, + models). Write the migration, then update the snapshot with LOOM_UPDATE_SNAPSHOTS=1.
      \(diff(from: snapshot, to: current))
      """,
      sourceLocation: sourceLocation
    )
  }

  /// A connection with the settings `open` applies, holding `schema` and a log with the first
  /// `recorded` migrations.
  @DatabaseActor
  private static func replayStart(migrator: Migrator, schema: String, recorded: Int) async throws -> Database {
    let db = try await Database.openInMemory(configuration: DatabaseConfiguration())
    do {
      try await db.execScript(schema)
      try await migrator._recordApplied(recorded, on: db)
    } catch {
      db.close()
      throw error
    }
    return db
  }

  /// A line diff: removed lines with `-`, inserted lines with `+`.
  private static func diff(from old: String, to new: String) -> String {
    let oldLines = old.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
    let newLines = new.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
    var removed = Set<Int>()
    var inserted: [Int: String] = [:]
    for change in newLines.difference(from: oldLines) {
      switch change {
      case .remove(let offset, _, _): removed.insert(offset)
      case .insert(let offset, let element, _): inserted[offset] = element
      }
    }
    var lines: [String] = []
    var newIndex = 0
    for (offset, line) in oldLines.enumerated() {
      while let insertion = inserted[newIndex] {
        lines.append("+ \(insertion)")
        newIndex += 1
      }
      if removed.contains(offset) {
        lines.append("- \(line)")
      } else {
        newIndex += 1
      }
    }
    while let insertion = inserted[newIndex] {
      lines.append("+ \(insertion)")
      newIndex += 1
    }
    return lines.joined(separator: "\n")
  }
}
