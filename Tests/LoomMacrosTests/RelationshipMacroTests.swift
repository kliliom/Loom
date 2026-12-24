import XCTest

/// Relationship classification, loader calls and diagnostics (`05-relationships.md` §4, §11).
final class RelationshipMacroTests: XCTestCase {
  /// The excerpt of `05` §4: the memberwise `init` and the `Record` extension, character for character.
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
    assertContains(
      expansion,
      ##"""
        init(
          id: ID,
          userID: User.ID,
          fileID: File.ID,
          size: Int,
          count: Int,
          file: File? = nil,
          attributes: [Attributes] = []
        ) {
          self.id = id
          self.userID = userID
          self.fileID = fileID
          self.size = size
          self.count = count
          self.file = file
          self.attributes = attributes
        }
      """##
    )
    assertContains(
      expansion,
      ##"""
      extension UserFile: Loom.Record {
        static let tableName: String = "user_file"
        static let columnNames: [String] = ["id", "user_id", "file_id", "size", "count"]
        static let columns: Columns = Columns(qualifier: "user_file")
        static let selectList: String =
          #""user_file"."id", "user_file"."user_id", "user_file"."file_id", "user_file"."size", "user_file"."count""#

        @LoomCore.DatabaseActor
        static func read(from stmt: borrowing LoomCore.StatementHandle, startingAt index: inout LoomCore.ManagedIndex) throws -> UserFile {
          UserFile(
            id: try ID.column(of: stmt, at: &index),
            userID: try User.ID.column(of: stmt, at: &index),
            fileID: try File.ID.column(of: stmt, at: &index),
            size: try Int.column(of: stmt, at: &index),
            count: try Int.column(of: stmt, at: &index),
            file: nil,
            attributes: []
          )
        }

        static let hasRelationships: Bool = true
        @LoomCore.DatabaseActor
        static func loadRelationships(into rows: inout [UserFile], on database: LoomCore.Database) async throws {
          try await Loom.RelationshipLoader.loadToOne(
            &rows, into: \.file, foreignKey: \.fileID, target: File.self, on: database)
          try await Loom.RelationshipLoader.loadToMany(
            &rows, into: \.attributes, child: Attributes.self, inverse: nil, property: "attributes", on: database)
        }
      }
      """##
    )
    assertContains(expansion, "struct Columns: Loom.ColumnNamespace {")
    assertContains(expansion, "struct Draft: Loom.DraftProtocol {")
    assertContains(expansion, "struct Patch: Loom.PatchProtocol {")
  }

  /// `file` and `attributes` are absent from `Columns`, `Draft`, `Patch`, `columnNames`, `selectList` and `schema`.
  func testToOneInferred() {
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
    assertContains(
      expansion,
      ##"""
          try await Loom.RelationshipLoader.loadToOne(
            &rows, into: \.file, foreignKey: \.fileID, target: File.self, on: database)
      """##
    )
    assertContains(expansion, #"static let columnNames: [String] = ["id", "user_id", "file_id", "size", "count"]"#)
    for head in ["struct Columns", "struct Draft", "struct Patch", "extension UserFile: Loom.TableRecord"] {
      let part = declaration(head, in: expansion)
      assertAbsent(part, "file:")
      assertAbsent(part, "self.file ")
      assertAbsent(part, "\"file\"")
      assertAbsent(part, "attributes")
    }
    assertAbsent(expansion, #""user_file"."file""#)
    assertAbsent(expansion, #""user_file"."attributes""#)
  }

  /// A sibling typed `File.ID?` or `Optional<File.ID>` gives the same call.
  func testToOneNullableKey() {
    let expansion = expand(
      ##"""
      @Table
      struct Attachment {
        typealias RawID = Int
        var id: ID
        var fileID: File.ID?
        var file: File?
        var ownerID: Optional<User.ID>
        var owner: Optional<User>
      }
      """##
    )
    assertContains(expansion, #"&rows, into: \.file, foreignKey: \.fileID, target: File.self, on: database)"#)
    assertContains(expansion, #"&rows, into: \.owner, foreignKey: \.ownerID, target: User.self, on: database)"#)
    assertContains(expansion, "file: File? = nil,")
    assertContains(expansion, "owner: Optional<User> = nil")
  }

  /// `Note?` without a `Note.ID` sibling is a nullable column (rule 8).
  func testToOneZeroCandidates() {
    let expansion = expand(
      ##"""
      @Table
      struct Entry {
        typealias RawID = Int
        var id: ID
        var note: Note?
      }
      """##
    )
    assertContains(expansion, "let note: LoomCore.ColumnExpression<Note?>")
    assertContains(expansion, #"static let columnNames: [String] = ["id", "note"]"#)
    assertContains(
      expansion,
      #"Loom.ColumnSchema(name: "note", storage: .strict(Note.defaultSQLStorageType), nullable: true),"#
    )
    assertAbsent(expansion, "RelationshipLoader")
    assertAbsent(expansion, "hasRelationships")
  }

  /// `Models.File?` matches a sibling typed `Models.File.ID` and not one typed `File.ID`: in `B` it is a column.
  func testToOneModuleQualified() {
    let expansion = expand(
      ##"""
      @Table
      struct A {
        typealias RawID = Int
        var id: ID
        var fileID: Models.File.ID
        var file: Models.File?
      }

      @Table
      struct B {
        typealias RawID = Int
        var id: ID
        var fileID: File.ID
        var file: Models.File?
      }
      """##
    )
    assertContains(expansion, #"&rows, into: \.file, foreignKey: \.fileID, target: Models.File.self, on: database)"#)
    assertContains(expansion, "let file: LoomCore.ColumnExpression<Models.File?>")
    assertContains(expansion, #"static let columnNames: [String] = ["id", "file_id", "file"]"#)
    XCTAssertEqual(expansion.components(separatedBy: "loadToOne").count - 1, 1)
  }

  /// Rule 7: one fix-it per candidate, each inserting the rooted attribute.
  func testToOneAmbiguous() {
    let source = ##"""
      @Table
      struct Revision {
        typealias RawID = Int
        var id: ID
        var fileID: File.ID
        var previousFileID: File.ID?
        var file: File?
      }
      """##
    assertExpansion(
      source,
      ##"""
      struct Revision {
        typealias RawID = Int
        var id: ID
        var fileID: File.ID
        var previousFileID: File.ID?
        var file: File?
      }
      """##,
      diagnostics: [
        diagnostic(
          "relation.ambiguousToOne",
          #"'file' is ambiguous: 'fileID' and 'previousFileID' are both typed 'File.ID'. Add '@Relation(via: \Revision.fileID)' to choose the foreign key."#,
          line: 7,
          column: 7,
          fixIts: [#"add '@Relation(via: \Revision.fileID)'"#, #"add '@Relation(via: \Revision.previousFileID)'"#]
        )
      ],
      applyFixIts: [#"add '@Relation(via: \Revision.previousFileID)'"#],
      fixedSource: ##"""
        @Table
        struct Revision {
          typealias RawID = Int
          var id: ID
          var fileID: File.ID
          var previousFileID: File.ID?
          @Relation(via: \Revision.previousFileID) var file: File?
        }
        """##
    )
  }

  /// `05` §4.2, character for character; `\Self.previousFileID` produces the identical expansion.
  func testToOneVia() {
    let expansion = expand(
      ##"""
      @Table
      struct Revision {
        typealias RawID = Int
        var id: ID
        var fileID: File.ID
        var previousFileID: File.ID?
        @Relation(via: \Revision.fileID) var file: File?
        @Relation(via: \Revision.previousFileID) var previous: File?
      }
      """##
    )
    assertContains(
      expansion,
      ##"""
        @LoomCore.DatabaseActor
        static func loadRelationships(into rows: inout [Revision], on database: LoomCore.Database) async throws {
          try await Loom.RelationshipLoader.loadToOne(
            &rows, into: \.file, foreignKey: \.fileID, target: File.self, on: database)
          try await Loom.RelationshipLoader.loadToOne(
            &rows, into: \.previous, foreignKey: \.previousFileID, target: File.self, on: database)
        }
      """##
    )
    let withSelf = expand(
      ##"""
      @Table
      struct Revision {
        typealias RawID = Int
        var id: ID
        var fileID: File.ID
        var previousFileID: File.ID?
        @Relation(via: \Self.fileID) var file: File?
        @Relation(via: \Self.previousFileID) var previous: File?
      }
      """##
    )
    XCTAssertEqual(withSelf.replacingOccurrences(of: #"\Self."#, with: #"\Revision."#), expansion)
  }

  /// Rule 5: the named sibling is taken on trust, whatever its written type.
  func testToOneViaOtherSpelling() {
    let expansion = expand(
      ##"""
      @Table
      struct Entry {
        typealias RawID = Int
        var id: ID
        var fileID: File.ID
        @Relation(via: \Self.fileID) var usage: FileUsage?
      }
      """##
    )
    assertContains(
      expansion,
      ##"""
          try await Loom.RelationshipLoader.loadToOne(
            &rows, into: \.usage, foreignKey: \.fileID, target: FileUsage.self, on: database)
      """##
    )
  }

  /// `via:` rooted at another type, `inverse:` rooted at a type other than the element type; the fix-it replaces the root.
  func testKeyPathRoot() {
    let source = ##"""
      @Table
      struct Revision {
        typealias RawID = Int
        var id: ID
        var fileID: File.ID
        @Relation(via: \File.id) var file: File?
        @Relation(inverse: \User.id) var notes: [Note]
      }
      """##
    assertExpansion(
      source,
      ##"""
      struct Revision {
        typealias RawID = Int
        var id: ID
        var fileID: File.ID
        var file: File?
        var notes: [Note]
      }
      """##,
      diagnostics: [
        diagnostic(
          "relation.keyPathRoot",
          "'via:' must be rooted at 'Revision' (or 'Self').",
          line: 6,
          column: 19,
          fixIts: ["replace the root with 'Revision'"]
        ),
        diagnostic(
          "relation.keyPathRoot",
          "'inverse:' must be rooted at 'Note', the element type of 'notes'.",
          line: 7,
          column: 23,
          fixIts: ["replace the root with 'Note'"]
        ),
      ],
      applyFixIts: ["replace the root with 'Revision'", "replace the root with 'Note'"],
      fixedSource: ##"""
        @Table
        struct Revision {
          typealias RawID = Int
          var id: ID
          var fileID: File.ID
          @Relation(via: \Revision.id) var file: File?
          @Relation(inverse: \Note.id) var notes: [Note]
        }
        """##
    )
  }

  /// The pre-check of `05` §4.4: every spelling, whatever attributes the property carries; `[Node]` is not affected.
  func testSelfToOne() {
    let source = ##"""
      @Table
      struct Node {
        typealias RawID = Int
        var id: ID
        var parentID: Node.ID?
        var a: Node?
        var b: Optional<Node>
        var c: Self?
        var d: Node
        @Column var e: Node?
        @Transient var f: Node? = nil
        var g: Self
        var children: [Node]
      }
      """##
    assertExpansion(
      source,
      ##"""
      struct Node {
        typealias RawID = Int
        var id: ID
        var parentID: Node.ID?
        var a: Node?
        var b: Optional<Node>
        var c: Self?
        var d: Node
        var e: Node?
        var f: Node? = nil
        var g: Self
        var children: [Node]
      }
      """##,
      diagnostics: [
        diagnostic(
          "relation.selfToOne",
          "'a' would store a 'Node' inside 'Node', which a struct cannot do. Keep the 'Node.ID' column and fetch the parent by id, or declare the other direction as 'var children: [Node]'.",
          line: 6,
          column: 7
        ),
        diagnostic(
          "relation.selfToOne",
          "'b' would store a 'Node' inside 'Node', which a struct cannot do. Keep the 'Node.ID' column and fetch the parent by id, or declare the other direction as 'var children: [Node]'.",
          line: 7,
          column: 7
        ),
        diagnostic(
          "relation.selfToOne",
          "'c' would store a 'Node' inside 'Node', which a struct cannot do. Keep the 'Node.ID' column and fetch the parent by id, or declare the other direction as 'var children: [Node]'.",
          line: 8,
          column: 7
        ),
        diagnostic(
          "relation.selfToOne",
          "'d' would store a 'Node' inside 'Node', which a struct cannot do. Keep the 'Node.ID' column and fetch the parent by id, or declare the other direction as 'var children: [Node]'.",
          line: 9,
          column: 7
        ),
        diagnostic(
          "relation.selfToOne",
          "'e' would store a 'Node' inside 'Node', which a struct cannot do. Keep the 'Node.ID' column and fetch the parent by id, or declare the other direction as 'var children: [Node]'.",
          line: 10,
          column: 15
        ),
        diagnostic(
          "relation.selfToOne",
          "'f' would store a 'Node' inside 'Node', which a struct cannot do. Keep the 'Node.ID' column and fetch the parent by id, or declare the other direction as 'var children: [Node]'.",
          line: 11,
          column: 18
        ),
        diagnostic(
          "relation.selfToOne",
          "'g' would store a 'Node' inside 'Node', which a struct cannot do. Keep the 'Node.ID' column and fetch the parent by id, or declare the other direction as 'var children: [Node]'.",
          line: 12,
          column: 7
        ),
      ]
    )
  }

  /// Without a `parentID` sibling, and with the qualified spelling of a nested model.
  func testSelfToOneWithoutSibling() {
    let source = ##"""
      @Table
      struct Node {
        typealias RawID = Int
        var id: ID
        var parent: Node?
      }

      enum Outer {
        @Table
        struct Node {
          typealias RawID = Int
          var id: ID
          var parent: Outer.Node?
        }
      }
      """##
    assertExpansion(
      source,
      ##"""
      struct Node {
        typealias RawID = Int
        var id: ID
        var parent: Node?
      }

      enum Outer {
        struct Node {
          typealias RawID = Int
          var id: ID
          var parent: Outer.Node?
        }
      }
      """##,
      diagnostics: [
        diagnostic(
          "relation.selfToOne",
          "'parent' would store a 'Node' inside 'Node', which a struct cannot do. Keep the 'Node.ID' column and fetch the parent by id, or declare the other direction as 'var children: [Node]'.",
          line: 5,
          column: 7
        ),
        diagnostic(
          "relation.selfToOne",
          "'parent' would store a 'Node' inside 'Node', which a struct cannot do. Keep the 'Node.ID' column and fetch the parent by id, or declare the other direction as 'var children: [Node]'.",
          line: 13,
          column: 9
        ),
      ]
    )
  }

  /// In a `@View` the same diagnostic, not `relation.onView`.
  func testSelfToOneInView() {
    let source = ##"""
      @View("v")
      struct Node {
        var id: Int
        var parent: Node?
        static let definition: ViewDefinition = .sql("SELECT 1")
      }
      """##
    assertExpansion(
      source,
      ##"""
      struct Node {
        var id: Int
        var parent: Node?
        static let definition: ViewDefinition = .sql("SELECT 1")
      }
      """##,
      diagnostics: [
        diagnostic(
          "relation.selfToOne",
          "'parent' would store a 'Node' inside 'Node', which a struct cannot do. Keep the 'Node.ID' column and fetch the parent by id, or declare the other direction as 'var children: [Node]'.",
          line: 4,
          column: 7
        )
      ]
    )
  }

  func testSelfToManyExpansion() {
    let expansion = expand(
      ##"""
      @Table
      struct Node {
        typealias RawID = Int
        var id: Node.ID
        var parentID: Node.ID?
        var children: [Node]
      }
      """##
    )
    assertContains(
      expansion,
      ##"""
          try await Loom.RelationshipLoader.loadToMany(
            &rows, into: \.children, child: Node.self, inverse: nil, property: "children", on: database)
      """##
    )
    assertContains(expansion, #"static let columnNames: [String] = ["id", "parent_id"]"#)
    assertContains(expansion, "let parentID: LoomCore.ColumnExpression<Node.ID?>")
    XCTAssertEqual(expansion.components(separatedBy: "Loom.ForeignKeyDescriptor(").count - 1, 1)
    assertContains(
      expansion,
      #"Loom.ForeignKeyDescriptor(column: "parent_id", target: Node.self, keyPath: \Node.parentID, nullable: true),"#
    )
  }

  /// A key typed with another record's id is an ordinary candidate.
  func testSharedKeyToOne() {
    let expansion = expand(
      ##"""
      @Table
      struct FileMeta {
        var id: File.ID
        var note: String
        var file: File?
      }
      """##
    )
    assertContains(expansion, #"&rows, into: \.file, foreignKey: \.id, target: File.self, on: database)"#)
  }

  /// A relationship, a transient, a computed property, the property itself and an unknown name.
  func testToOneViaNotFound() {
    let source = ##"""
      @Table
      struct Revision {
        typealias RawID = Int
        var id: ID
        var fileID: File.ID
        var file: File?
        @Transient var cache: Int = 0
        var computed: File.ID { fileID }
        @Relation(via: \Revision.file) var a: File?
        @Relation(via: \Revision.cache) var b: File?
        @Relation(via: \Revision.computed) var c: File?
        @Relation(via: \Self.d) var d: File?
        @Relation(via: \Revision.missing) var e: File?
      }
      """##
    assertExpansion(
      source,
      ##"""
      struct Revision {
        typealias RawID = Int
        var id: ID
        var fileID: File.ID
        var file: File?
        var cache: Int = 0
        var computed: File.ID { fileID }
        var a: File?
        var b: File?
        var c: File?
        var d: File?
        var e: File?
      }
      """##,
      diagnostics: [
        diagnostic("relation.viaNotFound", "'file' is not a column of 'Revision'.", line: 9, column: 28),
        diagnostic("relation.viaNotFound", "'cache' is not a column of 'Revision'.", line: 10, column: 28),
        diagnostic("relation.viaNotFound", "'computed' is not a column of 'Revision'.", line: 11, column: 28),
        diagnostic("relation.viaNotFound", "'d' is not a column of 'Revision'.", line: 12, column: 24),
        diagnostic("relation.viaNotFound", "'missing' is not a column of 'Revision'.", line: 13, column: 28),
      ]
    )
  }

  /// Rule 9; the fix-it inserts `?`.
  func testToOneNonOptional() {
    let source = ##"""
      @Table
      struct Entry {
        typealias RawID = Int
        var id: ID
        var fileID: File.ID
        var file: File
        var ownerID: User.ID?
        var owner: User
      }
      """##
    assertExpansion(
      source,
      ##"""
      struct Entry {
        typealias RawID = Int
        var id: ID
        var fileID: File.ID
        var file: File
        var ownerID: User.ID?
        var owner: User
      }
      """##,
      diagnostics: [
        diagnostic(
          "relation.nonOptionalToOne",
          "'file' is a to-one relationship to 'File' (sibling 'fileID' is typed 'File.ID') and must be optional. Declare it as 'File?'.",
          line: 6,
          column: 7,
          fixIts: ["make 'file' optional"]
        ),
        diagnostic(
          "relation.nonOptionalToOne",
          "'owner' is a to-one relationship to 'User' (sibling 'ownerID' is typed 'User.ID?') and must be optional. Declare it as 'User?'.",
          line: 8,
          column: 7,
          fixIts: ["make 'owner' optional"]
        ),
      ],
      applyFixIts: ["make 'file' optional", "make 'owner' optional"],
      fixedSource: ##"""
        @Table
        struct Entry {
          typealias RawID = Int
          var id: ID
          var fileID: File.ID
          var file: File?
          var ownerID: User.ID?
          var owner: User?
        }
        """##
    )
  }

  /// Rule 4.
  func testOptionalArray() {
    let source = ##"""
      @Table
      struct Entry {
        typealias RawID = Int
        var id: ID
        var a: [Attributes]?
        var b: Optional<[Attributes]>
        var c: Array<Attributes>?
      }
      """##
    assertExpansion(
      source,
      ##"""
      struct Entry {
        typealias RawID = Int
        var id: ID
        var a: [Attributes]?
        var b: Optional<[Attributes]>
        var c: Array<Attributes>?
      }
      """##,
      diagnostics: [
        diagnostic(
          "relation.optionalArray",
          "'[Attributes]?' is not a relationship. Use '[Attributes]' for a to-many relationship or add '@Column' for a JSON column.",
          line: 5,
          column: 10
        ),
        diagnostic(
          "relation.optionalArray",
          "'[Attributes]?' is not a relationship. Use '[Attributes]' for a to-many relationship or add '@Column' for a JSON column.",
          line: 6,
          column: 10
        ),
        diagnostic(
          "relation.optionalArray",
          "'[Attributes]?' is not a relationship. Use '[Attributes]' for a to-many relationship or add '@Column' for a JSON column.",
          line: 7,
          column: 10
        ),
      ]
    )
  }

  /// With `@Column` an optional array is a nullable JSON column (rule 2).
  func testOptionalArrayColumn() {
    let expansion = expand(
      ##"""
      @Table
      struct Entry {
        typealias RawID = Int
        var id: ID
        @Column var tags: [String]?
      }
      """##
    )
    assertContains(expansion, "let tags: LoomCore.ColumnExpression<[String]?>")
    assertContains(expansion, "nullable: true),")
    assertAbsent(expansion, "RelationshipLoader")
  }

  func testMustBeVar() {
    let source = ##"""
      @Table
      struct Entry {
        typealias RawID = Int
        var id: ID
        var fileID: File.ID
        let file: File?
        let attributes: [Attributes]
      }
      """##
    assertExpansion(
      source,
      ##"""
      struct Entry {
        typealias RawID = Int
        var id: ID
        var fileID: File.ID
        let file: File?
        let attributes: [Attributes]
      }
      """##,
      diagnostics: [
        diagnostic(
          "relation.mustBeVar",
          "Relationship properties must be 'var'; Loom assigns them after decoding.",
          line: 6,
          column: 3
        ),
        diagnostic(
          "relation.mustBeVar",
          "Relationship properties must be 'var'; Loom assigns them after decoding.",
          line: 7,
          column: 3
        ),
      ]
    )
  }

  func testInitializerRejected() {
    let source = ##"""
      @Table
      struct Entry {
        typealias RawID = Int
        var id: ID
        var fileID: File.ID
        var file: File? = File(id: 1)
        var attributes: [Attributes] = [Attributes()]
        var notes: [Note] = .init()
      }
      """##
    assertExpansion(
      source,
      ##"""
      struct Entry {
        typealias RawID = Int
        var id: ID
        var fileID: File.ID
        var file: File? = File(id: 1)
        var attributes: [Attributes] = [Attributes()]
        var notes: [Note] = .init()
      }
      """##,
      diagnostics: [
        diagnostic(
          "relation.initializer",
          "Relationship properties are filled by loading; remove the initializer or use the default 'nil' / '[]'.",
          line: 6,
          column: 21
        ),
        diagnostic(
          "relation.initializer",
          "Relationship properties are filled by loading; remove the initializer or use the default 'nil' / '[]'.",
          line: 7,
          column: 34
        ),
        diagnostic(
          "relation.initializer",
          "Relationship properties are filled by loading; remove the initializer or use the default 'nil' / '[]'.",
          line: 8,
          column: 23
        ),
      ]
    )
  }

  /// `= nil` and `= []` are accepted.
  func testInitializerCanonical() {
    let source = ##"""
      @Table
      struct Entry {
        typealias RawID = Int
        var id: ID
        var fileID: File.ID
        var file: File? = nil
        var attributes: [Attributes] = []
      }
      """##
    assertExpansion(
      source,
      ##"""
      struct Entry {
        typealias RawID = Int
        var id: ID
        var fileID: File.ID
        var file: File? = nil
        var attributes: [Attributes] = []

        typealias ID = Loom.EntityID<Entry, Int>

        typealias Live = Loom.Live<Entry>

        init(id: ID, fileID: File.ID, file: File? = nil, attributes: [Attributes] = []) {
          self.id = id
          self.fileID = fileID
          self.file = file
          self.attributes = attributes
        }

        struct Columns: Loom.ColumnNamespace {
          let id: LoomCore.ColumnExpression<ID>
          let fileID: LoomCore.ColumnExpression<File.ID>
          init(qualifier: String) {
            self.id = LoomCore.ColumnExpression("id", of: qualifier)
            self.fileID = LoomCore.ColumnExpression("file_id", of: qualifier)
          }
        }

        struct Draft: Loom.DraftProtocol {
          typealias OwningRecord = Entry
          var id: ID?
          var fileID: File.ID
          init(id: ID? = nil, fileID: File.ID) {
            self.id = id
            self.fileID = fileID
          }
          init(_ row: Entry) {
            self.init(id: row.id, fileID: row.fileID)
          }
        }

        struct Patch: Loom.PatchProtocol {
          typealias OwningRecord = Entry
          var fileID: Loom.Field<File.ID> = .unset
          init() {}
          var assignments: [(column: String, binder: LoomCore.Database.ManagedBinder)] {
            var result: [(column: String, binder: LoomCore.Database.ManagedBinder)] = []
            if case .set(let value) = self.fileID { result.append(("\"file_id\"", value.managedBinder)) }
            return result
          }
        }
      }

      extension Entry: Loom.Record {
        static let tableName: String = "entry"
        static let columnNames: [String] = ["id", "file_id"]
        static let columns: Columns = Columns(qualifier: "entry")
        static let selectList: String = #""entry"."id", "entry"."file_id""#
        @LoomCore.DatabaseActor
        static func read(from stmt: borrowing LoomCore.StatementHandle, startingAt index: inout LoomCore.ManagedIndex) throws -> Entry {
          Entry(
            id: try ID.column(of: stmt, at: &index),
            fileID: try File.ID.column(of: stmt, at: &index),
            file: nil,
            attributes: []
          )
        }

        static let hasRelationships: Bool = true
        @LoomCore.DatabaseActor
        static func loadRelationships(into rows: inout [Entry], on database: LoomCore.Database) async throws {
          try await Loom.RelationshipLoader.loadToOne(
            &rows, into: \.file, foreignKey: \.fileID, target: File.self, on: database)
          try await Loom.RelationshipLoader.loadToMany(
            &rows, into: \.attributes, child: Attributes.self, inverse: nil, property: "attributes", on: database)
        }
      }

      extension Entry: Loom.Identified {
        static let primaryKeyColumns: [String] = ["id"]
        static let primaryKeyPredicate: String = #""entry"."id" = ?"#
        static let primaryKeyIsRowID: Bool = true
        static func rowID(of id: ID) -> Int64? { Int64(id.rawValue) }
        static let selectByIDSQL: String =
          #"SELECT "entry"."id", "entry"."file_id" FROM "entry" WHERE "entry"."id" = ?"#
        static let existsByIDSQL: String = #"SELECT 1 FROM "entry" WHERE "entry"."id" = ?"#
      }

      extension Entry: Loom.TableRecord {
        static let schema: Loom.TableSchema = Loom.TableSchema(
          name: "entry",
          formerNames: [],
          columns: [
            Loom.ColumnSchema(name: "id", storage: .strict(ID.defaultSQLStorageType), nullable: false),
            Loom.ColumnSchema(name: "file_id", storage: .strict(File.ID.defaultSQLStorageType), nullable: false),
          ],
          primaryKey: ["id"],
          autoincrement: false,
          foreignKeys: [
            Loom.ForeignKeySchema(columns: ["file_id"], target: File.self, onDelete: .restrict, onUpdate: .cascade),
          ],
          indexes: [],
          uniques: [],
          checks: [],
          strict: true,
          withoutRowID: false
        )
        static let foreignKeys: [Loom.ForeignKeyDescriptor] = [
          Loom.ForeignKeyDescriptor(column: "file_id", target: File.self, keyPath: \Entry.fileID, nullable: false),
        ]

        static let insertSQL: String =
          #"INSERT INTO "entry" ("id", "file_id") VALUES (?, ?) RETURNING "entry"."id", "entry"."file_id""#
        static let insertIfAbsentSQL: String =
          #"INSERT INTO "entry" ("id", "file_id") VALUES (?, ?) ON CONFLICT DO NOTHING RETURNING "entry"."id", "entry"."file_id""#
        static func insertBinder(_ draft: Draft) -> LoomCore.Database.ManagedBinder {
          { stmt, index in
            try ID?.bind(to: stmt, value: draft.id, at: &index)
            try File.ID.bind(to: stmt, value: draft.fileID, at: &index)
          }
        }
        static func insertBinder(_ row: Entry) -> LoomCore.Database.ManagedBinder {
          { stmt, index in
            try ID.bind(to: stmt, value: row.id, at: &index)
            try File.ID.bind(to: stmt, value: row.fileID, at: &index)
          }
        }
      }

      extension Entry: Loom.IdentifiedTableRecord {
        static let versionColumn: String? = nil
        static let deleteByIDSQL: String = #"DELETE FROM "entry" WHERE "entry"."id" = ? RETURNING 1"#
        static let updateSQL: String =
          #"UPDATE "entry" SET "file_id" = ? WHERE "entry"."id" = ? RETURNING "entry"."id", "entry"."file_id""#
        static func updateBinder(_ row: Entry) -> LoomCore.Database.ManagedBinder {
          { stmt, index in
            try File.ID.bind(to: stmt, value: row.fileID, at: &index)
            try ID.bind(to: stmt, value: row.id, at: &index)
          }
        }
        static let upsertSQL: String =
          #"INSERT INTO "entry" ("id", "file_id") VALUES (?, ?) ON CONFLICT ("id") DO UPDATE SET "file_id" = "excluded"."file_id" RETURNING "entry"."id", "entry"."file_id""#
        static let upsertUpdatesOnConflict = true
      }

      extension Entry: Equatable {}
      """##
    )
    let expansion = expand(source, allowingDiagnostics: false)
    assertContains(expansion, "  init(id: ID, fileID: File.ID, file: File? = nil, attributes: [Attributes] = []) {")
    assertContains(
      expansion,
      ##"""
            file: nil,
            attributes: []
      """##
    )
  }

  func testConflictingAttributes() {
    let source = ##"""
      @Table
      struct Entry {
        typealias RawID = Int
        var id: ID
        var fileID: File.ID
        @Relation(via: \Entry.fileID) @Column var file: File?
        @Relation @Transient var cache: [Attributes] = []
      }
      """##
    assertExpansion(
      source,
      ##"""
      struct Entry {
        typealias RawID = Int
        var id: ID
        var fileID: File.ID
        var file: File?
        var cache: [Attributes] = []
      }
      """##,
      diagnostics: [
        diagnostic(
          "relation.conflictingAttributes",
          "'@Relation' cannot be combined with '@Column' or '@Transient'.",
          line: 6,
          column: 3
        ),
        diagnostic(
          "relation.conflictingAttributes",
          "'@Relation' cannot be combined with '@Column' or '@Transient'.",
          line: 7,
          column: 3
        ),
      ]
    )
  }

  func testViaOnToMany() {
    let source = ##"""
      @Table
      struct Entry {
        typealias RawID = Int
        var id: ID
        var fileID: File.ID
        @Relation(via: \Entry.fileID) var attributes: [Attributes]
      }
      """##
    assertExpansion(
      source,
      ##"""
      struct Entry {
        typealias RawID = Int
        var id: ID
        var fileID: File.ID
        var attributes: [Attributes]
      }
      """##,
      diagnostics: [
        diagnostic(
          "relation.viaOnToMany",
          "'via:' applies to to-one relationships; use 'inverse:' for '[Attributes]'.",
          line: 6,
          column: 18
        )
      ]
    )
  }

  /// On a to-one relationship and on an `X?` column alike: `relation.inverseOnToOne`, not `relation.notARelationship`.
  func testInverseOnToOne() {
    let source = ##"""
      @Table
      struct Entry {
        typealias RawID = Int
        var id: ID
        var fileID: File.ID
        @Relation(inverse: \File.entryID) var file: File?
        @Relation(inverse: \Document.authorID) var note: Note?
      }
      """##
    assertExpansion(
      source,
      ##"""
      struct Entry {
        typealias RawID = Int
        var id: ID
        var fileID: File.ID
        var file: File?
        var note: Note?
      }
      """##,
      diagnostics: [
        diagnostic(
          "relation.inverseOnToOne",
          "'inverse:' applies to to-many relationships; use 'via:' for 'File?'.",
          line: 6,
          column: 22
        ),
        diagnostic(
          "relation.inverseOnToOne",
          "'inverse:' applies to to-many relationships; use 'via:' for 'Note?'.",
          line: 7,
          column: 22
        ),
      ]
    )
  }

  /// Not a key-path literal with exactly one property component. A key path without a root is refused
  /// by the compiler first; the macro reports the same shape error.
  func testKeyPathShape() {
    let source = ##"""
      @Table
      struct Revision {
        typealias RawID = Int
        var id: ID
        var fileID: File.ID
        @Relation(via: \Revision.file.id) var a: File?
        @Relation(via: path) var b: File?
        @Relation(via: \Revision.fileID?) var c: File?
        @Relation(inverse: \Document.author.id) var d: [Document]
        @Relation(inverse: "authorID") var e: [Document]
        @Relation(via: \.fileID) var f: File?
      }
      """##
    assertExpansion(
      source,
      ##"""
      struct Revision {
        typealias RawID = Int
        var id: ID
        var fileID: File.ID
        var a: File?
        var b: File?
        var c: File?
        var d: [Document]
        var e: [Document]
        var f: File?
      }
      """##,
      diagnostics: [
        diagnostic("relation.keyPathShape", #"Expected a key path such as '\Revision.fileID'."#, line: 6, column: 18),
        diagnostic("relation.keyPathShape", #"Expected a key path such as '\Revision.fileID'."#, line: 7, column: 18),
        diagnostic("relation.keyPathShape", #"Expected a key path such as '\Revision.fileID'."#, line: 8, column: 18),
        diagnostic("relation.keyPathShape", #"Expected a key path such as '\Revision.fileID'."#, line: 9, column: 22),
        diagnostic("relation.keyPathShape", #"Expected a key path such as '\Revision.fileID'."#, line: 10, column: 22),
        diagnostic("relation.keyPathShape", #"Expected a key path such as '\Revision.fileID'."#, line: 11, column: 18),
      ]
    )
  }

  /// `@Relation` on a property that rule 8 or rule 10 makes a column, and on a computed property; reported at the attribute.
  func testNotARelationship() {
    let source = ##"""
      @Table
      struct Entry {
        typealias RawID = Int
        var id: ID
        var fileID: File.ID
        @Relation var count: Int
        @Relation var note: Note?
        @Relation(via: \Self.fileID) var usage: FileUsage
        @Relation(inverse: \Document.authorID) var total: Int
        @Relation var computed: Int { 0 }
      }
      """##
    assertExpansion(
      source,
      ##"""
      struct Entry {
        typealias RawID = Int
        var id: ID
        var fileID: File.ID
        var count: Int
        var note: Note?
        var usage: FileUsage
        var total: Int
        var computed: Int { 0 }
      }
      """##,
      diagnostics: [
        diagnostic(
          "relation.notARelationship",
          "'@Relation' applies only to 'X?' with a sibling 'X.ID' or to '[X]' properties.",
          line: 10,
          column: 3
        ),
        diagnostic(
          "relation.notARelationship",
          "'@Relation' applies only to 'X?' with a sibling 'X.ID' or to '[X]' properties.",
          line: 6,
          column: 3
        ),
        diagnostic(
          "relation.notARelationship",
          "'@Relation' applies only to 'X?' with a sibling 'X.ID' or to '[X]' properties.",
          line: 7,
          column: 3
        ),
        diagnostic(
          "relation.notARelationship",
          "'@Relation' applies only to 'X?' with a sibling 'X.ID' or to '[X]' properties.",
          line: 8,
          column: 3
        ),
        diagnostic(
          "relation.notARelationship",
          "'@Relation' applies only to 'X?' with a sibling 'X.ID' or to '[X]' properties.",
          line: 9,
          column: 3
        ),
      ]
    )
  }

  /// A bare `[X]` or `Array<X>` is a to-many relationship; `@Column var tags: [String]` is a column.
  func testToManyInferred() {
    let expansion = expand(
      ##"""
      @Table
      struct Entry {
        typealias RawID = Int
        var id: ID
        var attributes: [Attributes]
        var notes: Array<Note>
        @Column var tags: [String]
      }
      """##
    )
    assertContains(
      expansion,
      #"&rows, into: \.attributes, child: Attributes.self, inverse: nil, property: "attributes", on: database)"#
    )
    assertContains(
      expansion,
      #"&rows, into: \.notes, child: Note.self, inverse: nil, property: "notes", on: database)"#
    )
    assertContains(expansion, #"static let columnNames: [String] = ["id", "tags"]"#)
    assertContains(expansion, "attributes: [Attributes] = [], notes: Array<Note> = [], tags: [String]")
    XCTAssertEqual(expansion.components(separatedBy: "loadToMany").count - 1, 2)
  }

  /// `05` §4.1, character for character: the literal is copied.
  func testToManyInverse() {
    let expansion = expand(
      ##"""
      @Table
      struct User {
        typealias RawID = Int
        var id: ID
        var name: String
        @Relation(inverse: \Document.authorID) var authored: [Document]
        @Relation(inverse: \Document.editorID) var edited: [Document]
      }
      """##
    )
    assertContains(
      expansion,
      ##"""
        @LoomCore.DatabaseActor
        static func loadRelationships(into rows: inout [User], on database: LoomCore.Database) async throws {
          try await Loom.RelationshipLoader.loadToMany(
            &rows, into: \.authored, child: Document.self, inverse: \Document.authorID, property: "authored", on: database)
          try await Loom.RelationshipLoader.loadToMany(
            &rows, into: \.edited, child: Document.self, inverse: \Document.editorID, property: "edited", on: database)
        }
      """##
    )
  }

  func testToManyNeedsPrimaryKey() {
    let source = ##"""
      @Table
      struct Log {
        var message: String
        var lines: [LogLine]
      }
      """##
    assertExpansion(
      source,
      ##"""
      struct Log {
        var message: String
        var lines: [LogLine]
      }
      """##,
      diagnostics: [
        diagnostic(
          "relation.toManyNeedsPrimaryKey",
          "To-many relationships require a primary key on 'Log'; add 'typealias RawID' and 'var id: ID' or '@Column(primaryKey: true)'.",
          line: 4,
          column: 7
        )
      ]
    )
  }

  /// A to-one shape, a bare `[X]` and `@Relation` in a view. The message names the property's target type.
  func testViewRefusesRelationships() {
    let source = ##"""
      @View("v")
      struct Listing {
        var fileID: File.ID
        var file: File?
        var attributes: [Attributes]
        @Relation var count: Int
        @Relation(via: \Listing.fileID) var usage: FileUsage?
        @Column var tags: [String]
        static let definition: ViewDefinition = .sql("SELECT 1")
      }
      """##
    assertExpansion(
      source,
      ##"""
      struct Listing {
        var fileID: File.ID
        var file: File?
        var attributes: [Attributes]
        var count: Int
        var usage: FileUsage?
        var tags: [String]
        static let definition: ViewDefinition = .sql("SELECT 1")
      }
      """##,
      diagnostics: [
        diagnostic(
          "relation.onView",
          "Views do not load relationships. Keep the 'File.ID' column and fetch 'File' separately, or add '@Column' if '[File]' is a JSON column.",
          line: 4,
          column: 7
        ),
        diagnostic(
          "relation.onView",
          "Views do not load relationships. Keep the 'Attributes.ID' column and fetch 'Attributes' separately, or add '@Column' if '[Attributes]' is a JSON column.",
          line: 5,
          column: 7
        ),
        diagnostic(
          "relation.onView",
          "Views do not load relationships. Keep the 'Int.ID' column and fetch 'Int' separately, or add '@Column' if '[Int]' is a JSON column.",
          line: 6,
          column: 3
        ),
        diagnostic(
          "relation.onView",
          "Views do not load relationships. Keep the 'FileUsage.ID' column and fetch 'FileUsage' separately, or add '@Column' if '[FileUsage]' is a JSON column.",
          line: 7,
          column: 3
        ),
      ]
    )
  }

  /// Rule 9 does not apply to views, and `@Column var tags: [String]` is a JSON column there.
  func testViewNonOptionalBesideIDIsAColumn() {
    let expansion = expand(
      ##"""
      @View("v")
      struct Listing {
        var fileID: File.ID
        var file: File
        @Column var tags: [String]
        static let definition: ViewDefinition = .sql("SELECT 1")
      }
      """##
    )
    assertContains(expansion, #"static let columnNames: [String] = ["file_id", "file", "tags"]"#)
  }

  /// `@Column(references:)` plays no part in classification.
  func testReferencesNoneStillToOne() {
    let expansion = expand(
      ##"""
      @Table
      struct Entry {
        typealias RawID = Int
        var id: ID
        @Column(references: .none) var fileID: File.ID
        var file: File?
      }
      """##
    )
    assertContains(expansion, #"&rows, into: \.file, foreignKey: \.fileID, target: File.self, on: database)"#)
    assertContains(expansion, "static let foreignKeys: [Loom.ForeignKeyDescriptor] = []")
  }

  /// Present and `true` with relationships; absent without.
  func testHasRelationshipsEmitted() {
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
    assertContains(
      expansion,
      ##"""
        static let hasRelationships: Bool = true
        @LoomCore.DatabaseActor
        static func loadRelationships(into rows: inout [UserFile], on database: LoomCore.Database) async throws {
      """##
    )
    let plain = expand("@Table struct User { typealias RawID = Int; var id: ID; var name: String }")
    assertAbsent(plain, "hasRelationships")
    assertAbsent(plain, "loadRelationships")
    assertAbsent(plain, "RelationshipLoader")
  }

  /// `file: File? = nil`, `attributes: [Attributes] = []`; `read` passes `file: nil, attributes: []`.
  func testMemberwiseInitDefaultsAndReadSetsDefaults() {
    let source = ##"""
      @Table
      struct Entry {
        typealias RawID = Int
        var id: ID
        var fileID: File.ID
        var file: File?
        var attributes: [Attributes]
      }
      """##
    assertExpansion(
      source,
      ##"""
      struct Entry {
        typealias RawID = Int
        var id: ID
        var fileID: File.ID
        var file: File?
        var attributes: [Attributes]

        typealias ID = Loom.EntityID<Entry, Int>

        typealias Live = Loom.Live<Entry>

        init(id: ID, fileID: File.ID, file: File? = nil, attributes: [Attributes] = []) {
          self.id = id
          self.fileID = fileID
          self.file = file
          self.attributes = attributes
        }

        struct Columns: Loom.ColumnNamespace {
          let id: LoomCore.ColumnExpression<ID>
          let fileID: LoomCore.ColumnExpression<File.ID>
          init(qualifier: String) {
            self.id = LoomCore.ColumnExpression("id", of: qualifier)
            self.fileID = LoomCore.ColumnExpression("file_id", of: qualifier)
          }
        }

        struct Draft: Loom.DraftProtocol {
          typealias OwningRecord = Entry
          var id: ID?
          var fileID: File.ID
          init(id: ID? = nil, fileID: File.ID) {
            self.id = id
            self.fileID = fileID
          }
          init(_ row: Entry) {
            self.init(id: row.id, fileID: row.fileID)
          }
        }

        struct Patch: Loom.PatchProtocol {
          typealias OwningRecord = Entry
          var fileID: Loom.Field<File.ID> = .unset
          init() {}
          var assignments: [(column: String, binder: LoomCore.Database.ManagedBinder)] {
            var result: [(column: String, binder: LoomCore.Database.ManagedBinder)] = []
            if case .set(let value) = self.fileID { result.append(("\"file_id\"", value.managedBinder)) }
            return result
          }
        }
      }

      extension Entry: Loom.Record {
        static let tableName: String = "entry"
        static let columnNames: [String] = ["id", "file_id"]
        static let columns: Columns = Columns(qualifier: "entry")
        static let selectList: String = #""entry"."id", "entry"."file_id""#
        @LoomCore.DatabaseActor
        static func read(from stmt: borrowing LoomCore.StatementHandle, startingAt index: inout LoomCore.ManagedIndex) throws -> Entry {
          Entry(
            id: try ID.column(of: stmt, at: &index),
            fileID: try File.ID.column(of: stmt, at: &index),
            file: nil,
            attributes: []
          )
        }

        static let hasRelationships: Bool = true
        @LoomCore.DatabaseActor
        static func loadRelationships(into rows: inout [Entry], on database: LoomCore.Database) async throws {
          try await Loom.RelationshipLoader.loadToOne(
            &rows, into: \.file, foreignKey: \.fileID, target: File.self, on: database)
          try await Loom.RelationshipLoader.loadToMany(
            &rows, into: \.attributes, child: Attributes.self, inverse: nil, property: "attributes", on: database)
        }
      }

      extension Entry: Loom.Identified {
        static let primaryKeyColumns: [String] = ["id"]
        static let primaryKeyPredicate: String = #""entry"."id" = ?"#
        static let primaryKeyIsRowID: Bool = true
        static func rowID(of id: ID) -> Int64? { Int64(id.rawValue) }
        static let selectByIDSQL: String =
          #"SELECT "entry"."id", "entry"."file_id" FROM "entry" WHERE "entry"."id" = ?"#
        static let existsByIDSQL: String = #"SELECT 1 FROM "entry" WHERE "entry"."id" = ?"#
      }

      extension Entry: Loom.TableRecord {
        static let schema: Loom.TableSchema = Loom.TableSchema(
          name: "entry",
          formerNames: [],
          columns: [
            Loom.ColumnSchema(name: "id", storage: .strict(ID.defaultSQLStorageType), nullable: false),
            Loom.ColumnSchema(name: "file_id", storage: .strict(File.ID.defaultSQLStorageType), nullable: false),
          ],
          primaryKey: ["id"],
          autoincrement: false,
          foreignKeys: [
            Loom.ForeignKeySchema(columns: ["file_id"], target: File.self, onDelete: .restrict, onUpdate: .cascade),
          ],
          indexes: [],
          uniques: [],
          checks: [],
          strict: true,
          withoutRowID: false
        )
        static let foreignKeys: [Loom.ForeignKeyDescriptor] = [
          Loom.ForeignKeyDescriptor(column: "file_id", target: File.self, keyPath: \Entry.fileID, nullable: false),
        ]

        static let insertSQL: String =
          #"INSERT INTO "entry" ("id", "file_id") VALUES (?, ?) RETURNING "entry"."id", "entry"."file_id""#
        static let insertIfAbsentSQL: String =
          #"INSERT INTO "entry" ("id", "file_id") VALUES (?, ?) ON CONFLICT DO NOTHING RETURNING "entry"."id", "entry"."file_id""#
        static func insertBinder(_ draft: Draft) -> LoomCore.Database.ManagedBinder {
          { stmt, index in
            try ID?.bind(to: stmt, value: draft.id, at: &index)
            try File.ID.bind(to: stmt, value: draft.fileID, at: &index)
          }
        }
        static func insertBinder(_ row: Entry) -> LoomCore.Database.ManagedBinder {
          { stmt, index in
            try ID.bind(to: stmt, value: row.id, at: &index)
            try File.ID.bind(to: stmt, value: row.fileID, at: &index)
          }
        }
      }

      extension Entry: Loom.IdentifiedTableRecord {
        static let versionColumn: String? = nil
        static let deleteByIDSQL: String = #"DELETE FROM "entry" WHERE "entry"."id" = ? RETURNING 1"#
        static let updateSQL: String =
          #"UPDATE "entry" SET "file_id" = ? WHERE "entry"."id" = ? RETURNING "entry"."id", "entry"."file_id""#
        static func updateBinder(_ row: Entry) -> LoomCore.Database.ManagedBinder {
          { stmt, index in
            try File.ID.bind(to: stmt, value: row.fileID, at: &index)
            try ID.bind(to: stmt, value: row.id, at: &index)
          }
        }
        static let upsertSQL: String =
          #"INSERT INTO "entry" ("id", "file_id") VALUES (?, ?) ON CONFLICT ("id") DO UPDATE SET "file_id" = "excluded"."file_id" RETURNING "entry"."id", "entry"."file_id""#
        static let upsertUpdatesOnConflict = true
      }

      extension Entry: Equatable {}
      """##
    )
    let expansion = expand(source, allowingDiagnostics: false)
    assertContains(expansion, "  init(id: ID, fileID: File.ID, file: File? = nil, attributes: [Attributes] = []) {")
    assertContains(
      expansion,
      ##"""
            fileID: try File.ID.column(of: stmt, at: &index),
            file: nil,
            attributes: []
          )
      """##
    )
  }

  /// The access modifier reaches `hasRelationships` and `loadRelationships`.
  func testPublicRelationships() {
    let expansion = expand(
      ##"""
      @Table
      public struct Entry {
        public typealias RawID = Int
        public var id: ID
        public var fileID: File.ID
        public var file: File?
      }
      """##
    )
    assertContains(
      expansion,
      ##"""
        public static let hasRelationships: Bool = true
        @LoomCore.DatabaseActor
        public static func loadRelationships(into rows: inout [Entry], on database: LoomCore.Database) async throws {
      """##
    )
  }
}
