import Foundation
@_spi(Testing) import LoomCore
import Testing

@testable import Loom

// `Migrator.eraseDatabaseOnSchemaChange` (`10-database-and-configuration.md` §6.1 step 5, Requirement 14; §11
// `EraseOnSchemaChangeTests`). The DEBUG cases are compiled in DEBUG builds only; the release case is the suite
// `EraseOnSchemaChangeReleaseTests`, which `.bin/release-tests` builds and runs with `-c release`.

// MARK: - Models

/// The table `md_item` as a first build declares it.
@Table("md_item")
struct MDItemV1 {
  typealias RawID = Int
  var id: ID
  var name: String
}

/// The same table after a developer added a column to the model and wrote no migration.
@Table("md_item")
struct MDItemV2 {
  typealias RawID = Int
  var id: ID
  var name: String
  var note: String?
}

@View("md_item_names")
struct MDItemNamesV1 {
  var name: String
  static let definition: ViewDefinition = .sql(#"SELECT "name" FROM "md_item""#)
}

/// The view after the same developer added the new column to it as well.
@View("md_item_names")
struct MDItemNamesV2 {
  var name: String
  var note: String?
  static let definition: ViewDefinition = .sql(#"SELECT "name", "note" FROM "md_item""#)
}

/// A view that can never validate: its definition names its column `label`, its model `name`.
@View("md_item_labels")
struct MDItemLabels {
  var name: String
  static let definition: ViewDefinition = .sql(#"SELECT "name" AS "label" FROM "md_item""#)
}

// MARK: - Fixtures

@DatabaseActor
enum MDErase {
  static let first = Migration("001-first") { m in
    try await m.execute(#"UPDATE "md_item" SET "name" = "name""#)
  }
  static let second = Migration("002-second") { m in
    try await m.execute(#"UPDATE "md_item" SET "name" = "name""#)
  }

  static func migrator(
    _ migrations: [Migration] = [],
    tables: [any TableRecord.Type] = [MDItemV1.self],
    views: [any ViewRecord.Type] = [],
    erasing: Bool = true
  ) -> Migrator {
    var migrator = Migrator(migrations: migrations, schema: Schema(tables: tables, views: views))
    migrator.eraseDatabaseOnSchemaChange = erasing
    return migrator
  }

  /// Creates the database of an earlier launch with `migrator` and two rows, and closes it.
  static func create(_ url: URL, _ migrator: Migrator) async throws {
    let db = try await Database.open(url: url, configuration: Support.configuration(migrator))
    try await db.exec(raw: #"INSERT INTO "md_item" ("name") VALUES ('kept'), ('too')"#)
    db.close()
  }

  static func names(_ db: Database) async throws -> [String] {
    try await Support.strings(#"SELECT "name" FROM "md_item" ORDER BY "id""#, on: db)
  }

  static func columns(_ db: Database) async throws -> [String] {
    try await db.tableInfo("md_item").map(\.name)
  }

  /// The file's identity: a file that was deleted and created again has another number.
  nonisolated static func fileNumber(_ url: URL, _ suffix: String = "") throws -> UInt64 {
    let attributes = try FileManager.default.attributesOfItem(atPath: url.path(percentEncoded: false) + suffix)
    return try #require(attributes[.systemFileNumber] as? UInt64)
  }

  /// What a database holds, read through a LoomCore connection so that no migrator touches it.
  static func contents(_ url: URL) async throws -> (names: [String], log: [String], columns: [String]) {
    let db = try Database.open(url: url)
    defer { db.close() }
    return (try await names(db), try await Support.log(db), try await columns(db))
  }

  nonisolated static func erasures(_ warnings: [String]) -> [String] {
    warnings.filter { $0.hasPrefix("database erased by eraseDatabaseOnSchemaChange") }
  }
}

// MARK: - DEBUG

#if DEBUG
@DatabaseActor
@Suite struct EraseOnSchemaChangeTests {
  // MARK: Erased

  /// A column added to the model without a migration: the tables differ from the models and this `open` neither
  /// created the schema nor migrated.
  @Test func aSchemaMismatchErasesTheDatabase() async throws {
    let url = Support.temporaryURL()
    defer { Support.removeDirectory(of: url) }
    try await MDErase.create(url, MDErase.migrator())
    let numbers = try ["", "-wal", "-shm"].map { try MDErase.fileNumber(url, $0) }
    // A journal a rollback-journal connection might have left: it goes with the file.
    try Data().write(to: MD.sibling(url, "-journal"))
    let changed = MDErase.migrator(tables: [MDItemV2.self])

    let (db, warnings) = try await Support.recordingWarnings {
      try await Database.open(url: url, configuration: Support.configuration(changed))
    }
    defer { db.close() }
    // The file and its siblings are other files now.
    #expect(try MDErase.fileNumber(url) != numbers[0])
    #expect(try MDErase.fileNumber(url, "-wal") != numbers[1])
    #expect(try MDErase.fileNumber(url, "-shm") != numbers[2])
    #expect(!MD.exists(url, "-journal"))
    // A fresh install of the present models, with no rows.
    #expect(try await MDErase.columns(db) == ["id", "name", "note"])
    #expect(try await MDErase.names(db).isEmpty)
    #expect(try await Support.log(db) == ["_loom_baseline"])
    #expect(try await changed.validateSchema(db).isEmpty)
    #expect(db.configuration?.migrator?.eraseDatabaseOnSchemaChange == true)
    // One warning, and it names the reason.
    #expect(warnings.count == 1)
    #expect(MDErase.erasures(warnings).count == 1)
    #expect(warnings.first?.contains("the tables differ from the declared models") == true)
  }

  /// The last migration removed from the list.
  @Test func unknownMigrationsEraseTheDatabase() async throws {
    let url = Support.temporaryURL()
    defer { Support.removeDirectory(of: url) }
    try await MDErase.create(url, MDErase.migrator([MDErase.first, MDErase.second]))
    let number = try MDErase.fileNumber(url)
    let shorter = MDErase.migrator([MDErase.first])

    let (db, warnings) = try await Support.recordingWarnings {
      try await Database.open(url: url, configuration: Support.configuration(shorter))
    }
    defer { db.close() }
    #expect(try MDErase.fileNumber(url) != number)
    #expect(try await MDErase.names(db).isEmpty)
    #expect(try await Support.log(db) == ["_loom_baseline", "001-first"])
    #expect(try await db.getUserVersion() == 1)
    #expect(warnings.count == 1)
    #expect(MDErase.erasures(warnings).count == 1)
  }

  /// A migration renamed.
  @Test func aMigrationHistoryMismatchErasesTheDatabase() async throws {
    let url = Support.temporaryURL()
    defer { Support.removeDirectory(of: url) }
    try await MDErase.create(url, MDErase.migrator([MDErase.first, MDErase.second]))
    let number = try MDErase.fileNumber(url)
    let renamed = MDErase.migrator([MDErase.first, Migration("002-renamed", MDErase.second.body)])

    let (db, warnings) = try await Support.recordingWarnings {
      try await Database.open(url: url, configuration: Support.configuration(renamed))
    }
    defer { db.close() }
    #expect(try MDErase.fileNumber(url) != number)
    #expect(try await MDErase.names(db).isEmpty)
    #expect(try await Support.log(db) == ["_loom_baseline", "001-first", "002-renamed"])
    #expect(warnings.count == 1)
    #expect(MDErase.erasures(warnings).count == 1)
  }

  /// A column added to a model and to a view, without a migration: the view difference is caused by the table
  /// difference, and a new file validates.
  @Test func aTableDifferenceWithAViewDifferenceItCausesErasesTheDatabase() async throws {
    let url = Support.temporaryURL()
    defer { Support.removeDirectory(of: url) }
    try await MDErase.create(url, MDErase.migrator(views: [MDItemNamesV1.self]))
    let number = try MDErase.fileNumber(url)
    let changed = MDErase.migrator(tables: [MDItemV2.self], views: [MDItemNamesV2.self])

    // Without the flag: a table difference and the view difference it causes.
    var keeping = changed
    keeping.eraseDatabaseOnSchemaChange = false
    let error = await MD.ormError { try await MD.openAndClose(url, Support.configuration(keeping)) }
    let differences = try #require(error?.schemaDifferences)
    #expect(
      differences.contains {
        if case .missingColumn(table: "md_item", column: "note", presentAs: nil) = $0 { return true }
        return false
      }
    )
    #expect(
      differences.contains {
        switch $0 {
        case .missingView, .viewColumns, .invalidView: return true
        default: return false
        }
      }
    )
    #expect(try MDErase.fileNumber(url) == number)

    let (db, warnings) = try await Support.recordingWarnings {
      try await Database.open(url: url, configuration: Support.configuration(changed))
    }
    defer { db.close() }
    #expect(try MDErase.fileNumber(url) != number)
    #expect(try await MDErase.columns(db) == ["id", "name", "note"])
    #expect(try await MDErase.names(db).isEmpty)
    #expect(try await Support.names(ofType: "view", on: db) == ["md_item_names"])
    #expect(try await changed.validateSchema(db).isEmpty)
    #expect(MDErase.erasures(warnings).count == 1)
  }

  // MARK: Not erased

  /// A bug in a new migration must not destroy the developer's data.
  @Test func aThrowingMigrationBodyErasesNothing() async throws {
    let url = Support.temporaryURL()
    defer { Support.removeDirectory(of: url) }
    try await MDErase.create(url, MDErase.migrator([MDErase.first]))
    let number = try MDErase.fileNumber(url)
    let before = try MD.bytes(url)
    let failing = MDErase.migrator([
      MDErase.first,
      Migration("002-fails") { m in
        try await m.execute(#"DELETE FROM "md_item""#)
        throw MDFailure()
      },
    ])

    let (error, warnings) = await Support.recordingWarnings {
      await MD.ormError { try await MD.openAndClose(url, Support.configuration(failing)) }
    }
    #expect(error?.migrationFailure?.name == "002-fails")
    #expect(error?.migrationFailure?.underlying is MDFailure)
    #expect(MDErase.erasures(warnings).isEmpty)
    #expect(try MDErase.fileNumber(url) == number)
    #expect(try MD.bytes(url) == before)
    let contents = try await MDErase.contents(url)
    #expect(contents.names == ["kept", "too"])
    #expect(contents.log == ["_loom_baseline", "001-first"])
  }

  /// A new migration that omits a column the model has: `.migrationFailed` whose `underlying` is
  /// `.schemaMismatch` (`09` §6.3 rule 21). Wrapped, so never a reason to erase.
  @Test func aMigrationThatLeavesTheTablesDifferentErasesNothing() async throws {
    let url = Support.temporaryURL()
    defer { Support.removeDirectory(of: url) }
    try await MDErase.create(url, MDErase.migrator([MDErase.first]))
    let number = try MDErase.fileNumber(url)
    let before = try MD.bytes(url)
    let incomplete = MDErase.migrator([MDErase.first, MDErase.second], tables: [MDItemV2.self])

    let (error, warnings) = await Support.recordingWarnings {
      await MD.ormError { try await MD.openAndClose(url, Support.configuration(incomplete)) }
    }
    #expect(error?.migrationFailure?.name == "002-second")
    let differences = try #require((error?.migrationFailure?.underlying as? LoomORMError)?.schemaDifferences)
    #expect(
      differences.contains {
        if case .missingColumn(table: "md_item", column: "note", presentAs: nil) = $0 { return true }
        return false
      }
    )
    #expect(MDErase.erasures(warnings).isEmpty)
    #expect(try MDErase.fileNumber(url) == number)
    #expect(try MD.bytes(url) == before)
    let contents = try await MDErase.contents(url)
    #expect(contents.names == ["kept", "too"])
    #expect(contents.log == ["_loom_baseline", "001-first"])
    #expect(contents.columns == ["id", "name"])
  }

  /// Views are created from the models on every open, so a new file would fail in the same way.
  @Test func aMismatchOfViewDifferencesOnlyErasesNothing() async throws {
    let url = Support.temporaryURL()
    defer { Support.removeDirectory(of: url) }
    try await MDErase.create(url, MDErase.migrator())
    let number = try MDErase.fileNumber(url)
    let withView = MDErase.migrator(views: [MDItemLabels.self])

    let (error, warnings) = await Support.recordingWarnings {
      await MD.ormError { try await MD.openAndClose(url, Support.configuration(withView)) }
    }
    let differences = try #require(error?.schemaDifferences)
    #expect(differences.count == 1)
    guard case .viewColumns(view: "md_item_labels", let expected, let actual)? = differences.first else {
      Issue.record("unexpected \(differences)")
      return
    }
    #expect(expected == ["name"])
    #expect(actual == ["label"])
    #expect(MDErase.erasures(warnings).isEmpty)
    #expect(try MDErase.fileNumber(url) == number)
    #expect(try await MDErase.contents(url).names == ["kept", "too"])
  }

  /// A database Loom did not create is never deleted, and never written to. The fixture and the reason are those
  /// of `OpenSequenceTests.anUnmanagedDatabaseIsRefusedByteForByteUnchanged`.
  @Test func anUnmanagedDatabaseIsNeverErased() async throws {
    let url = Support.temporaryURL()
    defer { Support.removeDirectory(of: url) }
    try await MD.makeFile(at: url, journalMode: .delete)
    let before = try MD.bytes(url)

    let (error, warnings) = await Support.recordingWarnings {
      await MD.ormError { try await MD.openAndClose(url, Support.configuration(MDErase.migrator())) }
    }
    guard case .unmanagedDatabase? = error else {
      Issue.record("unexpected \(String(describing: error))")
      return
    }
    #expect(warnings.isEmpty)
    #expect(try MD.bytes(url) == before)
    for suffix in ["-wal", "-shm", "-journal"] {
      #expect(!MD.exists(url, suffix))
    }
  }

  /// Erasing happens once: the second attempt's error propagates. The first attempt finds a table difference;
  /// the second, on the new file, the view that can never validate.
  @Test func aMismatchThatPersistsAfterErasingPropagates() async throws {
    let url = Support.temporaryURL()
    defer { Support.removeDirectory(of: url) }
    try await MDErase.create(url, MDErase.migrator())
    let number = try MDErase.fileNumber(url)
    let hopeless = MDErase.migrator(tables: [MDItemV2.self], views: [MDItemLabels.self])

    let (error, warnings) = await Support.recordingWarnings {
      await MD.ormError { try await MD.openAndClose(url, Support.configuration(hopeless)) }
    }
    // The second attempt's error: it has no table difference left.
    let differences = try #require(error?.schemaDifferences)
    #expect(differences.count == 1)
    guard case .viewColumns(view: "md_item_labels", _, _)? = differences.first else {
      Issue.record("unexpected \(differences)")
      return
    }
    // Exactly one erase.
    #expect(MDErase.erasures(warnings).count == 1)
    #expect(try MDErase.fileNumber(url) != number)
    // The file is the second attempt's: the present models, no rows.
    let contents = try await MDErase.contents(url)
    #expect(contents.columns == ["id", "name", "note"])
    #expect(contents.names.isEmpty)
    #expect(contents.log == ["_loom_baseline"])

    // An `open` that created the schema itself does not erase either: the code cannot validate against its own
    // output. The file above is managed now, so use a new one.
    let fresh = Support.temporaryURL()
    defer { Support.removeDirectory(of: fresh) }
    let (freshError, freshWarnings) = await Support.recordingWarnings {
      await MD.ormError { try await MD.openAndClose(fresh, Support.configuration(hopeless)) }
    }
    #expect(freshError?.schemaDifferences?.count == 1)
    #expect(freshWarnings.isEmpty)
  }

  @Test func withTheFlagOffTheErrorPropagatesAndTheFileIsUntouched() async throws {
    let url = Support.temporaryURL()
    defer { Support.removeDirectory(of: url) }
    try await MDErase.create(url, MDErase.migrator([MDErase.first, MDErase.second]))
    let number = try MDErase.fileNumber(url)
    let before = try MD.bytes(url)

    let cases: [(Migrator, String)] = [
      (MDErase.migrator([MDErase.first, MDErase.second], tables: [MDItemV2.self], erasing: false), "schema"),
      (MDErase.migrator([MDErase.first], erasing: false), "unknown"),
      (MDErase.migrator([MDErase.first, Migration("002-renamed", MDErase.second.body)], erasing: false), "history"),
    ]
    for (migrator, expected) in cases {
      let (error, warnings) = await Support.recordingWarnings {
        await MD.ormError { try await MD.openAndClose(url, Support.configuration(migrator)) }
      }
      switch error {
      case .schemaMismatch?: #expect(expected == "schema")
      case .unknownMigrations(let names)?:
        #expect(expected == "unknown")
        #expect(names == ["002-second"])
      case .migrationHistoryMismatch(let wanted, let found)?:
        #expect(expected == "history")
        #expect(wanted == "002-renamed")
        #expect(found == "002-second")
      default: Issue.record("unexpected \(String(describing: error))")
      }
      #expect(warnings.isEmpty)
      #expect(try MDErase.fileNumber(url) == number)
      #expect(try MD.bytes(url) == before)
    }
    let contents = try await MDErase.contents(url)
    #expect(contents.names == ["kept", "too"])
    #expect(contents.log == ["_loom_baseline", "001-first", "002-second"])
  }

  @Test func aReadOnlyDatabaseIsNeverErased() async throws {
    let url = Support.temporaryURL()
    defer { Support.removeDirectory(of: url) }
    try await MDErase.create(url, MDErase.migrator())
    let number = try MDErase.fileNumber(url)
    let before = try MD.bytes(url)
    let changed = MDErase.migrator(tables: [MDItemV2.self])

    let (error, warnings) = await Support.recordingWarnings {
      await MD.ormError {
        try await MD.openAndClose(url, MD.configuration(migrator: changed, readOnly: true))
      }
    }
    #expect(error?.schemaDifferences != nil)
    #expect(warnings.isEmpty)
    #expect(try MDErase.fileNumber(url) == number)
    #expect(try MD.bytes(url) == before)
    #expect(try await MDErase.contents(url).names == ["kept", "too"])
  }
}
#endif

// MARK: - Release

/// `10` Requirement 14: release builds ignore the flag. The body is compiled without DEBUG only; run it with
/// `.bin/release-tests`.
@DatabaseActor
@Suite struct EraseOnSchemaChangeReleaseTests {
  #if !DEBUG
  @Test func aReleaseBuildIgnoresTheFlag() async throws {
    let url = Support.temporaryURL()
    defer { Support.removeDirectory(of: url) }
    try await MDErase.create(url, MDErase.migrator())
    let number = try MDErase.fileNumber(url)

    // Flag on, and a file whose table lacks a column of the model: `open` succeeds without validating.
    let changed = MDErase.migrator(tables: [MDItemV2.self])
    #expect(changed.eraseDatabaseOnSchemaChange)
    #expect(changed.validateInDebug)
    let db = try await Database.open(url: url, configuration: Support.configuration(changed))
    defer { db.close() }
    #expect(try MDErase.fileNumber(url) == number)
    #expect(try await MDErase.names(db) == ["kept", "too"])
    #expect(try await MDErase.columns(db) == ["id", "name"])
    #expect(try await Support.log(db) == ["_loom_baseline"])
    // Asked for by hand, validation still finds the difference: `open` did not look.
    let error = await MD.ormError { _ = try await changed.validateSchema(db) }
    #expect(error?.schemaDifferences != nil)
  }

  /// The errors of the log are errors in release builds too, and erase nothing there either.
  @Test func aReleaseBuildPropagatesALogErrorAndKeepsTheFile() async throws {
    let url = Support.temporaryURL()
    defer { Support.removeDirectory(of: url) }
    try await MDErase.create(url, MDErase.migrator([MDErase.first, MDErase.second]))
    let number = try MDErase.fileNumber(url)

    let error = await MD.ormError {
      try await MD.openAndClose(url, Support.configuration(MDErase.migrator([MDErase.first])))
    }
    guard case .unknownMigrations(let names)? = error else {
      Issue.record("unexpected \(String(describing: error))")
      return
    }
    #expect(names == ["002-second"])
    #expect(try MDErase.fileNumber(url) == number)
    let contents = try await MDErase.contents(url)
    #expect(contents.names == ["kept", "too"])
    #expect(contents.log == ["_loom_baseline", "001-first", "002-second"])
  }
  #endif
}
