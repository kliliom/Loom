import Foundation
import Loom
import Testing

/// The Phase 1 part of `LoomORMErrorTests` (`11-errors.md` §3, §11): texts, `description`,
/// `Equatable` and `isBusy`. Mapping of constraint errors is Phase 3.
@Suite struct LoomORMErrorTests {
  private struct Plain: Error {}
  private struct Described: LocalizedError {
    var errorDescription: String? { "described" }
  }
  private enum Status: String, Codable { case draft }
  private struct Users: Codable {
    var users: [String: [String: Status]]
  }
  private struct Wrapper: Codable {
    var ratio: Double
  }

  private static let busy = LoomError.sqlite(5, message: "database is locked")

  /// Every case with its expected case name and text, through an exhaustive switch.
  private func expectation(for error: LoomORMError) -> (name: String, text: String) {
    switch error {
    case .notFound: ("notFound", "User with id 7 was not found.")
    case .staleEntity: ("staleEntity", "User with id 7 was modified by another writer; reload and retry.")
    case .uniqueViolation: ("uniqueViolation", "Unique constraint violated on user(name, email).")
    case .foreignKeyViolation:
      ("foreignKeyViolation", "Foreign key constraint violated: FOREIGN KEY constraint failed.")
    case .notNullViolation: ("notNullViolation", "user.name must not be NULL.")
    case .checkViolation: ("checkViolation", "Check constraint violated: size_max.")
    case .constraintViolation: ("constraintViolation", "Constraint violated: msg.")
    case .unresolvedRelationship:
      ("unresolvedRelationship", "user.authored: no foreign key to user found on the child type.")
    case .ambiguousRelationship:
      (
        "ambiguousRelationship",
        "user.authored: several foreign keys to user on the child type (author_id, editor_id); add @Relation(inverse:)."
      )
    case .unboundQuery: ("unboundQuery", "Query has no database; use db.from(T.self) or fetch(on:).")
    case .schemaMismatch:
      ("schemaMismatch", "Schema differs from the declared models (1 difference(s)):\ntable t is not declared")
    case .migrationFailed: ("migrationFailed", "Migration \"004\" failed: described")
    case .unknownMigrations:
      (
        "unknownMigrations",
        "Database was written by a newer build: it contains migrations this build does not know (005, 006)."
      )
    case .migrationHistoryMismatch:
      (
        "migrationHistoryMismatch",
        "Migration history differs from this build's list: expected \"002\" where the database has \"002b\". A migration that already shipped was renamed, removed or reordered, or a new one was inserted before it."
      )
    case .unmanagedDatabase:
      ("unmanagedDatabase", "Database has tables or other objects but no Loom migration log; Loom did not create it.")
    case .unsupported: ("unsupported", "the message")
    }
  }

  private static let everyCase: [LoomORMError] = [
    .notFound(entity: "User", id: "7"),
    .staleEntity(entity: "User", id: "7"),
    .uniqueViolation(table: "user", columns: ["name", "email"]),
    .foreignKeyViolation(message: "FOREIGN KEY constraint failed"),
    .notNullViolation(table: "user", column: "name"),
    .checkViolation(message: "size_max"),
    .constraintViolation(message: "msg"),
    .unresolvedRelationship(parent: "user", property: "authored"),
    .ambiguousRelationship(parent: "user", property: "authored", candidates: ["author_id", "editor_id"]),
    .unboundQuery,
    .schemaMismatch([.extraTable("t")]),
    .migrationFailed(name: "004", underlying: Described()),
    .unknownMigrations(["005", "006"]),
    .migrationHistoryMismatch(expected: "002", found: "002b"),
    .unmanagedDatabase,
    .unsupported("the message"),
  ]

  @Test func errorDescriptionAndDescriptionOfEveryCase() {
    #expect(Self.everyCase.count == 16)
    for error in Self.everyCase {
      let expected = expectation(for: error)
      #expect(error.errorDescription == expected.text)
      #expect(String(describing: error) == "\(expected.name): \(expected.text)")
      #expect("\(error)" == error.description)
      #expect(error.localizedDescription == expected.text)
    }
  }

  @Test func alternateTexts() {
    #expect(
      LoomORMError.uniqueViolation(table: "user", columns: []).errorDescription == "Unique constraint violated on user."
    )
    #expect(
      LoomORMError.notNullViolation(table: "user", column: "").errorDescription
        == "A NOT NULL constraint was violated on user."
    )
    #expect(
      LoomORMError.migrationFailed(name: Migrator.baselineName, underlying: Described()).errorDescription
        == "Creating the database schema failed: described"
    )
    #expect(
      LoomORMError.migrationFailed(name: Migrator.viewsName, underlying: Described()).errorDescription
        == "Creating the views failed: described"
    )
    #expect(Migrator.baselineName == "_loom_baseline")
    #expect(Migrator.viewsName == "_loom_views")
  }

  @Test func underlyingErrorText() {
    func text(_ underlying: any Error) -> String? {
      LoomORMError.migrationFailed(name: "m", underlying: underlying).errorDescription
    }
    // A `LoomError` is a `LocalizedError` whose description is its message.
    #expect(
      text(LoomError.sqlite(1, message: "duplicate column name: first_name"))
        == "Migration \"m\" failed: duplicate column name: first_name"
    )
    // Not a `LocalizedError`: `String(describing:)`, never `localizedDescription`.
    #expect(text(Plain()) == "Migration \"m\" failed: Plain()")
    #expect(text(CancellationError()) == "Migration \"m\" failed: CancellationError()")
    #expect(
      text(LoomORMError.unsupported("inner")) == "Migration \"m\" failed: inner"
    )
  }

  @Test func codingErrorsPrintTheCaseAndThePathLength() throws {
    func failure<T: Decodable>(_ type: T.Type, _ json: String) -> any Error {
      do {
        _ = try JSONDecoder().decode(type, from: Data(json.utf8))
        return Plain()
      } catch {
        return error
      }
    }
    func text(_ underlying: any Error) -> String? {
      LoomORMError.migrationFailed(name: "m", underlying: underlying).errorDescription
    }
    let sentinel = "S3NTINEL-7f3a"
    let dictionary = failure([String: Status].self, #"{"alice@\#(sentinel).example": "nope"}"#)
    #expect(dictionary is DecodingError)
    #expect(text(dictionary) == "Migration \"m\" failed: DecodingError.dataCorrupted (coding path: 1 component)")
    let nested = failure(Users.self, #"{"users": {"\#(sentinel)-user-key": {"status": "nope"}}}"#)
    #expect(text(nested) == "Migration \"m\" failed: DecodingError.dataCorrupted (coding path: 3 components)")
    let notJSON = failure([String: Status].self, "not json")
    #expect(text(notJSON) == "Migration \"m\" failed: DecodingError.dataCorrupted (coding path: 0 components)")
    let missing = failure(Wrapper.self, "{}")
    #expect(text(missing) == "Migration \"m\" failed: DecodingError.keyNotFound (coding path: 0 components)")
    let mismatch = failure(Wrapper.self, #"{"ratio": "x"}"#)
    #expect(text(mismatch) == "Migration \"m\" failed: DecodingError.typeMismatch (coding path: 1 component)")
    let null = failure([Int].self, "[null]")
    #expect(text(null) == "Migration \"m\" failed: DecodingError.valueNotFound (coding path: 1 component)")

    var encoding: (any Error)?
    do {
      _ = try JSONEncoder().encode(Wrapper(ratio: .nan))
    } catch {
      encoding = error
    }
    let invalid = try #require(encoding)
    #expect(text(invalid) == "Migration \"m\" failed: EncodingError.invalidValue (coding path: 1 component)")

    for error in [dictionary, nested] {
      let wrapped = LoomORMError.migrationFailed(name: "m", underlying: error)
      #expect(String(describing: error).contains(sentinel))
      #expect(!(wrapped.errorDescription ?? "").contains(sentinel))
      #expect(!String(describing: wrapped).contains(sentinel))
      #expect(!wrapped.localizedDescription.contains(sentinel))
    }
  }

  // MARK: schemaMismatch lines

  /// The line of every `SchemaDifference` case, through an exhaustive switch.
  private func line(for difference: SchemaDifference) -> String {
    switch difference {
    case .missingTable(_, presentAs: let old):
      old == nil ? "table t is missing" : "table t is missing; table old exists (rename pending)"
    case .extraTable: "table t is not declared"
    case .missingColumn(table: _, column: _, presentAs: let old):
      old == nil ? "column t.c is missing" : "column t.c is missing; column t.old exists (rename pending)"
    case .extraColumn: "column t.c is not declared"
    case .columnType(table: _, column: _, expected: _, let actual):
      actual.isEmpty ? "column t.c: type none, expected INTEGER" : "column t.c: type TEXT, expected INTEGER"
    case .columnNullability(table: _, column: _, expectedNullable: let nullable):
      nullable ? "column t.c is NOT NULL, expected nullable" : "column t.c is nullable, expected NOT NULL"
    case .columnDefault(table: _, column: _, let expected, let actual):
      "column t.c: default \(actual ?? "none"), expected \(expected ?? "none")"
    case .primaryKey(table: _, expected: _, let actual):
      actual.isEmpty ? "table t: primary key (none), expected (a, b)" : "table t: primary key (a), expected (a, b)"
    case .autoincrement(table: _, let expected):
      expected ? "table t: AUTOINCREMENT is missing" : "table t: AUTOINCREMENT is not declared"
    case .foreignKey: "table t: foreign key: detail"
    case .missingIndex(table: _, columns: _, let unique):
      unique ? "table t: unique index on (a, b) is missing" : "table t: index on (a, b) is missing"
    case .extraIndex: "index name on t is not declared"
    case .indexDefinition: "index name on t: detail"
    case .checks(table: _, expected: _, let actual):
      actual.isEmpty
        ? "table t: checks none, expected CHECK (a > 0), CHECK (b > 0)"
        : "table t: checks CHECK (a > 0), expected CHECK (a > 0), CHECK (b > 0)"
    case .strict(table: _, let expected):
      expected ? "table t is not STRICT, expected STRICT" : "table t is STRICT, expected not STRICT"
    case .withoutRowID(table: _, let expected):
      expected ? "table t is a rowid table, expected WITHOUT ROWID" : "table t is WITHOUT ROWID, expected a rowid table"
    case .missingView: "view v is missing"
    case .extraView: "view v is not declared"
    case .viewColumns: "view v: columns (a), expected (a, b)"
    case .invalidView: "view v does not compile: no such table: main.x"
    case .trigger: "trigger name on t: detail"
    case .virtualTable: "virtual table t: actual, expected expected"
    case .committedMigrations: "Migrations committed earlier in this run and not rolled back: a, b"
    }
  }

  private static let everyDifference: [SchemaDifference] = [
    .missingTable("t", presentAs: nil),
    .missingTable("t", presentAs: "old"),
    .extraTable("t"),
    .missingColumn(table: "t", column: "c", presentAs: nil),
    .missingColumn(table: "t", column: "c", presentAs: "old"),
    .extraColumn(table: "t", column: "c"),
    .columnType(table: "t", column: "c", expected: .integer, actual: "TEXT"),
    .columnType(table: "t", column: "c", expected: .integer, actual: ""),
    .columnNullability(table: "t", column: "c", expectedNullable: false),
    .columnNullability(table: "t", column: "c", expectedNullable: true),
    .columnDefault(table: "t", column: "c", expected: "0", actual: "1"),
    .columnDefault(table: "t", column: "c", expected: nil, actual: "1"),
    .columnDefault(table: "t", column: "c", expected: "0", actual: nil),
    .primaryKey(table: "t", expected: ["a", "b"], actual: ["a"]),
    .primaryKey(table: "t", expected: ["a", "b"], actual: []),
    .autoincrement(table: "t", expected: true),
    .autoincrement(table: "t", expected: false),
    .foreignKey(table: "t", detail: "detail"),
    .missingIndex(table: "t", columns: ["a", "b"], unique: false),
    .missingIndex(table: "t", columns: ["a", "b"], unique: true),
    .extraIndex(table: "t", name: "name"),
    .indexDefinition(table: "t", name: "name", detail: "detail"),
    .checks(table: "t", expected: ["a > 0", "b > 0"], actual: ["a > 0"]),
    .checks(table: "t", expected: ["a > 0", "b > 0"], actual: []),
    .strict(table: "t", expected: true),
    .strict(table: "t", expected: false),
    .withoutRowID(table: "t", expected: true),
    .withoutRowID(table: "t", expected: false),
    .missingView("v"),
    .extraView("v"),
    .viewColumns(view: "v", expected: ["a", "b"], actual: ["a"]),
    .invalidView(view: "v", message: "no such table: main.x"),
    .trigger(table: "t", name: "name", detail: "detail"),
    .virtualTable(table: "t", expected: "expected", actual: "actual"),
    .committedMigrations(["a", "b"]),
  ]

  @Test func schemaMismatchLineOfEveryDifference() {
    for difference in Self.everyDifference {
      let count = if case .committedMigrations = difference { 0 } else { 1 }
      let expected = "Schema differs from the declared models (\(count) difference(s)):\n\(line(for: difference))"
      #expect(LoomORMError.schemaMismatch([difference]).errorDescription == expected)
    }
    #expect(
      LoomORMError.schemaMismatch([
        .checks(table: "t", expected: [], actual: ["a > 0"])
      ]).errorDescription
        == "Schema differs from the declared models (1 difference(s)):\ntable t: checks CHECK (a > 0), expected none"
    )
  }

  @Test func schemaMismatchListsInOrderAndDoesNotCountTheNote() {
    let error = LoomORMError.schemaMismatch([
      .committedMigrations(["a", "b"]), .missingView("v"), .extraTable("t"),
    ])
    #expect(
      error.errorDescription == """
        Schema differs from the declared models (2 difference(s)):
        Migrations committed earlier in this run and not rolled back: a, b
        view v is missing
        table t is not declared
        """
    )
    #expect(error.description.hasPrefix("schemaMismatch: Schema differs"))
  }

  @Test func warningsAreTheDifferencesThatLoseNothing() {
    let warnings = Self.everyDifference.filter(\.isWarning)
    #expect(!warnings.isEmpty)
    #expect(SchemaDifference.extraTable("t").isWarning)
    #expect(SchemaDifference.extraColumn(table: "t", column: "c").isWarning)
    #expect(SchemaDifference.extraIndex(table: "t", name: "i").isWarning)
    #expect(SchemaDifference.missingTable("t", presentAs: nil).isWarning == false)
    #expect(SchemaDifference.columnType(table: "t", column: "c", expected: .text, actual: "BLOB").isWarning == false)
    #expect(Set(Self.everyDifference).count == Self.everyDifference.count)
  }

  // MARK: Equatable and isBusy

  @Test func equatable() {
    for (index, error) in Self.everyCase.enumerated() {
      for (otherIndex, other) in Self.everyCase.enumerated() {
        #expect((error == other) == (index == otherIndex))
      }
    }
    #expect(LoomORMError.notFound(entity: "User", id: "7") != .notFound(entity: "User", id: "8"))
    #expect(LoomORMError.uniqueViolation(table: "t", columns: ["a"]) != .uniqueViolation(table: "t", columns: ["b"]))
    #expect(LoomORMError.schemaMismatch([.extraTable("a")]) != .schemaMismatch([.extraTable("b")]))
    // `migrationFailed` compares `name` and `String(describing: underlying)`.
    #expect(
      LoomORMError.migrationFailed(name: "m", underlying: LoomError.sqlite(5, message: "x"))
        == .migrationFailed(name: "m", underlying: LoomError.sqlite(5, message: "x"))
    )
    #expect(
      LoomORMError.migrationFailed(name: "m", underlying: LoomError.sqlite(5, message: "x"))
        != .migrationFailed(name: "m", underlying: LoomError.sqlite(5, message: "y"))
    )
    #expect(
      LoomORMError.migrationFailed(name: "m", underlying: Described())
        != .migrationFailed(name: "n", underlying: Described())
    )
    #expect(
      LoomORMError.migrationFailed(name: "m", underlying: Described())
        != .migrationFailed(name: "m", underlying: Plain())
    )
    #expect(
      LoomORMError.migrationHistoryMismatch(expected: "a", found: "b")
        != .migrationHistoryMismatch(expected: "a", found: "c")
    )
    #expect(
      LoomORMError.migrationHistoryMismatch(expected: "a", found: "b")
        != .migrationHistoryMismatch(expected: "c", found: "b")
    )
  }

  @Test func isBusy() {
    #expect(LoomORMError.isBusy(Self.busy))
    // With an extended code: SQLITE_BUSY_SNAPSHOT (5 | 2 << 8) and SQLITE_BUSY_TIMEOUT (5 | 3 << 8).
    #expect(LoomORMError.isBusy(LoomError.sqlite(517, message: "database is locked")))
    #expect(LoomORMError.isBusy(LoomError.sqlite(773, message: "database is locked")))
    #expect(LoomORMError.isBusy(LoomORMError.migrationFailed(name: "m", underlying: Self.busy)))

    let constraint = LoomError.sqlite(19, message: "UNIQUE constraint failed: t.a")
    #expect(LoomORMError.isBusy(constraint) == false)
    #expect(LoomORMError.isBusy(LoomORMError.migrationFailed(name: "m", underlying: constraint)) == false)
    // One level only.
    let nested = LoomORMError.migrationFailed(
      name: "outer",
      underlying: LoomORMError.migrationFailed(name: "inner", underlying: Self.busy)
    )
    #expect(LoomORMError.isBusy(nested) == false)
    #expect(LoomORMError.isBusy(CancellationError()) == false)
    #expect(LoomORMError.isBusy(Plain()) == false)
    #expect(LoomORMError.isBusy(LoomORMError.unmanagedDatabase) == false)
    #expect(LoomORMError.isBusy(LoomError.core(.typeMappingFailed, message: "m")) == false)
  }
}
