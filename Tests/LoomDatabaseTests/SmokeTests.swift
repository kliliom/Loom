import Foundation
@_spi(Testing) import LoomCore
import LoomTesting
import Testing

@testable import Loom

@DatabaseActor
@Suite struct SmokeTests {
  @Test func freshInstallThenReplay() async throws {
    let url = Support.temporaryURL()
    defer { Support.removeDirectory(of: url) }
    let db1 = try await Database.open(url: url, configuration: Support.configuration(Support.release1Migrator()))
    #expect(try await Support.log(db1) == ["_loom_baseline"])
    #expect(try await db1.getUserVersion() == 0)
    try await db1.exec(raw: #"INSERT INTO "user" ("name") VALUES ('ada')"#)
    db1.close()

    let db3 = try await Database.open(url: url, configuration: Support.configuration(Support.runningMigrator()))
    #expect(try await Support.log(db3) == ["_loom_baseline", "001-create-attributes", "002-lowercase-attribute-keys"])
    #expect(try await db3.getUserVersion() == 2)
    #expect(try await Support.names(ofType: "view", on: db3) == ["v_custom_data"])
    #expect(try await db3.getForeignKeys())
    #expect(try await Support.runningMigrator().validateSchema(db3).isEmpty)
    #expect(try await Support.runningMigrator().hasCompletedMigrations(db3))
    let version = try await Support.schemaVersion(db3)
    try await Support.runningMigrator().migrate(db3)
    #expect(try await Support.schemaVersion(db3) == version)
    db3.close()
  }

  @Test func workedExampleMatchesFresh() async throws {
    try await MigrationTesting.assertMigratedSchemaMatchesFresh(
      Support.runningMigrator(),
      initialSchema: try Support.release1DDL()
    )
  }

  @Test func everyFeatureValidatesAfterAFreshInstall() async throws {
    let schema = Schema(
      tables: [User.self, File.self, Tag.self, Coverage.self, Loose.self, Defaults.self, AuditEntry.self],
      views: []
    )
    let db = try await Database.openInMemory(configuration: DatabaseConfiguration())
    let migrator = Migrator(migrations: [], schema: schema)
    try await migrator.migrate(db)
    let warnings = try await migrator.validateSchema(db)
    #expect(warnings.isEmpty)
  }

  @Test func brokenViewIsReportedAsInvalid() async throws {
    let db = try await Support.memory(Support.runningMigrator())
    try await db.exec(raw: #"DROP VIEW "v_custom_data""#)
    try await db.exec(raw: #"CREATE VIEW "v_custom_data" AS SELECT "nope" AS "other_name" FROM "attributes""#)
    let error = await Support.error { _ = try await Support.runningMigrator().validateSchema(db) }
    let differences = try #require((error as? LoomORMError)?.schemaDifferences)
    guard case .invalidView(let view, let message) = try #require(differences.first) else {
      Issue.record("unexpected \(differences)")
      return
    }
    #expect(view == "v_custom_data")
    #expect(message.contains("no such column"))
  }
}
