import Foundation
@_spi(Testing) import LoomCore
import LoomTesting
import SQLite3
import Testing

@testable import Loom

/// `09-schema-and-migrations.md` §11, `MigrationDSLTests`: the three checks of `addColumn` (§6.15 rule 51) and the
/// SQLite behaviour they stand for. Cases whose outcome depends on the library decide by
/// `sqlite3_libversion_number()`; the two libraries measured are Apple's SQLite 3.54.0 and 3.43.2 (§12 Q10).
extension MigrationDSLTests {
  /// Apple's SQLite 3.54.0, the macOS 27 system library.
  static let sqlite3_54_0: Int32 = 3_054_000
  /// Apple's SQLite 3.43.2, the library of the iOS 18.6 simulator runtime.
  static let sqlite3_43_2: Int32 = 3_043_002

  static let notNullMessage = "addColumn: a NOT NULL column needs a literal default; use rebuildTable"
  static let literalMessage = "addColumn: the default must be a literal; use rebuildTable"
  static let storageClassMessage = "addColumn: the default does not have the column's storage class"

  /// The script of a table `name` with the columns `id` and `k`, and two rows when `populated`.
  nonisolated static func table(_ name: String = "t", strict: Bool, populated: Bool) -> String {
    var script =
      #"CREATE TABLE "\#(name)" ("id" INTEGER PRIMARY KEY, "k" INTEGER NOT NULL)\#(strict ? " STRICT" : "");"#
    if populated {
      script += "\n" + #"INSERT INTO "\#(name)" ("id", "k") VALUES (1, 10), (2, 20);"#
    }
    return script + "\n"
  }

  /// A default with the storage class of another column type.
  struct Mismatch: Sendable, CustomTestStringConvertible {
    var storage: SQLStorageType
    var literal: String
    var testDescription: String { "\(storage.rawValue) DEFAULT \(literal)" }
    /// The raw statement `addColumn` would run if it did not refuse the pair.
    func statement(on table: String) -> String {
      #"ALTER TABLE "\#(table)" ADD COLUMN "c" \#(storage.rawValue) DEFAULT \#(literal)"#
    }
  }

  /// §11: the pairs `addColumn` refuses on a `STRICT` table.
  nonisolated static let mismatches = [
    Mismatch(storage: .integer, literal: "'abc'"),
    Mismatch(storage: .integer, literal: "1.5"),
    Mismatch(storage: .integer, literal: "9223372036854775808"),
    Mismatch(storage: .integer, literal: "x'00'"),
    Mismatch(storage: .real, literal: "'abc'"),
    Mismatch(storage: .text, literal: "0"),
    Mismatch(storage: .text, literal: "x'00'"),
    Mismatch(storage: .blob, literal: "'x'"),
    Mismatch(storage: .blob, literal: "0"),
  ]

  /// The same pairs without `TEXT DEFAULT 0`: SQLite stores a numeric default of a `TEXT` column as text on every
  /// table (§6.15 rule 51, the table's last column), so that pair never leaves a value of another class.
  nonisolated static let mismatchesSQLiteRefuses = mismatches.filter { !($0.storage == .text && $0.literal == "0") }

  // MARK: The refusals

  @Test(arguments: [true, false])
  func addColumnRefusesAColumnSQLiteAcceptsOnlyOnAnEmptyTable(strict: Bool) async throws {
    // On an empty table SQLite takes each of these, which is why a migration test would pass and the device fail.
    let db = try await MC.database(Self.table(strict: strict, populated: false))
    defer { db.close() }
    let notNull: [String?] = [nil, "NULL", " null ", "(NULL)"]
    for value in notNull {
      let step = try await MC.attempt(on: db) { m in
        try await m.alterTable("t").addColumn("c", .text, nullable: false, default: value)
      }
      #expect(step.unsupported == Self.notNullMessage, "default: \(value ?? "nil")")
      #expect(step.statements(startingWith: "ALTER TABLE").isEmpty)
    }
    let expressions = [
      "CURRENT_TIMESTAMP", "(1 + 1)", "CURRENT_TIME", "CURRENT_DATE", "lower('X')", "1 + 1", "(CAST('1' AS INTEGER))",
      "\"k\"", "",
    ]
    for value in expressions {
      for nullable in [true, false] {
        let step = try await MC.attempt(on: db) { m in
          try await m.alterTable("t").addColumn("c", .text, nullable: nullable, default: value)
        }
        #expect(step.unsupported == Self.literalMessage, "default: \(value)")
        #expect(step.statements(startingWith: "ALTER TABLE").isEmpty)
        // §8: thrown inside the body, so the step fails wrapped and rolls back.
        #expect((step.error as? LoomORMError)?.migrationFailure?.name == "step-1")
      }
    }
    #expect(try await db.tableInfo("t").map(\.name) == ["id", "k"])
    #expect(try await Support.log(db) == [Migrator.baselineName])
  }

  @Test func addColumnRefusesADefaultOfAnotherStorageClassOnAStrictTable() async throws {
    let db = try await MC.database(
      Self.table(strict: true, populated: false) + Self.table("plain", strict: false, populated: false)
    )
    defer { db.close() }
    for mismatch in Self.mismatches {
      // The name is matched as SQLite matches it (§6.18 rule 59): `T` is the `STRICT` table `t`.
      for name in ["t", "T"] {
        let step = try await MC.attempt(on: db) { m in
          try await m.alterTable(name).addColumn("c", mismatch.storage, default: mismatch.literal)
        }
        #expect(step.unsupported == Self.storageClassMessage, "\(mismatch.testDescription)")
        #expect(step.statements(startingWith: "ALTER TABLE").isEmpty, "\(mismatch.testDescription)")
      }
    }
    #expect(try await db.tableInfo("t").map(\.name) == ["id", "k"])

    // A table that is not `STRICT` takes every literal for every type; the check does not apply to it.
    let step = try await MC.apply(on: db) { m in
      for (number, mismatch) in Self.mismatches.enumerated() {
        try await m.alterTable("plain").addColumn("c\(number)", mismatch.storage, default: mismatch.literal)
      }
    }
    #expect(
      step.statements(startingWith: "ALTER TABLE")
        == Self.mismatches.enumerated().map { number, mismatch in
          #"ALTER TABLE "plain" ADD COLUMN "c\#(number)" \#(mismatch.storage.rawValue) DEFAULT \#(mismatch.literal)"#
        }
    )
    #expect(try await db.tableInfo("plain").count == 2 + Self.mismatches.count)
  }

  @Test func addColumnLeavesAMissingTableToSQLite() async throws {
    // §6.15 rule 51: a table that `tableList` does not have gets SQLite's `no such table`, not a refusal.
    let db = try await MC.database(Self.table(strict: true, populated: true))
    defer { db.close() }
    let step = try await MC.attempt(on: db) { m in
      try await m.alterTable("never_there").addColumn("c", .integer, default: "'abc'")
    }
    #expect(step.unsupported == nil)
    #expect(try #require(step.sqliteMessage).contains("no such table"))
  }

  // MARK: Pinned SQLite behaviour the storage-class check stands for

  @Test(arguments: MigrationDSLTests.mismatchesSQLiteRefuses)
  func rawMismatchedDefaultOnAnEmptyStrictTable(_ mismatch: Mismatch) async throws {
    let db = try await MC.database(Self.table(strict: true, populated: false))
    defer { db.close() }
    // Every library takes the column while the table is empty.
    try await db.exec(raw: mismatch.statement(on: "t"))
    #expect(try await db.tableInfo("t").map(\.name) == ["id", "k", "c"])
    // The default cannot be stored: SQLITE_CONSTRAINT_DATATYPE.
    let error = await Support.error { try await db.exec(raw: #"INSERT INTO "t" ("id", "k") VALUES (1, 10)"#) }
    #expect((error as? LoomError)?.sqliteExtended?.rawValue == 3091)
    #expect(try await Support.count("t", on: db) == 0)
  }

  @Test func rawNumericDefaultOfATextColumnIsStoredAsText() async throws {
    // The one pair of §11 that SQLite accepts on every table: `addColumn` refuses it because its check is narrower
    // than SQLite's (§6.15 rule 51), not because a value of another class would be stored.
    let mismatch = Mismatch(storage: .text, literal: "0")
    let db = try await MC.database(
      Self.table(strict: true, populated: false) + Self.table("full", strict: true, populated: true)
    )
    defer { db.close() }
    try await db.exec(raw: mismatch.statement(on: "t"))
    try await db.exec(raw: #"INSERT INTO "t" ("id", "k") VALUES (1, 10)"#)
    #expect(try await MC.rows(#"SELECT "c", typeof("c") FROM "t""#, columns: 2, on: db) == ["0|text"])
    try await db.exec(raw: mismatch.statement(on: "full"))
    #expect(try await MC.rows(#"SELECT DISTINCT "c", typeof("c") FROM "full""#, columns: 2, on: db) == ["0|text"])
    #expect(try await MC.rows("PRAGMA quick_check", on: db) == ["ok"])
  }

  /// What SQLite did with a raw `ADD COLUMN` on a `STRICT` table that has rows.
  enum PopulatedOutcome: Equatable {
    /// 3.54.0: refused, with SQLite's message.
    case refused(String)
    /// 3.43.2: accepted. The storage class the rows that existed read, and what `PRAGMA quick_check` says.
    case accepted(type: String, quickCheck: [String])

    var isRefusal: Bool {
      if case .refused = self { return true }
      return false
    }
  }

  @Test func rawMismatchedDefaultOnAPopulatedStrictTable() async throws {
    var outcomes: [(Mismatch, PopulatedOutcome)] = []
    for mismatch in Self.mismatchesSQLiteRefuses {
      let db = try await MC.database(Self.table(strict: true, populated: true))
      defer { db.close() }
      do {
        try await db.exec(raw: mismatch.statement(on: "t"))
        let types = try await MC.rows(#"SELECT DISTINCT typeof("c") FROM "t""#, on: db)
        let type = try #require(types.count == 1 ? types.first : nil)
        outcomes.append((mismatch, .accepted(type: type, quickCheck: try await MC.rows("PRAGMA quick_check", on: db))))
      } catch let error as LoomError {
        outcomes.append((mismatch, .refused(error.message)))
        #expect(try await db.tableInfo("t").map(\.name) == ["id", "k"])
      }
    }

    func expectRefused(_ mismatch: Mismatch, _ outcome: PopulatedOutcome) {
      guard case .refused(let message) = outcome else {
        Issue.record("\(mismatch.testDescription) was accepted: \(outcome)")
        return
      }
      #expect(message.contains("type mismatch on DEFAULT"), "\(mismatch.testDescription)")
    }
    func expectStoredAsItIs(_ mismatch: Mismatch, _ outcome: PopulatedOutcome) {
      guard case .accepted(let type, let quickCheck) = outcome else {
        Issue.record("\(mismatch.testDescription) was refused: \(outcome)")
        return
      }
      // The rows that existed read a value of the other class, and only `quick_check` says so.
      #expect(type != mismatch.storage.rawValue.lowercased(), "\(mismatch.testDescription)")
      let report = "non-\(mismatch.storage.rawValue) value in t.c"
      #expect(quickCheck.contains { $0.contains(report) }, "\(mismatch.testDescription): \(quickCheck)")
    }

    let library = sqlite3_libversion_number()
    switch library {
    case Self.sqlite3_54_0:
      for (mismatch, outcome) in outcomes { expectRefused(mismatch, outcome) }
    case Self.sqlite3_43_2:
      for (mismatch, outcome) in outcomes { expectStoredAsItIs(mismatch, outcome) }
    default:
      // The release between 3.43.2 and 3.54.0 that introduced SQLite's check was not determined: every pair takes
      // the same one of the two branches, and the run records which.
      let refusals = outcomes.filter { $0.1.isRefusal }.count
      #expect(refusals == 0 || refusals == outcomes.count, "SQLite \(library) splits the pairs: \(outcomes)")
      if refusals == outcomes.count {
        for (mismatch, outcome) in outcomes { expectRefused(mismatch, outcome) }
      } else {
        for (mismatch, outcome) in outcomes { expectStoredAsItIs(mismatch, outcome) }
      }
      print(
        "MigrationDSLTests: SQLite \(library) \(refusals == 0 ? "accepts" : "refuses") "
          + "a default of another storage class on a populated STRICT table"
      )
    }
  }

  // MARK: What addColumn accepts

  /// A literal `addColumn` accepts for a storage class, and the class the rows that existed then read.
  struct Match: Sendable {
    var storage: SQLStorageType
    var literal: String
    var type: String
  }

  /// §11 and the second column of the table in §6.15 rule 51.
  nonisolated static let matches: [Match] = {
    var matches = [
      Match(storage: .integer, literal: "0", type: "integer"),
      Match(storage: .integer, literal: "-1", type: "integer"),
      Match(storage: .integer, literal: "(0)", type: "integer"),
      Match(storage: .integer, literal: "-9223372036854775808", type: "integer"),
      Match(storage: .integer, literal: "9223372036854775807", type: "integer"),
      Match(storage: .integer, literal: "TRUE", type: "integer"),
      Match(storage: .integer, literal: "false", type: "integer"),
      Match(storage: .real, literal: "1", type: "real"),
      Match(storage: .real, literal: "-0.5", type: "real"),
      Match(storage: .real, literal: "1e3", type: "real"),
      Match(storage: .real, literal: ".5", type: "real"),
      Match(storage: .real, literal: "1e-05", type: "real"),
      Match(storage: .real, literal: "1e+30", type: "real"),
      Match(storage: .real, literal: "9.0e999", type: "real"),
      Match(storage: .real, literal: "-9.0e999", type: "real"),
      Match(storage: .text, literal: "'x'", type: "text"),
      Match(storage: .text, literal: "'it''s'", type: "text"),
      Match(storage: .text, literal: "''", type: "text"),
      Match(storage: .blob, literal: "x'00'", type: "blob"),
      Match(storage: .blob, literal: "X'0aFf'", type: "blob"),
    ]
    // `.any` takes every literal and stores it as it is.
    let asIs = [
      ("0", "integer"), ("-1", "integer"), ("(0)", "integer"), ("-9223372036854775808", "integer"),
      ("TRUE", "integer"), ("1", "integer"), ("-0.5", "real"), ("1e3", "real"), ("'x'", "text"), ("x'00'", "blob"),
    ]
    matches += asIs.map { Match(storage: .any, literal: $0.0, type: $0.1) }
    // A nullable column of every class with `NULL`.
    let classes: [SQLStorageType] = [.integer, .real, .text, .blob, .any]
    matches += classes.map { Match(storage: $0, literal: "NULL", type: "null") }
    return matches
  }()

  @Test func addColumnRunsWithAMatchingLiteralOnAPopulatedStrictTable() async throws {
    let db = try await MC.database(Self.table(strict: true, populated: true))
    defer { db.close() }
    let step = try await MC.apply(on: db) { m in
      for (number, match) in Self.matches.enumerated() {
        try await m.alterTable("t").addColumn("c\(number)", match.storage, default: match.literal)
      }
    }

    #expect(
      step.statements(startingWith: "ALTER TABLE")
        == Self.matches.enumerated().map { number, match in
          #"ALTER TABLE "t" ADD COLUMN "c\#(number)" \#(match.storage.rawValue) DEFAULT \#(match.literal)"#
        }
    )
    for (number, match) in Self.matches.enumerated() {
      // Every row that existed reads the default, in the column's class.
      let rows = try await MC.rows(
        #"SELECT typeof("c\#(number)"), "c\#(number)" IS \#(match.literal) FROM "t""#,
        columns: 2,
        on: db
      )
      // Measured: for rows that existed, SQLite 3.43.2 reads a whole-number real default of an `ANY` column as an
      // integer of the same value (`ANY DEFAULT 1e3` gives `integer`), and 3.54.0 reads it as a real. The spec
      // claims neither; versions not measured may do either.
      var types = [match.type]
      if match.storage == .any, match.literal == "1e3" {
        switch sqlite3_libversion_number() {
        case 3_054_000: types = ["real"]
        case 3_043_002: types = ["integer"]
        default: types = ["real", "integer"]
        }
      }
      #expect(
        types.contains { rows == ["\($0)|1", "\($0)|1"] },
        "\(match.storage.rawValue) DEFAULT \(match.literal): \(rows)"
      )
    }
    // A row inserted afterwards takes every default.
    try await db.exec(raw: #"INSERT INTO "t" ("id", "k") VALUES (3, 30)"#)
    // Nothing `addColumn` lets through leaves a value of another storage class in a `STRICT` table.
    #expect(try await MC.rows("PRAGMA quick_check", on: db) == ["ok"])
  }

  @Test func addColumnRendersAnAnyColumnWithoutATypeNameOutsideAStrictTable() async throws {
    // §6.1 rule 7: outside `STRICT` tables `ANY` is a type name with NUMERIC affinity.
    let db = try await MC.database(
      Self.table(strict: true, populated: true) + Self.table("plain", strict: false, populated: true)
    )
    defer { db.close() }
    let step = try await MC.apply(on: db) { m in
      try await m.alterTable("t").addColumn("raw", .any)
      try await m.alterTable("plain").addColumn("raw", .any)
      try await m.alterTable("plain").addColumn("flag", .any, nullable: false, default: "'00123'")
    }
    #expect(
      step.statements(startingWith: "ALTER TABLE") == [
        #"ALTER TABLE "t" ADD COLUMN "raw" ANY"#,
        #"ALTER TABLE "plain" ADD COLUMN "raw""#,
        #"ALTER TABLE "plain" ADD COLUMN "flag" NOT NULL DEFAULT '00123'"#,
      ]
    )
    try await db.exec(raw: #"UPDATE "plain" SET "raw" = '00123'"#)
    let rows = try await MC.rows(
      #"SELECT DISTINCT "raw", typeof("raw"), "flag", typeof("flag") FROM "plain""#,
      columns: 4,
      on: db
    )
    #expect(rows == ["00123|text|00123|text"])
  }

  // MARK: Rows SQLite 3.54.0 checks again (§6.15, "Cost on 3.54.0")

  @Test func addColumnOnAStrictTableThatHoldsARowViolatingItsCheck() async throws {
    let db = try await MC.database(
      #"CREATE TABLE "t" ("id" INTEGER PRIMARY KEY, "k" INTEGER NOT NULL, CHECK ("k" > 0)) STRICT;"#
    )
    defer { db.close() }
    // Ordinary writes cannot produce such a row.
    try await db.exec(raw: "PRAGMA ignore_check_constraints = 1")
    try await db.exec(raw: #"INSERT INTO "t" ("id", "k") VALUES (1, 10), (2, -20)"#)
    try await db.exec(raw: "PRAGMA ignore_check_constraints = 0")

    // The new column has no part in the check that fails.
    let step = try await MC.attempt(on: db) { m in try await m.alterTable("t").addColumn("note", .text) }

    let library = sqlite3_libversion_number()
    switch library {
    case Self.sqlite3_54_0:
      // 3.54.0 reads the whole table after `ADD COLUMN`, as `quick_check` does.
      #expect(try #require(step.sqliteMessage).contains("CHECK constraint failed"))
      #expect(try await db.tableInfo("t").map(\.name) == ["id", "k"])
    case Self.sqlite3_43_2:
      #expect(step.error == nil)
      #expect(try await db.tableInfo("t").map(\.name) == ["id", "k", "note"])
    default:
      // Not measured: one of the two, recorded.
      if let message = step.sqliteMessage {
        #expect(message.contains("CHECK constraint failed"))
      } else {
        #expect(step.error == nil)
      }
      print(
        "MigrationDSLTests: SQLite \(library) \(step.error == nil ? "accepts" : "refuses") "
          + "ADD COLUMN on a STRICT table that holds a row violating its CHECK"
      )
    }
  }

  // MARK: REAL NOT NULL (§6.15, "`REAL NOT NULL` on 3.43.2")

  @Test(arguments: [true, false])
  func realNotNullColumnWithADefaultOnAPopulatedTable(strict: Bool) async throws {
    let db = try await MC.database(Self.table(strict: strict, populated: true))
    defer { db.close() }
    let step = try await MC.apply(on: db) { m in
      try await m.alterTable("t").addColumn("ratio", .real, nullable: false, default: "1.5")
    }
    #expect(
      step.statements(startingWith: "ALTER TABLE") == [#"ALTER TABLE "t" ADD COLUMN "ratio" REAL NOT NULL DEFAULT 1.5"#]
    )
    #expect(
      try await MC.rows(#"SELECT "ratio", typeof("ratio") FROM "t""#, columns: 2, on: db) == [
        "1.5|real", "1.5|real",
      ]
    )
    // Recorded and not asserted: 3.43.2 reports `NULL value in t.ratio` for each row that existed, 3.54.0 nothing.
    let quickCheck = try await MC.rows("PRAGMA quick_check", on: db)
    print(
      "MigrationDSLTests: SQLite \(sqlite3_libversion_number()), quick_check after ADD COLUMN REAL NOT NULL "
        + "DEFAULT 1.5 on a \(strict ? "STRICT" : "non-STRICT") table with rows: \(quickCheck)"
    )

    // A following `addColumn` succeeds, and the rows still read the default.
    try await MC.apply(on: db) { m in try await m.alterTable("t").addColumn("after", .text, default: "'x'") }
    #expect(try await MC.rows(#"SELECT "ratio", "after" FROM "t""#, columns: 2, on: db) == ["1.5|x", "1.5|x"])
  }

  // MARK: Pinned raw statements, the same on both libraries

  /// A raw `ADD COLUMN` SQLite refuses on a table that has rows and accepts on an empty one.
  struct RawShape: Sendable, CustomTestStringConvertible {
    var column: String
    /// The words of SQLite's message that the spec quotes.
    var message: String
    var testDescription: String { column }
  }

  nonisolated static let rawShapes = [
    RawShape(column: #""c" TEXT NOT NULL"#, message: "Cannot add a NOT NULL column with default value NULL"),
    RawShape(
      column: #""c" TEXT DEFAULT CURRENT_TIMESTAMP"#,
      message: "Cannot add a column with non-constant default"
    ),
    RawShape(column: #""c" INTEGER GENERATED ALWAYS AS ("k" * 2) STORED"#, message: "cannot add a STORED column"),
    RawShape(column: #""n" INTEGER DEFAULT 0 CHECK ("n" > 0)"#, message: "CHECK constraint failed"),
    // Refused while foreign keys are enforced (§6.15 rule 52).
    RawShape(
      column: #""c" INTEGER DEFAULT 1 REFERENCES "parent" ("id")"#,
      message: "Cannot add a REFERENCES column with non-NULL default value"
    ),
  ]

  @Test(arguments: MigrationDSLTests.rawShapes, [true, false])
  func rawAddColumnThatSQLiteRefusesOnlyOnAPopulatedTable(_ shape: RawShape, strict: Bool) async throws {
    let parent = """
      CREATE TABLE "parent" ("id" INTEGER PRIMARY KEY) STRICT;
      INSERT INTO "parent" ("id") VALUES (1);

      """
    let db = try await MC.database(
      parent + Self.table("empty", strict: strict, populated: false)
        + Self.table("full", strict: strict, populated: true)
    )
    defer { db.close() }
    // A connection `open` configured enforces foreign keys, which the `REFERENCES` shape depends on.
    #expect(try await db.getForeignKeys())

    let refused = await Support.error { try await db.exec(raw: #"ALTER TABLE "full" ADD COLUMN \#(shape.column)"#) }
    #expect(try #require((refused as? LoomError)?.message).contains(shape.message))
    #expect(try await db.tableInfo("full").count == 2)

    try await db.exec(raw: #"ALTER TABLE "empty" ADD COLUMN \#(shape.column)"#)
    // `table_info` leaves generated columns out; the stored text has the column either way.
    #expect(try #require(try await Support.storedSQL("empty", on: db)).contains(shape.column))
  }

  @Test func rawReferencesColumnWithADefaultIsAcceptedInABody() async throws {
    // A body runs with enforcement off (§6.3 rule 17), so SQLite takes the column on a table with rows, and the
    // foreign-key check after the body verifies them (§6.15 rule 52).
    let db = try await MC.database(
      """
      CREATE TABLE "parent" ("id" INTEGER PRIMARY KEY) STRICT;
      INSERT INTO "parent" ("id") VALUES (1);

      """ + Self.table("full", strict: true, populated: true)
    )
    defer { db.close() }
    let step = try await MC.attempt(on: db) { m in
      try await m.execute(.raw(#"ALTER TABLE "full" ADD COLUMN "c" INTEGER DEFAULT 1 REFERENCES "parent" ("id")"#))
    }
    #expect(step.error == nil)
    #expect(try await MC.rows(#"SELECT DISTINCT "c" FROM "full""#, on: db) == ["1"])
  }

  @Test(arguments: [#""c" INTEGER PRIMARY KEY"#, #""c" TEXT UNIQUE"#], [true, false])
  func rawAddColumnThatSQLiteRefusesOnEveryTable(column: String, populated: Bool) async throws {
    let db = try await MC.database(Self.table(strict: true, populated: populated))
    defer { db.close() }
    let refused = await Support.error { try await db.exec(raw: #"ALTER TABLE "t" ADD COLUMN \#(column)"#) }
    #expect((refused as? LoomError)?.sqlite == .error)
    #expect(try await db.tableInfo("t").count == 2)
  }
}
