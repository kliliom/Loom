import XCTest

/// Foreign-key inference from the written type (`02-identifiers.md` §6.9, §11): the macro part.
final class ForeignKeyInferenceTests: XCTestCase {
  func testUserIDInfersForeignKey() {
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
          uniques: [],
          checks: [],
          strict: true,
          withoutRowID: false
        )
        static let foreignKeys: [Loom.ForeignKeyDescriptor] = [
          Loom.ForeignKeyDescriptor(column: "user_id", target: User.self, keyPath: \UserFile.userID, nullable: false),
          Loom.ForeignKeyDescriptor(column: "file_id", target: File.self, keyPath: \UserFile.fileID, nullable: false),
        ]
      """##
    )
  }

  /// A key typed with another record's id is a foreign key and, when that id is an integer, still explicit.
  func testSharedKeyIsAForeignKey() {
    let expansion = expand(
      ##"""
      @Table struct FileMeta { var id: File.ID; var note: String }
      """##
    )
    assertContains(expansion, #"static let primaryKeyColumns: [String] = ["id"]"#)
    assertContains(
      expansion,
      #"Loom.ForeignKeyDescriptor(column: "id", target: File.self, keyPath: \FileMeta.id, nullable: false),"#
    )
    assertContains(
      expansion,
      #"Loom.ForeignKeySchema(columns: ["id"], target: File.self, onDelete: .restrict, onUpdate: .cascade),"#
    )
    assertContains(expansion, "typealias ID = File.ID")
    assertContains(expansion, "static let primaryKeyIsRowID: Bool = false")
    assertContains(expansion, "init(id: File.ID, note: String) {")
    assertAbsent(expansion, "rowID(of")
  }

  func testOptionalUserIDIsNullable() {
    let expansion = expand(
      ##"""
      @Table
      struct Note {
        var id: Int
        var ownerID: User.ID?
        var editorID: Optional<User.ID>
      }
      """##
    )
    assertContains(
      expansion,
      #"Loom.ColumnSchema(name: "owner_id", storage: .strict(User.ID.defaultSQLStorageType), nullable: true),"#
    )
    assertContains(
      expansion,
      #"Loom.ForeignKeyDescriptor(column: "owner_id", target: User.self, keyPath: \Note.ownerID, nullable: true),"#
    )
    assertContains(
      expansion,
      #"Loom.ForeignKeyDescriptor(column: "editor_id", target: User.self, keyPath: \Note.editorID, nullable: true),"#
    )
  }

  /// No descriptor and no schema foreign key (and so no index).
  func testReferencesNoneSuppresses() {
    let expansion = expand(
      ##"""
      @Table
      struct Note {
        var id: Int
        @Column(references: .none) var ownerID: User.ID
      }
      """##
    )
    assertContains(expansion, "foreignKeys: [],")
    assertContains(expansion, "static let foreignKeys: [Loom.ForeignKeyDescriptor] = []")
    assertAbsent(expansion, "ForeignKeySchema(")
    assertAbsent(expansion, "ForeignKeyDescriptor(")
  }

  /// A schema foreign key with explicit names; `foreignKeys` has no descriptor for it.
  func testReferencesTableEmitsSchemaOnly() {
    let expansion = expand(
      ##"""
      @Table
      struct Note {
        var id: Int
        @Column(references: .table("accounts", column: "uid"), onDelete: .setNull) var ownerID: Int?
        @Column(references: .table("teams", column: "id"), index: false) var teamID: Int
      }
      """##
    )
    assertContains(
      expansion,
      ##"""
          foreignKeys: [
            Loom.ForeignKeySchema(columns: ["owner_id"], targetTable: "accounts", targetColumns: ["uid"], onDelete: .setNull, onUpdate: .cascade),
            Loom.ForeignKeySchema(columns: ["team_id"], targetTable: "teams", targetColumns: ["id"], onDelete: .restrict, onUpdate: .cascade, index: false),
          ],
      """##
    )
    assertContains(expansion, "static let foreignKeys: [Loom.ForeignKeyDescriptor] = []")
  }

  /// The target is a type, resolved to a table at runtime (`targetResolvedAtRuntime`); a qualified
  /// target keeps its qualifier.
  func testTargetIsNamedByType() {
    let expansion = expand(
      ##"""
      @Table("accounts")
      struct User {
        typealias RawID = Int
        var id: ID
        var managerID: User.ID?
        var teamID: Models.Team.ID
      }
      """##
    )
    assertContains(
      expansion,
      #"Loom.ForeignKeySchema(columns: ["manager_id"], target: User.self, onDelete: .restrict, onUpdate: .cascade),"#
    )
    assertContains(
      expansion,
      #"Loom.ForeignKeySchema(columns: ["team_id"], target: Models.Team.self, onDelete: .restrict, onUpdate: .cascade),"#
    )
    assertContains(
      expansion,
      #"Loom.ForeignKeyDescriptor(column: "team_id", target: Models.Team.self, keyPath: \User.teamID, nullable: false),"#
    )
  }

  /// Key columns of a composite key typed `X.ID` are foreign keys (`02` §4.4).
  func testCompositeKeyColumnsAreForeignKeys() {
    let expansion = expand(
      ##"""
      @Table
      struct Membership {
        @Column(primaryKey: true) var userID: User.ID
        @Column(primaryKey: true) var groupID: Group.ID
        var role: String
      }
      """##
    )
    assertContains(
      expansion,
      ##"""
            Loom.ColumnSchema(name: "role", storage: .strict(String.defaultSQLStorageType), nullable: false),
          ],
          primaryKey: ["user_id", "group_id"],
          autoincrement: false,
      """##
    )
    assertContains(
      expansion,
      ##"""
          checks: [],
          strict: true,
          withoutRowID: false
        )
      """##
    )
  }

  /// One descriptor, for the column typed with another record's id.
  func testBareIDWithoutSingleKeyIsNotAReference() {
    let expansion = expand(
      ##"""
      @Table
      struct Edge {
        @Column(primaryKey: true) var from: Int
        @Column(primaryKey: true) var to: Int
        var other: Other.ID
      }
      """##
    )
    XCTAssertEqual(expansion.components(separatedBy: "Loom.ForeignKeyDescriptor(").count - 1, 1)
  }
}
