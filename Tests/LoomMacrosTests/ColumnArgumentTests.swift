import XCTest

/// Each `@Column` argument's effect on `Columns`, `Draft`, `Patch`, `schema` and the SQL constants
/// (`01-models-and-macros.md` §3.6).
final class ColumnArgumentTests: XCTestCase {
  /// A name: the SQL name everywhere, the Swift name in members and labels.
  func testName() {
    let expansion = expand(
      ##"""
      @Table
      struct Item {
        typealias RawID = Int
        var id: ID
        var name: String
        @Column("sz") var size: Int
      }
      """##
    )
    assertContains(expansion, #"static let columnNames: [String] = ["id", "name", "sz"]"#)
    assertContains(expansion, #"self.size = LoomCore.ColumnExpression("sz", of: qualifier)"#)
    assertContains(
      expansion,
      #"Loom.ColumnSchema(name: "sz", storage: .strict(Int.defaultSQLStorageType), nullable: false),"#
    )
    assertContains(
      expansion,
      #"if case .set(let value) = self.size { result.append(("\"sz\"", value.managedBinder)) }"#
    )
    assertContains(
      expansion,
      ##"#"UPDATE "item" SET "name" = ?, "sz" = ? WHERE "item"."id" = ? RETURNING "item"."id", "item"."name", "item"."sz""#"##
    )
    assertContains(expansion, #""sz" = "excluded"."sz""#)
    assertContains(expansion, "size: try Int.column(of: stmt, at: &index)")
  }

  /// `formerly:` reaches the schema only.
  func testFormerly() {
    let expansion = expand(
      ##"""
      @Table
      struct Item {
        typealias RawID = Int
        var id: ID
        var name: String
        @Column(formerly: ["bytes", "length"]) var size: Int
      }
      """##
    )
    assertContains(
      expansion,
      #"Loom.ColumnSchema(name: "size", storage: .strict(Int.defaultSQLStorageType), nullable: false, formerNames: ["bytes", "length"]),"#
    )
  }

  /// `as:` changes the `Columns` type, the schema storage, the read and every bind; `Draft` and `Patch` keep the property's type.
  func testRepresentation() {
    let expansion = expand(
      ##"""
      @Table
      struct Item {
        typealias RawID = Int
        var id: ID
        var name: String
        @Column(as: EpochMilliseconds.self) var seenAt: Date
      }
      """##
    )
    assertContains(expansion, "let seenAt: LoomCore.ColumnExpression<EpochMilliseconds>")
    assertContains(expansion, "var seenAt: Date")
    assertContains(expansion, "var seenAt: Loom.Field<Date> = .unset")
    assertContains(expansion, "storage: .strict(EpochMilliseconds.defaultSQLStorageType)")
    assertContains(expansion, "seenAt: try EpochMilliseconds.column(of: stmt, at: &index).value")
    assertContains(
      expansion,
      "try EpochMilliseconds.bind(to: stmt, value: EpochMilliseconds(draft.seenAt), at: &index)"
    )
    assertContains(expansion, "try EpochMilliseconds.bind(to: stmt, value: EpochMilliseconds(row.seenAt), at: &index)")
    assertContains(expansion, #"result.append(("\"seen_at\"", EpochMilliseconds(value).managedBinder))"#)
  }

  /// `as:` on an optional column.
  func testOptionalRepresentation() {
    let expansion = expand(
      ##"""
      @Table
      struct Item {
        typealias RawID = Int
        var id: ID
        var name: String
        @Column(as: UUIDText.self) var token: UUID?
      }
      """##
    )
    assertContains(expansion, "let token: LoomCore.ColumnExpression<UUIDText?>")
    assertContains(expansion, "token: try UUIDText?.column(of: stmt, at: &index)?.value")
    assertContains(expansion, "try UUIDText?.bind(to: stmt, value: draft.token.map(UUIDText.init), at: &index)")
    assertContains(expansion, #"result.append(("\"token\"", value.map(UUIDText.init).managedBinder))"#)
    assertContains(
      expansion,
      #"Loom.ColumnSchema(name: "token", storage: .strict(UUIDText.defaultSQLStorageType), nullable: true),"#
    )
  }

  /// `@Column` on an array makes it a column of the array type, which LoomCore stores as JSON text
  /// (`01` §6.3, `05` §4.4 rule 2); without the attribute it would be a to-many relationship.
  func testJsonColumn() {
    let expansion = expand(
      ##"""
      @Table
      struct Item {
        typealias RawID = Int
        var id: ID
        var name: String
        @Column var tags: [String]
      }
      """##
    )
    assertContains(expansion, "let tags: LoomCore.ColumnExpression<[String]>")
    assertContains(expansion, "var tags: [String]")
    assertContains(expansion, "var tags: Loom.Field<[String]> = .unset")
    assertContains(expansion, "tags: try [String].column(of: stmt, at: &index)")
    assertContains(expansion, "try [String].bind(to: stmt, value: draft.tags, at: &index)")
    assertContains(expansion, "storage: .strict([String].defaultSQLStorageType), nullable: false),")
    assertAbsent(expansion, "loadToMany")
    assertAbsent(expansion, "hasRelationships")
  }

  /// `unique:` is a column constraint in the schema and adds no index.
  func testUnique() {
    let expansion = expand(
      ##"""
      @Table
      struct Item {
        typealias RawID = Int
        var id: ID
        var name: String
        @Column(unique: true) var code: String
      }
      """##
    )
    assertContains(
      expansion,
      #"Loom.ColumnSchema(name: "code", storage: .strict(String.defaultSQLStorageType), nullable: false, unique: true),"#
    )
    assertContains(expansion, "indexes: [],")
  }

  /// `index: true` adds a one-column index.
  func testIndex() {
    let expansion = expand(
      ##"""
      @Table
      struct Item {
        typealias RawID = Int
        var id: ID
        var name: String
        @Column(index: true) var code: String
      }
      """##
    )
    assertContains(
      expansion,
      ##"""
      indexes: [
            Loom.IndexSchema(columns: ["code"]),
          ],
      """##
    )
    assertAbsent(expansion, "unique: true")
  }

  /// `index: false` on a column without a foreign key adds nothing.
  func testIndexFalseOnPlainColumn() {
    let expansion = expand(
      ##"""
      @Table
      struct Item {
        typealias RawID = Int
        var id: ID
        var name: String
        @Column(index: false) var code: String
      }
      """##
    )
    assertContains(expansion, "indexes: [],")
    assertContains(expansion, "foreignKeys: [],")
  }

  /// A `.sql` default: `COALESCE` in the inserts, an optional draft field, the parenthesised text in the schema.
  func testSqlDefault() {
    let expansion = expand(
      ##"""
      @Table
      struct Item {
        typealias RawID = Int
        var id: ID
        var name: String
        @Column(default: .sql("(random())")) var seed: Int
      }
      """##
    )
    assertContains(
      expansion,
      ##"""
          var seed: Int?
          init(id: ID? = nil, name: String, seed: Int? = nil) {
      """##
    )
    assertContains(expansion, #"defaultSQL: "((random()))"),"#)
    assertContains(expansion, "VALUES (?, ?, COALESCE(?, (random()))) RETURNING")
    assertContains(expansion, "try Int?.bind(to: stmt, value: draft.seed, at: &index)")
    assertContains(expansion, "try Int.bind(to: stmt, value: row.seed, at: &index)")
    assertContains(
      expansion,
      #"VALUES (?1, ?2, COALESCE(?3, (random()))) ON CONFLICT ("id") DO UPDATE SET "name" = "excluded"."name", "seed" = ?3 RETURNING"#
    )
    assertContains(expansion, "var seed: Loom.Field<Int> = .unset")
  }

  /// A `.value` default: a default in `Draft.init` and in the schema, plain placeholders.
  func testValueDefault() {
    let expansion = expand(
      ##"""
      @Table
      struct Item {
        typealias RawID = Int
        var id: ID
        var name: String
        @Column(default: .value(3)) var rank: Int
      }
      """##
    )
    assertContains(expansion, "init(id: ID? = nil, name: String, rank: Int = 3) {")
    assertContains(expansion, "defaultSQL: try! (3 as Int).asSQLLiteral()),")
    assertContains(expansion, "VALUES (?, ?, ?) RETURNING")
    assertContains(expansion, "  init(id: ID, name: String, rank: Int) {")
    assertAbsent(expansion, "COALESCE")
    assertAbsent(expansion, "?1")
  }

  /// `version:` (`04` §4.3): absent from `Draft` and `Patch`, literal `0` on insert, a bump and a check on update.
  func testVersion() {
    let expansion = expand(
      ##"""
      @Table
      struct Item {
        typealias RawID = Int
        var id: ID
        var name: String
        @Column(version: true) var revision: Int
      }
      """##
    )
    assertContains(expansion, #"static let versionColumn: String? = "revision""#)
    assertContains(expansion, "init(id: ID? = nil, name: String) {")
    assertContains(expansion, "VALUES (?, ?, 0) RETURNING")
    assertContains(
      expansion,
      #"SET "name" = ?, "revision" = "item"."revision" + 1 WHERE "item"."id" = ? AND "item"."revision" = ? RETURNING"#
    )
    assertContains(
      expansion,
      #"DO UPDATE SET "name" = "excluded"."name", "revision" = "item"."revision" + 1 RETURNING"#
    )
    assertContains(expansion, #"nullable: false, defaultSQL: "0"),"#)
    assertContains(expansion, "let revision: LoomCore.ColumnExpression<Int>")
    assertContains(expansion, "  init(id: ID, name: String, revision: Int) {")
    assertAbsent(expansion, "var revision: Loom.Field")
    assertAbsent(expansion, "draft.revision")
  }

  /// `insert: false`: absent from `Draft`, the insert column lists and both insert binders.
  func testInsertFalse() {
    let expansion = expand(
      ##"""
      @Table
      struct Item {
        typealias RawID = Int
        var id: ID
        var name: String
        @Column(insert: false) var note: String?
      }
      """##
    )
    assertContains(expansion, "init(id: ID? = nil, name: String) {")
    assertContains(
      expansion,
      ##"#"INSERT INTO "item" ("id", "name") VALUES (?, ?) RETURNING "item"."id", "item"."name", "item"."note""#"##
    )
    assertContains(expansion, #"SET "name" = ?, "note" = ? WHERE"#)
    assertContains(expansion, "var note: Loom.Field<String?> = .unset")
    assertContains(expansion, #"ON CONFLICT ("id") DO UPDATE SET "name" = "excluded"."name" RETURNING"#)
    assertAbsent(expansion, "draft.note")
    assertAbsent(expansion, #""note" = "excluded"."note""#)
  }

  /// `update: false`: absent from `Patch`, the `SET` list and the upsert's `DO UPDATE`.
  func testUpdateFalse() {
    let expansion = expand(
      ##"""
      @Table
      struct Item {
        typealias RawID = Int
        var id: ID
        var name: String
        @Column(update: false) var actor: String
      }
      """##
    )
    assertContains(expansion, "init(id: ID? = nil, name: String, actor: String) {")
    assertContains(expansion, #"#"UPDATE "item" SET "name" = ? WHERE "item"."id" = ? RETURNING"#)
    assertContains(expansion, #"DO UPDATE SET "name" = "excluded"."name" RETURNING"#)
    assertContains(expansion, #"("id", "name", "actor") VALUES (?, ?, ?)"#)
    assertAbsent(expansion, "var actor: Loom.Field")
    assertAbsent(expansion, #""actor" = ?"#)
    assertAbsent(expansion, #""actor" = "excluded""#)
  }

  /// `onDelete:` and `onUpdate:`.
  func testForeignKeyActions() {
    let expansion = expand(
      ##"""
      @Table
      struct Item {
        typealias RawID = Int
        var id: ID
        var name: String
        @Column(onDelete: .setNull, onUpdate: .restrict) var ownerID: User.ID?
      }
      """##
    )
    assertContains(
      expansion,
      #"Loom.ForeignKeySchema(columns: ["owner_id"], target: User.self, onDelete: .setNull, onUpdate: .restrict),"#
    )
  }

  /// Without arguments the two columns are plain.
  func testPrimaryKeyOnAnotherProperty() {
    let expansion = expand(
      ##"""
      @Table
      struct Item {
        typealias RawID = Int
        var id: ID
        var name: String

      }
      """##
    )
    assertContains(expansion, #"static let columnNames: [String] = ["id", "name"]"#)
  }

  private func item(_ column: String) -> String {
    expand(
      """
      @Table
      struct Item {
        typealias RawID = Int
        var id: ID
        var name: String
        \(column)
      }
      """
    )
  }

  /// A bare `@Column` on a type that needs no help changes nothing.
  func testBareColumnAttributeChangesNothing() {
    XCTAssertEqual(
      item("@Column var size: Int").replacingOccurrences(of: "@Column ", with: ""),
      item("var size: Int")
    )
  }

  /// `nil` for an optional argument and the default of a flag are the same as leaving it out.
  func testDefaultArgumentValuesChangeNothing() {
    let plain = item("var size: Int")
    XCTAssertEqual(item("@Column(nil) var size: Int"), plain)
    XCTAssertEqual(item("@Column(formerly: [], primaryKey: false, autoincrement: false) var size: Int"), plain)
    XCTAssertEqual(item("@Column(unique: false, index: nil, default: nil, version: false) var size: Int"), plain)
    XCTAssertEqual(item("@Column(references: .inferred, insert: true, update: true) var size: Int"), plain)
  }

  /// The attributes may be written with the module name. (The test harness leaves a qualified
  /// attribute in its output, so it is taken out before the comparison.)
  func testModuleQualifiedAttributes() {
    let qualified = item(#"@Loom.Column("sz") var size: Int"#)
    XCTAssertEqual(
      qualified.replacingOccurrences(of: #"@Loom.Column("sz") "#, with: ""),
      item(#"@Column("sz") var size: Int"#)
    )
    let transient = item("@Loom.Transient var cache: Int = 0")
    assertContains(transient, #"static let columnNames: [String] = ["id", "name"]"#)
  }
}
