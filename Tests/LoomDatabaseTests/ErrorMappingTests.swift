import Foundation
@_spi(Testing) import LoomCore
import LoomTesting
import Testing

@testable import Loom

/// What `ErrorMappingTests` and `ErrorPropagationTests` share.
@DatabaseActor
enum ErSupport {
  /// The value no text may repeat (`11-errors.md` §11, "No column values in texts").
  static let sentinel = "S3NTINEL-7f3a"
  /// SQLite's one text for every foreign-key failure (`11` §6.1 rule 3).
  static let foreignKeyMessage = "FOREIGN KEY constraint failed"

  static func migrator(_ tables: [any TableRecord.Type], views: [any ViewRecord.Type] = []) -> Migrator {
    Migrator(migrations: [], schema: Schema(tables: tables, views: views))
  }

  /// An in-memory database whose tables the migrator created from the models.
  static func migrated(_ tables: any TableRecord.Type..., views: [any ViewRecord.Type] = []) async throws -> Database {
    try await Support.memory(migrator(tables, views: views))
  }

  /// An in-memory database opened by Loom without a migrator, so that nothing is validated, holding `ddl`.
  static func raw(_ ddl: String...) async throws -> Database {
    let db = try await Support.memory()
    for statement in ddl {
      try await db.exec(raw: statement)
    }
    return db
  }

  /// The `LoomError` of a statement executed through the raw LoomCore path.
  static func rawError(_ sql: String, on db: Database) async -> LoomError? {
    await Support.error { try await db.exec(raw: sql) } as? LoomError
  }

  /// The `LoomORMError` `body` throws; `nil` when it throws nothing or another type.
  static func ormError(_ body: () async throws -> Void) async -> LoomORMError? {
    await Support.error(of: body) as? LoomORMError
  }

  /// The three texts of an error that end up in logs.
  static func texts(of error: any Error) -> [String] {
    [
      (error as? any LocalizedError)?.errorDescription ?? "",
      String(describing: error),
      error.localizedDescription,
    ]
  }

  // MARK: Raw DDL

  static let named = #"CREATE TABLE "t" ("id" INTEGER PRIMARY KEY, "name" TEXT NOT NULL) STRICT"#
  static let namedIndex = #"CREATE UNIQUE INDEX "t_lower_name" ON "t" (lower("name"))"#
  static let spaced = #"CREATE TABLE "my table" ("id" INTEGER PRIMARY KEY, "a""b" TEXT NOT NULL UNIQUE) STRICT"#
  static let dotted = #"CREATE TABLE "a.b" ("id" INTEGER PRIMARY KEY, "c" TEXT NOT NULL UNIQUE) STRICT"#
  static let u7 =
    #"CREATE TABLE "u7" ("id" INTEGER PRIMARY KEY, "last, first" TEXT NOT NULL, "x.y" TEXT NOT NULL) STRICT"#
  static let u7Index = #"CREATE UNIQUE INDEX "u7_names" ON "u7" ("last, first", "x.y")"#
  static let u5 = #"CREATE TABLE "u5" ("id" INTEGER PRIMARY KEY, "name" TEXT NOT NULL, "kind" TEXT NOT NULL) STRICT"#
  static let u5Index = #"CREATE UNIQUE INDEX "u5.mixed, idx" ON "u5" (lower("name"), "kind")"#
  static let n1 = #"CREATE TABLE "n1" ("id" INTEGER PRIMARY KEY, "we.ird" TEXT NOT NULL) STRICT"#
  static let note =
    #"CREATE TABLE "er_note" ("id" INTEGER PRIMARY KEY, "body" TEXT NOT NULL, "tag" TEXT NOT NULL) STRICT"#
  static let deferred = """
    CREATE TABLE "er_deferred" ("id" INTEGER PRIMARY KEY, "parent_id" INTEGER NOT NULL \
    REFERENCES "er_parent" ("id") DEFERRABLE INITIALLY DEFERRED) STRICT
    """
  static let sized = """
    CREATE TABLE "er_sized" ("id" INTEGER PRIMARY KEY, "size" INTEGER NOT NULL, \
    CONSTRAINT "size_max" CHECK ("size" < 1000)) STRICT
    """
  static let strict = #"CREATE TABLE "er_strict" ("id" INTEGER PRIMARY KEY, "amount" INTEGER NOT NULL) STRICT"#
  static let guarded = #"CREATE TABLE "er_guarded" ("id" INTEGER PRIMARY KEY, "name" TEXT NOT NULL) STRICT"#
  static let audit = """
    CREATE TABLE "er_audit" ("id" INTEGER PRIMARY KEY, "tag" TEXT UNIQUE, "note" TEXT NOT NULL) STRICT
    """
  static let secret = """
    CREATE TABLE "er_secret" ("id" INTEGER PRIMARY KEY, "token" TEXT NOT NULL UNIQUE, \
    "code" TEXT NOT NULL CHECK (length("code") < 5), "memo" TEXT NOT NULL) STRICT
    """

  /// A trigger on `er_guarded` that runs `action` for rows named `name`.
  static func guardTrigger(_ timing: String = "BEFORE INSERT", name: String, _ action: String) -> String {
    """
    CREATE TRIGGER "er_guard_\(name)" \(timing) ON "er_guarded" WHEN NEW."name" = '\(name)' BEGIN \(action); END
    """
  }
}

/// The mapping of constraint failures (`11-errors.md` §6.1, §6.2; §11 `ErrorMappingTests`). The clauses that go
/// through bulk `Query.update` and `Query.delete` are Phase 4. `isBusy(_:)` is covered by `ErrorTests.isBusy`.
@DatabaseActor
@Suite struct ErrorMappingTests {
  // MARK: UNIQUE and PRIMARY KEY

  /// `11` §6.1 rule 3: `UNIQUE` on one column.
  @Test func uniqueOnOneColumn() async throws {
    let db = try await ErSupport.migrated(ErUser.self)
    defer { db.close() }
    _ = try await db.insert(ErUser.Draft(email: "ada@example.com"))

    let error = await ErSupport.ormError { _ = try await db.insert(ErUser.Draft(email: "ada@example.com")) }
    #expect(error == .uniqueViolation(table: "user", columns: ["email"]))
    #expect(error?.errorDescription == "Unique constraint violated on user(email).")
    #expect(try await Support.count("user", on: db) == 1)
  }

  /// `11` §2 requirement 2, §6.2: every row write of `04` §3 maps, with `table = T.tableName`.
  @Test func everyRowWriteMaps() async throws {
    let db = try await ErSupport.migrated(ErUser.self)
    defer { db.close() }
    let ada = try await db.insert(ErUser.Draft(email: "ada@example.com"))
    let bob = try await db.insert(ErUser.Draft(email: "bob@example.com"))
    let expected = LoomORMError.uniqueViolation(table: "user", columns: ["email"])
    let clash = ErUser(id: 7, email: ada.email)
    var renamed = bob
    renamed.email = ada.email

    #expect(await ErSupport.ormError { _ = try await db.insert(ErUser.Draft(email: ada.email)) } == expected)
    #expect(await ErSupport.ormError { _ = try await db.insert(clash) } == expected)
    let batch = [ErUser.Draft(email: "eve@example.com"), ErUser.Draft(email: ada.email)]
    #expect(await ErSupport.ormError { _ = try await db.insert(contentsOf: batch) } == expected)
    #expect(await ErSupport.ormError { _ = try await db.update(renamed) } == expected)
    #expect(await ErSupport.ormError { _ = try await db.update(bob.id) { $0.email = .set(ada.email) } } == expected)
    #expect(await ErSupport.ormError { _ = try await db.upsert(clash) } == expected)
    #expect(await ErSupport.ormError { _ = try await db.upsert(renamed) } == expected)
    #expect(await ErSupport.ormError { _ = try await db.save(clash) } == expected)
    // `insertIfAbsent` skips the conflict that the others report (`11` §7).
    #expect(try await db.insertIfAbsent(ErUser.Draft(email: ada.email)) == nil)

    #expect(
      try await Support.strings(#"SELECT "email" FROM "user" ORDER BY "id""#, on: db)
        == ["ada@example.com", "bob@example.com"]
    )
  }

  /// `11` §6.1 rule 3: a composite `UNIQUE (a, b)` reports its columns in declaration order.
  @Test func compositeUnique() async throws {
    let db = try await ErSupport.migrated(ErPair.self)
    defer { db.close() }
    _ = try await db.insert(ErPair.Draft(a: 1, b: 2))
    _ = try await db.insert(ErPair.Draft(a: 2, b: 1))

    let error = await ErSupport.ormError { _ = try await db.insert(ErPair.Draft(a: 1, b: 2)) }
    #expect(error == .uniqueViolation(table: "er_pair", columns: ["a", "b"]))
    #expect(error?.errorDescription == "Unique constraint violated on er_pair(a, b).")
  }

  /// `11` §6.1 rule 2: a duplicate `INTEGER PRIMARY KEY` carries `.constraintPrimaryKey` and is a unique violation.
  @Test func integerPrimaryKeyDuplicate() async throws {
    let db = try await ErSupport.migrated(ErParent.self)
    defer { db.close() }
    let row = ErParent(id: 1, name: "a")
    _ = try await db.insert(row)

    let error = await ErSupport.ormError { _ = try await db.insert(row) }
    #expect(error == .uniqueViolation(table: "er_parent", columns: ["id"]))
    let raw = await ErSupport.rawError(#"INSERT INTO "er_parent" ("id", "name") VALUES (1, 'b')"#, on: db)
    #expect(raw?.sqliteExtended == .constraintPrimaryKey)
    #expect(raw?.message == "UNIQUE constraint failed: er_parent.id")
  }

  /// `11` §6.1 rule 3: a duplicate `BLOB PRIMARY KEY` (a `UUID` key).
  @Test func blobPrimaryKeyDuplicate() async throws {
    let db = try await ErSupport.migrated(File.self)
    defer { db.close() }
    let file = try await db.insert(File.Draft(path: "/a"))

    let error = await ErSupport.ormError { _ = try await db.insert(File(id: file.id, path: "/b")) }
    #expect(error == .uniqueViolation(table: "file", columns: ["id"]))
    let draft = await ErSupport.ormError { _ = try await db.insert(File.Draft(id: file.id, path: "/c")) }
    #expect(draft == .uniqueViolation(table: "file", columns: ["id"]))
  }

  /// `11` §6.1 rule 3: a duplicate composite key of a `WITHOUT ROWID` table reports both key columns.
  @Test func withoutRowIDCompositePrimaryKeyDuplicate() async throws {
    let db = try await ErSupport.migrated(ErEdge.self)
    defer { db.close() }
    _ = try await db.insert(ErEdge(source: 1, target: 2, weight: 0))
    _ = try await db.insert(ErEdge(source: 2, target: 1, weight: 0))

    let error = await ErSupport.ormError { _ = try await db.insert(ErEdge(source: 1, target: 2, weight: 5)) }
    #expect(error == .uniqueViolation(table: "er_edge", columns: ["source", "target"]))
  }

  /// `11` §6.1 rule 4 step 2: a unique index with an expression is reported by its name; the table is the argument.
  @Test func uniqueExpressionIndex() async throws {
    let db = try await ErSupport.raw(ErSupport.named, ErSupport.namedIndex)
    defer { db.close() }
    _ = try await db.insert(ErNamed.Draft(name: "Ada"))

    let error = await ErSupport.ormError { _ = try await db.insert(ErNamed.Draft(name: "ADA")) }
    #expect(error == .uniqueViolation(table: "t", columns: []))
    #expect(error?.errorDescription == "Unique constraint violated on t.")
    let raw = await ErSupport.rawError(#"INSERT INTO "t" ("name") VALUES ('ada')"#, on: db)
    #expect(raw?.message == "UNIQUE constraint failed: index 't_lower_name'")
    #expect(raw?.sqliteExtended == .constraintUnique)
  }

  /// `11` §6.1 rule 4: SQLite reports names unquoted and unescaped, and no unquoting is attempted.
  @Test func quotedTableAndColumnNames() async throws {
    let db = try await ErSupport.raw(ErSupport.spaced)
    defer { db.close() }
    _ = try await db.insert(ErSpaced.Draft(value: "x"))

    let error = await ErSupport.ormError { _ = try await db.insert(ErSpaced.Draft(value: "x")) }
    #expect(error == .uniqueViolation(table: "my table", columns: ["a\"b"]))

    let raw = await ErSupport.rawError(#"INSERT INTO "my table" ("a""b") VALUES (NULL)"#, on: db)
    #expect(raw?.message == #"NOT NULL constraint failed: my table.a"b"#)
    #expect(
      LoomORMError.constraintError(from: try #require(raw), table: "my table")
        == .notNullViolation(table: "my table", column: "a\"b")
    )
  }

  /// `11` §6.1 rule 4: a table name with a dot mis-parses, because the table ends at the first dot. Pinned.
  @Test func tableNameContainingADot() async throws {
    let db = try await ErSupport.raw(ErSupport.dotted)
    defer { db.close() }
    _ = try await db.insert(ErDotted.Draft(c: "x"))

    let error = await ErSupport.ormError { _ = try await db.insert(ErDotted.Draft(c: "x")) }
    #expect(error == .uniqueViolation(table: "a", columns: ["b.c"]))

    let raw = await ErSupport.rawError(#"INSERT INTO "a.b" ("c") VALUES (NULL)"#, on: db)
    #expect(raw?.message == "NOT NULL constraint failed: a.b.c")
    #expect(
      LoomORMError.constraintError(from: try #require(raw), table: "a.b")
        == .notNullViolation(table: "a", column: "b.c")
    )
  }

  /// `11` §6.1 rule 4: the parse order. A column name with a comma and one with a dot survive; an index name with
  /// both is recognised before any splitting; a `NOT NULL` item is split at its first dot.
  @Test func parseOrder() async throws {
    let db = try await ErSupport.raw(ErSupport.u7, ErSupport.u7Index, ErSupport.u5, ErSupport.u5Index, ErSupport.n1)
    defer { db.close() }

    _ = try await db.insert(ErU7.Draft(lastFirst: "a", xy: "b"))
    let u7 = await ErSupport.ormError { _ = try await db.insert(ErU7.Draft(lastFirst: "a", xy: "b")) }
    #expect(u7 == .uniqueViolation(table: "u7", columns: ["last, first", "x.y"]))
    let rawU7 = await ErSupport.rawError(#"INSERT INTO "u7" ("last, first", "x.y") VALUES ('a', 'b')"#, on: db)
    #expect(rawU7?.message == "UNIQUE constraint failed: u7.last, first, u7.x.y")

    _ = try await db.insert(ErU5.Draft(name: "Ada", kind: "k"))
    let u5 = await ErSupport.ormError { _ = try await db.insert(ErU5.Draft(name: "ADA", kind: "k")) }
    #expect(u5 == .uniqueViolation(table: "u5", columns: []))
    let rawU5 = await ErSupport.rawError(#"INSERT INTO "u5" ("name", "kind") VALUES ('ada', 'k')"#, on: db)
    #expect(rawU5?.message == "UNIQUE constraint failed: index 'u5.mixed, idx'")
    // The table is the argument: nothing in the message names it.
    #expect(
      LoomORMError.constraintError(from: try #require(rawU5), table: "other")
        == .uniqueViolation(table: "other", columns: [])
    )

    let n1 = await ErSupport.ormError { _ = try await db.insert(ErN1.Draft(weird: nil)) }
    #expect(n1 == .notNullViolation(table: "n1", column: "we.ird"))
    #expect(n1?.errorDescription == "n1.we.ird must not be NULL.")
  }

  /// `11` §6.1 rule 5: a text that does not fit leaves the case alone and yields the `table` argument. No public
  /// path builds a `LoomError` with an extended code, so the parse steps are called directly.
  @Test func textsThatDoNotFit() {
    let unfit = ["UNIQUE constraint failed: nodot", "UNIQUE constraint failed: t., t.b", "nodot", "t.a, t.b", ""]
    for message in unfit + [
      "UNIQUE constraint failed: .a", "UNIQUE constraint failed: t.", "UNIQUE constraint failed: ",
    ] {
      let parsed = LoomORMError.parseUnique(message, table: "arg")
      #expect(parsed.table == "arg", "\(message)")
      #expect(parsed.columns == [], "\(message)")
      for code in [SQLiteExtendedResultCode.constraintUnique, .constraintPrimaryKey] {
        #expect(
          LoomORMError.constraintError(extended: code, message: message, table: "arg")
            == .uniqueViolation(table: "arg", columns: [])
        )
      }
    }

    let unfitNotNull = [
      "NOT NULL constraint failed: nodot", "NOT NULL constraint failed: .a", "NOT NULL constraint failed: t.",
      "t.a", "",
    ]
    for message in unfitNotNull {
      let parsed = LoomORMError.parseNotNull(message, table: "arg")
      #expect(parsed.table == "arg", "\(message)")
      #expect(parsed.column == "", "\(message)")
      let error = LoomORMError.constraintError(extended: .constraintNotNull, message: message, table: "arg")
      #expect(error == .notNullViolation(table: "arg", column: ""))
      #expect(error.errorDescription == "A NOT NULL constraint was violated on arg.")
    }

    // The texts that do fit, through the same steps.
    let unique = LoomORMError.parseUnique("UNIQUE constraint failed: t.a, t.b", table: "arg")
    #expect(unique.table == "t")
    #expect(unique.columns == ["a", "b"])
    let notNull = LoomORMError.parseNotNull("NOT NULL constraint failed: t.a", table: "arg")
    #expect(notNull.table == "t")
    #expect(notNull.column == "a")
    // A message of another kind under a code: the code selects the case (`11` §2 requirement 4).
    #expect(
      LoomORMError.constraintError(extended: .constraintCheck, message: "odd", table: "arg")
        == .checkViolation(message: "odd")
    )
  }

  // MARK: NOT NULL

  /// `11` §6.1 rule 3: `NOT NULL`, reached through an optional property over a non-null column, by an insert and
  /// by a patch.
  @Test func notNull() async throws {
    let db = try await ErSupport.raw(ErSupport.note)
    defer { db.close() }
    let expected = LoomORMError.notNullViolation(table: "er_note", column: "body")

    let inserted = await ErSupport.ormError { _ = try await db.insert(ErNote.Draft(body: nil, tag: "x")) }
    #expect(inserted == expected)
    #expect(inserted?.errorDescription == "er_note.body must not be NULL.")

    let row = try await db.insert(ErNote.Draft(body: "text", tag: "x"))
    #expect(await ErSupport.ormError { _ = try await db.update(row.id) { $0.body = .set(nil) } } == expected)
    var cleared = row
    cleared.body = nil
    #expect(await ErSupport.ormError { _ = try await db.update(cleared) } == expected)
    #expect(await ErSupport.ormError { _ = try await db.upsert(cleared) } == expected)
    // `insertIfAbsent` skips a uniqueness conflict and nothing else (`11` §7).
    #expect(await ErSupport.ormError { _ = try await db.insertIfAbsent(ErNote.Draft(body: nil, tag: "y")) } == expected)
    #expect(try await db.require(ErNote.self, id: row.id) == row)
    #expect(try await Support.count("er_note", on: db) == 1)
  }

  // MARK: Foreign keys

  /// `11` §6.1 rule 2: a child row without a parent fails the insert itself.
  @Test func immediateForeignKeyViolationOnInsert() async throws {
    let db = try await ErSupport.migrated(ErParent.self, ErRestricted.self)
    defer { db.close() }

    let error = await ErSupport.ormError { _ = try await db.insert(ErRestricted.Draft(parentID: 99)) }
    #expect(error == .foreignKeyViolation(message: ErSupport.foreignKeyMessage))
    #expect(error?.errorDescription == "Foreign key constraint violated: FOREIGN KEY constraint failed.")
    let raw = await ErSupport.rawError(#"INSERT INTO "er_restricted" ("parent_id") VALUES (99)"#, on: db)
    #expect(raw?.sqliteExtended == .constraintForeignKey)
    #expect(try await Support.count("er_restricted", on: db) == 0)
  }

  /// `11` §6.1 rule 2, `RESTRICT`: SQLite reports the trigger code with the foreign-key text, and the message rule
  /// maps it. The raw path shows `.constraintTrigger`, so this fails if that rule is dropped.
  @Test func restrictOnParentDeleteAndKeyUpdate() async throws {
    let db = try await ErSupport.migrated(ErParent.self, ErRestricted.self)
    defer { db.close() }
    let parent = try await db.insert(ErParent.Draft(name: "p"))
    _ = try await db.insert(ErRestricted.Draft(parentID: parent.id))
    let expected = LoomORMError.foreignKeyViolation(message: ErSupport.foreignKeyMessage)

    #expect(await ErSupport.ormError { _ = try await db.delete(parent) } == expected)
    #expect(await ErSupport.ormError { _ = try await db.delete(ErParent.self, id: parent.id) } == expected)
    #expect(await ErSupport.ormError { _ = try await db.delete(ErParent.self, ids: [parent.id]) } == expected)
    let rawDelete = try #require(await ErSupport.rawError(#"DELETE FROM "er_parent" WHERE "id" = 1"#, on: db))
    #expect(rawDelete.sqliteExtended == .constraintTrigger)
    #expect(rawDelete.message == ErSupport.foreignKeyMessage)
    #expect(LoomORMError.constraintError(from: rawDelete, table: "er_parent") == expected)

    // No row write of Loom assigns a key, so the key update is a raw statement whose error is mapped.
    let rawUpdate = try #require(await ErSupport.rawError(#"UPDATE "er_parent" SET "id" = 2 WHERE "id" = 1"#, on: db))
    #expect(rawUpdate.sqliteExtended == .constraintTrigger)
    #expect(rawUpdate.message == ErSupport.foreignKeyMessage)
    #expect(LoomORMError.constraintError(from: rawUpdate, table: "er_parent") == expected)

    #expect(try await db.require(ErParent.self, id: parent.id) == parent)
  }

  /// `11` §6.1 rule 2: under `NO ACTION` the same failures carry the foreign-key code.
  @Test func noActionOnParentDelete() async throws {
    let db = try await ErSupport.migrated(ErParent.self, ErNoAction.self)
    defer { db.close() }
    let parent = try await db.insert(ErParent.Draft(name: "p"))
    _ = try await db.insert(ErNoAction.Draft(parentID: parent.id))
    let expected = LoomORMError.foreignKeyViolation(message: ErSupport.foreignKeyMessage)

    #expect(await ErSupport.ormError { _ = try await db.delete(parent) } == expected)
    let rawDelete = await ErSupport.rawError(#"DELETE FROM "er_parent" WHERE "id" = 1"#, on: db)
    #expect(rawDelete?.sqliteExtended == .constraintForeignKey)
    #expect(rawDelete?.message == ErSupport.foreignKeyMessage)
    let rawUpdate = await ErSupport.rawError(#"UPDATE "er_parent" SET "id" = 2 WHERE "id" = 1"#, on: db)
    #expect(rawUpdate?.sqliteExtended == .constraintForeignKey)
    #expect(try await Support.count("er_parent", on: db) == 1)
  }

  /// `11` §6.2: a deferred foreign key fails LoomCore's `COMMIT` inside `write {}` and that error propagates
  /// unmapped; outside a scope the autocommit statement fails itself and is mapped.
  @Test func deferredForeignKeyViolation() async throws {
    let db = try await ErSupport.migrated(ErParent.self)
    defer { db.close() }
    try await db.exec(raw: ErSupport.deferred)

    let (scoped, statements) = await db.recordingExecutedSQL {
      await Support.error {
        try await db.write { db in
          // The statement itself succeeds: the check waits for the commit.
          let row = try await db.insert(ErDeferred.Draft(parentID: 99))
          #expect(row.parentID == 99)
        }
      }
    }
    #expect(!(scoped is LoomORMError))
    let loom = try #require(scoped as? LoomError)
    #expect(loom.sqlite == .constraint)
    #expect(loom.sqliteExtended == .constraintForeignKey)
    #expect(loom.message == ErSupport.foreignKeyMessage)
    #expect(
      statements == [
        "BEGIN IMMEDIATE TRANSACTION", ErDeferred.insertSQL, "COMMIT TRANSACTION", "ROLLBACK TRANSACTION",
      ]
    )
    #expect(db.isInTransaction == false)
    #expect(try await Support.count("er_deferred", on: db) == 0)

    let bare = await ErSupport.ormError { _ = try await db.insert(ErDeferred.Draft(parentID: 99)) }
    #expect(bare == .foreignKeyViolation(message: ErSupport.foreignKeyMessage))
    #expect(try await Support.count("er_deferred", on: db) == 0)

    // A parent that arrives before the commit satisfies the constraint.
    try await db.write { db in
      _ = try await db.insert(ErDeferred.Draft(parentID: 5))
      _ = try await db.insert(ErParent(id: 5, name: "late"))
    }
    #expect(try await Support.count("er_deferred", on: db) == 1)
  }

  // MARK: CHECK

  /// `11` §6.1 rule 7: SQLite's texts for a failed `CHECK`, pinned (measured on 3.54.0). Each check is violated by
  /// an insert and by updates of a row, with the same case and message. The bulk `Query.update` clauses are
  /// Phase 4.
  @Test func check() async throws {
    // A named check reports its name.
    let raw = try await ErSupport.raw(ErSupport.sized)
    defer { raw.close() }
    let named = LoomORMError.checkViolation(message: "size_max")
    #expect(await ErSupport.ormError { _ = try await raw.insert(ErSized.Draft(size: 1000)) } == named)
    var sized = try await raw.insert(ErSized.Draft(size: 1))
    #expect(await ErSupport.ormError { _ = try await raw.update(sized.id) { $0.size = .set(1000) } } == named)
    sized.size = 2000
    #expect(await ErSupport.ormError { _ = try await raw.update(sized) } == named)
    #expect(named.errorDescription == "Check constraint violated: size_max.")

    let db = try await ErSupport.migrated(ErLabelled.self, ErBox.self, ErRange.self)
    defer { db.close() }

    // An entry that starts with a function reports the expression as written.
    let function = LoomORMError.checkViolation(message: #"length("label") > 0"#)
    #expect(await ErSupport.ormError { _ = try await db.insert(ErLabelled.Draft(label: "")) } == function)
    var labelled = try await db.insert(ErLabelled.Draft(label: "x"))
    #expect(await ErSupport.ormError { _ = try await db.update(labelled.id) { $0.label = .set("") } } == function)
    labelled.label = ""
    #expect(await ErSupport.ormError { _ = try await db.update(labelled) } == function)
    #expect(await ErSupport.ormError { _ = try await db.upsert(labelled) } == function)

    // An entry that starts with a quoted column reports that identifier alone.
    let identifier = LoomORMError.checkViolation(message: "size")
    #expect(await ErSupport.ormError { _ = try await db.insert(ErBox.Draft(size: -1)) } == identifier)
    let box = try await db.insert(ErBox.Draft(size: 1))
    #expect(await ErSupport.ormError { _ = try await db.update(box.id) { $0.size = .set(-1) } } == identifier)

    // Two entries that start with the same column give the same message, whichever fails.
    let range = try await db.insert(ErRange.Draft(size: 1))
    for size in [-1, 1000] {
      #expect(await ErSupport.ormError { _ = try await db.insert(ErRange.Draft(size: size)) } == identifier)
      #expect(await ErSupport.ormError { _ = try await db.update(range.id) { $0.size = .set(size) } } == identifier)
    }
    #expect(try await db.require(ErRange.self, id: range.id).size == 1)
    #expect(try await Support.count("er_range", on: db) == 1)
  }

  // MARK: Datatype

  /// `11` §6.1 rule 3: text in an `INTEGER` column of a `STRICT` table is `SQLITE_CONSTRAINT_DATATYPE` and maps to
  /// the general case with SQLite's message.
  @Test func strictDatatypeMismatch() async throws {
    let db = try await ErSupport.raw(ErSupport.strict)
    defer { db.close() }
    let expected = LoomORMError.constraintViolation(
      message: "cannot store TEXT value in INTEGER column er_strict.amount"
    )

    #expect(await ErSupport.ormError { _ = try await db.insert(ErStrict.Draft(amount: "abc")) } == expected)
    #expect(
      expected.errorDescription == "Constraint violated: cannot store TEXT value in INTEGER column er_strict.amount."
    )
    let raw = await ErSupport.rawError(#"INSERT INTO "er_strict" ("amount") VALUES ('abc')"#, on: db)
    #expect(raw?.sqliteExtended == .constraintDatatype)
    #expect(try await Support.count("er_strict", on: db) == 0)
  }

  /// `11` §6.1 rule 6: text that is not an integer, written into a rowid alias, is `SQLITE_MISMATCH` on `STRICT`
  /// and ordinary tables, for `INSERT` and `UPDATE`. It is no constraint error and is not mapped.
  @Test func textIntoARowIDAliasIsNotMapped() async throws {
    for suffix in [" STRICT", ""] {
      let db = try await ErSupport.raw(
        #"CREATE TABLE "er_text_key" ("id" INTEGER PRIMARY KEY, "label" TEXT NOT NULL)"# + suffix
      )
      defer { db.close() }
      try await db.exec(raw: #"INSERT INTO "er_text_key" ("id", "label") VALUES (1, 'one')"#)

      let statements = [
        #"INSERT INTO "er_text_key" ("id", "label") VALUES ('abc', 'x')"#,
        #"UPDATE "er_text_key" SET "id" = 'abc' WHERE "id" = 1"#,
      ]
      for sql in statements {
        let raw = try #require(await ErSupport.rawError(sql, on: db), "\(sql)\(suffix)")
        #expect(raw.sqlite == .mismatch)
        #expect(raw.message == "datatype mismatch")
        #expect(LoomORMError.constraintError(from: raw, table: "er_text_key") == nil)
      }

      // Through a row write the same error propagates as LoomCore's.
      let written = await Support.error { _ = try await db.insert(ErTextKey(id: "abc", label: "x")) }
      #expect(!(written is LoomORMError))
      #expect((written as? LoomError)?.sqlite == .mismatch)
      #expect(try await Support.count("er_text_key", on: db) == 1)
    }
  }

  // MARK: Triggers

  /// `11` §6.1 rule 2: a `RAISE` in a user trigger is `.constraintViolation` with the trigger's message, except for
  /// the one message that SQLite uses for `RESTRICT`.
  @Test func raiseInATrigger() async throws {
    let db = try await ErSupport.raw(
      ErSupport.guarded,
      ErSupport.guardTrigger(name: "abort", "SELECT RAISE(ABORT, 'msg')"),
      ErSupport.guardTrigger(name: "fail", "SELECT RAISE(FAIL, 'failed')"),
      ErSupport.guardTrigger(name: "fk", "SELECT RAISE(ABORT, 'FOREIGN KEY constraint failed')")
    )
    defer { db.close() }

    let abort = await ErSupport.ormError { _ = try await db.insert(ErGuarded.Draft(name: "abort")) }
    #expect(abort == .constraintViolation(message: "msg"))
    #expect(abort?.errorDescription == "Constraint violated: msg.")
    let fail = await ErSupport.ormError { _ = try await db.insert(ErGuarded.Draft(name: "fail")) }
    #expect(fail == .constraintViolation(message: "failed"))
    let foreignKey = await ErSupport.ormError { _ = try await db.insert(ErGuarded.Draft(name: "fk")) }
    #expect(foreignKey == .foreignKeyViolation(message: ErSupport.foreignKeyMessage))

    for name in ["abort", "fk"] {
      let raw = await ErSupport.rawError(#"INSERT INTO "er_guarded" ("name") VALUES ('\#(name)')"#, on: db)
      #expect(raw?.sqliteExtended == .constraintTrigger)
    }
    #expect(try await Support.count("er_guarded", on: db) == 0)
  }

  /// `11` §6.1 rule 4: when a trigger's write to another table fails, the parsed table is the one that failed,
  /// not the `table` argument.
  @Test func triggerWritingAnotherTable() async throws {
    let db = try await ErSupport.raw(
      ErSupport.guarded,
      ErSupport.audit,
      ErSupport.guardTrigger(
        "AFTER INSERT",
        name: "dup",
        #"INSERT INTO "er_audit" ("tag", "note") VALUES ('fixed', 'n')"#
      ),
      ErSupport.guardTrigger(
        "AFTER INSERT",
        name: "null",
        #"INSERT INTO "er_audit" ("tag", "note") VALUES (NULL, NULL)"#
      )
    )
    defer { db.close() }
    _ = try await db.insert(ErGuarded.Draft(name: "dup"))

    let unique = await ErSupport.ormError { _ = try await db.insert(ErGuarded.Draft(name: "dup")) }
    #expect(unique == .uniqueViolation(table: "er_audit", columns: ["tag"]))
    let notNull = await ErSupport.ormError { _ = try await db.insert(ErGuarded.Draft(name: "null")) }
    #expect(notNull == .notNullViolation(table: "er_audit", column: "note"))
    #expect(try await Support.count("er_guarded", on: db) == 1)
    #expect(try await Support.count("er_audit", on: db) == 1)
  }

  // MARK: What is not mapped

  private struct Plain: Error {}

  /// `11` §6.1 rule 1: `nil` for a `LoomError` that is no constraint failure and for another error type.
  @Test func nilForBusyAndForOtherErrors() {
    #expect(LoomORMError.constraintError(from: LoomError.sqlite(5, message: "database is locked"), table: "t") == nil)
    #expect(LoomORMError.constraintError(from: LoomError.sqlite(517, message: "database is locked"), table: "t") == nil)
    #expect(LoomORMError.constraintError(from: LoomError.core(.typeMappingFailed, message: "m"), table: "t") == nil)
    #expect(LoomORMError.constraintError(from: CancellationError(), table: "t") == nil)
    #expect(LoomORMError.constraintError(from: Plain(), table: "t") == nil)
    // A `LoomORMError` is not mapped a second time.
    #expect(LoomORMError.constraintError(from: LoomORMError.checkViolation(message: "m"), table: "t") == nil)
  }

  /// `11` §6.1 rule 2: a constraint error built without an extended code is classified by its primary code alone.
  @Test func constraintErrorWithoutAnExtendedCode() {
    for message in ["UNIQUE constraint failed: t.a", "NOT NULL constraint failed: t.a", ErSupport.foreignKeyMessage] {
      // 2067 is reduced to the primary code by `LoomError.sqlite(_:message:)`.
      for code: Int32 in [19, 2067] {
        let error = LoomError.sqlite(code, message: message)
        #expect(error.sqliteExtended == nil)
        #expect(LoomORMError.constraintError(from: error, table: "t") == .constraintViolation(message: message))
      }
    }
  }
}
