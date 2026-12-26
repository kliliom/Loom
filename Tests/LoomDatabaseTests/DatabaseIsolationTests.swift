import Foundation
import LoomCore
import Testing

@testable import Loom

// The Phase 2 part of `IsolationTests` (`10-database-and-configuration.md` §11; Requirements 7 and 19). The cases
// are compile-time: this file builds in Swift 6 language mode, and the functions below are nonisolated, so every
// call into the database crosses to `DatabaseActor` and every value used after a call has crossed back.

/// What `mdUseTheDatabaseFromNoActor` brings back from `DatabaseActor`.
private struct MDIsolationResult: Sendable {
  var rowsRead: Int
  var rowsWritten: Int
  var warnings: [SchemaDifference]
  var hasConfiguration: Bool
}

private func mdRequireSendable<T: Sendable>(_ value: T) -> T { value }

/// A nonisolated `async` function awaits `open`, `write {}`, `read {}`, `migrate` and `validateSchema`, and uses
/// their results after each call (`10` §6.7 rules 1, 2 and 8).
nonisolated private func mdUseTheDatabaseFromNoActor(
  url: URL,
  configuration: DatabaseConfiguration
) async throws -> MDIsolationResult {
  // `Database` itself is `Sendable`: it leaves `open` and goes back into every call.
  let db = mdRequireSendable(try await Database.open(url: url, configuration: configuration))

  let written = try await db.write { db in
    try await db.exec(raw: #"INSERT INTO "user" ("name") VALUES ('ada')"#)
    try await db.exec(raw: #"INSERT INTO "user" ("name") VALUES ('grace')"#)
    return 2
  }
  let names = try await db.read { db in
    try await db.query(raw: #"SELECT "name" FROM "user" ORDER BY "id""#) { stmt, index, _ in
      try String.column(of: stmt, at: &index)
    }
  }

  // A migrator is a value: it is built here, on no actor, and its methods run on `DatabaseActor`.
  let migrator = Migrator(migrations: [], schema: Schema(tables: [User.self, File.self, UserFile.self]))
  try await migrator.migrate(db)
  let warnings = mdRequireSendable(try await migrator.validateSchema(db))

  let hasConfiguration = await db.configuration != nil
  await db.close()
  return MDIsolationResult(
    rowsRead: mdRequireSendable(names).count,
    rowsWritten: mdRequireSendable(written),
    warnings: warnings,
    hasConfiguration: hasConfiguration
  )
}

/// A configuration, migrator included, built on the main actor (`10` §6.7 rule 8: the describing types are
/// nonisolated and `Sendable`).
@MainActor
private func mdConfigurationBuiltOnTheMainActor() -> DatabaseConfiguration {
  var configuration = DatabaseConfiguration()
  configuration.busyTimeout = .milliseconds(250)
  configuration.migrator = Migrator(migrations: [], schema: Schema(tables: [User.self, File.self, UserFile.self]))
  return configuration
}

@Suite struct DatabaseIsolationTests {
  @Test func aNonisolatedAsyncFunctionUsesTheDatabase() async throws {
    let url = Support.temporaryURL()
    defer { Support.removeDirectory(of: url) }
    let result = try await mdUseTheDatabaseFromNoActor(
      url: url,
      configuration: await mdConfigurationBuiltOnTheMainActor()
    )
    #expect(result.rowsWritten == 2)
    #expect(result.rowsRead == 2)
    #expect(result.warnings.isEmpty)
    #expect(result.hasConfiguration)
  }

  /// The configuration is made on the main actor and handed to `open` from there.
  @MainActor
  @Test func aConfigurationBuiltOnTheMainActorIsPassedToOpen() async throws {
    let configuration = mdConfigurationBuiltOnTheMainActor()
    let url = Support.temporaryURL()
    defer { Support.removeDirectory(of: url) }
    let db = try await Database.open(url: url, configuration: configuration)
    let memory = try await Database.openInMemory(configuration: configuration)
    #expect(try await db.getBusyTimeout() == 250)
    #expect(try await memory.getBusyTimeout() == 250)
    #expect(await db.configuration?.busyTimeout == configuration.busyTimeout)
    let count = try await db.read { db in
      try await db.query(raw: #"SELECT count(*) FROM "user_file""#) { stmt, index, _ in
        try Int.column(of: stmt, at: &index)
      }
    }
    #expect(count == [0])
    await db.close()
    await memory.close()
  }
}
