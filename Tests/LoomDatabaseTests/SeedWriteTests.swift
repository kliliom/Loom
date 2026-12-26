import Foundation
@_spi(Testing) import LoomCore
import LoomTesting
import Testing

@testable import Loom

/// A value a `seed` hands back to its test.
@DatabaseActor
final class SpBox<Value> {
  var value: Value
  init(_ value: Value) { self.value = value }
}

/// The Phase 3 part of `09-schema-and-migrations.md` §11 (`13-roadmap.md` §2): a `seed` that inserts rows through
/// `db.insert` and reads a `ViewRecord`. `MigratorTests` holds the same cases with raw statements.
@DatabaseActor
@Suite struct SeedWriteTests {
  /// The running schema with the keyed view `v_file_usage`: until `Query` exists (Phase 4) a `ViewRecord` is read
  /// through `find`, which needs a key, so the keyless `CustomerEvent` is installed and not read here.
  static let schema = Schema(
    tables: [User.self, File.self, UserFile.self, Attributes.self],
    views: [CustomerEvent.self, FileUsage.self]
  )

  /// What the seed below saw.
  struct Seen: Sendable {
    var inTransaction = false
    var usage: FileUsage?
    var missingUsage: FileUsage?
    var loaded: UserFile?
    var listed: [FileUsage] = []
    var fileID: File.ID?
  }

  static func seedingMigrator(_ seen: SpBox<Seen>, runs: SpBox<Int>) -> Migrator {
    var migrator = Migrator(migrations: [], schema: schema)
    migrator.seed = { db in
      runs.value += 1
      seen.value.inTransaction = db.isInTransaction
      let user = try await db.insert(User.Draft(name: "root"))
      let files = try await db.insert(contentsOf: [File.Draft(path: "/etc"), File.Draft(path: "/var")])
      let userFile = try await db.insert(UserFile.Draft(userID: user.id, fileID: files[0].id, size: 4, count: 3))
      _ = try await db.insert(UserFile.Draft(userID: user.id, fileID: files[0].id, size: 1, count: 8))
      _ = try await db.insert(Attributes.Draft(userFileID: userFile.id, key: "Color", value: "red"))
      // A `ViewRecord`, read inside the creating transaction: the view exists and sees the rows just written.
      seen.value.usage = try await db.find(FileUsage.self, id: files[0].id)
      seen.value.missingUsage = try await db.find(FileUsage.self, id: files[1].id)
      seen.value.listed = try await db.find(FileUsage.self, ids: files.map(\.id))
      seen.value.loaded = try await db.require(UserFile.self, id: userFile.id)
      seen.value.fileID = files[0].id
    }
    return migrator
  }

  /// `09` §6.9 rule 38, §11: `seed` runs against the current schema, uses `@Table` and `@View` types, and its calls
  /// join the creating transaction; "it can read a `ViewRecord`".
  @Test func seedInsertsRowsAndReadsAViewRecord() async throws {
    let seen = SpBox(Seen())
    let runs = SpBox(0)
    let migrator = Self.seedingMigrator(seen, runs: runs)
    let db = try await Support.memory()
    defer { db.close() }
    let (_, statements) = try await db.recordingExecutedSQL { try await migrator.migrate(db) }

    #expect(runs.value == 1)
    #expect(seen.value.inTransaction)
    let fileID = try #require(seen.value.fileID)
    #expect(seen.value.usage == FileUsage(id: fileID, totalSize: 20))
    #expect(seen.value.missingUsage == nil)
    #expect(seen.value.listed == [FileUsage(id: fileID, totalSize: 20)])
    #expect(seen.value.loaded?.file == File(id: fileID, path: "/etc"))
    #expect(seen.value.loaded?.attributes.map(\.key) == ["Color"])

    // After the views, before the foreign-key check and the log rows (§5.2), all in the one exclusive transaction.
    let begin = try #require(statements.firstIndex(of: "BEGIN EXCLUSIVE TRANSACTION"))
    let view = try #require(statements.lastIndex { $0.hasPrefix("CREATE VIEW") })
    let firstInsert = try #require(statements.firstIndex(of: User.insertSQL))
    let viewRead = try #require(statements.firstIndex(of: FileUsage.selectByIDSQL))
    let lastRead = try #require(statements.lastIndex { $0.contains(#"FROM "attributes" WHERE"#) })
    let check = try #require(statements.firstIndex { $0.contains("foreign_key_check") })
    let baseline = try #require(statements.firstIndex { $0.hasPrefix(#"INSERT INTO "_loom_migrations""#) })
    let commit = try #require(statements[begin...].firstIndex(of: "COMMIT TRANSACTION"))
    let order = [begin, view, firstInsert, viewRead, lastRead, check, baseline, commit]
    #expect(order == order.sorted())

    // The seed's calls joined that transaction: `insert(contentsOf:)` is a savepoint in it, and `find` and
    // `require` of a type with relationships opened nothing.
    let seedStatements = Array(statements[firstInsert...lastRead])
    #expect(seedStatements.allSatisfy { !$0.hasPrefix("BEGIN") && !$0.hasPrefix("COMMIT") })
    #expect(seedStatements.filter { $0.hasPrefix("SAVEPOINT ") }.count == 1)
    #expect(seedStatements.filter { $0.hasPrefix("RELEASE SAVEPOINT ") }.count == 1)
    #expect(seedStatements.filter { $0 == File.insertSQL }.count == 2)
    #expect(seedStatements.contains(UserFile.selectByIDSQL))

    // The rows committed with the schema.
    #expect(try await Support.count("user", on: db) == 1)
    #expect(try await Support.count("user_file", on: db) == 2)
    #expect(try await db.find(FileUsage.self, id: fileID)?.totalSize == 20)
    #expect(try await Support.strings(#"SELECT "other_name" FROM "v_custom_data""#, on: db) == ["Color"])
    #expect(try await Support.log(db) == ["_loom_baseline"])

    // A second run finds the database managed: `seed` does not run again.
    try await migrator.migrate(db)
    #expect(runs.value == 1)
    #expect(try await Support.count("user", on: db) == 1)
  }

  /// The same seed through `Database.open(url:configuration:)`: it runs once, on the fresh install.
  @Test func seedRunsOnceThroughOpen() async throws {
    let url = Support.temporaryURL()
    defer { Support.removeDirectory(of: url) }
    let seen = SpBox(Seen())
    let runs = SpBox(0)
    let configuration = Support.configuration(Self.seedingMigrator(seen, runs: runs))

    let first = try await Database.open(url: url, configuration: configuration)
    #expect(runs.value == 1)
    let fileID = try #require(seen.value.fileID)
    #expect(try await first.require(FileUsage.self, id: fileID).totalSize == 20)
    #expect(first.isChangeTrackingInstalled == false)
    first.close()

    let second = try await Database.open(url: url, configuration: configuration)
    defer { second.close() }
    #expect(runs.value == 1)
    #expect(try await Support.count("user", on: second) == 1)
    #expect(try await second.find(FileUsage.self, id: fileID) == seen.value.usage)
  }

  static func orphanSeedingMigrator() -> Migrator {
    var migrator = Migrator(migrations: [], schema: schema)
    migrator.seed = { db in
      _ = try await db.insert(User.Draft(name: "root"))
      // No `user_file` row has this key.
      _ = try await db.insert(Attributes.Draft(userFileID: UserFile.ID(), key: "k", value: "v"))
    }
    return migrator
  }

  /// `09` §6.9 rule 38, §11: on a connection `open` returned, `foreign_keys` is on and the seed's `db.insert` itself
  /// fails, with the error `db.insert` maps the failure to.
  @Test func seedRowWithoutItsParentFailsOnAnEnforcingConnection() async throws {
    let db = try await Support.memory()
    defer { db.close() }
    #expect(try await db.getForeignKeys())
    let error = await Support.error { try await Self.orphanSeedingMigrator().migrate(db) }
    let failure = try #require((error as? LoomORMError)?.migrationFailure)
    #expect(failure.name == Migrator.baselineName)
    #expect(failure.underlying as? LoomORMError == .foreignKeyViolation(message: "FOREIGN KEY constraint failed"))
    // The creating transaction rolled back: no table, `_loom_migrations` included, and no row of the seed.
    #expect(try await Support.scalar(Int.self, #"SELECT count(*) FROM "sqlite_schema""#, on: db) == 0)
    #expect(try await db.getUserVersion() == 0)
    #expect(db.isInTransaction == false)

    // Through `open`, the same failure closes the connection and leaves the file fresh.
    let url = Support.temporaryURL()
    defer { Support.removeDirectory(of: url) }
    let opening = await Support.error {
      _ = try await Database.open(url: url, configuration: Support.configuration(Self.orphanSeedingMigrator()))
    }
    let wrapped = try #require((opening as? LoomORMError)?.migrationFailure)
    #expect(wrapped.name == Migrator.baselineName)
    #expect(wrapped.underlying as? LoomORMError == .foreignKeyViolation(message: "FOREIGN KEY constraint failed"))
    let seen = SpBox(Seen())
    let runs = SpBox(0)
    let fixed = try await Database.open(
      url: url,
      configuration: Support.configuration(Self.seedingMigrator(seen, runs: runs))
    )
    defer { fixed.close() }
    #expect(runs.value == 1)
    #expect(try await Support.count("attributes", on: fixed) == 1)
  }

  /// `09` §6.9 rule 38, §11: on a LoomCore connection `foreign_keys` is off, `db.insert` stores the row, and only
  /// the check after `seed` finds it; with `foreignKeyCheck = false` the same seed commits.
  @Test func seedRowWithoutItsParentFailsTheCheckOnALoomCoreConnection() async throws {
    let db = try Database.openInMemory()
    defer { db.close() }
    #expect(try await db.getForeignKeys() == false)
    var migrator = Self.orphanSeedingMigrator()
    let error = await Support.error { try await migrator.migrate(db) }
    let failure = try #require((error as? LoomORMError)?.migrationFailure)
    #expect(failure.name == Migrator.baselineName)
    #expect(
      failure.underlying as? LoomORMError
        == .foreignKeyViolation(message: "foreign key check failed: 1 row; (attributes, 1, user_file)")
    )
    #expect(try await Support.scalar(Int.self, #"SELECT count(*) FROM "sqlite_schema""#, on: db) == 0)
    #expect(try await db.getForeignKeys() == false)

    // Pins that the check is what refuses the row.
    migrator.foreignKeyCheck = false
    let (_, statements) = try await db.recordingExecutedSQL { try await migrator.migrate(db) }
    #expect(!statements.contains { $0.contains("foreign_key_check") })
    #expect(statements.contains(Attributes.insertSQL))
    #expect(try await Support.count("attributes", on: db) == 1)
    #expect(try await Support.log(db) == ["_loom_baseline"])
  }
}
