import Foundation
@_spi(Testing) import LoomCore
import LoomTesting
import Testing

@testable import Loom

// MARK: - Models

/// A view whose definition is an unbound query: one projected column.
@View("bw_v_user_names")
struct BwUserNames {
  var name: String
  static let definition: ViewDefinition = .query(User.all().select(\.name))
}

/// A keyed view over a join, with a predicate that compares columns and so binds nothing.
@View("bw_v_file_paths")
struct BwFilePaths {
  var id: UserFile.ID
  var path: String
  var size: Int
  static let definition: ViewDefinition = .query(
    UserFile.all()
      .join(File.self) { $0.fileID == $1.id }
      .where { userFile, _ in userFile.size > userFile.count + userFile.count }
      .select { ($0.id, $1.path, $0.size) }
  )
}

/// A predicate with a value: the statement binds a parameter.
@View("bw_v_bound")
struct BwBoundView {
  var name: String
  static let definition: ViewDefinition = .query(User.all().select(\.name).where { $0.name == "ada" })
}

/// `limit(_:)` binds its count (`03` §6.2 rule 9), so a limited query is no view definition either.
@View("bw_v_limited")
struct BwLimitedView {
  var name: String
  static let definition: ViewDefinition = .query(User.all().select(\.name).limit(1))
}

@DatabaseActor
private enum BwViews {
  static let tables: [any TableRecord.Type] = [User.self, File.self, UserFile.self, Attributes.self]
  static let tablesOnly = Migrator(migrations: [], schema: Schema(tables: tables))
  static let schema = Schema(tables: tables, views: [BwUserNames.self, BwFilePaths.self])
  static let migrator = Migrator(migrations: [], schema: schema)

  static let userNamesSQL = #"CREATE VIEW "bw_v_user_names" AS SELECT "user"."name" FROM "user""#
  static let filePathsSQL =
    #"CREATE VIEW "bw_v_file_paths" AS SELECT "user_file"."id", "file"."path", "user_file"."size" "#
    + #"FROM "user_file" JOIN "file" ON ("user_file"."file_id" = "file"."id") "#
    + #"WHERE ("user_file"."size" > ("user_file"."count" + "user_file"."count"))"#

  static let bindsParameters = "view definitions cannot bind parameters"

  static func bound(_ view: any ViewRecord.Type) -> Migrator {
    Migrator(migrations: [], schema: Schema(tables: tables, views: [BwUserNames.self, view]))
  }

  static func schemaCount(_ db: Database) async throws -> Int {
    try await Support.scalar(Int.self, #"SELECT count(*) FROM "sqlite_schema""#, on: db)
  }
}

// MARK: - Suite

/// `09-schema-and-migrations.md` §3.1, §6.3 rule 19 and the `.query` cases of §11 (Phase 4 of `13`): a view
/// defined by an unbound query (`03-query-dsl.md` §6.7 rule 36).
@DatabaseActor
@Suite struct QueryViewDefinitionTests {
  /// An unbound query is a `SQLRenderable`; the definition renders its `statement()` and needs no database.
  @Test func definitionRendersTheStatementOfTheQuery() throws {
    let query = User.all().select(\.name)
    #expect(query.database == nil)
    let renderable: any SQLRenderable = query
    #expect(renderable.statement().sql == query.statement().sql)
    #expect(try ViewDefinition.query(query).renderedSelect() == query.statement().sql)
    #expect(normalizedSQL(try BwUserNames.definition.renderedSelect()) == #"SELECT "user"."name" FROM "user""#)
    let ddl = normalizedSQL(try BwViews.schema.renderDDL())
    #expect(ddl.contains(BwViews.userNamesSQL))
    #expect(ddl.contains(BwViews.filePathsSQL))
    // A joined, projected query is one as well, through `QueryProtocol`.
    let joined = UserFile.all().join(File.self) { $0.fileID == $1.id }.select { ($0.id, $1.path) }
    #expect(
      normalizedSQL(try ViewDefinition.query(joined).renderedSelect())
        == #"SELECT "user_file"."id", "file"."path" FROM "user_file" "#
        + #"JOIN "file" ON ("user_file"."file_id" = "file"."id")"#
    )
  }

  /// A fresh install creates the views, they read back through `db.from(View.self).fetch()`, and
  /// `validateSchema` accepts them.
  @Test func freshInstallCreatesTheViewAndItReadsBack() async throws {
    let db = try await Support.memory(BwViews.migrator)
    defer { db.close() }
    let rows = try await SpSupport.insertRunningRows(on: db)

    #expect(try await Support.names(ofType: "view", on: db) == ["bw_v_user_names", "bw_v_file_paths"])
    #expect(normalizedSQL(try await Support.storedSQL("bw_v_user_names", on: db) ?? "") == BwViews.userNamesSQL)
    #expect(normalizedSQL(try await Support.storedSQL("bw_v_file_paths", on: db) ?? "") == BwViews.filePathsSQL)

    let names = try await db.from(BwUserNames.self).order(\.name).fetch()
    #expect(names.map(\.name) == ["ada", "edsger", "grace"])
    #expect(try await db.from(BwUserNames.self).where { $0.name.like("%a%") }.fetchCount() == 2)

    // Sizes 10, 5 and 30 with counts 2, 4 and 1: the second row fails the predicate of the view.
    let paths = try await db.from(BwFilePaths.self).order(\.size).fetch()
    #expect(paths.map(\.size) == [10, 30])
    #expect(paths.map(\.path) == ["/a", "/a"])
    #expect(paths.map(\.id) == [rows.userFiles[0].id, rows.userFiles[2].id])
    let one = try await db.from(BwFilePaths.self).where { $0.id == rows.userFiles[2].id }.fetchOne()
    #expect(one?.size == 30)
    // A view is joined like a table.
    let joined = try await db.from(UserFile.self)
      .leftJoin(BwFilePaths.self) { $0.id == $1.id }
      .select { ($0.size, $1.path) }
      .order { userFile, _ in [userFile.size.asc()] }
      .fetch()
    #expect(joined.map(\.0) == [5, 10, 30])
    #expect(joined.map(\.1) == [nil, "/a", "/a"])

    #expect(try await BwViews.migrator.validateSchema(db).isEmpty)
  }

  /// The view step creates a `.query` view on a database that has the tables, and leaves it alone afterwards:
  /// the stored text equals the rendered one.
  @Test func viewStepCreatesTheViewOnAnExistingDatabase() async throws {
    let db = try await Support.memory(BwViews.tablesOnly)
    defer { db.close() }
    _ = try await SpSupport.insertRunningRows(on: db)
    #expect(try await Support.names(ofType: "view", on: db) == [])

    let (_, statements) = try await db.recordingExecutedSQL { try await BwViews.migrator.migrate(db) }
    #expect(statements.filter { $0 == "BEGIN EXCLUSIVE TRANSACTION" }.count == 1)
    #expect(
      statements.filter { $0.hasPrefix("CREATE VIEW") }.map(normalizedSQL)
        == [BwViews.userNamesSQL, BwViews.filePathsSQL]
    )
    #expect(try await db.from(BwUserNames.self).select(\.name).order(\.name).fetch() == ["ada", "edsger", "grace"])
    #expect(try await db.from(BwFilePaths.self).fetchCount() == 2)
    #expect(try await BwViews.migrator.validateSchema(db).isEmpty)

    let version = try await Support.schemaVersion(db)
    let (_, again) = try await db.recordingExecutedSQL { try await BwViews.migrator.migrate(db) }
    #expect(try await Support.schemaVersion(db) == version)
    #expect(!again.contains("BEGIN EXCLUSIVE TRANSACTION"))
    #expect(!again.contains { $0.hasPrefix("CREATE VIEW") || $0.hasPrefix("DROP VIEW") })
  }

  /// A `.query` definition with a bound parameter is `.unsupported`, unwrapped, before anything starts: on an
  /// existing database, and on an empty file, which stays empty.
  @Test(arguments: [0, 1])
  func definitionWithABoundParameterIsUnsupported(_ index: Int) async throws {
    let views: [any ViewRecord.Type] = [BwBoundView.self, BwLimitedView.self]
    let view = views[index]
    let migrator = BwViews.bound(view)
    let expected = LoomORMError.unsupported(BwViews.bindsParameters)

    #expect(Support.syncError { _ = try view.definition.renderedSelect() } as? LoomORMError == expected)
    #expect(Support.syncError { _ = try migrator.schema.renderDDL() } as? LoomORMError == expected)

    // An existing database: nothing is written, the view that would render is not created either.
    let existing = try await Support.memory(BwViews.tablesOnly)
    defer { existing.close() }
    let version = try await Support.schemaVersion(existing)
    let (error, statements) = await existing.recordingExecutedSQL {
      await Support.error { try await migrator.migrate(existing) }
    }
    #expect(error as? LoomORMError == expected)
    #expect((error as? LoomORMError)?.migrationFailure == nil)
    #expect(try await Support.schemaVersion(existing) == version)
    #expect(try await Support.names(ofType: "view", on: existing) == [])
    #expect(!statements.contains { $0.hasPrefix("BEGIN EXCLUSIVE") })
    #expect(!statements.contains { $0.hasPrefix("CREATE") })

    // An empty file stays empty.
    let url = Support.temporaryURL()
    defer { Support.removeDirectory(of: url) }
    let empty = try await Database.open(url: url, configuration: Support.configuration())
    let onEmpty = await Support.error { try await migrator.migrate(empty) }
    #expect(onEmpty as? LoomORMError == expected)
    #expect(try await BwViews.schemaCount(empty) == 0)
    empty.close()

    // The same through `open`, which runs the migrator: it throws, and the file it leaves has no object.
    let second = Support.temporaryURL()
    defer { Support.removeDirectory(of: second) }
    let opened = await Support.error {
      let db = try await Database.open(url: second, configuration: Support.configuration(migrator))
      db.close()
    }
    #expect(opened as? LoomORMError == expected)
    let reopened = try await Database.open(url: second, configuration: Support.configuration())
    defer { reopened.close() }
    #expect(try await BwViews.schemaCount(reopened) == 0)
  }
}

extension Support {
  /// The error a synchronous `body` throws, or `nil`.
  fileprivate static func syncError(_ body: () throws -> Void) -> (any Error)? {
    do {
      try body()
      return nil
    } catch {
      return error
    }
  }
}
