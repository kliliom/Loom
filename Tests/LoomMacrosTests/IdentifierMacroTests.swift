import XCTest

/// Key declaration forms (`02-identifiers.md` §4, §6.3, §6.4, §11).
final class IdentifierMacroTests: XCTestCase {
  /// The `User` expansion of `02` §4.3.
  func testRawIDIntGeneratesEntityIDAndRowidFlag() {
    let expansion = expand(
      ##"""
      @Table
      struct User {
        typealias RawID = Int
        var id: ID
        var name: String
      }
      """##
    )
    assertContains(
      expansion,
      ##"""
        typealias ID = Loom.EntityID<User, Int>

        typealias Live = Loom.Live<User>

        init(id: ID, name: String) {
          self.id = id
          self.name = name
        }

        struct Columns: Loom.ColumnNamespace {
          let id: LoomCore.ColumnExpression<ID>
          let name: LoomCore.ColumnExpression<String>
          init(qualifier: String) {
            self.id = LoomCore.ColumnExpression("id", of: qualifier)
            self.name = LoomCore.ColumnExpression("name", of: qualifier)
          }
        }

        struct Draft: Loom.DraftProtocol {
          typealias OwningRecord = User
          var id: ID?
          var name: String
          init(id: ID? = nil, name: String) {
            self.id = id
            self.name = name
          }
          init(_ row: User) {
            self.init(id: row.id, name: row.name)
          }
        }

        struct Patch: Loom.PatchProtocol {
          typealias OwningRecord = User
          var name: Loom.Field<String> = .unset
          init() {}
          var assignments: [(column: String, binder: LoomCore.Database.ManagedBinder)] {
            var result: [(column: String, binder: LoomCore.Database.ManagedBinder)] = []
            if case .set(let value) = self.name { result.append(("\"name\"", value.managedBinder)) }
            return result
          }
        }
      """##
    )
    assertContains(
      expansion,
      ##"""
      extension User: Loom.Identified {
        static let primaryKeyColumns: [String] = ["id"]
        static let primaryKeyPredicate: String = #""user"."id" = ?"#
        static let primaryKeyIsRowID: Bool = true
        static func rowID(of id: ID) -> Int64? { Int64(id.rawValue) }
        static let selectByIDSQL: String = #"SELECT "user"."id", "user"."name" FROM "user" WHERE "user"."id" = ?"#
        static let existsByIDSQL: String = #"SELECT 1 FROM "user" WHERE "user"."id" = ?"#
      }
      """##
    )
  }

  /// `02` §4.2: a `UUID` key gets a fresh default in the draft and is not a rowid.
  func testRawIDUUIDGeneratesDraftDefault() {
    let expansion = expand(
      ##"""
      @Table
      struct UserFile {
        typealias RawID = UUID
        var id: ID
        var userID: User.ID
        var fileID: File.ID
        var size: Int
        var count: Int
        var total: Int { size * count }
        var file: File?
        var attributes: [Attributes]
      }
      """##
    )
    assertContains(expansion, "init(id: ID = ID(UUID()), userID: User.ID, fileID: File.ID, size: Int, count: Int) {")
    assertContains(expansion, "static let primaryKeyIsRowID: Bool = false")
    assertContains(expansion, "typealias ID = Loom.EntityID<UserFile, UUID>")
    assertContains(
      expansion,
      ##"""
      struct Draft: Loom.DraftProtocol {
          typealias OwningRecord = UserFile
          var id: ID
      """##
    )
    assertAbsent(expansion, "rowID(of")
  }

  /// `02` §6.3 rule 5: the default is written with the spelling of `RawID`, and only a `RawID` spelled
  /// `UUID` or `Foundation.UUID` gets one.
  func testUuidKeyDefaultFollowsSpelling() {
    let expansion = expand(
      ##"""
      @Table
      struct A {
        typealias RawID = Foundation.UUID
        var id: ID
        var name: String
      }

      @Table
      struct B {
        typealias Key = UUID
        typealias RawID = Key
        var id: ID
        var name: String
      }

      @Table
      struct C {
        var id: UUID
        var name: String
      }

      @Table
      struct E {
        @Column(primaryKey: true) var token: UUID
        var name: String
      }
      """##
    )
    assertContains(expansion, "init(id: ID = ID(Foundation.UUID()), name: String) {")
    assertContains(expansion, "typealias ID = Loom.EntityID<A, Foundation.UUID>")
    assertContains(expansion, "typealias ID = Loom.EntityID<B, Key>")
    assertContains(expansion, "init(id: ID, name: String) {")
    assertContains(expansion, "typealias ID = UUID")
    assertContains(expansion, "init(id: UUID, name: String) {")
    assertContains(expansion, "init(token: UUID, name: String) {")
    XCTAssertEqual(expansion.components(separatedBy: "UUID()").count - 1, 1)
  }

  /// `rowID(of:)` is generated for rowid keys only: through `rawValue` for an `EntityID`, directly for a
  /// bare integer.
  func testRowIDAccessor() {
    let expansion = expand(
      ##"""
      @Table struct User { typealias RawID = Int; var id: ID; var name: String }
      @Table struct Counter { var id: Int; var hits: Int }
      @Table struct Big { typealias RawID = Int64; var id: ID; var name: String }
      @Table struct Small { @Column(primaryKey: true) var code: Int32; var name: String }
      @Table struct UserFile { typealias RawID = UUID; var id: ID; var size: Int }
      @Table struct Membership { @Column(primaryKey: true) var a: Int; @Column(primaryKey: true) var b: Int; var role: String }
      """##
    )
    assertContains(expansion, "static func rowID(of id: ID) -> Int64? { Int64(id.rawValue) }")
    assertContains(expansion, "static func rowID(of id: ID) -> Int64? { Int64(id) }")
    XCTAssertEqual(expansion.components(separatedBy: "static func rowID(of id: ID)").count - 1, 4)
    XCTAssertEqual(expansion.components(separatedBy: "static let primaryKeyIsRowID: Bool = true").count - 1, 4)
    XCTAssertEqual(expansion.components(separatedBy: "static let primaryKeyIsRowID: Bool = false").count - 1, 2)
  }

  func testRawIDStringRequiresDraftID() {
    let expansion = expand(
      ##"""
      @Table
      struct Setting {
        typealias RawID = String
        var id: ID
        var value: String
      }
      """##
    )
    assertContains(
      expansion,
      ##"""
          var id: ID
          var value: String
          init(id: ID, value: String) {
      """##
    )
    assertContains(expansion, "typealias ID = Loom.EntityID<Setting, String>")
    assertContains(expansion, "try ID.bind(to: stmt, value: draft.id, at: &index)")
    assertAbsent(expansion, "rowID(of")
  }

  /// `02` §4.5.
  func testBareIntIDIsRowid() {
    let expansion = expand(
      ##"""
      @Table struct Counter { var id: Int; var hits: Int }
      """##
    )
    assertContains(expansion, "typealias ID = Int")
    assertContains(
      expansion,
      ##"""
          var id: Int?
          var hits: Int
          init(id: Int? = nil, hits: Int) {
      """##
    )
    assertContains(expansion, "static let primaryKeyIsRowID: Bool = true")
    assertContains(expansion, "static func rowID(of id: ID) -> Int64? { Int64(id) }")
    assertContains(expansion, "try Int?.bind(to: stmt, value: draft.id, at: &index)")
  }

  /// `02` §4.5.
  func testBareStringID() {
    let expansion = expand(
      ##"""
      @Table struct Setting { var id: String; var value: String }
      """##
    )
    assertContains(expansion, "typealias ID = String")
    assertContains(expansion, "init(id: String, value: String) {")
    assertContains(expansion, #"static let primaryKeyColumns: [String] = ["id"]"#)
    assertContains(expansion, "static let primaryKeyIsRowID: Bool = false")
    assertAbsent(expansion, "rowID(of")
  }

  func testPrimaryKeyColumnNotNamedID() {
    let source = ##"""
      @Table
      struct Country {
        @Column(primaryKey: true) var code: String
        var name: String
      }
      """##
    assertExpansion(
      source,
      ##"""
      struct Country {
        var code: String
        var name: String

        typealias ID = String

        var id: ID { self.code }

        typealias Live = Loom.Live<Country>

        init(code: String, name: String) {
          self.code = code
          self.name = name
        }

        struct Columns: Loom.ColumnNamespace {
          let code: LoomCore.ColumnExpression<String>
          let name: LoomCore.ColumnExpression<String>
          init(qualifier: String) {
            self.code = LoomCore.ColumnExpression("code", of: qualifier)
            self.name = LoomCore.ColumnExpression("name", of: qualifier)
          }
        }

        struct Draft: Loom.DraftProtocol {
          typealias OwningRecord = Country
          var code: String
          var name: String
          init(code: String, name: String) {
            self.code = code
            self.name = name
          }
          init(_ row: Country) {
            self.init(code: row.code, name: row.name)
          }
        }

        struct Patch: Loom.PatchProtocol {
          typealias OwningRecord = Country
          var name: Loom.Field<String> = .unset
          init() {}
          var assignments: [(column: String, binder: LoomCore.Database.ManagedBinder)] {
            var result: [(column: String, binder: LoomCore.Database.ManagedBinder)] = []
            if case .set(let value) = self.name { result.append(("\"name\"", value.managedBinder)) }
            return result
          }
        }
      }

      extension Country: Loom.Record {
        static let tableName: String = "country"
        static let columnNames: [String] = ["code", "name"]
        static let columns: Columns = Columns(qualifier: "country")
        static let selectList: String = #""country"."code", "country"."name""#
        @LoomCore.DatabaseActor
        static func read(from stmt: borrowing LoomCore.StatementHandle, startingAt index: inout LoomCore.ManagedIndex) throws -> Country {
          Country(
            code: try String.column(of: stmt, at: &index),
            name: try String.column(of: stmt, at: &index)
          )
        }
      }

      extension Country: Loom.Identified {
        static let primaryKeyColumns: [String] = ["code"]
        static let primaryKeyPredicate: String = #""country"."code" = ?"#
        static let primaryKeyIsRowID: Bool = false
        static let selectByIDSQL: String =
          #"SELECT "country"."code", "country"."name" FROM "country" WHERE "country"."code" = ?"#
        static let existsByIDSQL: String = #"SELECT 1 FROM "country" WHERE "country"."code" = ?"#
      }

      extension Country: Loom.TableRecord {
        static let schema: Loom.TableSchema = Loom.TableSchema(
          name: "country",
          formerNames: [],
          columns: [
            Loom.ColumnSchema(name: "code", storage: .strict(String.defaultSQLStorageType), nullable: false),
            Loom.ColumnSchema(name: "name", storage: .strict(String.defaultSQLStorageType), nullable: false),
          ],
          primaryKey: ["code"],
          autoincrement: false,
          foreignKeys: [],
          indexes: [],
          uniques: [],
          checks: [],
          strict: true,
          withoutRowID: false
        )
        static let foreignKeys: [Loom.ForeignKeyDescriptor] = []

        static let insertSQL: String =
          #"INSERT INTO "country" ("code", "name") VALUES (?, ?) RETURNING "country"."code", "country"."name""#
        static let insertIfAbsentSQL: String =
          #"INSERT INTO "country" ("code", "name") VALUES (?, ?) ON CONFLICT DO NOTHING RETURNING "country"."code", "country"."name""#
        static func insertBinder(_ draft: Draft) -> LoomCore.Database.ManagedBinder {
          { stmt, index in
            try String.bind(to: stmt, value: draft.code, at: &index)
            try String.bind(to: stmt, value: draft.name, at: &index)
          }
        }
        static func insertBinder(_ row: Country) -> LoomCore.Database.ManagedBinder {
          { stmt, index in
            try String.bind(to: stmt, value: row.code, at: &index)
            try String.bind(to: stmt, value: row.name, at: &index)
          }
        }
      }

      extension Country: Loom.IdentifiedTableRecord {
        static let versionColumn: String? = nil
        static let deleteByIDSQL: String = #"DELETE FROM "country" WHERE "country"."code" = ? RETURNING 1"#
        static let updateSQL: String =
          #"UPDATE "country" SET "name" = ? WHERE "country"."code" = ? RETURNING "country"."code", "country"."name""#
        static func updateBinder(_ row: Country) -> LoomCore.Database.ManagedBinder {
          { stmt, index in
            try String.bind(to: stmt, value: row.name, at: &index)
            try String.bind(to: stmt, value: row.code, at: &index)
          }
        }
        static let upsertSQL: String =
          #"INSERT INTO "country" ("code", "name") VALUES (?, ?) ON CONFLICT ("code") DO UPDATE SET "name" = "excluded"."name" RETURNING "country"."code", "country"."name""#
        static let upsertUpdatesOnConflict = true
      }

      extension Country: Equatable {}
      """##
    )
    let expansion = expand(source, allowingDiagnostics: false)
    assertContains(expansion, "  typealias ID = String")
    assertContains(expansion, "  var id: ID { self.code }")
    assertContains(expansion, #"static let primaryKeyColumns: [String] = ["code"]"#)
    assertContains(expansion, ##"static let primaryKeyPredicate: String = #""country"."code" = ?"#"##)
  }

  /// `02` §4.5: no `ID`, no `Live`, no `Identified`, no `IdentifiedTableRecord`.
  func testNoKeyGeneratesNoIdentified() {
    let source = ##"""
      @Table struct LogLine { var message: String; var at: Double }
      """##
    assertExpansion(
      source,
      ##"""
      struct LogLine { var message: String; var at: Double 

        init(message: String, at: Double) {
          self.message = message
          self.at = at
        }

        struct Columns: Loom.ColumnNamespace {
          let message: LoomCore.ColumnExpression<String>
          let at: LoomCore.ColumnExpression<Double>
          init(qualifier: String) {
            self.message = LoomCore.ColumnExpression("message", of: qualifier)
            self.at = LoomCore.ColumnExpression("at", of: qualifier)
          }
        }

        struct Draft: Loom.DraftProtocol {
          typealias OwningRecord = LogLine
          var message: String
          var at: Double
          init(message: String, at: Double) {
            self.message = message
            self.at = at
          }
          init(_ row: LogLine) {
            self.init(message: row.message, at: row.at)
          }
        }

        struct Patch: Loom.PatchProtocol {
          typealias OwningRecord = LogLine
          var message: Loom.Field<String> = .unset
          var at: Loom.Field<Double> = .unset
          init() {}
          var assignments: [(column: String, binder: LoomCore.Database.ManagedBinder)] {
            var result: [(column: String, binder: LoomCore.Database.ManagedBinder)] = []
            if case .set(let value) = self.message { result.append(("\"message\"", value.managedBinder)) }
            if case .set(let value) = self.at { result.append(("\"at\"", value.managedBinder)) }
            return result
          }
        }
      }

      extension LogLine: Loom.Record {
        static let tableName: String = "log_line"
        static let columnNames: [String] = ["message", "at"]
        static let columns: Columns = Columns(qualifier: "log_line")
        static let selectList: String = #""log_line"."message", "log_line"."at""#
        @LoomCore.DatabaseActor
        static func read(from stmt: borrowing LoomCore.StatementHandle, startingAt index: inout LoomCore.ManagedIndex) throws -> LogLine {
          LogLine(
            message: try String.column(of: stmt, at: &index),
            at: try Double.column(of: stmt, at: &index)
          )
        }
      }

      extension LogLine: Loom.TableRecord {
        static let schema: Loom.TableSchema = Loom.TableSchema(
          name: "log_line",
          formerNames: [],
          columns: [
            Loom.ColumnSchema(name: "message", storage: .strict(String.defaultSQLStorageType), nullable: false),
            Loom.ColumnSchema(name: "at", storage: .strict(Double.defaultSQLStorageType), nullable: false),
          ],
          primaryKey: [],
          autoincrement: false,
          foreignKeys: [],
          indexes: [],
          uniques: [],
          checks: [],
          strict: true,
          withoutRowID: false
        )
        static let foreignKeys: [Loom.ForeignKeyDescriptor] = []

        static let insertSQL: String =
          #"INSERT INTO "log_line" ("message", "at") VALUES (?, ?) RETURNING "log_line"."message", "log_line"."at""#
        static let insertIfAbsentSQL: String =
          #"INSERT INTO "log_line" ("message", "at") VALUES (?, ?) ON CONFLICT DO NOTHING RETURNING "log_line"."message", "log_line"."at""#
        static func insertBinder(_ draft: Draft) -> LoomCore.Database.ManagedBinder {
          { stmt, index in
            try String.bind(to: stmt, value: draft.message, at: &index)
            try Double.bind(to: stmt, value: draft.at, at: &index)
          }
        }
        static func insertBinder(_ row: LogLine) -> LoomCore.Database.ManagedBinder {
          { stmt, index in
            try String.bind(to: stmt, value: row.message, at: &index)
            try Double.bind(to: stmt, value: row.at, at: &index)
          }
        }
      }

      extension LogLine: Equatable {}
      """##
    )
    let expansion = expand(source, allowingDiagnostics: false)
    assertContains(expansion, "init(message: String, at: Double) {")
    assertContains(expansion, "extension LogLine: Loom.TableRecord {")
    assertContains(expansion, "primaryKey: [],")
    assertAbsent(expansion, "typealias ID")
    assertAbsent(expansion, "typealias Live")
    assertAbsent(expansion, "Loom.Identified")
    assertAbsent(expansion, "Loom.IdentifiedTableRecord")
    assertAbsent(expansion, "updateSQL")
    assertAbsent(expansion, "primaryKeyColumns")
  }

  /// `02` §4.6: a view with a key is `Identified` and has `Live`; it has no draft, no delete statement
  /// and no `IdentifiedTableRecord` conformance.
  func testViewKey() {
    let source = ##"""
      @View("v_file_usage")
      struct FileUsage {
        var id: File.ID          // one row per file: the view groups by it
        var totalSize: Int
        static let definition: ViewDefinition = .sql(
          #"SELECT "file_id" AS "id", SUM("size" * "count") AS "total_size" FROM "user_file" GROUP BY "file_id""#)
      }
      """##
    assertExpansion(
      source,
      ##"""
      struct FileUsage {
        var id: File.ID          // one row per file: the view groups by it
        var totalSize: Int
        static let definition: ViewDefinition = .sql(
          #"SELECT "file_id" AS "id", SUM("size" * "count") AS "total_size" FROM "user_file" GROUP BY "file_id""#)

        typealias ID = File.ID

        typealias Live = Loom.Live<FileUsage>

        init(id: File.ID, totalSize: Int) {
          self.id = id
          self.totalSize = totalSize
        }

        struct Columns: Loom.ColumnNamespace {
          let id: LoomCore.ColumnExpression<File.ID>
          let totalSize: LoomCore.ColumnExpression<Int>
          init(qualifier: String) {
            self.id = LoomCore.ColumnExpression("id", of: qualifier)
            self.totalSize = LoomCore.ColumnExpression("total_size", of: qualifier)
          }
        }
      }

      extension FileUsage: Loom.Record {
        static let tableName: String = "v_file_usage"
        static let columnNames: [String] = ["id", "total_size"]
        static let columns: Columns = Columns(qualifier: "v_file_usage")
        static let selectList: String = #""v_file_usage"."id", "v_file_usage"."total_size""#
        @LoomCore.DatabaseActor
        static func read(from stmt: borrowing LoomCore.StatementHandle, startingAt index: inout LoomCore.ManagedIndex) throws -> FileUsage {
          FileUsage(
            id: try File.ID.column(of: stmt, at: &index),
            totalSize: try Int.column(of: stmt, at: &index)
          )
        }
      }

      extension FileUsage: Loom.Identified {
        static let primaryKeyColumns: [String] = ["id"]
        static let primaryKeyPredicate: String = #""v_file_usage"."id" = ?"#
        static let primaryKeyIsRowID: Bool = false
        static let selectByIDSQL: String =
          #"SELECT "v_file_usage"."id", "v_file_usage"."total_size" FROM "v_file_usage" WHERE "v_file_usage"."id" = ?"#
        static let existsByIDSQL: String = #"SELECT 1 FROM "v_file_usage" WHERE "v_file_usage"."id" = ?"#
      }

      extension FileUsage: Loom.ViewRecord {}

      extension FileUsage: Equatable {}
      """##
    )
    let expansion = expand(source, allowingDiagnostics: false)
    assertContains(
      expansion,
      ##"""
        typealias ID = File.ID

        typealias Live = Loom.Live<FileUsage>
      """##
    )
    assertContains(
      expansion,
      ##"""
      extension FileUsage: Loom.Identified {
        static let primaryKeyColumns: [String] = ["id"]
        static let primaryKeyPredicate: String = #""v_file_usage"."id" = ?"#
        static let primaryKeyIsRowID: Bool = false
        static let selectByIDSQL: String =
          #"SELECT "v_file_usage"."id", "v_file_usage"."total_size" FROM "v_file_usage" WHERE "v_file_usage"."id" = ?"#
        static let existsByIDSQL: String = #"SELECT 1 FROM "v_file_usage" WHERE "v_file_usage"."id" = ?"#
      }
      """##
    )
    assertContains(expansion, "extension FileUsage: Loom.ViewRecord {}")
    assertAbsent(expansion, "deleteByIDSQL")
    assertAbsent(expansion, "IdentifiedTableRecord")
    assertAbsent(expansion, "struct Draft")
    assertAbsent(expansion, "struct Patch")
    assertAbsent(expansion, "insertSQL")
    assertAbsent(expansion, "ForeignKey")
    assertAbsent(expansion, "rowID(of")
  }

  /// `autoincrement` on a view key warns; an integer key of a view is not a rowid.
  func testViewKeyAutoincrementWarns() {
    let source = ##"""
      @View("v_numbers")
      struct Number {
        @Column(autoincrement: true) var id: Int
        static let definition: ViewDefinition = .sql("SELECT 1 AS id")
      }
      """##
    assertExpansion(
      source,
      ##"""
      struct Number {
        var id: Int
        static let definition: ViewDefinition = .sql("SELECT 1 AS id")

        typealias ID = Int

        typealias Live = Loom.Live<Number>

        init(id: Int) {
          self.id = id
        }

        struct Columns: Loom.ColumnNamespace {
          let id: LoomCore.ColumnExpression<Int>
          init(qualifier: String) {
            self.id = LoomCore.ColumnExpression("id", of: qualifier)
          }
        }
      }

      extension Number: Loom.Record {
        static let tableName: String = "v_numbers"
        static let columnNames: [String] = ["id"]
        static let columns: Columns = Columns(qualifier: "v_numbers")
        static let selectList: String = #""v_numbers"."id""#
        @LoomCore.DatabaseActor
        static func read(from stmt: borrowing LoomCore.StatementHandle, startingAt index: inout LoomCore.ManagedIndex) throws -> Number {
          Number(id: try Int.column(of: stmt, at: &index))
        }
      }

      extension Number: Loom.Identified {
        static let primaryKeyColumns: [String] = ["id"]
        static let primaryKeyPredicate: String = #""v_numbers"."id" = ?"#
        static let primaryKeyIsRowID: Bool = false
        static let selectByIDSQL: String = #"SELECT "v_numbers"."id" FROM "v_numbers" WHERE "v_numbers"."id" = ?"#
        static let existsByIDSQL: String = #"SELECT 1 FROM "v_numbers" WHERE "v_numbers"."id" = ?"#
      }

      extension Number: Loom.ViewRecord {}

      extension Number: Equatable {}
      """##,
      diagnostics: [
        diagnostic(
          "view.ignoredColumnArgument",
          "argument ignored on a view column",
          line: 3,
          column: 11,
          severity: .warning
        )
      ]
    )
    let expansion = expand(source, allowingDiagnostics: true)
    assertContains(expansion, "static let primaryKeyIsRowID: Bool = false")
    assertAbsent(expansion, "rowID(of")
  }

  /// `@Column("pk", primaryKey: true) var id: ID` with `RawID` expands like `@Column("pk") var id: ID`.
  func testRawIDWithRedundantPrimaryKeyOnID() {
    let expansion = expand(
      ##"""
      @Table
      struct Item {
        typealias RawID = Int
        @Column("pk", primaryKey: true) var id: ID
        var name: String
      }
      """##
    )
    assertContains(expansion, #"static let primaryKeyColumns: [String] = ["pk"]"#)
    assertContains(expansion, ##"static let primaryKeyPredicate: String = #""item"."pk" = ?"#"##)
    assertContains(expansion, #"primaryKey: ["pk"],"#)
    XCTAssertEqual(
      expansion,
      expand(
        ##"""
        @Table
        struct Item {
          typealias RawID = Int
          @Column("pk") var id: ID
          var name: String
        }
        """##
      )
    )
  }

  func testWithoutRowIDMakesIntKeyExplicit() {
    let expansion = expand(
      ##"""
      @Table(withoutRowID: true)
      struct Item {
        typealias RawID = Int
        var id: ID
        var name: String
      }
      """##
    )
    assertContains(
      expansion,
      ##"""
          var id: ID
          var name: String
          init(id: ID, name: String) {
      """##
    )
    assertContains(expansion, "static let primaryKeyIsRowID: Bool = false")
    assertContains(expansion, "withoutRowID: true")
    assertAbsent(expansion, "rowID(of")
  }

  func testAutoincrementRendersInSchema() {
    let expansion = expand(
      ##"""
      @Table
      struct Event {
        typealias RawID = Int
        @Column(autoincrement: true) var id: ID
        var name: String
      }
      """##
    )
    assertContains(
      expansion,
      ##"""
      primaryKey: ["id"],
          autoincrement: true,
      """##
    )
    assertContains(expansion, "init(id: ID? = nil, name: String) {")
  }

  /// A UUID key, a column that is not the key, one column of a composite key, a `WITHOUT ROWID` table
  /// and a key typed with another record's id: none of them is a rowid key.
  func testAutoincrementRequiresIntKey() {
    let source = ##"""
      @Table
      struct A {
        typealias RawID = UUID
        @Column(autoincrement: true) var id: ID
        var name: String
      }

      @Table
      struct B {
        var id: Int
        @Column(autoincrement: true) var serial: Int
      }

      @Table
      struct C {
        @Column(primaryKey: true, autoincrement: true) var a: Int
        @Column(primaryKey: true) var b: Int
      }

      @Table(withoutRowID: true)
      struct E {
        @Column(autoincrement: true) var id: Int
        var name: String
      }

      @Table
      struct F {
        @Column(autoincrement: true) var id: User.ID
        var name: String
      }
      """##
    assertExpansion(
      source,
      ##"""
      struct A {
        typealias RawID = UUID
        var id: ID
        var name: String
      }
      struct B {
        var id: Int
        var serial: Int
      }
      struct C {
        var a: Int
        var b: Int
      }
      struct E {
        var id: Int
        var name: String
      }
      struct F {
        var id: User.ID
        var name: String
      }
      """##,
      diagnostics: [
        diagnostic(
          "table.autoincrementRequiresIntKey",
          "AUTOINCREMENT requires an Int primary key",
          line: 4,
          column: 11
        ),
        diagnostic(
          "table.autoincrementRequiresIntKey",
          "AUTOINCREMENT requires an Int primary key",
          line: 11,
          column: 11
        ),
        diagnostic(
          "table.autoincrementRequiresIntKey",
          "AUTOINCREMENT requires an Int primary key",
          line: 16,
          column: 29
        ),
        diagnostic(
          "table.autoincrementRequiresIntKey",
          "AUTOINCREMENT requires an Int primary key",
          line: 22,
          column: 11
        ),
        diagnostic(
          "table.autoincrementRequiresIntKey",
          "AUTOINCREMENT requires an Int primary key",
          line: 28,
          column: 11
        ),
      ]
    )
  }

  /// `02` §6.10: the macro never writes `Identifiable`, and a model that states it expands to the same text.
  func testIdentifiableNeverWritten() {
    let expansion = expand(
      ##"""
      @Table struct User: Identifiable { typealias RawID = Int; var id: ID; var name: String }
      """##
    )
    assertContains(expansion, "extension User: Loom.Identified {")
    XCTAssertEqual(expansion.components(separatedBy: "Identifiable").count - 1, 1)
    let plain = expand("@Table struct User { typealias RawID = Int; var id: ID; var name: String }")
    XCTAssertEqual(expansion.replacingOccurrences(of: "struct User: Identifiable {", with: "struct User {"), plain)
  }

  /// `02` §6.4: the four spellings that make a rowid key; the draft's key is optional.
  func testIntegerKeySpellings() {
    let expansion = expand(
      ##"""
      @Table struct A { typealias RawID = Int; var id: ID; var name: String }
      @Table struct B { typealias RawID = Int64; var id: ID; var name: String }
      @Table struct C { var id: Int; var name: String }
      @Table struct E { @Column(primaryKey: true) var code: Int32; var name: String }
      """##
    )
    assertContains(expansion, "init(id: ID? = nil, name: String) {")
    assertContains(expansion, "init(id: Int? = nil, name: String) {")
    assertContains(expansion, "init(code: Int32? = nil, name: String) {")
    XCTAssertEqual(expansion.components(separatedBy: "static let primaryKeyIsRowID: Bool = true").count - 1, 4)
    assertAbsent(expansion, "primaryKeyIsRowID: Bool = false")
  }

  /// `02` §6.4 rule 6: a key typed through another name is explicit: required in the draft, no `rowID(of:)`.
  func testIntegerKeySpellingsThatAreExplicit() {
    let expansion = expand(
      ##"""
      @Table struct UserProfile { var id: User.ID; var bio: String }
      @Table struct Seat { @Column(primaryKey: true) var userID: User.ID; var row: Int }
      @Table struct G { typealias Serial = Int; typealias RawID = Serial; var id: ID; var name: String }
      @Table struct H { typealias Serial = Int; var id: Serial; var name: String }
      """##
    )
    assertContains(expansion, "init(id: User.ID, bio: String) {")
    assertContains(expansion, "init(userID: User.ID, row: Int) {")
    assertContains(expansion, "init(id: ID, name: String) {")
    assertContains(expansion, "init(id: Serial, name: String) {")
    assertAbsent(expansion, "rowID(of")
    assertAbsent(expansion, "primaryKeyIsRowID: Bool = true")
    assertAbsent(expansion, "ID? = nil")
    assertAbsent(expansion, "Serial? = nil")
  }

  /// `primaryKeyPredicate` is qualified, and every by-id statement contains it verbatim.
  func testKeyPredicateIsQualified() {
    let expansion = expand(
      ##"""
      @Table struct User { typealias RawID = Int; var id: ID; var name: String }
      @Table struct Membership { @Column(primaryKey: true) var userID: User.ID; @Column(primaryKey: true) var groupID: Group.ID; var role: String }
      @View("v_file_usage") struct FileUsage { var id: File.ID; var totalSize: Int; static let definition: ViewDefinition = .sql("") }
      """##
    )
    for predicate in [
      #""user"."id" = ?"#, #""membership"."user_id" = ? AND "membership"."group_id" = ?"#, #""v_file_usage"."id" = ?"#,
    ] {
      assertContains(expansion, "static let primaryKeyPredicate: String = #\"\(predicate)\"#")
      for statement in ["selectByIDSQL", "existsByIDSQL"] {
        let line = expansion.components(separatedBy: "static let \(statement): String").dropFirst()
          .first { $0.contains(predicate) }
        XCTAssertNotNil(line, "\(statement) with \(predicate)")
      }
    }
    assertContains(expansion, #"DELETE FROM "user" WHERE "user"."id" = ? RETURNING 1"#)
    assertContains(expansion, #"WHERE "user"."id" = ? RETURNING "user"."id", "user"."name""#)
    assertContains(
      expansion,
      #"DELETE FROM "membership" WHERE "membership"."user_id" = ? AND "membership"."group_id" = ? RETURNING 1"#
    )
    assertContains(expansion, #"WHERE "membership"."user_id" = ? AND "membership"."group_id" = ? RETURNING"#)
  }

  /// `RawID` with no `id`, and with a computed `id`.
  func testRawIDWithoutIDProperty() {
    let source = ##"""
      @Table
      struct A {
        typealias RawID = Int
        var name: String
      }

      @Table
      struct B {
        typealias RawID = Int
        var name: String
        var id: ID { ID(rawValue: 1) }
      }

      @View("v")
      struct C {
        typealias RawID = Int
        var name: String
        static let definition: ViewDefinition = .sql("SELECT 1")
      }
      """##
    assertExpansion(
      source,
      ##"""
      struct A {
        typealias RawID = Int
        var name: String
      }
      struct B {
        typealias RawID = Int
        var name: String
        var id: ID { ID(rawValue: 1) }
      }
      struct C {
        typealias RawID = Int
        var name: String
        static let definition: ViewDefinition = .sql("SELECT 1")
      }
      """##,
      diagnostics: [
        diagnostic(
          "table.rawIDWithoutIDProperty",
          "'RawID' declares the key type, but 'A' has no stored 'id'; add 'var id: ID'",
          line: 3,
          column: 13
        ),
        diagnostic(
          "table.rawIDWithoutIDProperty",
          "'RawID' declares the key type, but 'B' has no stored 'id'; add 'var id: ID'",
          line: 9,
          column: 13
        ),
        diagnostic(
          "table.rawIDWithoutIDProperty",
          "'RawID' declares the key type, but 'C' has no stored 'id'; add 'var id: ID'",
          line: 16,
          column: 13
        ),
      ]
    )
  }

  func testIdTypeWithRawID() {
    let source = ##"""
      @Table
      struct A {
        typealias RawID = Int
        var id: Int
        var name: String
      }

      @Table
      struct B {
        typealias RawID = Int
        var id: ID?
        var name: String
      }

      @Table
      struct C {
        typealias RawID = Int
        var id: User.ID
        var name: String
      }
      """##
    assertExpansion(
      source,
      ##"""
      struct A {
        typealias RawID = Int
        var id: Int
        var name: String
      }
      struct B {
        typealias RawID = Int
        var id: ID?
        var name: String
      }
      struct C {
        typealias RawID = Int
        var id: User.ID
        var name: String
      }
      """##,
      diagnostics: [
        diagnostic("table.idTypeWithRawID", "'id' must be typed 'ID' when 'RawID' is declared", line: 4, column: 11),
        diagnostic("table.idTypeWithRawID", "'id' must be typed 'ID' when 'RawID' is declared", line: 11, column: 11),
        diagnostic("table.idTypeWithRawID", "'id' must be typed 'ID' when 'RawID' is declared", line: 18, column: 11),
      ]
    )
  }

  /// `ID`, `Self.ID` and `<StructName>.ID` are accepted.
  func testIdTypeWithRawIDAccepted() {
    let expansion = expand(
      ##"""
      @Table struct A { typealias RawID = Int; var id: ID; var name: String }
      @Table struct B { typealias RawID = Int; var id: Self.ID; var name: String }
      @Table struct C { typealias RawID = Int; var id: C.ID; var name: String }
      """##
    )
    assertContains(expansion, "typealias ID = Loom.EntityID<A, Int>")
    assertContains(expansion, "typealias ID = Loom.EntityID<B, Int>")
    assertContains(expansion, "typealias ID = Loom.EntityID<C, Int>")
    assertContains(expansion, "var id: B.ID?")
    assertContains(expansion, "var id: C.ID?")
  }

  /// `id` typed `ID` without a `typealias RawID` in the body (one outside the body does not count).
  func testMissingRawID() {
    let source = ##"""
      typealias RawID = Int

      @Table
      struct A {
        var id: ID
        var name: String
      }

      @Table
      struct B {
        var id: Self.ID
        var name: String
      }

      @Table
      struct C {
        var id: C.ID
        var name: String
      }
      """##
    assertExpansion(
      source,
      ##"""
      typealias RawID = Int
      struct A {
        var id: ID
        var name: String
      }
      struct B {
        var id: Self.ID
        var name: String
      }
      struct C {
        var id: C.ID
        var name: String
      }
      """##,
      diagnostics: [
        diagnostic("table.missingRawID", "declare 'typealias RawID' inside the struct", line: 5, column: 11),
        diagnostic("table.missingRawID", "declare 'typealias RawID' inside the struct", line: 11, column: 11),
        diagnostic("table.missingRawID", "declare 'typealias RawID' inside the struct", line: 17, column: 11),
      ]
    )
  }

  func testRawIDWithPrimaryKeyOnOtherColumn() {
    let source = ##"""
      @Table
      struct A {
        typealias RawID = Int
        var id: ID
        @Column(primaryKey: true) var code: String
      }
      """##
    assertExpansion(
      source,
      ##"""
      struct A {
        typealias RawID = Int
        var id: ID
        var code: String
      }
      """##,
      diagnostics: [
        diagnostic("table.primaryKeyWithRawID", "'RawID' already declares the primary key", line: 5, column: 11)
      ]
    )
  }

  func testUserIDBesidePrimaryKeyColumn() {
    let source = ##"""
      @Table
      struct A {
        var id: Int
        @Column(primaryKey: true) var code: String
      }
      """##
    assertExpansion(
      source,
      ##"""
      struct A {
        var id: Int
        var code: String
      }
      """##,
      diagnostics: [
        diagnostic("table.idReservedForPrimaryKey", "'id' is reserved for the primary key", line: 3, column: 7)
      ]
    )
  }

  func testWithoutRowIDWithoutKey() {
    let source = ##"""
      @Table(withoutRowID: true)
      struct LogLine {
        var message: String
        var at: Double
      }
      """##
    assertExpansion(
      source,
      ##"""
      struct LogLine {
        var message: String
        var at: Double
      }
      """##,
      diagnostics: [
        diagnostic(
          "table.withoutRowIDWithoutKey",
          "a WITHOUT ROWID table needs a primary key; add 'typealias RawID' with 'var id: ID', or '@Column(primaryKey: true)'",
          line: 1,
          column: 8
        )
      ]
    )
  }

  /// The identifier-related excerpt of `02` §4.2 and the statements of `02` §5.1.
  func testUserFileExcerpt() {
    let expansion = expand(
      ##"""
      @Table
      struct UserFile {
        typealias RawID = UUID
        var id: ID
        var userID: User.ID
        var fileID: File.ID
        var size: Int
        var count: Int
        var total: Int { size * count }
        var file: File?
        var attributes: [Attributes]
      }
      """##
    )
    assertContains(expansion, "  typealias ID = Loom.EntityID<UserFile, UUID>")
    assertContains(
      expansion,
      ##"""
        struct Draft: Loom.DraftProtocol {
          typealias OwningRecord = UserFile
          var id: ID
      """##
    )
    assertContains(
      expansion,
      "    init(id: ID = ID(UUID()), userID: User.ID, fileID: File.ID, size: Int, count: Int) {"
    )
    assertContains(expansion, "    init(_ row: UserFile) {")
    assertContains(
      expansion,
      ##"""
      extension UserFile: Loom.Identified {
        static let primaryKeyColumns: [String] = ["id"]
        static let primaryKeyPredicate: String = #""user_file"."id" = ?"#
        static let primaryKeyIsRowID: Bool = false
        static let selectByIDSQL: String =
          #"SELECT "user_file"."id", "user_file"."user_id", "user_file"."file_id", "user_file"."size", "user_file"."count" FROM "user_file" WHERE "user_file"."id" = ?"#
        static let existsByIDSQL: String = #"SELECT 1 FROM "user_file" WHERE "user_file"."id" = ?"#
      }
      """##
    )
    assertContains(
      expansion,
      ##"""
        static let foreignKeys: [Loom.ForeignKeyDescriptor] = [
          Loom.ForeignKeyDescriptor(column: "user_id", target: User.self, keyPath: \UserFile.userID, nullable: false),
          Loom.ForeignKeyDescriptor(column: "file_id", target: File.self, keyPath: \UserFile.fileID, nullable: false),
        ]
      """##
    )
    assertContains(
      expansion,
      ##"""
        static let versionColumn: String? = nil
        static let deleteByIDSQL: String = #"DELETE FROM "user_file" WHERE "user_file"."id" = ? RETURNING 1"#
      """##
    )
    assertContains(
      expansion,
      #"SELECT "user_file"."id", "user_file"."user_id", "user_file"."file_id", "user_file"."size", "user_file"."count" FROM "user_file" WHERE "user_file"."id" = ?"#
    )
    assertContains(expansion, #"SELECT 1 FROM "user_file" WHERE "user_file"."id" = ?"#)
    assertContains(expansion, #"DELETE FROM "user_file" WHERE "user_file"."id" = ? RETURNING 1"#)
    assertAbsent(expansion, "rowID(of")
  }
}
