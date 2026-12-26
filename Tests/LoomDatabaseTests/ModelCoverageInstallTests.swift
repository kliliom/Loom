import Foundation
import LoomCore
import Testing

@testable import Loom

/// The Phase 2 clause of `ModelCoverageTests` (`01-models-and-macros.md` §11, requirement 15): a fresh install of
/// the fixtures that use every declarable feature, followed by `validateSchema`, reports no difference
/// (`09-schema-and-migrations.md` §6.4).
@DatabaseActor
@Suite struct ModelCoverageInstallTests {
  /// `Coverage` (every column option, `#Index`, `#Unique` with `name:`, `checks:`, `formerly:`) with the tables its
  /// foreign keys name, `Loose` (`strict: false`, `withoutRowID: true`), `Defaults` (every form of `default:`),
  /// `Tag`, `AuditEntry`, and the key forms: composite, text, plain integer, no key, a key that is a foreign key,
  /// `autoincrement`, `WITHOUT ROWID`, and a view with a key.
  static let everyFeature = Schema(
    tables: [
      User.self, File.self, UserFile.self, Attributes.self,
      Coverage.self, Loose.self, Defaults.self, Tag.self, AuditEntry.self,
      Group.self, Membership.self, Setting.self, Counter.self, LogLine.self, UserProfile.self, Favorite.self,
      Stamp.self, Coupon.self, Ticket.self, Serial.self, Ledger.self, Slot.self,
    ],
    views: [CustomerEvent.self, FileUsage.self]
  )

  /// `Coverage.legacyID` references `legacy_user`, a table no model declares. SQLite does not look for the parent
  /// table when it runs `CREATE TABLE`, and `validateSchema` compares the foreign key as the child declares it
  /// (`PRAGMA foreign_key_list`), so the install validates without that table. The parent is needed only by
  /// statements that write to `coverage_item` (see the next case).
  @Test func freshInstallValidatesWithoutADifference() async throws {
    let migrator = Migrator(migrations: [], schema: Self.everyFeature)
    for location in ["memory", "file"] {
      let url = Support.temporaryURL()
      defer { Support.removeDirectory(of: url) }
      let (db, warnings) = try await Support.recordingWarnings {
        // `open` validates in DEBUG; a difference that is not a warning would throw here.
        location == "memory"
          ? try await Support.memory(migrator)
          : try await Database.open(url: url, configuration: Support.configuration(migrator))
      }
      defer { db.close() }
      // Not even a warning: neither logged by `open` nor returned by the call.
      #expect(warnings.isEmpty)
      #expect(try await migrator.validateSchema(db).isEmpty)
      #expect(try await Support.log(db) == ["_loom_baseline"])
      #expect(try await Support.names(ofType: "view", on: db) == ["v_custom_data", "v_file_usage"])
      #expect(try await Support.names(ofType: "table", on: db).contains("legacy_user") == false)
      // The declared foreign key is in the stored table, parent or no parent.
      let parents = try await db.foreignKeyList("coverage_item").map(\.table).sorted()
      #expect(parents == ["file", "legacy_user", "user"])
    }
  }

  /// Why an application still has to provide the parent: with `foreign_keys` on, SQLite refuses every statement
  /// that writes to the child while the parent table is missing. Creating it in `Migrator.seed` makes the writes
  /// work, and validation then reports it as a table no model declares: a warning, not a failure (`09` §6.4).
  @Test func theUndeclaredParentTableIsNeededForWritesAndValidatesAsAWarning() async throws {
    let insert = """
      INSERT INTO "coverage_item" ("code", "headline", "file_id", "rank", "score") \
      VALUES ('c', 't', x'00112233445566778899AABBCCDDEEFF', 1, 1.0)
      """
    let insertFile = #"INSERT INTO "file" ("id", "path") VALUES (x'00112233445566778899AABBCCDDEEFF', 'p')"#

    let bare = Migrator(migrations: [], schema: Self.everyFeature)
    let without = try await Support.memory(bare)
    defer { without.close() }
    try await without.exec(raw: insertFile)
    let error = await Support.error { try await without.exec(raw: insert) }
    #expect((error as? LoomError)?.message.contains("no such table: main.legacy_user") == true)

    var seeded = Migrator(migrations: [], schema: Self.everyFeature)
    seeded.seed = { db in
      try await db.exec(raw: #"CREATE TABLE "legacy_user" ("pk" INTEGER PRIMARY KEY) STRICT"#)
    }
    let (with, warnings) = try await Support.recordingWarnings { try await Support.memory(seeded) }
    defer { with.close() }
    try await with.exec(raw: insertFile)
    try await with.exec(raw: insert)
    #expect(try await Support.count("coverage_item", on: with) == 1)
    let differences = try await seeded.validateSchema(with)
    #expect(differences.count == 1)
    guard case .extraTable("legacy_user")? = differences.first else {
      Issue.record("unexpected \(differences)")
      return
    }
    #if DEBUG
    #expect(warnings.count == 1)
    #expect(warnings.first?.contains("legacy_user") == true)
    #endif
  }
}
