import Foundation
@_spi(Testing) import LoomCore
import LoomTesting
import Testing

@testable import Loom

// MARK: - The Phase 4 part of `IsolationTests` (`10-database-and-configuration.md` §11; Requirements 7 and 19)
//
// Compile-time: this file builds in Swift 6 language mode and the functions below are nonisolated and
// synchronous, so `db.from(_:)` and every clause method must be callable from no actor. The `db.observe` half of
// the same line of `10` §11 is in `DatabaseObservationTests.swift`.

/// A nonisolated synchronous function builds a query with `db.from(_:)` and clause methods.
nonisolated private func bwBuildSizes(_ db: Database, largerThan minSize: Int) -> Query<UserFile, Int> {
  db.from(UserFile.self)
    .where { $0.size > minSize }
    .order(\.size, .desc)
    .limit(2)
    .offset(0)
    .distinct()
    .select(\.size)
}

/// The same with a join, a grouped projection and every other clause, returned as "a query of any shape".
nonisolated private func bwBuildPaths(_ db: Database) -> some QueryProtocol<UserFile, (String, Int?)> {
  db.from(UserFile.self)
    .excludingRelationships()
    .join(File.self) { $0.fileID == $1.id }
    .where { userFile, _ in userFile.count > 0 }
    .group { _, file in [file.path] }
    .having { userFile, _ in userFile.size.sum() > 0 }
    .order { _, file in [file.path.asc()] }
    .select { ($1.path, $0.size.sum()) }
}

// MARK: - Suite

/// `03-query-dsl.md` §3.7: the raw `db.fetch(_:as:)`, for a record, an optional record and a tuple of
/// bindables. `StatementCacheTests` holds its caching rule (§6.3 rule 20).
@DatabaseActor
@Suite struct RawFetchTests {
  static let uf =
    #""user_file"."id", "user_file"."user_id", "user_file"."file_id", "user_file"."size", "user_file"."count""#

  /// The example of §3.7: model metadata interpolates raw, a column comparison interpolates as an expression
  /// with its value bound, and the rows have their relationship properties at `nil` / `[]`.
  @Test func recordsWithInterpolatedMetadata() async throws {
    let db = try await SpSupport.open()
    defer { db.close() }
    let rows = try await SpSupport.insertRunningRows(on: db)

    let minSize = 7
    let stmt: SQLStatement = """
      SELECT \(UserFile.selectList, mode: .raw) FROM \(UserFile.tableName, mode: .raw)
      WHERE \(UserFile.columns.size > minSize)
      """
    // `tableName` is the bare name, so `.raw` puts it into the text unquoted; `selectList` is quoted and qualified.
    #expect(normalizedSQL(stmt.sql) == #"SELECT \#(Self.uf) FROM user_file WHERE ("user_file"."size" > ?)"#)
    #expect(stmt.binders.count == 1)

    let (fetched, recording) = try await db.recordingExecutedSQL { try await db.fetch(stmt, as: UserFile.self) }
    // One statement: nothing loads relationships and no transaction is opened.
    #expect(recording == [stmt.sql])
    let userFiles = fetched.sorted { $0.size < $1.size }
    #expect(userFiles.map(\.id) == [rows.userFiles[0].id, rows.userFiles[2].id])
    #expect(userFiles.map(\.size) == [10, 30])
    #expect(userFiles.map(\.count) == [2, 1])
    #expect(userFiles.map(\.userID) == [rows.users[0].id, rows.users[1].id])
    #expect(userFiles.map(\.fileID) == [rows.files[0].id, rows.files[0].id])
    #expect(userFiles.allSatisfy { $0.file == nil && $0.attributes.isEmpty })
    // The same rows through a query have them loaded.
    let loaded = try await db.from(UserFile.self).where { $0.size > minSize }.order(\.size).fetch()
    #expect(loaded.map(\.file) == [rows.files[0], rows.files[0]])
    #expect(loaded.map(\.attributes.count) == [2, 1])

    // A record without relationships decodes to the rows a query returns.
    let users = try await db.fetch(
      #"SELECT \#(User.selectList, mode: .raw) FROM \#(User.tableName, mode: .raw) ORDER BY "id""#,
      as: User.self
    )
    #expect(users == rows.users)
    // No row is no element.
    let none = try await db.fetch(
      #"SELECT \#(User.selectList, mode: .raw) FROM "user" WHERE \#(User.columns.name == "nobody")"#,
      as: User.self
    )
    #expect(none.isEmpty)
    // A view record is a `RowDecodable` as well.
    let events = try await db.fetch(
      #"SELECT \#(CustomerEvent.selectList, mode: .raw) FROM \#(CustomerEvent.tableName, mode: .raw)"#,
      as: CustomerEvent.self
    )
    #expect(events.compactMap(\.name).sorted() == ["color", "color", "shape"])
  }

  /// What the example of §3.7 does not say: `tableName` is unquoted, so interpolated raw it is a valid `FROM` only
  /// for a name that needs no quoting. A table named `my table` needs `quotedSQLIdentifier`.
  @Test func rawTableNameIsNotQuoted() async throws {
    let db = try await ErSupport.raw(ErSupport.spaced)
    defer { db.close() }
    let row = try await db.insert(ErSpaced.Draft(value: "v"))
    #expect(ErSpaced.tableName == "my table")

    let asWritten = await MD.loomError {
      _ = try await db.fetch(
        #"SELECT \#(ErSpaced.selectList, mode: .raw) FROM \#(ErSpaced.tableName, mode: .raw)"#,
        as: ErSpaced.self
      )
    }
    #expect(asWritten?.sqlite == .error)
    let quoted = try await db.fetch(
      #"SELECT \#(ErSpaced.selectList, mode: .raw) FROM \#(quotedSQLIdentifier(ErSpaced.tableName), mode: .raw)"#,
      as: ErSpaced.self
    )
    #expect(quoted == [row])
  }

  /// Values are bound, never spliced: a value that reads as SQL matches nothing and changes nothing.
  @Test func interpolatedValuesAreBound() async throws {
    let db = try await SpSupport.open()
    defer { db.close() }
    let rows = try await SpSupport.insertRunningRows(on: db)

    let hostile = #"ada' OR '1'='1"#
    let byExpression = try await db.fetch(
      #"SELECT \#(User.selectList, mode: .raw) FROM "user" WHERE \#(User.columns.name == hostile)"#,
      as: User.self
    )
    #expect(byExpression.isEmpty)
    let byValue: SQLStatement = #"SELECT \#(User.selectList, mode: .raw) FROM "user" WHERE "name" = \#(hostile)"#
    #expect(byValue.binders.count == 1 && !byValue.sql.contains("OR"))
    #expect(try await db.fetch(byValue, as: User.self).isEmpty)

    let id = rows.users[1].id
    let grace = try await db.fetch(
      #"SELECT \#(User.selectList, mode: .raw) FROM "user" WHERE \#(User.columns.id == id)"#,
      as: User.self
    )
    #expect(grace == [rows.users[1]])
    #expect(try await Support.count("user", on: db) == 3)
  }

  /// `UserFile?` is a `RowDecodable`: an all-NULL row is `nil`, the meaning it has in a left join (§3.4).
  @Test func optionalRecord() async throws {
    let db = try await SpSupport.open()
    defer { db.close() }
    let rows = try await SpSupport.insertRunningRows(on: db)

    let padded = try await db.fetch("SELECT NULL, NULL, NULL, NULL, NULL", as: UserFile?.self)
    #expect(padded.count == 1 && padded[0] == nil)

    // A raw left join: the user without a file gives `nil`, the others their record.
    let joined = try await db.fetch(
      """
      SELECT \(UserFile.selectList, mode: .raw) FROM "user"
      LEFT JOIN "user_file" ON "user_file"."user_id" = "user"."id"
      ORDER BY "user"."id", "user_file"."size"
      """,
      as: UserFile?.self
    )
    #expect(joined.count == 4)
    #expect(joined.map { $0?.id } == [rows.userFiles[1].id, rows.userFiles[0].id, rows.userFiles[2].id, nil])
    #expect(joined.map { $0?.size } == [5, 10, 30, nil])
    #expect(joined.compactMap { $0 }.allSatisfy { $0.file == nil && $0.attributes.isEmpty })

    // A row that carries a value in any column is decoded or fails; it is not reported as `nil`.
    let partial = await Support.error {
      _ = try await db.fetch("SELECT NULL, NULL, NULL, 5, NULL", as: UserFile?.self)
    }
    #expect((partial as? LoomError)?.core == .nullValue)
    // The plain record never takes the all-NULL row.
    let plain = await Support.error {
      _ = try await db.fetch("SELECT NULL, NULL, NULL, NULL, NULL", as: UserFile.self)
    }
    #expect((plain as? LoomError)?.core == .nullValue)
  }

  /// The tuple overload: bindables in column order, optional elements among them.
  @Test func tuplesOfBindables() async throws {
    let db = try await SpSupport.open()
    defer { db.close() }
    let rows = try await SpSupport.insertRunningRows(on: db)

    let sums = try await db.fetch(
      """
      SELECT "user"."name", SUM("user_file"."size"), MAX("user_file"."count"), NULL FROM "user"
      LEFT JOIN "user_file" ON "user_file"."user_id" = "user"."id"
      GROUP BY "user"."id" ORDER BY "user"."id"
      """,
      as: (String, Int?, Int?, String?).self
    )
    #expect(sums.count == 3)
    #expect(sums.map(\.0) == ["ada", "grace", "edsger"])
    #expect(sums.map(\.1) == [15, 30, nil])
    #expect(sums.map(\.2) == [4, 1, nil])
    #expect(sums.allSatisfy { $0.3 == nil })

    // Typed ids, a `UUID` key among them, and a bound value.
    let size = 10
    let ids = try await db.fetch(
      #"SELECT "id", "user_id", "file_id", "size" FROM "user_file" WHERE \#(UserFile.columns.size >= size) "#
        + #"ORDER BY "size""#,
      as: (UserFile.ID, User.ID, File.ID?, Int).self
    )
    #expect(ids.map(\.0) == [rows.userFiles[0].id, rows.userFiles[2].id])
    #expect(ids.map(\.1) == [rows.users[0].id, rows.users[1].id])
    #expect(ids.map(\.2) == [rows.files[0].id, rows.files[0].id])
    #expect(ids.map(\.3) == [10, 30])

    // Two elements, and no row.
    let pairs = try await db.fetch(#"SELECT "name", "id" FROM "user" ORDER BY "id" DESC"#, as: (String, User.ID).self)
    #expect(pairs.map(\.0) == ["edsger", "grace", "ada"])
    #expect(pairs.map(\.1) == rows.users.reversed().map(\.id))
    #expect(try await db.fetch(#"SELECT "name", "id" FROM "user" WHERE 0"#, as: (String, Int).self).isEmpty)

    // NULL in an element that is not optional fails as any decode does.
    let null = await Support.error {
      _ = try await db.fetch(#"SELECT "name", NULL FROM "user""#, as: (String, Int).self)
    }
    #expect((null as? LoomError)?.core == .nullValue)
  }

  /// The raw fetch runs where the caller is: inside `write {}` it sees the transaction's own writes.
  @Test func runsInsideTheCallersTransaction() async throws {
    let db = try await SpSupport.open()
    defer { db.close() }
    _ = try await SpSupport.insertRunningRows(on: db)

    let names = try await db.write { db in
      _ = try await db.insert(User.Draft(name: "barbara"))
      let (rows, recording) = try await db.recordingExecutedSQL {
        try await db.fetch(#"SELECT "name", NULL FROM "user" ORDER BY "id""#, as: (String, Int?).self)
      }
      // The statement alone: no savepoint around a read.
      #expect(recording == [#"SELECT "name", NULL FROM "user" ORDER BY "id""#])
      return rows.map(\.0)
    }
    #expect(names == ["ada", "grace", "edsger", "barbara"])
  }

  // MARK: Double-quoted strings (`10` §6.1 step 2.6, §8, §11)

  /// A quoted name that matches no column is an error on a database Loom opened, never text; a connection
  /// opened by LoomCore alone reads it as text. Through `db.fetch(_:as:)`; `OpenSequenceTests` has the form that
  /// runs LoomCore's `query`.
  @Test func aMisspeltQuotedNameIsAnErrorThroughFetch() async throws {
    let statement: SQLStatement = #"SELECT "nope" FROM "user""#

    let db = try await Support.memory(Support.runningMigrator())
    defer { db.close() }
    try await db.exec(raw: #"INSERT INTO "user" ("name") VALUES ('ada')"#)
    let error = await MD.loomError { _ = try await db.fetch(statement, as: (String, Int?).self) }
    #expect(error?.sqlite == .error)
    // The words after these three differ between SQLite versions (`09` §6.11 rule 41).
    #expect(error?.message.hasPrefix("no such column") == true)
    // The record overload prepares the same statement and fails the same way.
    let asRecord = await MD.loomError { _ = try await db.fetch(statement, as: CustomerEvent.self) }
    #expect(asRecord?.sqlite == .error)
    #expect(asRecord?.message.hasPrefix("no such column") == true)

    // The default the setting guards against. Skipped when the SQLite build has it off.
    let plain = try Database.openInMemory()
    defer { plain.close() }
    guard try await plain.getDoubleQuotedStringLiterals().dml else { return }
    try await plain.exec(raw: try User.schema.createTableSQL())
    try await plain.exec(raw: #"INSERT INTO "user" ("name") VALUES ('ada')"#)
    #expect(try await plain.fetch(statement, as: CustomerEvent.self).map(\.name) == ["nope"])
  }

  // MARK: Isolation

  /// The queries the nonisolated synchronous functions above built execute as written.
  @Test func queriesBuiltFromNoActorExecute() async throws {
    let db = try await SpSupport.open()
    defer { db.close() }
    _ = try await SpSupport.insertRunningRows(on: db)

    let sizes = bwBuildSizes(db, largerThan: 5)
    #expect(sizes.database != nil)
    #expect(try await sizes.fetch() == [30, 10])
    #expect(
      normalizedSQL(sizes.statement().sql)
        == #"SELECT DISTINCT "user_file"."size" FROM "user_file" WHERE ("user_file"."size" > ?) "#
        + #"ORDER BY "user_file"."size" DESC LIMIT ? OFFSET ?"#
    )
    let paths = try await bwBuildPaths(db).fetch()
    #expect(paths.map(\.0) == ["/a", "/b"])
    #expect(paths.map(\.1) == [40, 5])
  }
}
