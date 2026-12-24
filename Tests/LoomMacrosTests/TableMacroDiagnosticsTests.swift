import XCTest

/// One test per row of `01-models-and-macros.md` §6.6 that is not a relationship diagnostic (those are in
/// `RelationshipMacroTests`) or a key diagnostic (`IdentifierMacroTests`). A model that has an error
/// expands to nothing, so the expected expansion is the source without its macro attributes.
final class TableMacroDiagnosticsTests: XCTestCase {
  func testNotAStruct() {
    let source = ##"""
      @Table
      final class Account {
        var id: Int = 0
      }

      @View("v")
      enum Listing {
        static let definition: ViewDefinition = .sql("SELECT 1")
      }

      @Table
      actor Store {
      }
      """##
    assertExpansion(
      source,
      ##"""
      final class Account {
        var id: Int = 0
      }
      enum Listing {
        static let definition: ViewDefinition = .sql("SELECT 1")
      }
      actor Store {
      }
      """##,
      diagnostics: [
        diagnostic("table.notAStruct", "@Table can only be applied to a struct", line: 1, column: 1),
        diagnostic("table.notAStruct", "@View can only be applied to a struct", line: 6, column: 1),
        diagnostic("table.notAStruct", "@Table can only be applied to a struct", line: 11, column: 1),
      ]
    )
  }

  func testMissingTypeAnnotation() {
    let source = ##"""
      @Table
      struct Counter {
        var count = 0
        @Transient var cache = 0
        var name: String
      }
      """##
    assertExpansion(
      source,
      ##"""
      struct Counter {
        var count = 0
        var cache = 0
        var name: String
      }
      """##,
      diagnostics: [
        diagnostic("table.missingTypeAnnotation", "'count' needs an explicit type annotation", line: 3, column: 7),
        diagnostic("table.missingTypeAnnotation", "'cache' needs an explicit type annotation", line: 4, column: 18),
      ]
    )
  }

  /// A custom attribute the macros do not know is taken for a property wrapper; `@available` is not one.
  func testPropertyWrapper() {
    let source = ##"""
      @Table
      struct Account {
        @Published var name: String
        @available(*, deprecated) var legacy: String
      }
      """##
    assertExpansion(
      source,
      ##"""
      struct Account {
        @Published var name: String
        @available(*, deprecated) var legacy: String
      }
      """##,
      diagnostics: [
        diagnostic(
          "table.propertyWrapper",
          "property wrappers are not supported on columns; use @Column(as:)",
          line: 3,
          column: 3
        )
      ]
    )
  }

  func testTransientNeedsDefault() {
    let source = ##"""
      @Table
      struct Account {
        var name: String
        @Transient var cache: Int
      }
      """##
    assertExpansion(
      source,
      ##"""
      struct Account {
        var name: String
        var cache: Int
      }
      """##,
      diagnostics: [
        diagnostic(
          "table.transientNeedsDefault",
          "@Transient property 'cache' needs a default value",
          line: 4,
          column: 18
        )
      ]
    )
  }

  func testLetWithInitialValue() {
    let source = ##"""
      @Table
      struct Fixture {
        let kind: String = "a"
        @Transient let cache: Int = 0
        var name: String
      }
      """##
    assertExpansion(
      source,
      ##"""
      struct Fixture {
        let kind: String = "a"
        let cache: Int = 0
        var name: String
      }
      """##,
      diagnostics: [
        diagnostic(
          "table.letWithInitialValue",
          "'kind' is a 'let' with an initial value; make it a 'var' or remove the value",
          line: 3,
          column: 7
        ),
        diagnostic(
          "table.letWithInitialValue",
          "'cache' is a 'let' with an initial value; make it a 'var' or remove the value",
          line: 4,
          column: 18
        ),
      ]
    )
  }

  /// `version: true` on a column that is not `Int`, and twice.
  func testVersionColumn() {
    let source = ##"""
      @Table
      struct Text {
        var id: Int
        @Column(version: true) var revision: String
      }

      @Table
      struct Twice {
        var id: Int
        @Column(version: true) var a: Int
        @Column(version: true) var b: Int
      }

      @Table
      struct Nullable {
        var id: Int
        @Column(version: true) var a: Int?
      }
      """##
    assertExpansion(
      source,
      ##"""
      struct Text {
        var id: Int
        var revision: String
      }
      struct Twice {
        var id: Int
        var a: Int
        var b: Int
      }
      struct Nullable {
        var id: Int
        var a: Int?
      }
      """##,
      diagnostics: [
        diagnostic("table.versionColumn", "version column must be a single Int", line: 4, column: 11),
        diagnostic("table.versionColumn", "version column must be a single Int", line: 11, column: 11),
        diagnostic("table.versionColumn", "version column must be a single Int", line: 17, column: 11),
      ]
    )
  }

  func testNonLiteralArgument() {
    let source = ##"""
      @Table(name)
      struct A {
        var x: Int
      }

      @Table
      struct B {
        @Column(columnName) var a: Int
        @Column(unique: flag) var b: Int
        @Column(formerly: names) var c: Int
        @Column("c\(1)") var d: Int
        @Column(onDelete: action) var e: User.ID
      }
      """##
    assertExpansion(
      source,
      ##"""
      struct A {
        var x: Int
      }
      struct B {
        var a: Int
        var b: Int
        var c: Int
        var d: Int
        var e: User.ID
      }
      """##,
      diagnostics: [
        diagnostic("table.nonLiteralArgument", "macro arguments must be literals", line: 1, column: 8),
        diagnostic("table.nonLiteralArgument", "macro arguments must be literals", line: 8, column: 11),
        diagnostic("table.nonLiteralArgument", "macro arguments must be literals", line: 9, column: 19),
        diagnostic("table.nonLiteralArgument", "macro arguments must be literals", line: 10, column: 21),
        diagnostic("table.nonLiteralArgument", "macro arguments must be literals", line: 11, column: 11),
        diagnostic("table.nonLiteralArgument", "macro arguments must be literals", line: 12, column: 21),
      ]
    )
  }

  /// The five generated type names, and the static names of the generated extension members. An
  /// instance member with one of the static names is not reserved.
  func testReservedMemberNames() {
    let source = ##"""
      @Table
      struct Account {
        var id: Int
        var name: String
        struct Draft {}
        enum Columns {}
        typealias Live = Int
        func Patch() {}
        static let schema = 1
        static var columns: Int { 0 }
        static let tableName = "x"
        static let columnNames = 1
        static let selectList = 1
        static let foreignKeys = 1
        static let primaryKeyColumns = 1
        static let primaryKeyPredicate = 1
        static let primaryKeyIsRowID = 1
        static func rowID() {}
        static let versionColumn = 1
        static let upsertUpdatesOnConflict = 1
        static func read() {}
        static let customSQL = ""
        static func nameBinder() {}
        func read() {}
        var selectList: Int { 0 }
      }
      """##
    assertExpansion(
      source,
      ##"""
      struct Account {
        var id: Int
        var name: String
        struct Draft {}
        enum Columns {}
        typealias Live = Int
        func Patch() {}
        static let schema = 1
        static var columns: Int { 0 }
        static let tableName = "x"
        static let columnNames = 1
        static let selectList = 1
        static let foreignKeys = 1
        static let primaryKeyColumns = 1
        static let primaryKeyPredicate = 1
        static let primaryKeyIsRowID = 1
        static func rowID() {}
        static let versionColumn = 1
        static let upsertUpdatesOnConflict = 1
        static func read() {}
        static let customSQL = ""
        static func nameBinder() {}
        func read() {}
        var selectList: Int { 0 }
      }
      """##,
      diagnostics: [
        diagnostic("table.reservedName", "'Draft' is reserved for generated members", line: 5, column: 10),
        diagnostic("table.reservedName", "'Columns' is reserved for generated members", line: 6, column: 8),
        diagnostic("table.reservedName", "'Live' is reserved for generated members", line: 7, column: 13),
        diagnostic("table.reservedName", "'Patch' is reserved for generated members", line: 8, column: 8),
        diagnostic("table.reservedName", "'schema' is reserved for generated members", line: 9, column: 14),
        diagnostic("table.reservedName", "'columns' is reserved for generated members", line: 10, column: 14),
        diagnostic("table.reservedName", "'tableName' is reserved for generated members", line: 11, column: 14),
        diagnostic("table.reservedName", "'columnNames' is reserved for generated members", line: 12, column: 14),
        diagnostic("table.reservedName", "'selectList' is reserved for generated members", line: 13, column: 14),
        diagnostic("table.reservedName", "'foreignKeys' is reserved for generated members", line: 14, column: 14),
        diagnostic("table.reservedName", "'primaryKeyColumns' is reserved for generated members", line: 15, column: 14),
        diagnostic(
          "table.reservedName",
          "'primaryKeyPredicate' is reserved for generated members",
          line: 16,
          column: 14
        ),
        diagnostic("table.reservedName", "'primaryKeyIsRowID' is reserved for generated members", line: 17, column: 14),
        diagnostic("table.reservedName", "'rowID' is reserved for generated members", line: 18, column: 15),
        diagnostic("table.reservedName", "'versionColumn' is reserved for generated members", line: 19, column: 14),
        diagnostic(
          "table.reservedName",
          "'upsertUpdatesOnConflict' is reserved for generated members",
          line: 20,
          column: 14
        ),
        diagnostic("table.reservedName", "'read' is reserved for generated members", line: 21, column: 15),
        diagnostic("table.reservedName", "'customSQL' is reserved for generated members", line: 22, column: 14),
        diagnostic("table.reservedName", "'nameBinder' is reserved for generated members", line: 23, column: 15),
      ]
    )
  }

  /// `05` §11 `reservedNames`.
  func testReservedRelationshipNames() {
    let source = ##"""
      @Table
      struct Account {
        var id: Int
        static let hasRelationships = true
        static func loadRelationships() {}
      }
      """##
    assertExpansion(
      source,
      ##"""
      struct Account {
        var id: Int
        static let hasRelationships = true
        static func loadRelationships() {}
      }
      """##,
      diagnostics: [
        diagnostic("table.reservedName", "'hasRelationships' is reserved for generated members", line: 4, column: 14),
        diagnostic("table.reservedName", "'loadRelationships' is reserved for generated members", line: 5, column: 15),
      ]
    )
  }

  /// A user member named `ID`, and a computed `id` where the macro generates one (`02` §4.1).
  func testReservedID() {
    let source = ##"""
      @Table
      struct A {
        var id: Int
        typealias ID = Int
      }

      @Table
      struct B {
        @Column(primaryKey: true) var a: Int
        @Column(primaryKey: true) var b: Int
        var id: String { "" }
      }

      @Table
      struct C {
        @Column(primaryKey: true) var code: String
        var id: String { code }
      }

      @Table
      struct E {
        @Column(primaryKey: true) var code: String
        static let id = 1
        struct ID {}
      }
      """##
    assertExpansion(
      source,
      ##"""
      struct A {
        var id: Int
        typealias ID = Int
      }
      struct B {
        var a: Int
        var b: Int
        var id: String { "" }
      }
      struct C {
        var code: String
        var id: String { code }
      }
      struct E {
        var code: String
        static let id = 1
        struct ID {}
      }
      """##,
      diagnostics: [
        diagnostic("table.reservedName", "'ID' is reserved for generated members", line: 4, column: 13),
        diagnostic("table.reservedName", "'id' is reserved for generated members", line: 11, column: 7),
        diagnostic("table.reservedName", "'id' is reserved for generated members", line: 17, column: 7),
        diagnostic("table.reservedName", "'ID' is reserved for generated members", line: 24, column: 10),
      ]
    )
  }

  func testModelNamedLikeGeneratedMember() {
    let source = ##"""
      @Table struct ID { var x: Int }
      @Table struct Live { var x: Int }
      @Table struct Columns { var x: Int }
      @Table struct Draft { var x: Int }
      @Table struct Patch { var x: Int }
      @Table struct OwningRecord { var x: Int }
      @View("a") struct Columns { var x: Int; static let definition: ViewDefinition = .sql("") }
      @View("b") struct OwningRecord { var x: Int; static let definition: ViewDefinition = .sql("") }
      """##
    assertExpansion(
      source,
      ##"""
      struct ID { var x: Int 
      }
      struct Live { var x: Int 
      }
      struct Columns { var x: Int 
      }
      struct Draft { var x: Int 
      }
      struct Patch { var x: Int 
      }
      struct OwningRecord { var x: Int 
      }
      struct Columns { var x: Int; static let definition: ViewDefinition = .sql("") 
      }
      struct OwningRecord { var x: Int; static let definition: ViewDefinition = .sql("") 
      }
      """##,
      diagnostics: [
        diagnostic("table.reservedName", "'ID' is reserved for generated members", line: 1, column: 15),
        diagnostic("table.reservedName", "'Live' is reserved for generated members", line: 2, column: 15),
        diagnostic("table.reservedName", "'Columns' is reserved for generated members", line: 3, column: 15),
        diagnostic("table.reservedName", "'Draft' is reserved for generated members", line: 4, column: 15),
        diagnostic("table.reservedName", "'Patch' is reserved for generated members", line: 5, column: 15),
        diagnostic("table.reservedName", "'OwningRecord' is reserved for generated members", line: 6, column: 15),
        diagnostic("table.reservedName", "'Columns' is reserved for generated members", line: 7, column: 19),
        diagnostic("table.reservedName", "'OwningRecord' is reserved for generated members", line: 8, column: 19),
      ]
    )
  }

  /// A stored property, a static property, a method and a type named `Loom` or `LoomCore`.
  func testMemberNamedLoom() {
    let source = ##"""
      @Table
      struct A {
        var id: Int
        var Loom: Int
        static let LoomCore = 1
      }

      @Table
      struct B {
        var id: Int
        func Loom() {}
        enum LoomCore {}
      }
      """##
    assertExpansion(
      source,
      ##"""
      struct A {
        var id: Int
        var Loom: Int
        static let LoomCore = 1
      }
      struct B {
        var id: Int
        func Loom() {}
        enum LoomCore {}
      }
      """##,
      diagnostics: [
        diagnostic("table.reservedName", "'Loom' is reserved for generated members", line: 4, column: 7),
        diagnostic("table.reservedName", "'LoomCore' is reserved for generated members", line: 5, column: 14),
        diagnostic("table.reservedName", "'Loom' is reserved for generated members", line: 11, column: 8),
        diagnostic("table.reservedName", "'LoomCore' is reserved for generated members", line: 12, column: 8),
      ]
    )
  }

  /// A patchable column named `assignments` would redeclare `Patch.assignments`.
  func testColumnNamedAssignments() {
    let source = ##"""
      @Table
      struct Job {
        var id: Int
        var assignments: Int
      }
      """##
    assertExpansion(
      source,
      ##"""
      struct Job {
        var id: Int
        var assignments: Int
      }
      """##,
      diagnostics: [
        diagnostic("table.reservedName", "'assignments' is reserved for generated members", line: 4, column: 7)
      ]
    )
  }

  /// Accepted as a key column or with `update: false`: `Patch` has no such field.
  func testColumnNamedAssignmentsAccepted() {
    let expansion = expand(
      ##"""
      @Table
      struct A {
        @Column(primaryKey: true) var assignments: Int
        var name: String
      }

      @Table
      struct B {
        var id: Int
        @Column(update: false) var assignments: Int
      }
      """##
    )
    assertContains(expansion, "typealias ID = Int")
    assertContains(expansion, #"static let columnNames: [String] = ["id", "assignments"]"#)
    assertAbsent(expansion, "var assignments: Loom.Field")
  }

  func testMemberwiseInitInBody() {
    let source = ##"""
      @Table
      struct User {
        var id: Int
        var name: String
        init(id: Int, name: String) {
          self.id = id
          self.name = name
        }
      }

      @View("v")
      struct Listing {
        var name: String?
        static let definition: ViewDefinition = .sql("SELECT 1")
        init(name: String?) { self.name = name }
      }
      """##
    assertExpansion(
      source,
      ##"""
      struct User {
        var id: Int
        var name: String
        init(id: Int, name: String) {
          self.id = id
          self.name = name
        }
      }
      struct Listing {
        var name: String?
        static let definition: ViewDefinition = .sql("SELECT 1")
        init(name: String?) { self.name = name }
      }
      """##,
      diagnostics: [
        diagnostic(
          "table.memberwiseInitConflict",
          "'init(id:name:)' is generated by @Table; remove this initializer or give it other parameters",
          line: 5,
          column: 3
        ),
        diagnostic(
          "table.memberwiseInitConflict",
          "'init(name:)' is generated by @View; remove this initializer or give it other parameters",
          line: 15,
          column: 3
        ),
      ]
    )
  }

  /// The same labels with other types, and other labels, are overloads.
  func testMemberwiseInitInBodyAccepted() {
    let expansion = expand(
      ##"""
      @Table
      struct User {
        var id: Int
        var name: String
        init(id: Int64, name: Substring) {
          self.init(id: Int(id), name: String(name))
        }
        init(named name: String) {
          self.init(id: 0, name: name)
        }
      }
      """##
    )
    assertContains(
      expansion,
      ##"""
        init(id: Int, name: String) {
          self.id = id
      """##
    )
  }

  /// At file scope, in a struct that is not a model, and in a type nested in a model.
  func testIndexOutsideTable() {
    let source = ##"""
      #Index<Tag>(\.label)

      struct Plain {
        #Unique<Plain>(\.label)
      }

      @Table
      struct Tag {
        var label: String
        struct Inner {
          #Index<Tag>(\.label)
        }
      }
      """##
    assertExpansion(
      source,
      ##"""
      struct Plain {
      }
      struct Tag {
        var label: String
        struct Inner {
        }

        init(label: String) {
          self.label = label
        }

        struct Columns: Loom.ColumnNamespace {
          let label: LoomCore.ColumnExpression<String>
          init(qualifier: String) {
            self.label = LoomCore.ColumnExpression("label", of: qualifier)
          }
        }

        struct Draft: Loom.DraftProtocol {
          typealias OwningRecord = Tag
          var label: String
          init(label: String) {
            self.label = label
          }
          init(_ row: Tag) {
            self.init(label: row.label)
          }
        }

        struct Patch: Loom.PatchProtocol {
          typealias OwningRecord = Tag
          var label: Loom.Field<String> = .unset
          init() {}
          var assignments: [(column: String, binder: LoomCore.Database.ManagedBinder)] {
            var result: [(column: String, binder: LoomCore.Database.ManagedBinder)] = []
            if case .set(let value) = self.label { result.append(("\"label\"", value.managedBinder)) }
            return result
          }
        }
      }

      extension Tag: Loom.Record {
        static let tableName: String = "tag"
        static let columnNames: [String] = ["label"]
        static let columns: Columns = Columns(qualifier: "tag")
        static let selectList: String = #""tag"."label""#
        @LoomCore.DatabaseActor
        static func read(from stmt: borrowing LoomCore.StatementHandle, startingAt index: inout LoomCore.ManagedIndex) throws -> Tag {
          Tag(label: try String.column(of: stmt, at: &index))
        }
      }

      extension Tag: Loom.TableRecord {
        static let schema: Loom.TableSchema = Loom.TableSchema(
          name: "tag",
          formerNames: [],
          columns: [
            Loom.ColumnSchema(name: "label", storage: .strict(String.defaultSQLStorageType), nullable: false),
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
          #"INSERT INTO "tag" ("label") VALUES (?) RETURNING "tag"."label""#
        static let insertIfAbsentSQL: String =
          #"INSERT INTO "tag" ("label") VALUES (?) ON CONFLICT DO NOTHING RETURNING "tag"."label""#
        static func insertBinder(_ draft: Draft) -> LoomCore.Database.ManagedBinder {
          { stmt, index in
            try String.bind(to: stmt, value: draft.label, at: &index)
          }
        }
        static func insertBinder(_ row: Tag) -> LoomCore.Database.ManagedBinder {
          { stmt, index in
            try String.bind(to: stmt, value: row.label, at: &index)
          }
        }
      }

      extension Tag: Equatable {}
      """##,
      diagnostics: [
        diagnostic("index.outsideTable", "#Index must be declared inside a @Table struct", line: 1, column: 1),
        diagnostic("index.outsideTable", "#Unique must be declared inside a @Table struct", line: 4, column: 3),
        diagnostic("index.outsideTable", "#Index must be declared inside a @Table struct", line: 11, column: 5),
      ]
    )
  }

  func testIndexRoot() {
    let source = ##"""
      @Table
      struct Tag {
        var label: String
        #Index<User>(\.label)
        #Unique<Models.Tag>(\.label)
      }
      """##
    assertExpansion(
      source,
      ##"""
      struct Tag {
        var label: String
      }
      """##,
      diagnostics: [
        diagnostic("index.root", "#Index<User> must name the enclosing type 'Tag'", line: 4, column: 10),
        diagnostic("index.root", "#Unique<Models.Tag> must name the enclosing type 'Tag'", line: 5, column: 11),
      ]
    )
  }

  /// A relationship, a transient, a computed property, two components, an unknown name and an
  /// argument that is not a key path.
  func testIndexNotAColumn() {
    let source = ##"""
      @Table
      struct Tag {
        typealias RawID = Int
        var id: ID
        var label: String
        var ownerID: User.ID
        var owner: User?
        @Transient var cache: Int = 0
        var doubled: String { label + label }
        #Index<Tag>(\.owner)
        #Index<Tag>(\.cache)
        #Index<Tag>(\.doubled)
        #Index<Tag>(\.ownerID.rawValue)
        #Index<Tag>(\.missing)
        #Index<Tag>("label")
      }
      """##
    assertExpansion(
      source,
      ##"""
      struct Tag {
        typealias RawID = Int
        var id: ID
        var label: String
        var ownerID: User.ID
        var owner: User?
        var cache: Int = 0
        var doubled: String { label + label }
      }
      """##,
      diagnostics: [
        diagnostic("index.notAColumn", "'owner' is not a column of 'Tag'", line: 10, column: 17),
        diagnostic("index.notAColumn", "'cache' is not a column of 'Tag'", line: 11, column: 17),
        diagnostic("index.notAColumn", "'doubled' is not a column of 'Tag'", line: 12, column: 17),
        diagnostic("index.notAColumn", #"'\.ownerID.rawValue' is not a column of 'Tag'"#, line: 13, column: 15),
        diagnostic("index.notAColumn", "'missing' is not a column of 'Tag'", line: 14, column: 17),
        diagnostic("index.notAColumn", #"'"label"' is not a column of 'Tag'"#, line: 15, column: 15),
      ]
    )
  }

  func testIndexColumns() {
    let source = ##"""
      @Table
      struct Tag {
        var label: String
        var kind: String
        #Index<Tag>()
        #Unique<Tag>(\.label, \.kind, \.label)
        #Index<Tag>(name: "empty")
      }
      """##
    assertExpansion(
      source,
      ##"""
      struct Tag {
        var label: String
        var kind: String
      }
      """##,
      diagnostics: [
        diagnostic("index.columns", "an index needs one or more distinct columns", line: 5, column: 3),
        diagnostic("index.columns", "an index needs one or more distinct columns", line: 6, column: 3),
        diagnostic("index.columns", "an index needs one or more distinct columns", line: 7, column: 3),
      ]
    )
  }

  /// The same columns and uniqueness (two `#Index`, and `#Index` beside `@Column(index: true)`), and the same `name:`.
  func testDuplicateIndex() {
    let source = ##"""
      @Table
      struct Tag {
        var label: String
        var kind: String
        @Column(index: true) var rank: Int
        #Index<Tag>(\.label)
        #Index<Tag>(\.label)
        #Index<Tag>(\.rank)
        #Unique<Tag>(\.kind, name: "same")
        #Index<Tag>(\.kind, \.label, name: "same")
      }
      """##
    assertExpansion(
      source,
      ##"""
      struct Tag {
        var label: String
        var kind: String
        var rank: Int
      }
      """##,
      diagnostics: [
        diagnostic("index.duplicate", "duplicate index", line: 7, column: 3),
        diagnostic("index.duplicate", "duplicate index", line: 8, column: 3),
        diagnostic("index.duplicate", "duplicate index", line: 10, column: 3),
      ]
    )
  }

  /// Other uniqueness or another column order is another index.
  func testIndexesThatAreNotDuplicates() {
    let expansion = expand(
      ##"""
      @Table
      struct Tag {
        var label: String
        var kind: String
        #Index<Tag>(\.label)
        #Unique<Tag>(\.label)
        #Index<Tag>(\.label, \.kind)
        #Index<Tag>(\.kind, \.label)
      }
      """##
    )
    assertContains(
      expansion,
      ##"""
          indexes: [
            Loom.IndexSchema(columns: ["label"]),
            Loom.IndexSchema(columns: ["label"], unique: true),
            Loom.IndexSchema(columns: ["label", "kind"]),
            Loom.IndexSchema(columns: ["kind", "label"]),
          ],
      """##
    )
  }

  /// Empty, with a NUL, or starting with `sqlite_` / `_loom_`; derived names and former names included.
  func testInvalidSQLName() {
    let source = ##"""
      @Table("")
      struct A {
        var x: Int
      }

      @Table("sqlite_things")
      struct B {
        var x: Int
      }

      @Table
      struct C {
        @Column("_loom_meta") var a: Int
        @Column("") var b: Int
        @Column("a\0b") var c: Int
        @Column(formerly: ["sqlite_old"]) var d: Int
        var sqlite_e: Int
      }

      @Table(formerly: ["_loom_old"])
      struct F {
        var x: Int
      }

      @View("")
      struct G {
        var x: Int
        static let definition: ViewDefinition = .sql("SELECT 1")
      }
      """##
    assertExpansion(
      source,
      ##"""
      struct A {
        var x: Int
      }
      struct B {
        var x: Int
      }
      struct C {
        var a: Int
        var b: Int
        var c: Int
        var d: Int
        var sqlite_e: Int
      }
      struct F {
        var x: Int
      }
      struct G {
        var x: Int
        static let definition: ViewDefinition = .sql("SELECT 1")
      }
      """##,
      diagnostics: [
        diagnostic("table.invalidSQLName", "invalid SQL name", line: 1, column: 8),
        diagnostic("table.invalidSQLName", "invalid SQL name", line: 6, column: 8),
        diagnostic("table.invalidSQLName", "invalid SQL name", line: 16, column: 22),
        diagnostic("table.invalidSQLName", "invalid SQL name", line: 13, column: 11),
        diagnostic("table.invalidSQLName", "invalid SQL name", line: 14, column: 11),
        diagnostic("table.invalidSQLName", "invalid SQL name", line: 15, column: 11),
        diagnostic("table.invalidSQLName", "invalid SQL name", line: 17, column: 7),
        diagnostic("table.invalidSQLName", "invalid SQL name", line: 20, column: 19),
        diagnostic("table.invalidSQLName", "invalid SQL name", line: 25, column: 7),
      ]
    )
  }

  func testTableNamedExcluded() {
    let source = ##"""
      @Table
      struct Excluded {
        var x: Int
      }

      @Table("excluded")
      struct A {
        var x: Int
      }

      @Table("EXCLUDED")
      struct B {
        var x: Int
      }
      """##
    assertExpansion(
      source,
      ##"""
      struct Excluded {
        var x: Int
      }
      struct A {
        var x: Int
      }
      struct B {
        var x: Int
      }
      """##,
      diagnostics: [
        diagnostic(
          "table.namedExcluded",
          "a table cannot be named 'excluded'; SQLite uses that name for the proposed row in ON CONFLICT DO UPDATE",
          line: 2,
          column: 8
        ),
        diagnostic(
          "table.namedExcluded",
          "a table cannot be named 'excluded'; SQLite uses that name for the proposed row in ON CONFLICT DO UPDATE",
          line: 6,
          column: 8
        ),
        diagnostic(
          "table.namedExcluded",
          "a table cannot be named 'excluded'; SQLite uses that name for the proposed row in ON CONFLICT DO UPDATE",
          line: 11,
          column: 8
        ),
      ]
    )
  }

  /// A column named `excluded` and `@View("excluded")` are not refused.
  func testExcludedAsColumnOrViewName() {
    let expansion = expand(
      ##"""
      @Table
      struct Rule {
        var id: Int
        var excluded: Bool
      }

      @View("excluded")
      struct Hidden {
        var name: String
        static let definition: ViewDefinition = .sql("SELECT 1")
      }
      """##
    )
    assertContains(expansion, #"DO UPDATE SET "excluded" = "excluded"."excluded" RETURNING"#)
    assertContains(expansion, #"static let tableName: String = "excluded""#)
  }

  func testEmptyModel() {
    let source = ##"""
      @Table
      struct Empty {
      }

      @Table
      struct OnlyComputed {
        var total: Int { 0 }
        @Transient var cache: Int = 0
        static let shared = 1
      }

      @View("v")
      struct Nothing {
        static let definition: ViewDefinition = .sql("SELECT 1")
      }
      """##
    assertExpansion(
      source,
      ##"""
      struct Empty {
      }
      struct OnlyComputed {
        var total: Int { 0 }
        var cache: Int = 0
        static let shared = 1
      }
      struct Nothing {
        static let definition: ViewDefinition = .sql("SELECT 1")
      }
      """##,
      diagnostics: [
        diagnostic("table.noColumns", "'Empty' declares no columns", line: 2, column: 8),
        diagnostic("table.noColumns", "'OnlyComputed' declares no columns", line: 6, column: 8),
        diagnostic("table.noColumns", "'Nothing' declares no columns", line: 13, column: 8),
      ]
    )
  }

  func testConditionalCompilation() {
    let source = ##"""
      @Table
      struct Account {
        var id: Int
        #if DEBUG
          var debugNote: String?
        #endif
      }
      """##
    assertExpansion(
      source,
      ##"""
      struct Account {
        var id: Int
        #if DEBUG
          var debugNote: String?
        #endif
      }
      """##,
      diagnostics: [
        diagnostic(
          "table.conditionalCompilation",
          "'#if' inside a model is not supported; put the condition around the whole type",
          line: 4,
          column: 3
        )
      ]
    )
  }

  func testNoInsertableColumn() {
    let source = ##"""
      @Table
      struct Clock {
        @Column(default: .sql("CURRENT_TIMESTAMP"), insert: false) var now: Date
        @Column(insert: false) var note: String?
      }
      """##
    assertExpansion(
      source,
      ##"""
      struct Clock {
        var now: Date
        var note: String?
      }
      """##,
      diagnostics: [
        diagnostic(
          "table.noInsertableColumn",
          "'Clock' has no insertable column; remove 'insert: false' from at least one column",
          line: 2,
          column: 8
        )
      ]
    )
  }

  /// A single key and one column of a composite key.
  func testInsertFalseOnKeyColumn() {
    let source = ##"""
      @Table
      struct A {
        typealias RawID = Int
        @Column(insert: false) var id: ID
        var name: String
      }

      @Table
      struct B {
        @Column(primaryKey: true) var a: Int
        @Column(primaryKey: true, default: .value(1), insert: false) var b: Int
        var name: String
      }

      @Table
      struct C {
        @Column(insert: false) var id: Int
        var name: String
      }
      """##
    assertExpansion(
      source,
      ##"""
      struct A {
        typealias RawID = Int
        var id: ID
        var name: String
      }
      struct B {
        var a: Int
        var b: Int
        var name: String
      }
      struct C {
        var id: Int
        var name: String
      }
      """##,
      diagnostics: [
        diagnostic("table.insertFalseOnKey", "primary-key column 'id' cannot be 'insert: false'", line: 4, column: 11),
        diagnostic("table.insertFalseOnKey", "primary-key column 'b' cannot be 'insert: false'", line: 11, column: 49),
        diagnostic("table.insertFalseOnKey", "primary-key column 'id' cannot be 'insert: false'", line: 17, column: 11),
      ]
    )
  }

  func testInsertFalseWithoutDefault() {
    let source = ##"""
      @Table
      struct Stamp {
        var id: Int
        @Column(insert: false) var tag: String
        @Column(insert: false) var note: String?
        @Column(default: .value("x"), insert: false) var kind: String
      }
      """##
    assertExpansion(
      source,
      ##"""
      struct Stamp {
        var id: Int
        var tag: String
        var note: String?
        var kind: String
      }
      """##,
      diagnostics: [
        diagnostic(
          "table.insertFalseWithoutDefault",
          "column 'tag' is excluded from inserts but has no default; make it optional or add default:",
          line: 4,
          column: 11
        )
      ]
    )
  }

  /// A call, an interpolated string, an operator expression, `nil`, an array and a dictionary literal,
  /// and a leading `-` on something that is not a number.
  func testValueDefaultPayload() {
    let source = ##"""
      @Table
      struct Product {
        var id: Int
        @Column(default: .value(Date())) var a: Date
        @Column(default: .value("a\(b)")) var b: String
        @Column(default: .value(1 + 1)) var c: Int
        @Column(default: .value(nil)) var d: Int?
        @Column(default: .value([1])) var e: [Int]
        @Column(default: .value(["a": 1])) var f: [String: Int]
        @Column(default: .value(-Defaults.one)) var g: Int
        @Column(default: .value(!true)) var h: Bool
      }
      """##
    assertExpansion(
      source,
      ##"""
      struct Product {
        var id: Int
        var a: Date
        var b: String
        var c: Int
        var d: Int?
        var e: [Int]
        var f: [String: Int]
        var g: Int
        var h: Bool
      }
      """##,
      diagnostics: [
        diagnostic(
          "table.valueDefaultPayload",
          "'.value' takes a literal or a reference to a constant; use '.sql' for an expression",
          line: 4,
          column: 27
        ),
        diagnostic(
          "table.valueDefaultPayload",
          "'.value' takes a literal or a reference to a constant; use '.sql' for an expression",
          line: 5,
          column: 27
        ),
        diagnostic(
          "table.valueDefaultPayload",
          "'.value' takes a literal or a reference to a constant; use '.sql' for an expression",
          line: 6,
          column: 27
        ),
        diagnostic(
          "table.valueDefaultPayload",
          "'.value' takes a literal or a reference to a constant; use '.sql' for an expression",
          line: 7,
          column: 27
        ),
        diagnostic(
          "table.valueDefaultPayload",
          "'.value' takes a literal or a reference to a constant; use '.sql' for an expression",
          line: 8,
          column: 27
        ),
        diagnostic(
          "table.valueDefaultPayload",
          "'.value' takes a literal or a reference to a constant; use '.sql' for an expression",
          line: 9,
          column: 27
        ),
        diagnostic(
          "table.valueDefaultPayload",
          "'.value' takes a literal or a reference to a constant; use '.sql' for an expression",
          line: 10,
          column: 27
        ),
        diagnostic(
          "table.valueDefaultPayload",
          "'.value' takes a literal or a reference to a constant; use '.sql' for an expression",
          line: 11,
          column: 27
        ),
      ]
    )
  }

  func testValueDefaultPayloadAccepted() {
    let expansion = expand(
      ##"""
      @Table
      struct Product {
        var id: Int
        @Column(default: .value(-1)) var a: Int
        @Column(default: .value(Status.draft)) var b: Status
        @Column(default: .value(-1.5)) var c: Double
        @Column(default: .value(true)) var d: Bool
        @Column(default: .value("text")) var e: String
        @Column(default: .value(Defaults.limit)) var f: Int
      }
      """##
    )
    assertContains(expansion, "a: Int = -1,")
    assertContains(expansion, "b: Status = Status.draft,")
    assertContains(expansion, "c: Double = -1.5,")
    assertContains(expansion, "d: Bool = true,")
    assertContains(expansion, #"e: String = "text","#)
    assertContains(expansion, "f: Int = Defaults.limit")
    assertContains(expansion, "defaultSQL: try! (-1 as Int).asSQLLiteral()),")
    assertContains(expansion, "defaultSQL: try! (Status.draft as Status).asSQLLiteral()),")
  }

  /// A column or relationship type, or an `@Column(as:)` type, that names `OwningRecord` without a
  /// qualifier, reported at the property.
  func testReservedTypeName() {
    let source = ##"""
      @Table
      struct Pet {
        typealias RawID = Int
        var id: ID
        var ownerID: OwningRecord.ID
        var owner: OwningRecord?
        var all: [OwningRecord]
        @Column var meta: Loom.JSON<OwningRecord.Meta>
        @Column(as: OwningRecord.Text.self) var note: String
        var map: [String: OwningRecord.Kind]
      }

      @View("v")
      struct Listing {
        var plain: OwningRecord
        static let definition: ViewDefinition = .sql("SELECT 1")
      }
      """##
    assertExpansion(
      source,
      ##"""
      struct Pet {
        typealias RawID = Int
        var id: ID
        var ownerID: OwningRecord.ID
        var owner: OwningRecord?
        var all: [OwningRecord]
        var meta: Loom.JSON<OwningRecord.Meta>
        var note: String
        var map: [String: OwningRecord.Kind]
      }
      struct Listing {
        var plain: OwningRecord
        static let definition: ViewDefinition = .sql("SELECT 1")
      }
      """##,
      diagnostics: [
        diagnostic(
          "table.reservedTypeName",
          "'OwningRecord' is the name of a generated alias inside 'Draft' and 'Patch' and hides this type there; qualify the type or refer to it through a typealias with another name",
          line: 5,
          column: 7
        ),
        diagnostic(
          "table.reservedTypeName",
          "'OwningRecord' is the name of a generated alias inside 'Draft' and 'Patch' and hides this type there; qualify the type or refer to it through a typealias with another name",
          line: 6,
          column: 7
        ),
        diagnostic(
          "table.reservedTypeName",
          "'OwningRecord' is the name of a generated alias inside 'Draft' and 'Patch' and hides this type there; qualify the type or refer to it through a typealias with another name",
          line: 7,
          column: 7
        ),
        diagnostic(
          "table.reservedTypeName",
          "'OwningRecord' is the name of a generated alias inside 'Draft' and 'Patch' and hides this type there; qualify the type or refer to it through a typealias with another name",
          line: 8,
          column: 15
        ),
        diagnostic(
          "table.reservedTypeName",
          "'OwningRecord' is the name of a generated alias inside 'Draft' and 'Patch' and hides this type there; qualify the type or refer to it through a typealias with another name",
          line: 9,
          column: 43
        ),
        diagnostic(
          "table.reservedTypeName",
          "'OwningRecord' is the name of a generated alias inside 'Draft' and 'Patch' and hides this type there; qualify the type or refer to it through a typealias with another name",
          line: 10,
          column: 7
        ),
        diagnostic(
          "table.reservedTypeName",
          "'OwningRecord' is the name of a generated alias inside 'Draft' and 'Patch' and hides this type there; qualify the type or refer to it through a typealias with another name",
          line: 15,
          column: 7
        ),
      ]
    )
  }

  /// A qualified `OwningRecord`, `Owner.ID` and a longer identifier are not reported.
  func testReservedTypeNameAccepted() {
    let expansion = expand(
      ##"""
      @Table
      struct Pet {
        typealias RawID = Int
        var id: ID
        var ownerID: Models.OwningRecord.ID
        var keeperID: Owner.ID
        var kind: OwningRecordKind
      }
      """##
    )
    assertContains(expansion, "var ownerID: Models.OwningRecord.ID")
    assertContains(expansion, "var keeperID: Loom.Field<Owner.ID> = .unset")
  }

  func testViewMissingDefinition() {
    let source = ##"""
      @View("v")
      struct Listing {
        var name: String
      }

      @View("w")
      struct Other {
        var name: String
        var definition: ViewDefinition { .sql("") }
      }
      """##
    assertExpansion(
      source,
      ##"""
      struct Listing {
        var name: String
      }
      struct Other {
        var name: String
        var definition: ViewDefinition { .sql("") }
      }
      """##,
      diagnostics: [
        diagnostic(
          "view.missingDefinition",
          "@View requires 'static let definition: ViewDefinition'",
          line: 1,
          column: 1
        ),
        diagnostic(
          "view.missingDefinition",
          "@View requires 'static let definition: ViewDefinition'",
          line: 6,
          column: 1
        ),
      ]
    )
  }

  /// Each ignored argument warns and the view still expands; a name, `as:` and `primaryKey:` are used.
  func testViewIgnoredColumnArguments() {
    let source = ##"""
      @View("v")
      struct Listing {
        @Column(autoincrement: true) var a: Int
        @Column(unique: true) var b: Int
        @Column(index: true) var c: Int
        @Column(default: .value(1)) var d: Int
        @Column(version: true) var e: Int
        @Column(references: .none) var f: User.ID
        @Column(onDelete: .cascade) var g: User.ID
        @Column(onUpdate: .cascade) var h: User.ID
        @Column(insert: false) var i: Int
        @Column(update: false) var j: Int
        @Column("k2", as: TextDate.self, primaryKey: true) var k: Date
        static let definition: ViewDefinition = .sql("SELECT 1")
      }
      """##
    assertExpansion(
      source,
      ##"""
      struct Listing {
        var a: Int
        var b: Int
        var c: Int
        var d: Int
        var e: Int
        var f: User.ID
        var g: User.ID
        var h: User.ID
        var i: Int
        var j: Int
        var k: Date
        static let definition: ViewDefinition = .sql("SELECT 1")

        typealias ID = Date

        var id: ID { self.k }

        typealias Live = Loom.Live<Listing>

        init(a: Int, b: Int, c: Int, d: Int, e: Int, f: User.ID, g: User.ID, h: User.ID, i: Int, j: Int, k: Date) {
          self.a = a
          self.b = b
          self.c = c
          self.d = d
          self.e = e
          self.f = f
          self.g = g
          self.h = h
          self.i = i
          self.j = j
          self.k = k
        }

        struct Columns: Loom.ColumnNamespace {
          let a: LoomCore.ColumnExpression<Int>
          let b: LoomCore.ColumnExpression<Int>
          let c: LoomCore.ColumnExpression<Int>
          let d: LoomCore.ColumnExpression<Int>
          let e: LoomCore.ColumnExpression<Int>
          let f: LoomCore.ColumnExpression<User.ID>
          let g: LoomCore.ColumnExpression<User.ID>
          let h: LoomCore.ColumnExpression<User.ID>
          let i: LoomCore.ColumnExpression<Int>
          let j: LoomCore.ColumnExpression<Int>
          let k: LoomCore.ColumnExpression<TextDate>
          init(qualifier: String) {
            self.a = LoomCore.ColumnExpression("a", of: qualifier)
            self.b = LoomCore.ColumnExpression("b", of: qualifier)
            self.c = LoomCore.ColumnExpression("c", of: qualifier)
            self.d = LoomCore.ColumnExpression("d", of: qualifier)
            self.e = LoomCore.ColumnExpression("e", of: qualifier)
            self.f = LoomCore.ColumnExpression("f", of: qualifier)
            self.g = LoomCore.ColumnExpression("g", of: qualifier)
            self.h = LoomCore.ColumnExpression("h", of: qualifier)
            self.i = LoomCore.ColumnExpression("i", of: qualifier)
            self.j = LoomCore.ColumnExpression("j", of: qualifier)
            self.k = LoomCore.ColumnExpression("k2", of: qualifier)
          }
        }
      }

      extension Listing: Loom.Record {
        static let tableName: String = "v"
        static let columnNames: [String] = ["a", "b", "c", "d", "e", "f", "g", "h", "i", "j", "k2"]
        static let columns: Columns = Columns(qualifier: "v")
        static let selectList: String =
          #""v"."a", "v"."b", "v"."c", "v"."d", "v"."e", "v"."f", "v"."g", "v"."h", "v"."i", "v"."j", "v"."k2""#

        @LoomCore.DatabaseActor
        static func read(from stmt: borrowing LoomCore.StatementHandle, startingAt index: inout LoomCore.ManagedIndex) throws -> Listing {
          Listing(
            a: try Int.column(of: stmt, at: &index),
            b: try Int.column(of: stmt, at: &index),
            c: try Int.column(of: stmt, at: &index),
            d: try Int.column(of: stmt, at: &index),
            e: try Int.column(of: stmt, at: &index),
            f: try User.ID.column(of: stmt, at: &index),
            g: try User.ID.column(of: stmt, at: &index),
            h: try User.ID.column(of: stmt, at: &index),
            i: try Int.column(of: stmt, at: &index),
            j: try Int.column(of: stmt, at: &index),
            k: try TextDate.column(of: stmt, at: &index).value
          )
        }
      }

      extension Listing: Loom.Identified {
        static let primaryKeyColumns: [String] = ["k2"]
        static let primaryKeyPredicate: String = #""v"."k2" = ?"#
        static let primaryKeyIsRowID: Bool = false
        static let selectByIDSQL: String =
          #"SELECT "v"."a", "v"."b", "v"."c", "v"."d", "v"."e", "v"."f", "v"."g", "v"."h", "v"."i", "v"."j", "v"."k2" FROM "v" WHERE "v"."k2" = ?"#
        static let existsByIDSQL: String = #"SELECT 1 FROM "v" WHERE "v"."k2" = ?"#
      }

      extension Listing: Loom.ViewRecord {}

      extension Listing: Equatable {}
      """##,
      diagnostics: [
        diagnostic(
          "view.ignoredColumnArgument",
          "argument ignored on a view column",
          line: 3,
          column: 11,
          severity: .warning
        ),
        diagnostic(
          "view.ignoredColumnArgument",
          "argument ignored on a view column",
          line: 4,
          column: 11,
          severity: .warning
        ),
        diagnostic(
          "view.ignoredColumnArgument",
          "argument ignored on a view column",
          line: 5,
          column: 11,
          severity: .warning
        ),
        diagnostic(
          "view.ignoredColumnArgument",
          "argument ignored on a view column",
          line: 6,
          column: 11,
          severity: .warning
        ),
        diagnostic(
          "view.ignoredColumnArgument",
          "argument ignored on a view column",
          line: 7,
          column: 11,
          severity: .warning
        ),
        diagnostic(
          "view.ignoredColumnArgument",
          "argument ignored on a view column",
          line: 8,
          column: 11,
          severity: .warning
        ),
        diagnostic(
          "view.ignoredColumnArgument",
          "argument ignored on a view column",
          line: 9,
          column: 11,
          severity: .warning
        ),
        diagnostic(
          "view.ignoredColumnArgument",
          "argument ignored on a view column",
          line: 10,
          column: 11,
          severity: .warning
        ),
        diagnostic(
          "view.ignoredColumnArgument",
          "argument ignored on a view column",
          line: 11,
          column: 11,
          severity: .warning
        ),
        diagnostic(
          "view.ignoredColumnArgument",
          "argument ignored on a view column",
          line: 12,
          column: 11,
          severity: .warning
        ),
      ]
    )
    let expansion = expand(source, allowingDiagnostics: true)
    assertContains(
      expansion,
      #"static let columnNames: [String] = ["a", "b", "c", "d", "e", "f", "g", "h", "i", "j", "k2"]"#
    )
    assertContains(expansion, "typealias ID = Date")
  }

  func testViewIndex() {
    let source = ##"""
      @View("v")
      struct Listing {
        var name: String
        static let definition: ViewDefinition = .sql("SELECT 1")
        #Index<Listing>(\.name)
        #Unique<Listing>(\.name)
      }
      """##
    assertExpansion(
      source,
      ##"""
      struct Listing {
        var name: String
        static let definition: ViewDefinition = .sql("SELECT 1")
      }
      """##,
      diagnostics: [
        diagnostic("view.index", "views have no indexes", line: 5, column: 3),
        diagnostic("view.index", "views have no indexes", line: 6, column: 3),
      ]
    )
  }
}
