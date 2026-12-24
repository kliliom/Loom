import Foundation
import XCTest

/// `@Table` expansions (`01-models-and-macros.md` §11).
///
/// The expected text of `testUserFile` is §4.1 of that spec, character for character, with one
/// difference in layout: swift-syntax separates the members a macro returns by a blank line, so
/// `typealias ID` and `typealias Live` are not on adjacent lines.
final class TableMacroExpansionTests: XCTestCase {
  /// The full expansion of the running example (`01` §4.1).
  func testUserFile() {
    let source = ##"""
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
    assertExpansion(
      source,
      ##"""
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

        typealias ID = Loom.EntityID<UserFile, UUID>

        typealias Live = Loom.Live<UserFile>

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

        struct Columns: Loom.ColumnNamespace {
          let id: LoomCore.ColumnExpression<ID>
          let userID: LoomCore.ColumnExpression<User.ID>
          let fileID: LoomCore.ColumnExpression<File.ID>
          let size: LoomCore.ColumnExpression<Int>
          let count: LoomCore.ColumnExpression<Int>
          init(qualifier: String) {
            self.id = LoomCore.ColumnExpression("id", of: qualifier)
            self.userID = LoomCore.ColumnExpression("user_id", of: qualifier)
            self.fileID = LoomCore.ColumnExpression("file_id", of: qualifier)
            self.size = LoomCore.ColumnExpression("size", of: qualifier)
            self.count = LoomCore.ColumnExpression("count", of: qualifier)
          }
        }

        struct Draft: Loom.DraftProtocol {
          typealias OwningRecord = UserFile
          var id: ID
          var userID: User.ID
          var fileID: File.ID
          var size: Int
          var count: Int
          init(id: ID = ID(UUID()), userID: User.ID, fileID: File.ID, size: Int, count: Int) {
            self.id = id
            self.userID = userID
            self.fileID = fileID
            self.size = size
            self.count = count
          }
          init(_ row: UserFile) {
            self.init(id: row.id, userID: row.userID, fileID: row.fileID, size: row.size, count: row.count)
          }
        }

        struct Patch: Loom.PatchProtocol {
          typealias OwningRecord = UserFile
          var userID: Loom.Field<User.ID> = .unset
          var fileID: Loom.Field<File.ID> = .unset
          var size: Loom.Field<Int> = .unset
          var count: Loom.Field<Int> = .unset
          init() {}
          var assignments: [(column: String, binder: LoomCore.Database.ManagedBinder)] {
            var result: [(column: String, binder: LoomCore.Database.ManagedBinder)] = []
            if case .set(let value) = self.userID { result.append(("\"user_id\"", value.managedBinder)) }
            if case .set(let value) = self.fileID { result.append(("\"file_id\"", value.managedBinder)) }
            if case .set(let value) = self.size { result.append(("\"size\"", value.managedBinder)) }
            if case .set(let value) = self.count { result.append(("\"count\"", value.managedBinder)) }
            return result
          }
        }
      }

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

      extension UserFile: Loom.Identified {
        static let primaryKeyColumns: [String] = ["id"]
        static let primaryKeyPredicate: String = #""user_file"."id" = ?"#
        static let primaryKeyIsRowID: Bool = false
        static let selectByIDSQL: String =
          #"SELECT "user_file"."id", "user_file"."user_id", "user_file"."file_id", "user_file"."size", "user_file"."count" FROM "user_file" WHERE "user_file"."id" = ?"#
        static let existsByIDSQL: String = #"SELECT 1 FROM "user_file" WHERE "user_file"."id" = ?"#
      }

      extension UserFile: Loom.TableRecord {
        static let schema: Loom.TableSchema = Loom.TableSchema(
          name: "user_file",
          formerNames: [],
          columns: [
            Loom.ColumnSchema(name: "id", storage: .strict(ID.defaultSQLStorageType), nullable: false),
            Loom.ColumnSchema(name: "user_id", storage: .strict(User.ID.defaultSQLStorageType), nullable: false),
            Loom.ColumnSchema(name: "file_id", storage: .strict(File.ID.defaultSQLStorageType), nullable: false),
            Loom.ColumnSchema(name: "size", storage: .strict(Int.defaultSQLStorageType), nullable: false),
            Loom.ColumnSchema(name: "count", storage: .strict(Int.defaultSQLStorageType), nullable: false),
          ],
          primaryKey: ["id"],
          autoincrement: false,
          foreignKeys: [
            Loom.ForeignKeySchema(columns: ["user_id"], target: User.self, onDelete: .restrict, onUpdate: .cascade),
            Loom.ForeignKeySchema(columns: ["file_id"], target: File.self, onDelete: .restrict, onUpdate: .cascade),
          ],
          indexes: [],
          uniques: [],
          checks: [],
          strict: true,
          withoutRowID: false
        )
        static let foreignKeys: [Loom.ForeignKeyDescriptor] = [
          Loom.ForeignKeyDescriptor(column: "user_id", target: User.self, keyPath: \UserFile.userID, nullable: false),
          Loom.ForeignKeyDescriptor(column: "file_id", target: File.self, keyPath: \UserFile.fileID, nullable: false),
        ]

        static let insertSQL: String =
          #"INSERT INTO "user_file" ("id", "user_id", "file_id", "size", "count") VALUES (?, ?, ?, ?, ?) RETURNING "user_file"."id", "user_file"."user_id", "user_file"."file_id", "user_file"."size", "user_file"."count""#
        static let insertIfAbsentSQL: String =
          #"INSERT INTO "user_file" ("id", "user_id", "file_id", "size", "count") VALUES (?, ?, ?, ?, ?) ON CONFLICT DO NOTHING RETURNING "user_file"."id", "user_file"."user_id", "user_file"."file_id", "user_file"."size", "user_file"."count""#
        static func insertBinder(_ draft: Draft) -> LoomCore.Database.ManagedBinder {
          { stmt, index in
            try ID.bind(to: stmt, value: draft.id, at: &index)
            try User.ID.bind(to: stmt, value: draft.userID, at: &index)
            try File.ID.bind(to: stmt, value: draft.fileID, at: &index)
            try Int.bind(to: stmt, value: draft.size, at: &index)
            try Int.bind(to: stmt, value: draft.count, at: &index)
          }
        }
        static func insertBinder(_ row: UserFile) -> LoomCore.Database.ManagedBinder {
          { stmt, index in
            try ID.bind(to: stmt, value: row.id, at: &index)
            try User.ID.bind(to: stmt, value: row.userID, at: &index)
            try File.ID.bind(to: stmt, value: row.fileID, at: &index)
            try Int.bind(to: stmt, value: row.size, at: &index)
            try Int.bind(to: stmt, value: row.count, at: &index)
          }
        }
      }

      extension UserFile: Loom.IdentifiedTableRecord {
        static let versionColumn: String? = nil
        static let deleteByIDSQL: String = #"DELETE FROM "user_file" WHERE "user_file"."id" = ? RETURNING 1"#
        static let updateSQL: String =
          #"UPDATE "user_file" SET "user_id" = ?, "file_id" = ?, "size" = ?, "count" = ? WHERE "user_file"."id" = ? RETURNING "user_file"."id", "user_file"."user_id", "user_file"."file_id", "user_file"."size", "user_file"."count""#
        static func updateBinder(_ row: UserFile) -> LoomCore.Database.ManagedBinder {
          { stmt, index in
            try User.ID.bind(to: stmt, value: row.userID, at: &index)
            try File.ID.bind(to: stmt, value: row.fileID, at: &index)
            try Int.bind(to: stmt, value: row.size, at: &index)
            try Int.bind(to: stmt, value: row.count, at: &index)
            try ID.bind(to: stmt, value: row.id, at: &index)
          }
        }
        static let upsertSQL: String =
          #"INSERT INTO "user_file" ("id", "user_id", "file_id", "size", "count") VALUES (?, ?, ?, ?, ?) ON CONFLICT ("id") DO UPDATE SET "user_id" = "excluded"."user_id", "file_id" = "excluded"."file_id", "size" = "excluded"."size", "count" = "excluded"."count" RETURNING "user_file"."id", "user_file"."user_id", "user_file"."file_id", "user_file"."size", "user_file"."count""#
        static let upsertUpdatesOnConflict = true
      }

      extension UserFile: Equatable {}
      """##
    )
  }

  /// Representations, a transient, a `.sql` default and a version column (`01` §4.3, `04` §4.3).
  /// The fragments are the members those two sections print.
  func testAuditEntry() {
    let source = ##"""
      @Table("audit_log", formerly: ["audit"])
      public struct AuditEntry {
        public typealias RawID = Int
        public var id: ID
        @Column(as: TextDate.self, default: .sql("CURRENT_TIMESTAMP")) public var createdAt: Date?
        @Column(as: JSON<[String: String]>.self) public var payload: [String: String]
        @Column(update: false) public let actor: String
        @Column(version: true) public var revision: Int
        @Transient public var isSelected: Bool = false
      }
      """##
    assertExpansion(
      source,
      ##"""
      public struct AuditEntry {
        public typealias RawID = Int
        public var id: ID
        public var createdAt: Date?
        public var payload: [String: String]
        public let actor: String
        public var revision: Int
        public var isSelected: Bool = false

        public typealias ID = Loom.EntityID<AuditEntry, Int>

        public typealias Live = Loom.Live<AuditEntry>

        public init(
          id: ID,
          createdAt: Date? = nil,
          payload: [String: String],
          actor: String,
          revision: Int,
          isSelected: Bool = false
        ) {
          self.id = id
          self.createdAt = createdAt
          self.payload = payload
          self.actor = actor
          self.revision = revision
          self.isSelected = isSelected
        }

        public struct Columns: Loom.ColumnNamespace {
          public let id: LoomCore.ColumnExpression<ID>
          public let createdAt: LoomCore.ColumnExpression<TextDate?>
          public let payload: LoomCore.ColumnExpression<Loom.JSON<[String: String]>>
          public let actor: LoomCore.ColumnExpression<String>
          public let revision: LoomCore.ColumnExpression<Int>
          public init(qualifier: String) {
            self.id = LoomCore.ColumnExpression("id", of: qualifier)
            self.createdAt = LoomCore.ColumnExpression("created_at", of: qualifier)
            self.payload = LoomCore.ColumnExpression("payload", of: qualifier)
            self.actor = LoomCore.ColumnExpression("actor", of: qualifier)
            self.revision = LoomCore.ColumnExpression("revision", of: qualifier)
          }
        }

        public struct Draft: Loom.DraftProtocol {
          public typealias OwningRecord = AuditEntry
          public var id: ID?
          public var createdAt: Date?
          public var payload: [String: String]
          public var actor: String
          public init(id: ID? = nil, createdAt: Date? = nil, payload: [String: String], actor: String) {
            self.id = id
            self.createdAt = createdAt
            self.payload = payload
            self.actor = actor
          }
          public init(_ row: AuditEntry) {
            self.init(id: row.id, createdAt: row.createdAt, payload: row.payload, actor: row.actor)
          }
        }

        public struct Patch: Loom.PatchProtocol {
          public typealias OwningRecord = AuditEntry
          public var createdAt: Loom.Field<Date?> = .unset
          public var payload: Loom.Field<[String: String]> = .unset
          public init() {}
          public var assignments: [(column: String, binder: LoomCore.Database.ManagedBinder)] {
            var result: [(column: String, binder: LoomCore.Database.ManagedBinder)] = []
            if case .set(let value) = self.createdAt { result.append(("\"created_at\"", value.map(TextDate.init).managedBinder)) }
            if case .set(let value) = self.payload { result.append(("\"payload\"", Loom.JSON(value).managedBinder)) }
            return result
          }
        }
      }

      extension AuditEntry: Loom.Record {
        public static let tableName: String = "audit_log"
        public static let columnNames: [String] = ["id", "created_at", "payload", "actor", "revision"]
        public static let columns: Columns = Columns(qualifier: "audit_log")
        public static let selectList: String =
          #""audit_log"."id", "audit_log"."created_at", "audit_log"."payload", "audit_log"."actor", "audit_log"."revision""#

        @LoomCore.DatabaseActor
        public static func read(from stmt: borrowing LoomCore.StatementHandle, startingAt index: inout LoomCore.ManagedIndex) throws -> AuditEntry {
          AuditEntry(
            id: try ID.column(of: stmt, at: &index),
            createdAt: try TextDate?.column(of: stmt, at: &index)?.value,
            payload: try Loom.JSON<[String: String]>.column(of: stmt, at: &index).value,
            actor: try String.column(of: stmt, at: &index),
            revision: try Int.column(of: stmt, at: &index)
          )
        }
      }

      extension AuditEntry: Loom.Identified {
        public static let primaryKeyColumns: [String] = ["id"]
        public static let primaryKeyPredicate: String = #""audit_log"."id" = ?"#
        public static let primaryKeyIsRowID: Bool = true
        public static func rowID(of id: ID) -> Int64? { Int64(id.rawValue) }
        public static let selectByIDSQL: String =
          #"SELECT "audit_log"."id", "audit_log"."created_at", "audit_log"."payload", "audit_log"."actor", "audit_log"."revision" FROM "audit_log" WHERE "audit_log"."id" = ?"#
        public static let existsByIDSQL: String = #"SELECT 1 FROM "audit_log" WHERE "audit_log"."id" = ?"#
      }

      extension AuditEntry: Loom.TableRecord {
        public static let schema: Loom.TableSchema = Loom.TableSchema(
          name: "audit_log",
          formerNames: ["audit"],
          columns: [
            Loom.ColumnSchema(name: "id", storage: .strict(ID.defaultSQLStorageType), nullable: false),
            Loom.ColumnSchema(name: "created_at", storage: .strict(TextDate.defaultSQLStorageType), nullable: true, defaultSQL: "(CURRENT_TIMESTAMP)"),
            Loom.ColumnSchema(name: "payload", storage: .strict(Loom.JSON<[String: String]>.defaultSQLStorageType), nullable: false),
            Loom.ColumnSchema(name: "actor", storage: .strict(String.defaultSQLStorageType), nullable: false),
            Loom.ColumnSchema(name: "revision", storage: .strict(Int.defaultSQLStorageType), nullable: false, defaultSQL: "0"),
          ],
          primaryKey: ["id"],
          autoincrement: false,
          foreignKeys: [],
          indexes: [],
          uniques: [],
          checks: [],
          strict: true,
          withoutRowID: false
        )
        public static let foreignKeys: [Loom.ForeignKeyDescriptor] = []

        public static let insertSQL: String =
          #"INSERT INTO "audit_log" ("id", "created_at", "payload", "actor", "revision") VALUES (?, COALESCE(?, CURRENT_TIMESTAMP), ?, ?, 0) RETURNING "audit_log"."id", "audit_log"."created_at", "audit_log"."payload", "audit_log"."actor", "audit_log"."revision""#
        public static let insertIfAbsentSQL: String =
          #"INSERT INTO "audit_log" ("id", "created_at", "payload", "actor", "revision") VALUES (?, COALESCE(?, CURRENT_TIMESTAMP), ?, ?, 0) ON CONFLICT DO NOTHING RETURNING "audit_log"."id", "audit_log"."created_at", "audit_log"."payload", "audit_log"."actor", "audit_log"."revision""#
        public static func insertBinder(_ draft: Draft) -> LoomCore.Database.ManagedBinder {
          { stmt, index in
            try ID?.bind(to: stmt, value: draft.id, at: &index)
            try TextDate?.bind(to: stmt, value: draft.createdAt.map(TextDate.init), at: &index)
            try Loom.JSON<[String: String]>.bind(to: stmt, value: Loom.JSON(draft.payload), at: &index)
            try String.bind(to: stmt, value: draft.actor, at: &index)
          }
        }
        public static func insertBinder(_ row: AuditEntry) -> LoomCore.Database.ManagedBinder {
          { stmt, index in
            try ID.bind(to: stmt, value: row.id, at: &index)
            try TextDate?.bind(to: stmt, value: row.createdAt.map(TextDate.init), at: &index)
            try Loom.JSON<[String: String]>.bind(to: stmt, value: Loom.JSON(row.payload), at: &index)
            try String.bind(to: stmt, value: row.actor, at: &index)
          }
        }
      }

      extension AuditEntry: Loom.IdentifiedTableRecord {
        public static let versionColumn: String? = "revision"
        public static let deleteByIDSQL: String = #"DELETE FROM "audit_log" WHERE "audit_log"."id" = ? RETURNING 1"#
        public static let updateSQL: String =
          #"UPDATE "audit_log" SET "created_at" = ?, "payload" = ?, "revision" = "audit_log"."revision" + 1 WHERE "audit_log"."id" = ? AND "audit_log"."revision" = ? RETURNING "audit_log"."id", "audit_log"."created_at", "audit_log"."payload", "audit_log"."actor", "audit_log"."revision""#
        public static func updateBinder(_ row: AuditEntry) -> LoomCore.Database.ManagedBinder {
          { stmt, index in
            try TextDate?.bind(to: stmt, value: row.createdAt.map(TextDate.init), at: &index)
            try Loom.JSON<[String: String]>.bind(to: stmt, value: Loom.JSON(row.payload), at: &index)
            try ID.bind(to: stmt, value: row.id, at: &index)
            try Int.bind(to: stmt, value: row.revision, at: &index)
          }
        }
        public static let upsertSQL: String =
          #"INSERT INTO "audit_log" ("id", "created_at", "payload", "actor", "revision") VALUES (?1, COALESCE(?2, CURRENT_TIMESTAMP), ?3, ?4, 0) ON CONFLICT ("id") DO UPDATE SET "created_at" = ?2, "payload" = "excluded"."payload", "revision" = "audit_log"."revision" + 1 RETURNING "audit_log"."id", "audit_log"."created_at", "audit_log"."payload", "audit_log"."actor", "audit_log"."revision""#
        public static let upsertUpdatesOnConflict = true
      }

      extension AuditEntry: Equatable {}
      """##
    )
    let expansion = expand(source, allowingDiagnostics: false)
    assertContains(expansion, "  public typealias ID = Loom.EntityID<AuditEntry, Int>")
    assertContains(
      expansion,
      ##"""
        public struct Columns: Loom.ColumnNamespace {
          public let id: LoomCore.ColumnExpression<ID>
          public let createdAt: LoomCore.ColumnExpression<TextDate?>
          public let payload: LoomCore.ColumnExpression<Loom.JSON<[String: String]>>
          public let actor: LoomCore.ColumnExpression<String>
          public let revision: LoomCore.ColumnExpression<Int>
      """##
    )
    assertContains(
      expansion,
      ##"""
        public struct Draft: Loom.DraftProtocol {
          public typealias OwningRecord = AuditEntry
          public var id: ID?
          public var createdAt: Date?
          public var payload: [String: String]
          public var actor: String
          public init(id: ID? = nil, createdAt: Date? = nil, payload: [String: String], actor: String)
      """##
    )
    assertContains(
      expansion,
      ##"""
        public struct Patch: Loom.PatchProtocol {
          public typealias OwningRecord = AuditEntry
          public var createdAt: Loom.Field<Date?> = .unset
          public var payload: Loom.Field<[String: String]> = .unset
          public init() {}
          public var assignments: [(column: String, binder: LoomCore.Database.ManagedBinder)] {
            var result: [(column: String, binder: LoomCore.Database.ManagedBinder)] = []
            if case .set(let value) = self.createdAt { result.append(("\"created_at\"", value.map(TextDate.init).managedBinder)) }
            if case .set(let value) = self.payload { result.append(("\"payload\"", Loom.JSON(value).managedBinder)) }
            return result
          }
        }
      """##
    )
    assertContains(
      expansion,
      ##"""
      extension AuditEntry: Loom.Record {
        public static let tableName: String = "audit_log"
        public static let columnNames: [String] = ["id", "created_at", "payload", "actor", "revision"]
      """##
    )
    assertContains(
      expansion,
      ##"""
        @LoomCore.DatabaseActor
        public static func read(from stmt: borrowing LoomCore.StatementHandle, startingAt index: inout LoomCore.ManagedIndex) throws -> AuditEntry {
          AuditEntry(
            id: try ID.column(of: stmt, at: &index),
            createdAt: try TextDate?.column(of: stmt, at: &index)?.value,
            payload: try Loom.JSON<[String: String]>.column(of: stmt, at: &index).value,
            actor: try String.column(of: stmt, at: &index),
            revision: try Int.column(of: stmt, at: &index)
          )
        }
      """##
    )
    assertContains(
      expansion,
      ##"""
      extension AuditEntry: Loom.TableRecord {
        public static let schema: Loom.TableSchema = Loom.TableSchema(
          name: "audit_log",
          formerNames: ["audit"],
          columns: [
            Loom.ColumnSchema(name: "id", storage: .strict(ID.defaultSQLStorageType), nullable: false),
            Loom.ColumnSchema(name: "created_at", storage: .strict(TextDate.defaultSQLStorageType), nullable: true, defaultSQL: "(CURRENT_TIMESTAMP)"),
            Loom.ColumnSchema(name: "payload", storage: .strict(Loom.JSON<[String: String]>.defaultSQLStorageType), nullable: false),
            Loom.ColumnSchema(name: "actor", storage: .strict(String.defaultSQLStorageType), nullable: false),
            Loom.ColumnSchema(name: "revision", storage: .strict(Int.defaultSQLStorageType), nullable: false, defaultSQL: "0"),
          ],
          primaryKey: ["id"],
      """##
    )
    assertContains(
      expansion,
      ##"""
        public static let insertSQL: String =
          #"INSERT INTO "audit_log" ("id", "created_at", "payload", "actor", "revision") VALUES (?, COALESCE(?, CURRENT_TIMESTAMP), ?, ?, 0) RETURNING "audit_log"."id", "audit_log"."created_at", "audit_log"."payload", "audit_log"."actor", "audit_log"."revision""#
      """##
    )
    assertContains(
      expansion,
      ##"""
        public static func insertBinder(_ draft: Draft) -> LoomCore.Database.ManagedBinder {
          { stmt, index in
            try ID?.bind(to: stmt, value: draft.id, at: &index)
            try TextDate?.bind(to: stmt, value: draft.createdAt.map(TextDate.init), at: &index)
            try Loom.JSON<[String: String]>.bind(to: stmt, value: Loom.JSON(draft.payload), at: &index)
            try String.bind(to: stmt, value: draft.actor, at: &index)
          }
        }
      """##
    )
    assertContains(
      expansion,
      ##"""
      extension AuditEntry: Loom.IdentifiedTableRecord {
        public static let versionColumn: String? = "revision"
        public static let deleteByIDSQL: String = #"DELETE FROM "audit_log" WHERE "audit_log"."id" = ? RETURNING 1"#
        public static let updateSQL: String =
      """##
    )
    assertContains(
      expansion,
      #"    #"UPDATE "audit_log" SET "created_at" = ?, "payload" = ?, "revision" = "audit_log"."revision" + 1 WHERE "audit_log"."id" = ? AND "audit_log"."revision" = ?"#
    )
    assertContains(
      expansion,
      ##"""
        public static let upsertUpdatesOnConflict = true
      }
      """##
    )
    assertContains(
      expansion,
      ##"""
        public struct Draft: Loom.DraftProtocol {
          public typealias OwningRecord = AuditEntry
          public var id: ID?
          public var createdAt: Date?
          public var payload: [String: String]
          public var actor: String
          public init(id: ID? = nil, createdAt: Date? = nil, payload: [String: String], actor: String) {
            self.id = id
            self.createdAt = createdAt
            self.payload = payload
            self.actor = actor
          }
          public init(_ row: AuditEntry) {
            self.init(id: row.id, createdAt: row.createdAt, payload: row.payload, actor: row.actor)
          }
        }

        public struct Patch: Loom.PatchProtocol {
          public typealias OwningRecord = AuditEntry
          public var createdAt: Loom.Field<Date?> = .unset
          public var payload: Loom.Field<[String: String]> = .unset
          public init() {}
          public var assignments: [(column: String, binder: LoomCore.Database.ManagedBinder)] {
            var result: [(column: String, binder: LoomCore.Database.ManagedBinder)] = []
            if case .set(let value) = self.createdAt { result.append(("\"created_at\"", value.map(TextDate.init).managedBinder)) }
            if case .set(let value) = self.payload { result.append(("\"payload\"", Loom.JSON(value).managedBinder)) }
            return result
          }
        }
      """##
    )
    assertContains(
      expansion,
      ##"""
        public static let insertSQL: String =
          #"INSERT INTO "audit_log" ("id", "created_at", "payload", "actor", "revision") VALUES (?, COALESCE(?, CURRENT_TIMESTAMP), ?, ?, 0) RETURNING "audit_log"."id", "audit_log"."created_at", "audit_log"."payload", "audit_log"."actor", "audit_log"."revision""#
        public static let insertIfAbsentSQL: String =
          #"INSERT INTO "audit_log" ("id", "created_at", "payload", "actor", "revision") VALUES (?, COALESCE(?, CURRENT_TIMESTAMP), ?, ?, 0) ON CONFLICT DO NOTHING RETURNING "audit_log"."id", "audit_log"."created_at", "audit_log"."payload", "audit_log"."actor", "audit_log"."revision""#
        public static func insertBinder(_ draft: Draft) -> LoomCore.Database.ManagedBinder {
          { stmt, index in
            try ID?.bind(to: stmt, value: draft.id, at: &index)
            try TextDate?.bind(to: stmt, value: draft.createdAt.map(TextDate.init), at: &index)
            try Loom.JSON<[String: String]>.bind(to: stmt, value: Loom.JSON(draft.payload), at: &index)
            try String.bind(to: stmt, value: draft.actor, at: &index)
          }
        }
        public static func insertBinder(_ row: AuditEntry) -> LoomCore.Database.ManagedBinder {
          { stmt, index in
            try ID.bind(to: stmt, value: row.id, at: &index)
            try TextDate?.bind(to: stmt, value: row.createdAt.map(TextDate.init), at: &index)
            try Loom.JSON<[String: String]>.bind(to: stmt, value: Loom.JSON(row.payload), at: &index)
            try String.bind(to: stmt, value: row.actor, at: &index)
          }
        }
      }
      """##
    )
    assertContains(
      expansion,
      ##"""
      extension AuditEntry: Loom.IdentifiedTableRecord {
        public static let versionColumn: String? = "revision"
        public static let deleteByIDSQL: String = #"DELETE FROM "audit_log" WHERE "audit_log"."id" = ? RETURNING 1"#
        public static let updateSQL: String =
          #"UPDATE "audit_log" SET "created_at" = ?, "payload" = ?, "revision" = "audit_log"."revision" + 1 WHERE "audit_log"."id" = ? AND "audit_log"."revision" = ? RETURNING "audit_log"."id", "audit_log"."created_at", "audit_log"."payload", "audit_log"."actor", "audit_log"."revision""#
        public static func updateBinder(_ row: AuditEntry) -> LoomCore.Database.ManagedBinder {
          { stmt, index in
            try TextDate?.bind(to: stmt, value: row.createdAt.map(TextDate.init), at: &index)
            try Loom.JSON<[String: String]>.bind(to: stmt, value: Loom.JSON(row.payload), at: &index)
            try ID.bind(to: stmt, value: row.id, at: &index)
            try Int.bind(to: stmt, value: row.revision, at: &index)
          }
        }
        public static let upsertSQL: String =
          #"INSERT INTO "audit_log" ("id", "created_at", "payload", "actor", "revision") VALUES (?1, COALESCE(?2, CURRENT_TIMESTAMP), ?3, ?4, 0) ON CONFLICT ("id") DO UPDATE SET "created_at" = ?2, "payload" = "excluded"."payload", "revision" = "audit_log"."revision" + 1 RETURNING "audit_log"."id", "audit_log"."created_at", "audit_log"."payload", "audit_log"."actor", "audit_log"."revision""#
        public static let upsertUpdatesOnConflict = true
      }
      """##
    )
    assertAbsent(expansion, "Hashable")
    assertAbsent(expansion, "Identifiable")
  }

  /// An integer rowid key (`02` §4.3): the members and the `Identified` extension are the spec's text.
  func testUser() {
    let source = ##"""
      @Table
      struct User {
        typealias RawID = Int
        var id: ID
        var name: String
      }
      """##
    assertExpansion(
      source,
      ##"""
      struct User {
        typealias RawID = Int
        var id: ID
        var name: String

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
      }

      extension User: Loom.Record {
        static let tableName: String = "user"
        static let columnNames: [String] = ["id", "name"]
        static let columns: Columns = Columns(qualifier: "user")
        static let selectList: String = #""user"."id", "user"."name""#
        @LoomCore.DatabaseActor
        static func read(from stmt: borrowing LoomCore.StatementHandle, startingAt index: inout LoomCore.ManagedIndex) throws -> User {
          User(
            id: try ID.column(of: stmt, at: &index),
            name: try String.column(of: stmt, at: &index)
          )
        }
      }

      extension User: Loom.Identified {
        static let primaryKeyColumns: [String] = ["id"]
        static let primaryKeyPredicate: String = #""user"."id" = ?"#
        static let primaryKeyIsRowID: Bool = true
        static func rowID(of id: ID) -> Int64? { Int64(id.rawValue) }
        static let selectByIDSQL: String = #"SELECT "user"."id", "user"."name" FROM "user" WHERE "user"."id" = ?"#
        static let existsByIDSQL: String = #"SELECT 1 FROM "user" WHERE "user"."id" = ?"#
      }

      extension User: Loom.TableRecord {
        static let schema: Loom.TableSchema = Loom.TableSchema(
          name: "user",
          formerNames: [],
          columns: [
            Loom.ColumnSchema(name: "id", storage: .strict(ID.defaultSQLStorageType), nullable: false),
            Loom.ColumnSchema(name: "name", storage: .strict(String.defaultSQLStorageType), nullable: false),
          ],
          primaryKey: ["id"],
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
          #"INSERT INTO "user" ("id", "name") VALUES (?, ?) RETURNING "user"."id", "user"."name""#
        static let insertIfAbsentSQL: String =
          #"INSERT INTO "user" ("id", "name") VALUES (?, ?) ON CONFLICT DO NOTHING RETURNING "user"."id", "user"."name""#
        static func insertBinder(_ draft: Draft) -> LoomCore.Database.ManagedBinder {
          { stmt, index in
            try ID?.bind(to: stmt, value: draft.id, at: &index)
            try String.bind(to: stmt, value: draft.name, at: &index)
          }
        }
        static func insertBinder(_ row: User) -> LoomCore.Database.ManagedBinder {
          { stmt, index in
            try ID.bind(to: stmt, value: row.id, at: &index)
            try String.bind(to: stmt, value: row.name, at: &index)
          }
        }
      }

      extension User: Loom.IdentifiedTableRecord {
        static let versionColumn: String? = nil
        static let deleteByIDSQL: String = #"DELETE FROM "user" WHERE "user"."id" = ? RETURNING 1"#
        static let updateSQL: String =
          #"UPDATE "user" SET "name" = ? WHERE "user"."id" = ? RETURNING "user"."id", "user"."name""#
        static func updateBinder(_ row: User) -> LoomCore.Database.ManagedBinder {
          { stmt, index in
            try String.bind(to: stmt, value: row.name, at: &index)
            try ID.bind(to: stmt, value: row.id, at: &index)
          }
        }
        static let upsertSQL: String =
          #"INSERT INTO "user" ("id", "name") VALUES (?, ?) ON CONFLICT ("id") DO UPDATE SET "name" = "excluded"."name" RETURNING "user"."id", "user"."name""#
        static let upsertUpdatesOnConflict = true
      }

      extension User: Equatable {}
      """##
    )
    let expansion = expand(source, allowingDiagnostics: false)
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
    assertContains(expansion, "static let upsertUpdatesOnConflict = true")
  }

  /// Every column is a key column (`04` §5.6): `updateSQL` is the text of `selectByIDSQL`, `updateBinder`
  /// binds the key only, `Patch` has no fields and the upsert ends in `DO NOTHING`.
  func testFavorite() {
    let source = ##"""
      @Table
      struct Favorite {
        @Column(primaryKey: true) var userID: User.ID
        @Column(primaryKey: true) var fileID: File.ID
      }
      """##
    assertExpansion(
      source,
      ##"""
      struct Favorite {
        var userID: User.ID
        var fileID: File.ID

        struct ID: Loom.EntityIdentifier {
          var userID: User.ID
          var fileID: File.ID
          init(userID: User.ID, fileID: File.ID) {
            self.userID = userID
            self.fileID = fileID
          }
          static let columnCount: Int = 2
          @LoomCore.DatabaseActor
          func bind(to stmt: borrowing LoomCore.StatementHandle, at index: inout LoomCore.ManagedIndex) throws {
            try User.ID.bind(to: stmt, value: self.userID, at: &index)
            try File.ID.bind(to: stmt, value: self.fileID, at: &index)
          }
          @LoomCore.DatabaseActor
          static func read(from stmt: borrowing LoomCore.StatementHandle, at index: inout LoomCore.ManagedIndex) throws -> ID {
            ID(
              userID: try User.ID.column(of: stmt, at: &index),
              fileID: try File.ID.column(of: stmt, at: &index)
            )
          }
        }

        var id: ID {
          ID(userID: self.userID, fileID: self.fileID)
        }

        typealias Live = Loom.Live<Favorite>

        init(userID: User.ID, fileID: File.ID) {
          self.userID = userID
          self.fileID = fileID
        }

        struct Columns: Loom.ColumnNamespace {
          let userID: LoomCore.ColumnExpression<User.ID>
          let fileID: LoomCore.ColumnExpression<File.ID>
          init(qualifier: String) {
            self.userID = LoomCore.ColumnExpression("user_id", of: qualifier)
            self.fileID = LoomCore.ColumnExpression("file_id", of: qualifier)
          }
        }

        struct Draft: Loom.DraftProtocol {
          typealias OwningRecord = Favorite
          var userID: User.ID
          var fileID: File.ID
          init(userID: User.ID, fileID: File.ID) {
            self.userID = userID
            self.fileID = fileID
          }
          init(_ row: Favorite) {
            self.init(userID: row.userID, fileID: row.fileID)
          }
        }

        struct Patch: Loom.PatchProtocol {
          typealias OwningRecord = Favorite
          init() {}
          var assignments: [(column: String, binder: LoomCore.Database.ManagedBinder)] { [] }
        }
      }

      extension Favorite: Loom.Record {
        static let tableName: String = "favorite"
        static let columnNames: [String] = ["user_id", "file_id"]
        static let columns: Columns = Columns(qualifier: "favorite")
        static let selectList: String = #""favorite"."user_id", "favorite"."file_id""#
        @LoomCore.DatabaseActor
        static func read(from stmt: borrowing LoomCore.StatementHandle, startingAt index: inout LoomCore.ManagedIndex) throws -> Favorite {
          Favorite(
            userID: try User.ID.column(of: stmt, at: &index),
            fileID: try File.ID.column(of: stmt, at: &index)
          )
        }
      }

      extension Favorite: Loom.Identified {
        static let primaryKeyColumns: [String] = ["user_id", "file_id"]
        static let primaryKeyPredicate: String = #""favorite"."user_id" = ? AND "favorite"."file_id" = ?"#
        static let primaryKeyIsRowID: Bool = false
        static let selectByIDSQL: String =
          #"SELECT "favorite"."user_id", "favorite"."file_id" FROM "favorite" WHERE "favorite"."user_id" = ? AND "favorite"."file_id" = ?"#
        static let existsByIDSQL: String = #"SELECT 1 FROM "favorite" WHERE "favorite"."user_id" = ? AND "favorite"."file_id" = ?"#
      }

      extension Favorite: Loom.TableRecord {
        static let schema: Loom.TableSchema = Loom.TableSchema(
          name: "favorite",
          formerNames: [],
          columns: [
            Loom.ColumnSchema(name: "user_id", storage: .strict(User.ID.defaultSQLStorageType), nullable: false),
            Loom.ColumnSchema(name: "file_id", storage: .strict(File.ID.defaultSQLStorageType), nullable: false),
          ],
          primaryKey: ["user_id", "file_id"],
          autoincrement: false,
          foreignKeys: [
            Loom.ForeignKeySchema(columns: ["user_id"], target: User.self, onDelete: .restrict, onUpdate: .cascade),
            Loom.ForeignKeySchema(columns: ["file_id"], target: File.self, onDelete: .restrict, onUpdate: .cascade),
          ],
          indexes: [],
          uniques: [],
          checks: [],
          strict: true,
          withoutRowID: false
        )
        static let foreignKeys: [Loom.ForeignKeyDescriptor] = [
          Loom.ForeignKeyDescriptor(column: "user_id", target: User.self, keyPath: \Favorite.userID, nullable: false),
          Loom.ForeignKeyDescriptor(column: "file_id", target: File.self, keyPath: \Favorite.fileID, nullable: false),
        ]

        static let insertSQL: String =
          #"INSERT INTO "favorite" ("user_id", "file_id") VALUES (?, ?) RETURNING "favorite"."user_id", "favorite"."file_id""#
        static let insertIfAbsentSQL: String =
          #"INSERT INTO "favorite" ("user_id", "file_id") VALUES (?, ?) ON CONFLICT DO NOTHING RETURNING "favorite"."user_id", "favorite"."file_id""#
        static func insertBinder(_ draft: Draft) -> LoomCore.Database.ManagedBinder {
          { stmt, index in
            try User.ID.bind(to: stmt, value: draft.userID, at: &index)
            try File.ID.bind(to: stmt, value: draft.fileID, at: &index)
          }
        }
        static func insertBinder(_ row: Favorite) -> LoomCore.Database.ManagedBinder {
          { stmt, index in
            try User.ID.bind(to: stmt, value: row.userID, at: &index)
            try File.ID.bind(to: stmt, value: row.fileID, at: &index)
          }
        }
      }

      extension Favorite: Loom.IdentifiedTableRecord {
        static let versionColumn: String? = nil
        static let deleteByIDSQL: String = #"DELETE FROM "favorite" WHERE "favorite"."user_id" = ? AND "favorite"."file_id" = ? RETURNING 1"#
        static let updateSQL: String =
          #"SELECT "favorite"."user_id", "favorite"."file_id" FROM "favorite" WHERE "favorite"."user_id" = ? AND "favorite"."file_id" = ?"#
        static func updateBinder(_ row: Favorite) -> LoomCore.Database.ManagedBinder {
          { stmt, index in
            try User.ID.bind(to: stmt, value: row.userID, at: &index)
            try File.ID.bind(to: stmt, value: row.fileID, at: &index)
          }
        }
        static let upsertSQL: String =
          #"INSERT INTO "favorite" ("user_id", "file_id") VALUES (?, ?) ON CONFLICT ("user_id", "file_id") DO NOTHING RETURNING "favorite"."user_id", "favorite"."file_id""#
        static let upsertUpdatesOnConflict = false
      }

      extension Favorite: Equatable {}
      """##
    )
    let expansion = expand(source, allowingDiagnostics: false)
    assertContains(expansion, "static let upsertUpdatesOnConflict = false")
    assertContains(
      expansion,
      ##"#"INSERT INTO "favorite" ("user_id", "file_id") VALUES (?, ?) RETURNING "favorite"."user_id", "favorite"."file_id""#"##
    )
    assertContains(
      expansion,
      ##"#"INSERT INTO "favorite" ("user_id", "file_id") VALUES (?, ?) ON CONFLICT ("user_id", "file_id") DO NOTHING RETURNING "favorite"."user_id", "favorite"."file_id""#"##
    )
    let select =
      #"SELECT "favorite"."user_id", "favorite"."file_id" FROM "favorite" WHERE "favorite"."user_id" = ? AND "favorite"."file_id" = ?"#
    assertContains(expansion, "static let selectByIDSQL: String =\n    #\"\(select)\"#")
    assertContains(expansion, "static let updateSQL: String =\n    #\"\(select)\"#")
  }

  /// The one non-key column is `insert: false` and updatable (`04` §5.7): a real `UPDATE` beside a
  /// `DO NOTHING` upsert.
  func testStamp() {
    let source = ##"""
      @Table
      struct Stamp {
        typealias RawID = Int
        var id: ID
        @Column(default: .value("x"), insert: false) var tag: String
      }
      """##
    assertExpansion(
      source,
      ##"""
      struct Stamp {
        typealias RawID = Int
        var id: ID
        var tag: String

        typealias ID = Loom.EntityID<Stamp, Int>

        typealias Live = Loom.Live<Stamp>

        init(id: ID, tag: String) {
          self.id = id
          self.tag = tag
        }

        struct Columns: Loom.ColumnNamespace {
          let id: LoomCore.ColumnExpression<ID>
          let tag: LoomCore.ColumnExpression<String>
          init(qualifier: String) {
            self.id = LoomCore.ColumnExpression("id", of: qualifier)
            self.tag = LoomCore.ColumnExpression("tag", of: qualifier)
          }
        }

        struct Draft: Loom.DraftProtocol {
          typealias OwningRecord = Stamp
          var id: ID?
          init(id: ID? = nil) {
            self.id = id
          }
          init(_ row: Stamp) {
            self.init(id: row.id)
          }
        }

        struct Patch: Loom.PatchProtocol {
          typealias OwningRecord = Stamp
          var tag: Loom.Field<String> = .unset
          init() {}
          var assignments: [(column: String, binder: LoomCore.Database.ManagedBinder)] {
            var result: [(column: String, binder: LoomCore.Database.ManagedBinder)] = []
            if case .set(let value) = self.tag { result.append(("\"tag\"", value.managedBinder)) }
            return result
          }
        }
      }

      extension Stamp: Loom.Record {
        static let tableName: String = "stamp"
        static let columnNames: [String] = ["id", "tag"]
        static let columns: Columns = Columns(qualifier: "stamp")
        static let selectList: String = #""stamp"."id", "stamp"."tag""#
        @LoomCore.DatabaseActor
        static func read(from stmt: borrowing LoomCore.StatementHandle, startingAt index: inout LoomCore.ManagedIndex) throws -> Stamp {
          Stamp(
            id: try ID.column(of: stmt, at: &index),
            tag: try String.column(of: stmt, at: &index)
          )
        }
      }

      extension Stamp: Loom.Identified {
        static let primaryKeyColumns: [String] = ["id"]
        static let primaryKeyPredicate: String = #""stamp"."id" = ?"#
        static let primaryKeyIsRowID: Bool = true
        static func rowID(of id: ID) -> Int64? { Int64(id.rawValue) }
        static let selectByIDSQL: String =
          #"SELECT "stamp"."id", "stamp"."tag" FROM "stamp" WHERE "stamp"."id" = ?"#
        static let existsByIDSQL: String = #"SELECT 1 FROM "stamp" WHERE "stamp"."id" = ?"#
      }

      extension Stamp: Loom.TableRecord {
        static let schema: Loom.TableSchema = Loom.TableSchema(
          name: "stamp",
          formerNames: [],
          columns: [
            Loom.ColumnSchema(name: "id", storage: .strict(ID.defaultSQLStorageType), nullable: false),
            Loom.ColumnSchema(name: "tag", storage: .strict(String.defaultSQLStorageType), nullable: false, defaultSQL: try! ("x" as String).asSQLLiteral()),
          ],
          primaryKey: ["id"],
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
          #"INSERT INTO "stamp" ("id") VALUES (?) RETURNING "stamp"."id", "stamp"."tag""#
        static let insertIfAbsentSQL: String =
          #"INSERT INTO "stamp" ("id") VALUES (?) ON CONFLICT DO NOTHING RETURNING "stamp"."id", "stamp"."tag""#
        static func insertBinder(_ draft: Draft) -> LoomCore.Database.ManagedBinder {
          { stmt, index in
            try ID?.bind(to: stmt, value: draft.id, at: &index)
          }
        }
        static func insertBinder(_ row: Stamp) -> LoomCore.Database.ManagedBinder {
          { stmt, index in
            try ID.bind(to: stmt, value: row.id, at: &index)
          }
        }
      }

      extension Stamp: Loom.IdentifiedTableRecord {
        static let versionColumn: String? = nil
        static let deleteByIDSQL: String = #"DELETE FROM "stamp" WHERE "stamp"."id" = ? RETURNING 1"#
        static let updateSQL: String =
          #"UPDATE "stamp" SET "tag" = ? WHERE "stamp"."id" = ? RETURNING "stamp"."id", "stamp"."tag""#
        static func updateBinder(_ row: Stamp) -> LoomCore.Database.ManagedBinder {
          { stmt, index in
            try String.bind(to: stmt, value: row.tag, at: &index)
            try ID.bind(to: stmt, value: row.id, at: &index)
          }
        }
        static let upsertSQL: String =
          #"INSERT INTO "stamp" ("id") VALUES (?) ON CONFLICT ("id") DO NOTHING RETURNING "stamp"."id", "stamp"."tag""#
        static let upsertUpdatesOnConflict = false
      }

      extension Stamp: Equatable {}
      """##
    )
    let expansion = expand(source, allowingDiagnostics: false)
    assertContains(expansion, ##"#"INSERT INTO "stamp" ("id") VALUES (?) RETURNING "stamp"."id", "stamp"."tag""#"##)
    assertContains(
      expansion,
      ##"#"UPDATE "stamp" SET "tag" = ? WHERE "stamp"."id" = ? RETURNING "stamp"."id", "stamp"."tag""#"##
    )
    assertContains(
      expansion,
      ##"#"INSERT INTO "stamp" ("id") VALUES (?) ON CONFLICT ("id") DO NOTHING RETURNING "stamp"."id", "stamp"."tag""#"##
    )
    assertContains(expansion, "static let upsertUpdatesOnConflict = false")
  }

  /// `#Unique`, `#Index`, `name:` and `checks:` (`09` §5.1).
  func testTag() {
    let source = ##"""
      @Table(checks: [#"length("label") > 0"#])
      struct Tag {
        typealias RawID = Int
        var id: ID
        var ownerID: User.ID
        var label: String
        var createdAt: Date

        #Unique<Tag>(\.ownerID, \.label)
        #Index<Tag>(\.createdAt, name: "tag_created")
      }
      """##
    assertExpansion(
      source,
      ##"""
      struct Tag {
        typealias RawID = Int
        var id: ID
        var ownerID: User.ID
        var label: String
        var createdAt: Date

        typealias ID = Loom.EntityID<Tag, Int>

        typealias Live = Loom.Live<Tag>

        init(id: ID, ownerID: User.ID, label: String, createdAt: Date) {
          self.id = id
          self.ownerID = ownerID
          self.label = label
          self.createdAt = createdAt
        }

        struct Columns: Loom.ColumnNamespace {
          let id: LoomCore.ColumnExpression<ID>
          let ownerID: LoomCore.ColumnExpression<User.ID>
          let label: LoomCore.ColumnExpression<String>
          let createdAt: LoomCore.ColumnExpression<Date>
          init(qualifier: String) {
            self.id = LoomCore.ColumnExpression("id", of: qualifier)
            self.ownerID = LoomCore.ColumnExpression("owner_id", of: qualifier)
            self.label = LoomCore.ColumnExpression("label", of: qualifier)
            self.createdAt = LoomCore.ColumnExpression("created_at", of: qualifier)
          }
        }

        struct Draft: Loom.DraftProtocol {
          typealias OwningRecord = Tag
          var id: ID?
          var ownerID: User.ID
          var label: String
          var createdAt: Date
          init(id: ID? = nil, ownerID: User.ID, label: String, createdAt: Date) {
            self.id = id
            self.ownerID = ownerID
            self.label = label
            self.createdAt = createdAt
          }
          init(_ row: Tag) {
            self.init(id: row.id, ownerID: row.ownerID, label: row.label, createdAt: row.createdAt)
          }
        }

        struct Patch: Loom.PatchProtocol {
          typealias OwningRecord = Tag
          var ownerID: Loom.Field<User.ID> = .unset
          var label: Loom.Field<String> = .unset
          var createdAt: Loom.Field<Date> = .unset
          init() {}
          var assignments: [(column: String, binder: LoomCore.Database.ManagedBinder)] {
            var result: [(column: String, binder: LoomCore.Database.ManagedBinder)] = []
            if case .set(let value) = self.ownerID { result.append(("\"owner_id\"", value.managedBinder)) }
            if case .set(let value) = self.label { result.append(("\"label\"", value.managedBinder)) }
            if case .set(let value) = self.createdAt { result.append(("\"created_at\"", value.managedBinder)) }
            return result
          }
        }
      }

      extension Tag: Loom.Record {
        static let tableName: String = "tag"
        static let columnNames: [String] = ["id", "owner_id", "label", "created_at"]
        static let columns: Columns = Columns(qualifier: "tag")
        static let selectList: String = #""tag"."id", "tag"."owner_id", "tag"."label", "tag"."created_at""#
        @LoomCore.DatabaseActor
        static func read(from stmt: borrowing LoomCore.StatementHandle, startingAt index: inout LoomCore.ManagedIndex) throws -> Tag {
          Tag(
            id: try ID.column(of: stmt, at: &index),
            ownerID: try User.ID.column(of: stmt, at: &index),
            label: try String.column(of: stmt, at: &index),
            createdAt: try Date.column(of: stmt, at: &index)
          )
        }
      }

      extension Tag: Loom.Identified {
        static let primaryKeyColumns: [String] = ["id"]
        static let primaryKeyPredicate: String = #""tag"."id" = ?"#
        static let primaryKeyIsRowID: Bool = true
        static func rowID(of id: ID) -> Int64? { Int64(id.rawValue) }
        static let selectByIDSQL: String =
          #"SELECT "tag"."id", "tag"."owner_id", "tag"."label", "tag"."created_at" FROM "tag" WHERE "tag"."id" = ?"#
        static let existsByIDSQL: String = #"SELECT 1 FROM "tag" WHERE "tag"."id" = ?"#
      }

      extension Tag: Loom.TableRecord {
        static let schema: Loom.TableSchema = Loom.TableSchema(
          name: "tag",
          formerNames: [],
          columns: [
            Loom.ColumnSchema(name: "id", storage: .strict(ID.defaultSQLStorageType), nullable: false),
            Loom.ColumnSchema(name: "owner_id", storage: .strict(User.ID.defaultSQLStorageType), nullable: false),
            Loom.ColumnSchema(name: "label", storage: .strict(String.defaultSQLStorageType), nullable: false),
            Loom.ColumnSchema(name: "created_at", storage: .strict(Date.defaultSQLStorageType), nullable: false),
          ],
          primaryKey: ["id"],
          autoincrement: false,
          foreignKeys: [
            Loom.ForeignKeySchema(columns: ["owner_id"], target: User.self, onDelete: .restrict, onUpdate: .cascade),
          ],
          indexes: [
            Loom.IndexSchema(columns: ["owner_id", "label"], unique: true),
            Loom.IndexSchema(columns: ["created_at"], name: "tag_created"),
          ],
          uniques: [],
          checks: [#"length("label") > 0"#],
          strict: true,
          withoutRowID: false
        )
        static let foreignKeys: [Loom.ForeignKeyDescriptor] = [
          Loom.ForeignKeyDescriptor(column: "owner_id", target: User.self, keyPath: \Tag.ownerID, nullable: false),
        ]

        static let insertSQL: String =
          #"INSERT INTO "tag" ("id", "owner_id", "label", "created_at") VALUES (?, ?, ?, ?) RETURNING "tag"."id", "tag"."owner_id", "tag"."label", "tag"."created_at""#
        static let insertIfAbsentSQL: String =
          #"INSERT INTO "tag" ("id", "owner_id", "label", "created_at") VALUES (?, ?, ?, ?) ON CONFLICT DO NOTHING RETURNING "tag"."id", "tag"."owner_id", "tag"."label", "tag"."created_at""#
        static func insertBinder(_ draft: Draft) -> LoomCore.Database.ManagedBinder {
          { stmt, index in
            try ID?.bind(to: stmt, value: draft.id, at: &index)
            try User.ID.bind(to: stmt, value: draft.ownerID, at: &index)
            try String.bind(to: stmt, value: draft.label, at: &index)
            try Date.bind(to: stmt, value: draft.createdAt, at: &index)
          }
        }
        static func insertBinder(_ row: Tag) -> LoomCore.Database.ManagedBinder {
          { stmt, index in
            try ID.bind(to: stmt, value: row.id, at: &index)
            try User.ID.bind(to: stmt, value: row.ownerID, at: &index)
            try String.bind(to: stmt, value: row.label, at: &index)
            try Date.bind(to: stmt, value: row.createdAt, at: &index)
          }
        }
      }

      extension Tag: Loom.IdentifiedTableRecord {
        static let versionColumn: String? = nil
        static let deleteByIDSQL: String = #"DELETE FROM "tag" WHERE "tag"."id" = ? RETURNING 1"#
        static let updateSQL: String =
          #"UPDATE "tag" SET "owner_id" = ?, "label" = ?, "created_at" = ? WHERE "tag"."id" = ? RETURNING "tag"."id", "tag"."owner_id", "tag"."label", "tag"."created_at""#
        static func updateBinder(_ row: Tag) -> LoomCore.Database.ManagedBinder {
          { stmt, index in
            try User.ID.bind(to: stmt, value: row.ownerID, at: &index)
            try String.bind(to: stmt, value: row.label, at: &index)
            try Date.bind(to: stmt, value: row.createdAt, at: &index)
            try ID.bind(to: stmt, value: row.id, at: &index)
          }
        }
        static let upsertSQL: String =
          #"INSERT INTO "tag" ("id", "owner_id", "label", "created_at") VALUES (?, ?, ?, ?) ON CONFLICT ("id") DO UPDATE SET "owner_id" = "excluded"."owner_id", "label" = "excluded"."label", "created_at" = "excluded"."created_at" RETURNING "tag"."id", "tag"."owner_id", "tag"."label", "tag"."created_at""#
        static let upsertUpdatesOnConflict = true
      }

      extension Tag: Equatable {}
      """##
    )
    let expansion = expand(source, allowingDiagnostics: false)
    assertContains(
      expansion,
      ##"""
          indexes: [
            Loom.IndexSchema(columns: ["owner_id", "label"], unique: true),
            Loom.IndexSchema(columns: ["created_at"], name: "tag_created"),
          ],
          uniques: [],
          checks: [#"length("label") > 0"#],
      """##
    )
  }

  /// Every supported column type (`01` §6.3), on a table without a key.
  func testEveryColumnType() {
    let source = ##"""
      @Table
      struct Sample {
        var int: Int
        var int32: Int32
        var int64: Int64
        var bool: Bool
        var float: Float
        var double: Double
        var string: String
        var data: Data
        var uuid: UUID
        var date: Date
        var textDate: TextDate
        var optional: String?
        var spelledOptional: Optional<Int>
        var status: Status
        @Column var tags: [String]
        @Column var counts: [String: Int]
        var settings: Settings
        var ownerID: User.ID
        @Column(as: UUIDText.self) var token: UUID
        @Column(as: EpochMilliseconds.self) var seenAt: Date?
        @Column(as: Loom.JSON<Meta>.self) var meta: Meta
      }
      """##
    assertExpansion(
      source,
      ##"""
      struct Sample {
        var int: Int
        var int32: Int32
        var int64: Int64
        var bool: Bool
        var float: Float
        var double: Double
        var string: String
        var data: Data
        var uuid: UUID
        var date: Date
        var textDate: TextDate
        var optional: String?
        var spelledOptional: Optional<Int>
        var status: Status
        var tags: [String]
        var counts: [String: Int]
        var settings: Settings
        var ownerID: User.ID
        var token: UUID
        var seenAt: Date?
        var meta: Meta

        init(
          int: Int,
          int32: Int32,
          int64: Int64,
          bool: Bool,
          float: Float,
          double: Double,
          string: String,
          data: Data,
          uuid: UUID,
          date: Date,
          textDate: TextDate,
          optional: String? = nil,
          spelledOptional: Optional<Int> = nil,
          status: Status,
          tags: [String],
          counts: [String: Int],
          settings: Settings,
          ownerID: User.ID,
          token: UUID,
          seenAt: Date? = nil,
          meta: Meta
        ) {
          self.int = int
          self.int32 = int32
          self.int64 = int64
          self.bool = bool
          self.float = float
          self.double = double
          self.string = string
          self.data = data
          self.uuid = uuid
          self.date = date
          self.textDate = textDate
          self.optional = optional
          self.spelledOptional = spelledOptional
          self.status = status
          self.tags = tags
          self.counts = counts
          self.settings = settings
          self.ownerID = ownerID
          self.token = token
          self.seenAt = seenAt
          self.meta = meta
        }

        struct Columns: Loom.ColumnNamespace {
          let int: LoomCore.ColumnExpression<Int>
          let int32: LoomCore.ColumnExpression<Int32>
          let int64: LoomCore.ColumnExpression<Int64>
          let bool: LoomCore.ColumnExpression<Bool>
          let float: LoomCore.ColumnExpression<Float>
          let double: LoomCore.ColumnExpression<Double>
          let string: LoomCore.ColumnExpression<String>
          let data: LoomCore.ColumnExpression<Data>
          let uuid: LoomCore.ColumnExpression<UUID>
          let date: LoomCore.ColumnExpression<Date>
          let textDate: LoomCore.ColumnExpression<TextDate>
          let optional: LoomCore.ColumnExpression<String?>
          let spelledOptional: LoomCore.ColumnExpression<Optional<Int>>
          let status: LoomCore.ColumnExpression<Status>
          let tags: LoomCore.ColumnExpression<[String]>
          let counts: LoomCore.ColumnExpression<[String: Int]>
          let settings: LoomCore.ColumnExpression<Settings>
          let ownerID: LoomCore.ColumnExpression<User.ID>
          let token: LoomCore.ColumnExpression<UUIDText>
          let seenAt: LoomCore.ColumnExpression<EpochMilliseconds?>
          let meta: LoomCore.ColumnExpression<Loom.JSON<Meta>>
          init(qualifier: String) {
            self.int = LoomCore.ColumnExpression("int", of: qualifier)
            self.int32 = LoomCore.ColumnExpression("int32", of: qualifier)
            self.int64 = LoomCore.ColumnExpression("int64", of: qualifier)
            self.bool = LoomCore.ColumnExpression("bool", of: qualifier)
            self.float = LoomCore.ColumnExpression("float", of: qualifier)
            self.double = LoomCore.ColumnExpression("double", of: qualifier)
            self.string = LoomCore.ColumnExpression("string", of: qualifier)
            self.data = LoomCore.ColumnExpression("data", of: qualifier)
            self.uuid = LoomCore.ColumnExpression("uuid", of: qualifier)
            self.date = LoomCore.ColumnExpression("date", of: qualifier)
            self.textDate = LoomCore.ColumnExpression("text_date", of: qualifier)
            self.optional = LoomCore.ColumnExpression("optional", of: qualifier)
            self.spelledOptional = LoomCore.ColumnExpression("spelled_optional", of: qualifier)
            self.status = LoomCore.ColumnExpression("status", of: qualifier)
            self.tags = LoomCore.ColumnExpression("tags", of: qualifier)
            self.counts = LoomCore.ColumnExpression("counts", of: qualifier)
            self.settings = LoomCore.ColumnExpression("settings", of: qualifier)
            self.ownerID = LoomCore.ColumnExpression("owner_id", of: qualifier)
            self.token = LoomCore.ColumnExpression("token", of: qualifier)
            self.seenAt = LoomCore.ColumnExpression("seen_at", of: qualifier)
            self.meta = LoomCore.ColumnExpression("meta", of: qualifier)
          }
        }

        struct Draft: Loom.DraftProtocol {
          typealias OwningRecord = Sample
          var int: Int
          var int32: Int32
          var int64: Int64
          var bool: Bool
          var float: Float
          var double: Double
          var string: String
          var data: Data
          var uuid: UUID
          var date: Date
          var textDate: TextDate
          var optional: String?
          var spelledOptional: Optional<Int>
          var status: Status
          var tags: [String]
          var counts: [String: Int]
          var settings: Settings
          var ownerID: User.ID
          var token: UUID
          var seenAt: Date?
          var meta: Meta
          init(
            int: Int,
            int32: Int32,
            int64: Int64,
            bool: Bool,
            float: Float,
            double: Double,
            string: String,
            data: Data,
            uuid: UUID,
            date: Date,
            textDate: TextDate,
            optional: String?,
            spelledOptional: Optional<Int>,
            status: Status,
            tags: [String],
            counts: [String: Int],
            settings: Settings,
            ownerID: User.ID,
            token: UUID,
            seenAt: Date?,
            meta: Meta
          ) {
            self.int = int
            self.int32 = int32
            self.int64 = int64
            self.bool = bool
            self.float = float
            self.double = double
            self.string = string
            self.data = data
            self.uuid = uuid
            self.date = date
            self.textDate = textDate
            self.optional = optional
            self.spelledOptional = spelledOptional
            self.status = status
            self.tags = tags
            self.counts = counts
            self.settings = settings
            self.ownerID = ownerID
            self.token = token
            self.seenAt = seenAt
            self.meta = meta
          }
          init(_ row: Sample) {
            self.init(
              int: row.int,
              int32: row.int32,
              int64: row.int64,
              bool: row.bool,
              float: row.float,
              double: row.double,
              string: row.string,
              data: row.data,
              uuid: row.uuid,
              date: row.date,
              textDate: row.textDate,
              optional: row.optional,
              spelledOptional: row.spelledOptional,
              status: row.status,
              tags: row.tags,
              counts: row.counts,
              settings: row.settings,
              ownerID: row.ownerID,
              token: row.token,
              seenAt: row.seenAt,
              meta: row.meta
            )
          }
        }

        struct Patch: Loom.PatchProtocol {
          typealias OwningRecord = Sample
          var int: Loom.Field<Int> = .unset
          var int32: Loom.Field<Int32> = .unset
          var int64: Loom.Field<Int64> = .unset
          var bool: Loom.Field<Bool> = .unset
          var float: Loom.Field<Float> = .unset
          var double: Loom.Field<Double> = .unset
          var string: Loom.Field<String> = .unset
          var data: Loom.Field<Data> = .unset
          var uuid: Loom.Field<UUID> = .unset
          var date: Loom.Field<Date> = .unset
          var textDate: Loom.Field<TextDate> = .unset
          var optional: Loom.Field<String?> = .unset
          var spelledOptional: Loom.Field<Optional<Int>> = .unset
          var status: Loom.Field<Status> = .unset
          var tags: Loom.Field<[String]> = .unset
          var counts: Loom.Field<[String: Int]> = .unset
          var settings: Loom.Field<Settings> = .unset
          var ownerID: Loom.Field<User.ID> = .unset
          var token: Loom.Field<UUID> = .unset
          var seenAt: Loom.Field<Date?> = .unset
          var meta: Loom.Field<Meta> = .unset
          init() {}
          var assignments: [(column: String, binder: LoomCore.Database.ManagedBinder)] {
            var result: [(column: String, binder: LoomCore.Database.ManagedBinder)] = []
            if case .set(let value) = self.int { result.append(("\"int\"", value.managedBinder)) }
            if case .set(let value) = self.int32 { result.append(("\"int32\"", value.managedBinder)) }
            if case .set(let value) = self.int64 { result.append(("\"int64\"", value.managedBinder)) }
            if case .set(let value) = self.bool { result.append(("\"bool\"", value.managedBinder)) }
            if case .set(let value) = self.float { result.append(("\"float\"", value.managedBinder)) }
            if case .set(let value) = self.double { result.append(("\"double\"", value.managedBinder)) }
            if case .set(let value) = self.string { result.append(("\"string\"", value.managedBinder)) }
            if case .set(let value) = self.data { result.append(("\"data\"", value.managedBinder)) }
            if case .set(let value) = self.uuid { result.append(("\"uuid\"", value.managedBinder)) }
            if case .set(let value) = self.date { result.append(("\"date\"", value.managedBinder)) }
            if case .set(let value) = self.textDate { result.append(("\"text_date\"", value.managedBinder)) }
            if case .set(let value) = self.optional { result.append(("\"optional\"", value.managedBinder)) }
            if case .set(let value) = self.spelledOptional { result.append(("\"spelled_optional\"", value.managedBinder)) }
            if case .set(let value) = self.status { result.append(("\"status\"", value.managedBinder)) }
            if case .set(let value) = self.tags { result.append(("\"tags\"", value.managedBinder)) }
            if case .set(let value) = self.counts { result.append(("\"counts\"", value.managedBinder)) }
            if case .set(let value) = self.settings { result.append(("\"settings\"", value.managedBinder)) }
            if case .set(let value) = self.ownerID { result.append(("\"owner_id\"", value.managedBinder)) }
            if case .set(let value) = self.token { result.append(("\"token\"", UUIDText(value).managedBinder)) }
            if case .set(let value) = self.seenAt { result.append(("\"seen_at\"", value.map(EpochMilliseconds.init).managedBinder)) }
            if case .set(let value) = self.meta { result.append(("\"meta\"", Loom.JSON(value).managedBinder)) }
            return result
          }
        }
      }

      extension Sample: Loom.Record {
        static let tableName: String = "sample"
        static let columnNames: [String] = ["int", "int32", "int64", "bool", "float", "double", "string", "data", "uuid", "date", "text_date", "optional", "spelled_optional", "status", "tags", "counts", "settings", "owner_id", "token", "seen_at", "meta"]
        static let columns: Columns = Columns(qualifier: "sample")
        static let selectList: String =
          #""sample"."int", "sample"."int32", "sample"."int64", "sample"."bool", "sample"."float", "sample"."double", "sample"."string", "sample"."data", "sample"."uuid", "sample"."date", "sample"."text_date", "sample"."optional", "sample"."spelled_optional", "sample"."status", "sample"."tags", "sample"."counts", "sample"."settings", "sample"."owner_id", "sample"."token", "sample"."seen_at", "sample"."meta""#

        @LoomCore.DatabaseActor
        static func read(from stmt: borrowing LoomCore.StatementHandle, startingAt index: inout LoomCore.ManagedIndex) throws -> Sample {
          Sample(
            int: try Int.column(of: stmt, at: &index),
            int32: try Int32.column(of: stmt, at: &index),
            int64: try Int64.column(of: stmt, at: &index),
            bool: try Bool.column(of: stmt, at: &index),
            float: try Float.column(of: stmt, at: &index),
            double: try Double.column(of: stmt, at: &index),
            string: try String.column(of: stmt, at: &index),
            data: try Data.column(of: stmt, at: &index),
            uuid: try UUID.column(of: stmt, at: &index),
            date: try Date.column(of: stmt, at: &index),
            textDate: try TextDate.column(of: stmt, at: &index),
            optional: try String?.column(of: stmt, at: &index),
            spelledOptional: try Optional<Int>.column(of: stmt, at: &index),
            status: try Status.column(of: stmt, at: &index),
            tags: try [String].column(of: stmt, at: &index),
            counts: try [String: Int].column(of: stmt, at: &index),
            settings: try Settings.column(of: stmt, at: &index),
            ownerID: try User.ID.column(of: stmt, at: &index),
            token: try UUIDText.column(of: stmt, at: &index).value,
            seenAt: try EpochMilliseconds?.column(of: stmt, at: &index)?.value,
            meta: try Loom.JSON<Meta>.column(of: stmt, at: &index).value
          )
        }
      }

      extension Sample: Loom.TableRecord {
        static let schema: Loom.TableSchema = Loom.TableSchema(
          name: "sample",
          formerNames: [],
          columns: [
            Loom.ColumnSchema(name: "int", storage: .strict(Int.defaultSQLStorageType), nullable: false),
            Loom.ColumnSchema(name: "int32", storage: .strict(Int32.defaultSQLStorageType), nullable: false),
            Loom.ColumnSchema(name: "int64", storage: .strict(Int64.defaultSQLStorageType), nullable: false),
            Loom.ColumnSchema(name: "bool", storage: .strict(Bool.defaultSQLStorageType), nullable: false),
            Loom.ColumnSchema(name: "float", storage: .strict(Float.defaultSQLStorageType), nullable: false),
            Loom.ColumnSchema(name: "double", storage: .strict(Double.defaultSQLStorageType), nullable: false),
            Loom.ColumnSchema(name: "string", storage: .strict(String.defaultSQLStorageType), nullable: false),
            Loom.ColumnSchema(name: "data", storage: .strict(Data.defaultSQLStorageType), nullable: false),
            Loom.ColumnSchema(name: "uuid", storage: .strict(UUID.defaultSQLStorageType), nullable: false),
            Loom.ColumnSchema(name: "date", storage: .strict(Date.defaultSQLStorageType), nullable: false),
            Loom.ColumnSchema(name: "text_date", storage: .strict(TextDate.defaultSQLStorageType), nullable: false),
            Loom.ColumnSchema(name: "optional", storage: .strict(String.defaultSQLStorageType), nullable: true),
            Loom.ColumnSchema(name: "spelled_optional", storage: .strict(Int.defaultSQLStorageType), nullable: true),
            Loom.ColumnSchema(name: "status", storage: .strict(Status.defaultSQLStorageType), nullable: false),
            Loom.ColumnSchema(name: "tags", storage: .strict([String].defaultSQLStorageType), nullable: false),
            Loom.ColumnSchema(name: "counts", storage: .strict([String: Int].defaultSQLStorageType), nullable: false),
            Loom.ColumnSchema(name: "settings", storage: .strict(Settings.defaultSQLStorageType), nullable: false),
            Loom.ColumnSchema(name: "owner_id", storage: .strict(User.ID.defaultSQLStorageType), nullable: false),
            Loom.ColumnSchema(name: "token", storage: .strict(UUIDText.defaultSQLStorageType), nullable: false),
            Loom.ColumnSchema(name: "seen_at", storage: .strict(EpochMilliseconds.defaultSQLStorageType), nullable: true),
            Loom.ColumnSchema(name: "meta", storage: .strict(Loom.JSON<Meta>.defaultSQLStorageType), nullable: false),
          ],
          primaryKey: [],
          autoincrement: false,
          foreignKeys: [
            Loom.ForeignKeySchema(columns: ["owner_id"], target: User.self, onDelete: .restrict, onUpdate: .cascade),
          ],
          indexes: [],
          uniques: [],
          checks: [],
          strict: true,
          withoutRowID: false
        )
        static let foreignKeys: [Loom.ForeignKeyDescriptor] = [
          Loom.ForeignKeyDescriptor(column: "owner_id", target: User.self, keyPath: \Sample.ownerID, nullable: false),
        ]

        static let insertSQL: String =
          #"INSERT INTO "sample" ("int", "int32", "int64", "bool", "float", "double", "string", "data", "uuid", "date", "text_date", "optional", "spelled_optional", "status", "tags", "counts", "settings", "owner_id", "token", "seen_at", "meta") VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?) RETURNING "sample"."int", "sample"."int32", "sample"."int64", "sample"."bool", "sample"."float", "sample"."double", "sample"."string", "sample"."data", "sample"."uuid", "sample"."date", "sample"."text_date", "sample"."optional", "sample"."spelled_optional", "sample"."status", "sample"."tags", "sample"."counts", "sample"."settings", "sample"."owner_id", "sample"."token", "sample"."seen_at", "sample"."meta""#
        static let insertIfAbsentSQL: String =
          #"INSERT INTO "sample" ("int", "int32", "int64", "bool", "float", "double", "string", "data", "uuid", "date", "text_date", "optional", "spelled_optional", "status", "tags", "counts", "settings", "owner_id", "token", "seen_at", "meta") VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?) ON CONFLICT DO NOTHING RETURNING "sample"."int", "sample"."int32", "sample"."int64", "sample"."bool", "sample"."float", "sample"."double", "sample"."string", "sample"."data", "sample"."uuid", "sample"."date", "sample"."text_date", "sample"."optional", "sample"."spelled_optional", "sample"."status", "sample"."tags", "sample"."counts", "sample"."settings", "sample"."owner_id", "sample"."token", "sample"."seen_at", "sample"."meta""#
        static func insertBinder(_ draft: Draft) -> LoomCore.Database.ManagedBinder {
          { stmt, index in
            try Int.bind(to: stmt, value: draft.int, at: &index)
            try Int32.bind(to: stmt, value: draft.int32, at: &index)
            try Int64.bind(to: stmt, value: draft.int64, at: &index)
            try Bool.bind(to: stmt, value: draft.bool, at: &index)
            try Float.bind(to: stmt, value: draft.float, at: &index)
            try Double.bind(to: stmt, value: draft.double, at: &index)
            try String.bind(to: stmt, value: draft.string, at: &index)
            try Data.bind(to: stmt, value: draft.data, at: &index)
            try UUID.bind(to: stmt, value: draft.uuid, at: &index)
            try Date.bind(to: stmt, value: draft.date, at: &index)
            try TextDate.bind(to: stmt, value: draft.textDate, at: &index)
            try String?.bind(to: stmt, value: draft.optional, at: &index)
            try Optional<Int>.bind(to: stmt, value: draft.spelledOptional, at: &index)
            try Status.bind(to: stmt, value: draft.status, at: &index)
            try [String].bind(to: stmt, value: draft.tags, at: &index)
            try [String: Int].bind(to: stmt, value: draft.counts, at: &index)
            try Settings.bind(to: stmt, value: draft.settings, at: &index)
            try User.ID.bind(to: stmt, value: draft.ownerID, at: &index)
            try UUIDText.bind(to: stmt, value: UUIDText(draft.token), at: &index)
            try EpochMilliseconds?.bind(to: stmt, value: draft.seenAt.map(EpochMilliseconds.init), at: &index)
            try Loom.JSON<Meta>.bind(to: stmt, value: Loom.JSON(draft.meta), at: &index)
          }
        }
        static func insertBinder(_ row: Sample) -> LoomCore.Database.ManagedBinder {
          { stmt, index in
            try Int.bind(to: stmt, value: row.int, at: &index)
            try Int32.bind(to: stmt, value: row.int32, at: &index)
            try Int64.bind(to: stmt, value: row.int64, at: &index)
            try Bool.bind(to: stmt, value: row.bool, at: &index)
            try Float.bind(to: stmt, value: row.float, at: &index)
            try Double.bind(to: stmt, value: row.double, at: &index)
            try String.bind(to: stmt, value: row.string, at: &index)
            try Data.bind(to: stmt, value: row.data, at: &index)
            try UUID.bind(to: stmt, value: row.uuid, at: &index)
            try Date.bind(to: stmt, value: row.date, at: &index)
            try TextDate.bind(to: stmt, value: row.textDate, at: &index)
            try String?.bind(to: stmt, value: row.optional, at: &index)
            try Optional<Int>.bind(to: stmt, value: row.spelledOptional, at: &index)
            try Status.bind(to: stmt, value: row.status, at: &index)
            try [String].bind(to: stmt, value: row.tags, at: &index)
            try [String: Int].bind(to: stmt, value: row.counts, at: &index)
            try Settings.bind(to: stmt, value: row.settings, at: &index)
            try User.ID.bind(to: stmt, value: row.ownerID, at: &index)
            try UUIDText.bind(to: stmt, value: UUIDText(row.token), at: &index)
            try EpochMilliseconds?.bind(to: stmt, value: row.seenAt.map(EpochMilliseconds.init), at: &index)
            try Loom.JSON<Meta>.bind(to: stmt, value: Loom.JSON(row.meta), at: &index)
          }
        }
      }

      extension Sample: Equatable {}
      """##
    )
  }

  /// `public` reaches every generated member and extension member (`01` §6.4), the composite `ID` and
  /// the computed `id` included (`02` §11 `accessLevelPropagates`).
  func testPublicAccess() {
    let source = ##"""
      @Table
      public struct Membership {
        @Column(primaryKey: true) public var userID: User.ID
        @Column(primaryKey: true) public var groupID: Group.ID
        public var role: String
        public var user: User?
      }
      """##
    assertExpansion(
      source,
      ##"""
      public struct Membership {
        public var userID: User.ID
        public var groupID: Group.ID
        public var role: String
        public var user: User?

        public struct ID: Loom.EntityIdentifier {
          public var userID: User.ID
          public var groupID: Group.ID
          public init(userID: User.ID, groupID: Group.ID) {
            self.userID = userID
            self.groupID = groupID
          }
          public static let columnCount: Int = 2
          @LoomCore.DatabaseActor
          public func bind(to stmt: borrowing LoomCore.StatementHandle, at index: inout LoomCore.ManagedIndex) throws {
            try User.ID.bind(to: stmt, value: self.userID, at: &index)
            try Group.ID.bind(to: stmt, value: self.groupID, at: &index)
          }
          @LoomCore.DatabaseActor
          public static func read(from stmt: borrowing LoomCore.StatementHandle, at index: inout LoomCore.ManagedIndex) throws -> ID {
            ID(
              userID: try User.ID.column(of: stmt, at: &index),
              groupID: try Group.ID.column(of: stmt, at: &index)
            )
          }
        }

        public var id: ID {
          ID(userID: self.userID, groupID: self.groupID)
        }

        public typealias Live = Loom.Live<Membership>

        public init(userID: User.ID, groupID: Group.ID, role: String, user: User? = nil) {
          self.userID = userID
          self.groupID = groupID
          self.role = role
          self.user = user
        }

        public struct Columns: Loom.ColumnNamespace {
          public let userID: LoomCore.ColumnExpression<User.ID>
          public let groupID: LoomCore.ColumnExpression<Group.ID>
          public let role: LoomCore.ColumnExpression<String>
          public init(qualifier: String) {
            self.userID = LoomCore.ColumnExpression("user_id", of: qualifier)
            self.groupID = LoomCore.ColumnExpression("group_id", of: qualifier)
            self.role = LoomCore.ColumnExpression("role", of: qualifier)
          }
        }

        public struct Draft: Loom.DraftProtocol {
          public typealias OwningRecord = Membership
          public var userID: User.ID
          public var groupID: Group.ID
          public var role: String
          public init(userID: User.ID, groupID: Group.ID, role: String) {
            self.userID = userID
            self.groupID = groupID
            self.role = role
          }
          public init(_ row: Membership) {
            self.init(userID: row.userID, groupID: row.groupID, role: row.role)
          }
        }

        public struct Patch: Loom.PatchProtocol {
          public typealias OwningRecord = Membership
          public var role: Loom.Field<String> = .unset
          public init() {}
          public var assignments: [(column: String, binder: LoomCore.Database.ManagedBinder)] {
            var result: [(column: String, binder: LoomCore.Database.ManagedBinder)] = []
            if case .set(let value) = self.role { result.append(("\"role\"", value.managedBinder)) }
            return result
          }
        }
      }

      extension Membership: Loom.Record {
        public static let tableName: String = "membership"
        public static let columnNames: [String] = ["user_id", "group_id", "role"]
        public static let columns: Columns = Columns(qualifier: "membership")
        public static let selectList: String =
          #""membership"."user_id", "membership"."group_id", "membership"."role""#

        @LoomCore.DatabaseActor
        public static func read(from stmt: borrowing LoomCore.StatementHandle, startingAt index: inout LoomCore.ManagedIndex) throws -> Membership {
          Membership(
            userID: try User.ID.column(of: stmt, at: &index),
            groupID: try Group.ID.column(of: stmt, at: &index),
            role: try String.column(of: stmt, at: &index),
            user: nil
          )
        }

        public static let hasRelationships: Bool = true
        @LoomCore.DatabaseActor
        public static func loadRelationships(into rows: inout [Membership], on database: LoomCore.Database) async throws {
          try await Loom.RelationshipLoader.loadToOne(
            &rows, into: \.user, foreignKey: \.userID, target: User.self, on: database)
        }
      }

      extension Membership: Loom.Identified {
        public static let primaryKeyColumns: [String] = ["user_id", "group_id"]
        public static let primaryKeyPredicate: String = #""membership"."user_id" = ? AND "membership"."group_id" = ?"#
        public static let primaryKeyIsRowID: Bool = false
        public static let selectByIDSQL: String =
          #"SELECT "membership"."user_id", "membership"."group_id", "membership"."role" FROM "membership" WHERE "membership"."user_id" = ? AND "membership"."group_id" = ?"#
        public static let existsByIDSQL: String = #"SELECT 1 FROM "membership" WHERE "membership"."user_id" = ? AND "membership"."group_id" = ?"#
      }

      extension Membership: Loom.TableRecord {
        public static let schema: Loom.TableSchema = Loom.TableSchema(
          name: "membership",
          formerNames: [],
          columns: [
            Loom.ColumnSchema(name: "user_id", storage: .strict(User.ID.defaultSQLStorageType), nullable: false),
            Loom.ColumnSchema(name: "group_id", storage: .strict(Group.ID.defaultSQLStorageType), nullable: false),
            Loom.ColumnSchema(name: "role", storage: .strict(String.defaultSQLStorageType), nullable: false),
          ],
          primaryKey: ["user_id", "group_id"],
          autoincrement: false,
          foreignKeys: [
            Loom.ForeignKeySchema(columns: ["user_id"], target: User.self, onDelete: .restrict, onUpdate: .cascade),
            Loom.ForeignKeySchema(columns: ["group_id"], target: Group.self, onDelete: .restrict, onUpdate: .cascade),
          ],
          indexes: [],
          uniques: [],
          checks: [],
          strict: true,
          withoutRowID: false
        )
        public static let foreignKeys: [Loom.ForeignKeyDescriptor] = [
          Loom.ForeignKeyDescriptor(column: "user_id", target: User.self, keyPath: \Membership.userID, nullable: false),
          Loom.ForeignKeyDescriptor(column: "group_id", target: Group.self, keyPath: \Membership.groupID, nullable: false),
        ]

        public static let insertSQL: String =
          #"INSERT INTO "membership" ("user_id", "group_id", "role") VALUES (?, ?, ?) RETURNING "membership"."user_id", "membership"."group_id", "membership"."role""#
        public static let insertIfAbsentSQL: String =
          #"INSERT INTO "membership" ("user_id", "group_id", "role") VALUES (?, ?, ?) ON CONFLICT DO NOTHING RETURNING "membership"."user_id", "membership"."group_id", "membership"."role""#
        public static func insertBinder(_ draft: Draft) -> LoomCore.Database.ManagedBinder {
          { stmt, index in
            try User.ID.bind(to: stmt, value: draft.userID, at: &index)
            try Group.ID.bind(to: stmt, value: draft.groupID, at: &index)
            try String.bind(to: stmt, value: draft.role, at: &index)
          }
        }
        public static func insertBinder(_ row: Membership) -> LoomCore.Database.ManagedBinder {
          { stmt, index in
            try User.ID.bind(to: stmt, value: row.userID, at: &index)
            try Group.ID.bind(to: stmt, value: row.groupID, at: &index)
            try String.bind(to: stmt, value: row.role, at: &index)
          }
        }
      }

      extension Membership: Loom.IdentifiedTableRecord {
        public static let versionColumn: String? = nil
        public static let deleteByIDSQL: String = #"DELETE FROM "membership" WHERE "membership"."user_id" = ? AND "membership"."group_id" = ? RETURNING 1"#
        public static let updateSQL: String =
          #"UPDATE "membership" SET "role" = ? WHERE "membership"."user_id" = ? AND "membership"."group_id" = ? RETURNING "membership"."user_id", "membership"."group_id", "membership"."role""#
        public static func updateBinder(_ row: Membership) -> LoomCore.Database.ManagedBinder {
          { stmt, index in
            try String.bind(to: stmt, value: row.role, at: &index)
            try User.ID.bind(to: stmt, value: row.userID, at: &index)
            try Group.ID.bind(to: stmt, value: row.groupID, at: &index)
          }
        }
        public static let upsertSQL: String =
          #"INSERT INTO "membership" ("user_id", "group_id", "role") VALUES (?, ?, ?) ON CONFLICT ("user_id", "group_id") DO UPDATE SET "role" = "excluded"."role" RETURNING "membership"."user_id", "membership"."group_id", "membership"."role""#
        public static let upsertUpdatesOnConflict = true
      }

      extension Membership: Equatable {}
      """##
    )
  }

  /// `package` propagates like `public`; a bare `String` key is explicit (`02` §4.5).
  func testPackageAccess() {
    let source = ##"""
      @Table
      package struct Setting {
        package var id: String
        package var value: String
      }
      """##
    assertExpansion(
      source,
      ##"""
      package struct Setting {
        package var id: String
        package var value: String

        package typealias ID = String

        package typealias Live = Loom.Live<Setting>

        package init(id: String, value: String) {
          self.id = id
          self.value = value
        }

        package struct Columns: Loom.ColumnNamespace {
          package let id: LoomCore.ColumnExpression<String>
          package let value: LoomCore.ColumnExpression<String>
          package init(qualifier: String) {
            self.id = LoomCore.ColumnExpression("id", of: qualifier)
            self.value = LoomCore.ColumnExpression("value", of: qualifier)
          }
        }

        package struct Draft: Loom.DraftProtocol {
          package typealias OwningRecord = Setting
          package var id: String
          package var value: String
          package init(id: String, value: String) {
            self.id = id
            self.value = value
          }
          package init(_ row: Setting) {
            self.init(id: row.id, value: row.value)
          }
        }

        package struct Patch: Loom.PatchProtocol {
          package typealias OwningRecord = Setting
          package var value: Loom.Field<String> = .unset
          package init() {}
          package var assignments: [(column: String, binder: LoomCore.Database.ManagedBinder)] {
            var result: [(column: String, binder: LoomCore.Database.ManagedBinder)] = []
            if case .set(let value) = self.value { result.append(("\"value\"", value.managedBinder)) }
            return result
          }
        }
      }

      extension Setting: Loom.Record {
        package static let tableName: String = "setting"
        package static let columnNames: [String] = ["id", "value"]
        package static let columns: Columns = Columns(qualifier: "setting")
        package static let selectList: String = #""setting"."id", "setting"."value""#
        @LoomCore.DatabaseActor
        package static func read(from stmt: borrowing LoomCore.StatementHandle, startingAt index: inout LoomCore.ManagedIndex) throws -> Setting {
          Setting(
            id: try String.column(of: stmt, at: &index),
            value: try String.column(of: stmt, at: &index)
          )
        }
      }

      extension Setting: Loom.Identified {
        package static let primaryKeyColumns: [String] = ["id"]
        package static let primaryKeyPredicate: String = #""setting"."id" = ?"#
        package static let primaryKeyIsRowID: Bool = false
        package static let selectByIDSQL: String =
          #"SELECT "setting"."id", "setting"."value" FROM "setting" WHERE "setting"."id" = ?"#
        package static let existsByIDSQL: String = #"SELECT 1 FROM "setting" WHERE "setting"."id" = ?"#
      }

      extension Setting: Loom.TableRecord {
        package static let schema: Loom.TableSchema = Loom.TableSchema(
          name: "setting",
          formerNames: [],
          columns: [
            Loom.ColumnSchema(name: "id", storage: .strict(String.defaultSQLStorageType), nullable: false),
            Loom.ColumnSchema(name: "value", storage: .strict(String.defaultSQLStorageType), nullable: false),
          ],
          primaryKey: ["id"],
          autoincrement: false,
          foreignKeys: [],
          indexes: [],
          uniques: [],
          checks: [],
          strict: true,
          withoutRowID: false
        )
        package static let foreignKeys: [Loom.ForeignKeyDescriptor] = []

        package static let insertSQL: String =
          #"INSERT INTO "setting" ("id", "value") VALUES (?, ?) RETURNING "setting"."id", "setting"."value""#
        package static let insertIfAbsentSQL: String =
          #"INSERT INTO "setting" ("id", "value") VALUES (?, ?) ON CONFLICT DO NOTHING RETURNING "setting"."id", "setting"."value""#
        package static func insertBinder(_ draft: Draft) -> LoomCore.Database.ManagedBinder {
          { stmt, index in
            try String.bind(to: stmt, value: draft.id, at: &index)
            try String.bind(to: stmt, value: draft.value, at: &index)
          }
        }
        package static func insertBinder(_ row: Setting) -> LoomCore.Database.ManagedBinder {
          { stmt, index in
            try String.bind(to: stmt, value: row.id, at: &index)
            try String.bind(to: stmt, value: row.value, at: &index)
          }
        }
      }

      extension Setting: Loom.IdentifiedTableRecord {
        package static let versionColumn: String? = nil
        package static let deleteByIDSQL: String = #"DELETE FROM "setting" WHERE "setting"."id" = ? RETURNING 1"#
        package static let updateSQL: String =
          #"UPDATE "setting" SET "value" = ? WHERE "setting"."id" = ? RETURNING "setting"."id", "setting"."value""#
        package static func updateBinder(_ row: Setting) -> LoomCore.Database.ManagedBinder {
          { stmt, index in
            try String.bind(to: stmt, value: row.value, at: &index)
            try String.bind(to: stmt, value: row.id, at: &index)
          }
        }
        package static let upsertSQL: String =
          #"INSERT INTO "setting" ("id", "value") VALUES (?, ?) ON CONFLICT ("id") DO UPDATE SET "value" = "excluded"."value" RETURNING "setting"."id", "setting"."value""#
        package static let upsertUpdatesOnConflict = true
      }

      extension Setting: Equatable {}
      """##
    )
  }

  /// A `private` struct: the generated members carry no modifier (`01` §6.4).
  /// A bare `Int` key is a rowid key (`02` §4.5).
  func testPrivateStruct() {
    let source = ##"""
      @Table
      private struct Counter {
        var id: Int
        var hits: Int
      }
      """##
    assertExpansion(
      source,
      ##"""
      private struct Counter {
        var id: Int
        var hits: Int

        typealias ID = Int

        typealias Live = Loom.Live<Counter>

        init(id: Int, hits: Int) {
          self.id = id
          self.hits = hits
        }

        struct Columns: Loom.ColumnNamespace {
          let id: LoomCore.ColumnExpression<Int>
          let hits: LoomCore.ColumnExpression<Int>
          init(qualifier: String) {
            self.id = LoomCore.ColumnExpression("id", of: qualifier)
            self.hits = LoomCore.ColumnExpression("hits", of: qualifier)
          }
        }

        struct Draft: Loom.DraftProtocol {
          typealias OwningRecord = Counter
          var id: Int?
          var hits: Int
          init(id: Int? = nil, hits: Int) {
            self.id = id
            self.hits = hits
          }
          init(_ row: Counter) {
            self.init(id: row.id, hits: row.hits)
          }
        }

        struct Patch: Loom.PatchProtocol {
          typealias OwningRecord = Counter
          var hits: Loom.Field<Int> = .unset
          init() {}
          var assignments: [(column: String, binder: LoomCore.Database.ManagedBinder)] {
            var result: [(column: String, binder: LoomCore.Database.ManagedBinder)] = []
            if case .set(let value) = self.hits { result.append(("\"hits\"", value.managedBinder)) }
            return result
          }
        }
      }

      extension Counter: Loom.Record {
        static let tableName: String = "counter"
        static let columnNames: [String] = ["id", "hits"]
        static let columns: Columns = Columns(qualifier: "counter")
        static let selectList: String = #""counter"."id", "counter"."hits""#
        @LoomCore.DatabaseActor
        static func read(from stmt: borrowing LoomCore.StatementHandle, startingAt index: inout LoomCore.ManagedIndex) throws -> Counter {
          Counter(
            id: try Int.column(of: stmt, at: &index),
            hits: try Int.column(of: stmt, at: &index)
          )
        }
      }

      extension Counter: Loom.Identified {
        static let primaryKeyColumns: [String] = ["id"]
        static let primaryKeyPredicate: String = #""counter"."id" = ?"#
        static let primaryKeyIsRowID: Bool = true
        static func rowID(of id: ID) -> Int64? { Int64(id) }
        static let selectByIDSQL: String =
          #"SELECT "counter"."id", "counter"."hits" FROM "counter" WHERE "counter"."id" = ?"#
        static let existsByIDSQL: String = #"SELECT 1 FROM "counter" WHERE "counter"."id" = ?"#
      }

      extension Counter: Loom.TableRecord {
        static let schema: Loom.TableSchema = Loom.TableSchema(
          name: "counter",
          formerNames: [],
          columns: [
            Loom.ColumnSchema(name: "id", storage: .strict(Int.defaultSQLStorageType), nullable: false),
            Loom.ColumnSchema(name: "hits", storage: .strict(Int.defaultSQLStorageType), nullable: false),
          ],
          primaryKey: ["id"],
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
          #"INSERT INTO "counter" ("id", "hits") VALUES (?, ?) RETURNING "counter"."id", "counter"."hits""#
        static let insertIfAbsentSQL: String =
          #"INSERT INTO "counter" ("id", "hits") VALUES (?, ?) ON CONFLICT DO NOTHING RETURNING "counter"."id", "counter"."hits""#
        static func insertBinder(_ draft: Draft) -> LoomCore.Database.ManagedBinder {
          { stmt, index in
            try Int?.bind(to: stmt, value: draft.id, at: &index)
            try Int.bind(to: stmt, value: draft.hits, at: &index)
          }
        }
        static func insertBinder(_ row: Counter) -> LoomCore.Database.ManagedBinder {
          { stmt, index in
            try Int.bind(to: stmt, value: row.id, at: &index)
            try Int.bind(to: stmt, value: row.hits, at: &index)
          }
        }
      }

      extension Counter: Loom.IdentifiedTableRecord {
        static let versionColumn: String? = nil
        static let deleteByIDSQL: String = #"DELETE FROM "counter" WHERE "counter"."id" = ? RETURNING 1"#
        static let updateSQL: String =
          #"UPDATE "counter" SET "hits" = ? WHERE "counter"."id" = ? RETURNING "counter"."id", "counter"."hits""#
        static func updateBinder(_ row: Counter) -> LoomCore.Database.ManagedBinder {
          { stmt, index in
            try Int.bind(to: stmt, value: row.hits, at: &index)
            try Int.bind(to: stmt, value: row.id, at: &index)
          }
        }
        static let upsertSQL: String =
          #"INSERT INTO "counter" ("id", "hits") VALUES (?, ?) ON CONFLICT ("id") DO UPDATE SET "hits" = "excluded"."hits" RETURNING "counter"."id", "counter"."hits""#
        static let upsertUpdatesOnConflict = true
      }

      extension Counter: Equatable {}
      """##
    )
    let expansion = expand(source, allowingDiagnostics: false)
    assertContains(expansion, "  typealias ID = Int")
    assertContains(expansion, "  init(id: Int, hits: Int) {")
    assertContains(expansion, "  struct Draft: Loom.DraftProtocol {")
    assertContains(expansion, "  static let tableName: String")
    assertAbsent(expansion, "private typealias")
    assertAbsent(expansion, "private init")
    assertAbsent(expansion, "private static")
    assertAbsent(expansion, "private struct Columns")
    assertAbsent(expansion, "public ")
  }

  /// A `fileprivate` struct: the generated members carry no modifier (`01` §6.4).
  func testFileprivateStruct() {
    let expansion = expand(
      ##"""
      @Table
      fileprivate struct Counter {
        var id: Int
        var hits: Int
      }
      """##
    )
    assertContains(expansion, "  typealias ID = Int")
    assertContains(expansion, "  init(id: Int, hits: Int) {")
    assertContains(expansion, "  struct Draft: Loom.DraftProtocol {")
    assertContains(expansion, "  static let tableName: String")
    assertAbsent(expansion, "private typealias")
    assertAbsent(expansion, "private init")
    assertAbsent(expansion, "private static")
    assertAbsent(expansion, "private struct Columns")
    assertAbsent(expansion, "public ")
  }

  /// `@Table("name", formerly:)`, `strict: false` and `withoutRowID: true`; with `withoutRowID` an
  /// integer key is explicit (`02` §6.4 rule 5).
  func testTableOptions() {
    let expansion = expand(
      ##"""
      @Table("kv", formerly: ["key_value", "kv_old"], strict: false, withoutRowID: true)
      struct Entry {
        typealias RawID = Int
        var id: ID
        @Column("v", formerly: ["val"], unique: true) var value: String
      }
      """##
    )
    assertContains(expansion, #"static let tableName: String = "kv""#)
    assertContains(expansion, #"name: "kv","#)
    assertContains(expansion, #"formerNames: ["key_value", "kv_old"],"#)
    assertContains(expansion, "strict: false,")
    assertContains(expansion, "withoutRowID: true")
    assertContains(expansion, "static let primaryKeyIsRowID: Bool = false")
    assertContains(
      expansion,
      #"Loom.ColumnSchema(name: "v", storage: .strict(String.defaultSQLStorageType), nullable: false, unique: true, formerNames: ["val"]),"#
    )
    assertContains(
      expansion,
      ##"""
      var id: ID
          var value: String
          init(id: ID, value: String) {
      """##
    )
    assertContains(expansion, "try ID.bind(to: stmt, value: draft.id, at: &index)")
    assertAbsent(expansion, "rowID(of")
  }

  /// `@Column(index: false)` on a foreign key and the two actions (`01` §4.1 notes).
  func testForeignKeyIndexFalse() {
    let expansion = expand(
      ##"""
      @Table
      struct Note {
        typealias RawID = Int
        var id: ID
        @Column(index: false, onDelete: .cascade, onUpdate: .noAction) var ownerID: User.ID
        var editorID: User.ID?
      }
      """##
    )
    assertContains(
      expansion,
      ##"""
          foreignKeys: [
            Loom.ForeignKeySchema(columns: ["owner_id"], target: User.self, onDelete: .cascade, onUpdate: .noAction, index: false),
            Loom.ForeignKeySchema(columns: ["editor_id"], target: User.self, onDelete: .restrict, onUpdate: .cascade),
          ],
          indexes: [],
      """##
    )
    assertContains(
      expansion,
      #"Loom.ForeignKeyDescriptor(column: "editor_id", target: User.self, keyPath: \Note.editorID, nullable: true),"#
    )
  }

  /// A type whose only updatable column is its version column (`01` §5 rule 5).
  func testVersionIsTheOnlyUpdatableColumn() {
    let expansion = expand(
      ##"""
      @Table
      struct Lock {
        typealias RawID = Int
        var id: ID
        @Column(update: false) var name: String
        @Column(version: true) var v: Int
      }
      """##
    )
    assertContains(
      expansion,
      ##"#"UPDATE "lock" SET "v" = "lock"."v" + 1 WHERE "lock"."id" = ? AND "lock"."v" = ? RETURNING "lock"."id", "lock"."name", "lock"."v""#"##
    )
    assertContains(
      expansion,
      ##"""
          { stmt, index in
            try ID.bind(to: stmt, value: row.id, at: &index)
            try Int.bind(to: stmt, value: row.v, at: &index)
          }
      """##
    )
    assertContains(expansion, #"ON CONFLICT ("id") DO UPDATE SET "v" = "lock"."v" + 1 RETURNING"#)
    assertContains(expansion, "static let upsertUpdatesOnConflict = true")
    assertContains(expansion, "var assignments: [(column: String, binder: LoomCore.Database.ManagedBinder)] { [] }")
  }

  /// Initial values become the defaults of the memberwise `init` and of `Draft.init` (`01` §6.1): an
  /// optional `var` defaults to `nil` in the record and is required in the draft, a `let` is required in both.
  func testInitialValues() {
    let source = ##"""
      @Table
      struct Fixture {
        typealias RawID = Int
        var id: ID
        var count: Int = 0
        @Column var tags: [String] = []
        var note: String?
        let kind: String
        let actor: String?
        @Transient var isSelected: Bool = false
        @Transient var cache: Int?
        @Transient let token: String?
      }
      """##
    assertExpansion(
      source,
      ##"""
      struct Fixture {
        typealias RawID = Int
        var id: ID
        var count: Int = 0
        var tags: [String] = []
        var note: String?
        let kind: String
        let actor: String?
        var isSelected: Bool = false
        var cache: Int?
        let token: String?

        typealias ID = Loom.EntityID<Fixture, Int>

        typealias Live = Loom.Live<Fixture>

        init(
          id: ID,
          count: Int = 0,
          tags: [String] = [],
          note: String? = nil,
          kind: String,
          actor: String?,
          isSelected: Bool = false,
          cache: Int? = nil,
          token: String? = nil
        ) {
          self.id = id
          self.count = count
          self.tags = tags
          self.note = note
          self.kind = kind
          self.actor = actor
          self.isSelected = isSelected
          self.cache = cache
          self.token = token
        }

        struct Columns: Loom.ColumnNamespace {
          let id: LoomCore.ColumnExpression<ID>
          let count: LoomCore.ColumnExpression<Int>
          let tags: LoomCore.ColumnExpression<[String]>
          let note: LoomCore.ColumnExpression<String?>
          let kind: LoomCore.ColumnExpression<String>
          let actor: LoomCore.ColumnExpression<String?>
          init(qualifier: String) {
            self.id = LoomCore.ColumnExpression("id", of: qualifier)
            self.count = LoomCore.ColumnExpression("count", of: qualifier)
            self.tags = LoomCore.ColumnExpression("tags", of: qualifier)
            self.note = LoomCore.ColumnExpression("note", of: qualifier)
            self.kind = LoomCore.ColumnExpression("kind", of: qualifier)
            self.actor = LoomCore.ColumnExpression("actor", of: qualifier)
          }
        }

        struct Draft: Loom.DraftProtocol {
          typealias OwningRecord = Fixture
          var id: ID?
          var count: Int
          var tags: [String]
          var note: String?
          var kind: String
          var actor: String?
          init(id: ID? = nil, count: Int = 0, tags: [String] = [], note: String?, kind: String, actor: String?) {
            self.id = id
            self.count = count
            self.tags = tags
            self.note = note
            self.kind = kind
            self.actor = actor
          }
          init(_ row: Fixture) {
            self.init(id: row.id, count: row.count, tags: row.tags, note: row.note, kind: row.kind, actor: row.actor)
          }
        }

        struct Patch: Loom.PatchProtocol {
          typealias OwningRecord = Fixture
          var count: Loom.Field<Int> = .unset
          var tags: Loom.Field<[String]> = .unset
          var note: Loom.Field<String?> = .unset
          var kind: Loom.Field<String> = .unset
          var actor: Loom.Field<String?> = .unset
          init() {}
          var assignments: [(column: String, binder: LoomCore.Database.ManagedBinder)] {
            var result: [(column: String, binder: LoomCore.Database.ManagedBinder)] = []
            if case .set(let value) = self.count { result.append(("\"count\"", value.managedBinder)) }
            if case .set(let value) = self.tags { result.append(("\"tags\"", value.managedBinder)) }
            if case .set(let value) = self.note { result.append(("\"note\"", value.managedBinder)) }
            if case .set(let value) = self.kind { result.append(("\"kind\"", value.managedBinder)) }
            if case .set(let value) = self.actor { result.append(("\"actor\"", value.managedBinder)) }
            return result
          }
        }
      }

      extension Fixture: Loom.Record {
        static let tableName: String = "fixture"
        static let columnNames: [String] = ["id", "count", "tags", "note", "kind", "actor"]
        static let columns: Columns = Columns(qualifier: "fixture")
        static let selectList: String =
          #""fixture"."id", "fixture"."count", "fixture"."tags", "fixture"."note", "fixture"."kind", "fixture"."actor""#

        @LoomCore.DatabaseActor
        static func read(from stmt: borrowing LoomCore.StatementHandle, startingAt index: inout LoomCore.ManagedIndex) throws -> Fixture {
          Fixture(
            id: try ID.column(of: stmt, at: &index),
            count: try Int.column(of: stmt, at: &index),
            tags: try [String].column(of: stmt, at: &index),
            note: try String?.column(of: stmt, at: &index),
            kind: try String.column(of: stmt, at: &index),
            actor: try String?.column(of: stmt, at: &index)
          )
        }
      }

      extension Fixture: Loom.Identified {
        static let primaryKeyColumns: [String] = ["id"]
        static let primaryKeyPredicate: String = #""fixture"."id" = ?"#
        static let primaryKeyIsRowID: Bool = true
        static func rowID(of id: ID) -> Int64? { Int64(id.rawValue) }
        static let selectByIDSQL: String =
          #"SELECT "fixture"."id", "fixture"."count", "fixture"."tags", "fixture"."note", "fixture"."kind", "fixture"."actor" FROM "fixture" WHERE "fixture"."id" = ?"#
        static let existsByIDSQL: String = #"SELECT 1 FROM "fixture" WHERE "fixture"."id" = ?"#
      }

      extension Fixture: Loom.TableRecord {
        static let schema: Loom.TableSchema = Loom.TableSchema(
          name: "fixture",
          formerNames: [],
          columns: [
            Loom.ColumnSchema(name: "id", storage: .strict(ID.defaultSQLStorageType), nullable: false),
            Loom.ColumnSchema(name: "count", storage: .strict(Int.defaultSQLStorageType), nullable: false),
            Loom.ColumnSchema(name: "tags", storage: .strict([String].defaultSQLStorageType), nullable: false),
            Loom.ColumnSchema(name: "note", storage: .strict(String.defaultSQLStorageType), nullable: true),
            Loom.ColumnSchema(name: "kind", storage: .strict(String.defaultSQLStorageType), nullable: false),
            Loom.ColumnSchema(name: "actor", storage: .strict(String.defaultSQLStorageType), nullable: true),
          ],
          primaryKey: ["id"],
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
          #"INSERT INTO "fixture" ("id", "count", "tags", "note", "kind", "actor") VALUES (?, ?, ?, ?, ?, ?) RETURNING "fixture"."id", "fixture"."count", "fixture"."tags", "fixture"."note", "fixture"."kind", "fixture"."actor""#
        static let insertIfAbsentSQL: String =
          #"INSERT INTO "fixture" ("id", "count", "tags", "note", "kind", "actor") VALUES (?, ?, ?, ?, ?, ?) ON CONFLICT DO NOTHING RETURNING "fixture"."id", "fixture"."count", "fixture"."tags", "fixture"."note", "fixture"."kind", "fixture"."actor""#
        static func insertBinder(_ draft: Draft) -> LoomCore.Database.ManagedBinder {
          { stmt, index in
            try ID?.bind(to: stmt, value: draft.id, at: &index)
            try Int.bind(to: stmt, value: draft.count, at: &index)
            try [String].bind(to: stmt, value: draft.tags, at: &index)
            try String?.bind(to: stmt, value: draft.note, at: &index)
            try String.bind(to: stmt, value: draft.kind, at: &index)
            try String?.bind(to: stmt, value: draft.actor, at: &index)
          }
        }
        static func insertBinder(_ row: Fixture) -> LoomCore.Database.ManagedBinder {
          { stmt, index in
            try ID.bind(to: stmt, value: row.id, at: &index)
            try Int.bind(to: stmt, value: row.count, at: &index)
            try [String].bind(to: stmt, value: row.tags, at: &index)
            try String?.bind(to: stmt, value: row.note, at: &index)
            try String.bind(to: stmt, value: row.kind, at: &index)
            try String?.bind(to: stmt, value: row.actor, at: &index)
          }
        }
      }

      extension Fixture: Loom.IdentifiedTableRecord {
        static let versionColumn: String? = nil
        static let deleteByIDSQL: String = #"DELETE FROM "fixture" WHERE "fixture"."id" = ? RETURNING 1"#
        static let updateSQL: String =
          #"UPDATE "fixture" SET "count" = ?, "tags" = ?, "note" = ?, "kind" = ?, "actor" = ? WHERE "fixture"."id" = ? RETURNING "fixture"."id", "fixture"."count", "fixture"."tags", "fixture"."note", "fixture"."kind", "fixture"."actor""#
        static func updateBinder(_ row: Fixture) -> LoomCore.Database.ManagedBinder {
          { stmt, index in
            try Int.bind(to: stmt, value: row.count, at: &index)
            try [String].bind(to: stmt, value: row.tags, at: &index)
            try String?.bind(to: stmt, value: row.note, at: &index)
            try String.bind(to: stmt, value: row.kind, at: &index)
            try String?.bind(to: stmt, value: row.actor, at: &index)
            try ID.bind(to: stmt, value: row.id, at: &index)
          }
        }
        static let upsertSQL: String =
          #"INSERT INTO "fixture" ("id", "count", "tags", "note", "kind", "actor") VALUES (?, ?, ?, ?, ?, ?) ON CONFLICT ("id") DO UPDATE SET "count" = "excluded"."count", "tags" = "excluded"."tags", "note" = "excluded"."note", "kind" = "excluded"."kind", "actor" = "excluded"."actor" RETURNING "fixture"."id", "fixture"."count", "fixture"."tags", "fixture"."note", "fixture"."kind", "fixture"."actor""#
        static let upsertUpdatesOnConflict = true
      }

      extension Fixture: Equatable {}
      """##
    )
    let expansion = expand(source, allowingDiagnostics: false)
    assertContains(
      expansion,
      ##"""
          count: Int = 0,
          tags: [String] = [],
          note: String? = nil,
          kind: String,
          actor: String?,
          isSelected: Bool = false,
          cache: Int? = nil,
          token: String? = nil
      """##
    )
    assertContains(
      expansion,
      "init(id: ID? = nil, count: Int = 0, tags: [String] = [], note: String?, kind: String, actor: String?) {"
    )
  }

  /// `Equatable` in `conformingTo:` → the extension is emitted (`01` §6.5).
  func testEquatableListed() {
    let expansion = expand(
      ##"""
      @Table
      struct Point: Equatable {
        var x: Double
        var y: Double
      }
      """##
    )
    assertContains(expansion, "extension Point: Equatable {}")
  }

  /// A type that states `Equatable` itself: the compiler leaves it out of `conformingTo:` and no
  /// extension is emitted.
  func testEquatableNotListed() {
    let expansion = expand(
      ##"""
      @Table
      struct Point: Equatable {
        var x: Double
        var y: Double
      }
      """##,
      equatable: false
    )
    assertContains(expansion, "extension Point: Loom.TableRecord {")
    assertAbsent(expansion, "Equatable {}")
  }

  /// `Self` in copied text (`01` §6.8 rule 6): kept in the memberwise `init` and the extensions, written
  /// as the model's name in `Columns`, `Draft`, `Patch` and the composite `ID`.
  func testSelfInCopiedText() {
    let source = ##"""
      @Table
      struct Counter {
        static let start = 10
        @Column(primaryKey: true) var kind: Self.Kind
        @Column(primaryKey: true) var scope: String
        var count: Int = Self.start
        @Column(default: .value(Self.Kind.plain)) var fallback: Self.Kind
      }
      """##
    assertExpansion(
      source,
      ##"""
      struct Counter {
        static let start = 10
        var kind: Self.Kind
        var scope: String
        var count: Int = Self.start
        var fallback: Self.Kind

        struct ID: Loom.EntityIdentifier {
          var kind: Counter.Kind
          var scope: String
          init(kind: Counter.Kind, scope: String) {
            self.kind = kind
            self.scope = scope
          }
          static let columnCount: Int = 2
          @LoomCore.DatabaseActor
          func bind(to stmt: borrowing LoomCore.StatementHandle, at index: inout LoomCore.ManagedIndex) throws {
            try Counter.Kind.bind(to: stmt, value: self.kind, at: &index)
            try String.bind(to: stmt, value: self.scope, at: &index)
          }
          @LoomCore.DatabaseActor
          static func read(from stmt: borrowing LoomCore.StatementHandle, at index: inout LoomCore.ManagedIndex) throws -> ID {
            ID(
              kind: try Counter.Kind.column(of: stmt, at: &index),
              scope: try String.column(of: stmt, at: &index)
            )
          }
        }

        var id: ID {
          ID(kind: self.kind, scope: self.scope)
        }

        typealias Live = Loom.Live<Counter>

        init(kind: Self.Kind, scope: String, count: Int = Self.start, fallback: Self.Kind) {
          self.kind = kind
          self.scope = scope
          self.count = count
          self.fallback = fallback
        }

        struct Columns: Loom.ColumnNamespace {
          let kind: LoomCore.ColumnExpression<Counter.Kind>
          let scope: LoomCore.ColumnExpression<String>
          let count: LoomCore.ColumnExpression<Int>
          let fallback: LoomCore.ColumnExpression<Counter.Kind>
          init(qualifier: String) {
            self.kind = LoomCore.ColumnExpression("kind", of: qualifier)
            self.scope = LoomCore.ColumnExpression("scope", of: qualifier)
            self.count = LoomCore.ColumnExpression("count", of: qualifier)
            self.fallback = LoomCore.ColumnExpression("fallback", of: qualifier)
          }
        }

        struct Draft: Loom.DraftProtocol {
          typealias OwningRecord = Counter
          var kind: Counter.Kind
          var scope: String
          var count: Int
          var fallback: Counter.Kind
          init(kind: Counter.Kind, scope: String, count: Int = Counter.start, fallback: Counter.Kind = Counter.Kind.plain) {
            self.kind = kind
            self.scope = scope
            self.count = count
            self.fallback = fallback
          }
          init(_ row: Counter) {
            self.init(kind: row.kind, scope: row.scope, count: row.count, fallback: row.fallback)
          }
        }

        struct Patch: Loom.PatchProtocol {
          typealias OwningRecord = Counter
          var count: Loom.Field<Int> = .unset
          var fallback: Loom.Field<Counter.Kind> = .unset
          init() {}
          var assignments: [(column: String, binder: LoomCore.Database.ManagedBinder)] {
            var result: [(column: String, binder: LoomCore.Database.ManagedBinder)] = []
            if case .set(let value) = self.count { result.append(("\"count\"", value.managedBinder)) }
            if case .set(let value) = self.fallback { result.append(("\"fallback\"", value.managedBinder)) }
            return result
          }
        }
      }

      extension Counter: Loom.Record {
        static let tableName: String = "counter"
        static let columnNames: [String] = ["kind", "scope", "count", "fallback"]
        static let columns: Columns = Columns(qualifier: "counter")
        static let selectList: String =
          #""counter"."kind", "counter"."scope", "counter"."count", "counter"."fallback""#

        @LoomCore.DatabaseActor
        static func read(from stmt: borrowing LoomCore.StatementHandle, startingAt index: inout LoomCore.ManagedIndex) throws -> Counter {
          Counter(
            kind: try Self.Kind.column(of: stmt, at: &index),
            scope: try String.column(of: stmt, at: &index),
            count: try Int.column(of: stmt, at: &index),
            fallback: try Self.Kind.column(of: stmt, at: &index)
          )
        }
      }

      extension Counter: Loom.Identified {
        static let primaryKeyColumns: [String] = ["kind", "scope"]
        static let primaryKeyPredicate: String = #""counter"."kind" = ? AND "counter"."scope" = ?"#
        static let primaryKeyIsRowID: Bool = false
        static let selectByIDSQL: String =
          #"SELECT "counter"."kind", "counter"."scope", "counter"."count", "counter"."fallback" FROM "counter" WHERE "counter"."kind" = ? AND "counter"."scope" = ?"#
        static let existsByIDSQL: String = #"SELECT 1 FROM "counter" WHERE "counter"."kind" = ? AND "counter"."scope" = ?"#
      }

      extension Counter: Loom.TableRecord {
        static let schema: Loom.TableSchema = Loom.TableSchema(
          name: "counter",
          formerNames: [],
          columns: [
            Loom.ColumnSchema(name: "kind", storage: .strict(Self.Kind.defaultSQLStorageType), nullable: false),
            Loom.ColumnSchema(name: "scope", storage: .strict(String.defaultSQLStorageType), nullable: false),
            Loom.ColumnSchema(name: "count", storage: .strict(Int.defaultSQLStorageType), nullable: false),
            Loom.ColumnSchema(name: "fallback", storage: .strict(Self.Kind.defaultSQLStorageType), nullable: false, defaultSQL: try! (Self.Kind.plain as Self.Kind).asSQLLiteral()),
          ],
          primaryKey: ["kind", "scope"],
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
          #"INSERT INTO "counter" ("kind", "scope", "count", "fallback") VALUES (?, ?, ?, ?) RETURNING "counter"."kind", "counter"."scope", "counter"."count", "counter"."fallback""#
        static let insertIfAbsentSQL: String =
          #"INSERT INTO "counter" ("kind", "scope", "count", "fallback") VALUES (?, ?, ?, ?) ON CONFLICT DO NOTHING RETURNING "counter"."kind", "counter"."scope", "counter"."count", "counter"."fallback""#
        static func insertBinder(_ draft: Draft) -> LoomCore.Database.ManagedBinder {
          { stmt, index in
            try Self.Kind.bind(to: stmt, value: draft.kind, at: &index)
            try String.bind(to: stmt, value: draft.scope, at: &index)
            try Int.bind(to: stmt, value: draft.count, at: &index)
            try Self.Kind.bind(to: stmt, value: draft.fallback, at: &index)
          }
        }
        static func insertBinder(_ row: Counter) -> LoomCore.Database.ManagedBinder {
          { stmt, index in
            try Self.Kind.bind(to: stmt, value: row.kind, at: &index)
            try String.bind(to: stmt, value: row.scope, at: &index)
            try Int.bind(to: stmt, value: row.count, at: &index)
            try Self.Kind.bind(to: stmt, value: row.fallback, at: &index)
          }
        }
      }

      extension Counter: Loom.IdentifiedTableRecord {
        static let versionColumn: String? = nil
        static let deleteByIDSQL: String = #"DELETE FROM "counter" WHERE "counter"."kind" = ? AND "counter"."scope" = ? RETURNING 1"#
        static let updateSQL: String =
          #"UPDATE "counter" SET "count" = ?, "fallback" = ? WHERE "counter"."kind" = ? AND "counter"."scope" = ? RETURNING "counter"."kind", "counter"."scope", "counter"."count", "counter"."fallback""#
        static func updateBinder(_ row: Counter) -> LoomCore.Database.ManagedBinder {
          { stmt, index in
            try Int.bind(to: stmt, value: row.count, at: &index)
            try Self.Kind.bind(to: stmt, value: row.fallback, at: &index)
            try Self.Kind.bind(to: stmt, value: row.kind, at: &index)
            try String.bind(to: stmt, value: row.scope, at: &index)
          }
        }
        static let upsertSQL: String =
          #"INSERT INTO "counter" ("kind", "scope", "count", "fallback") VALUES (?, ?, ?, ?) ON CONFLICT ("kind", "scope") DO UPDATE SET "count" = "excluded"."count", "fallback" = "excluded"."fallback" RETURNING "counter"."kind", "counter"."scope", "counter"."count", "counter"."fallback""#
        static let upsertUpdatesOnConflict = true
      }

      extension Counter: Equatable {}
      """##
    )
    let expansion = expand(source, allowingDiagnostics: false)
    assertContains(expansion, "  init(kind: Self.Kind, scope: String, count: Int = Self.start, fallback: Self.Kind) {")
    assertContains(
      expansion,
      ##"""
          var kind: Counter.Kind
          var scope: String
          init(kind: Counter.Kind, scope: String) {
      """##
    )
    assertContains(
      expansion,
      "init(kind: Counter.Kind, scope: String, count: Int = Counter.start, fallback: Counter.Kind = Counter.Kind.plain) {"
    )
    assertContains(expansion, "let kind: LoomCore.ColumnExpression<Counter.Kind>")
    assertContains(expansion, "var fallback: Loom.Field<Counter.Kind> = .unset")
    assertContains(expansion, "kind: try Self.Kind.column(of: stmt, at: &index),")
    assertContains(expansion, "defaultSQL: try! (Self.Kind.plain as Self.Kind).asSQLLiteral()),")
  }

  /// Columns named like the locals and parameters of generated bodies (`01` §6.8): every member is
  /// read and assigned through `self.`, and rows and drafts through the value that holds them.
  func testHygieneOfLocalNames() {
    let source = ##"""
      @Table
      struct Names {
        typealias RawID = Int
        var id: ID
        var result: Int
        var qualifier: String
        var index: Int
        var stmt: String
        var value: Int?
        var row: Int
        var draft: Int
      }
      """##
    assertExpansion(
      source,
      ##"""
      struct Names {
        typealias RawID = Int
        var id: ID
        var result: Int
        var qualifier: String
        var index: Int
        var stmt: String
        var value: Int?
        var row: Int
        var draft: Int

        typealias ID = Loom.EntityID<Names, Int>

        typealias Live = Loom.Live<Names>

        init(id: ID, result: Int, qualifier: String, index: Int, stmt: String, value: Int? = nil, row: Int, draft: Int) {
          self.id = id
          self.result = result
          self.qualifier = qualifier
          self.index = index
          self.stmt = stmt
          self.value = value
          self.row = row
          self.draft = draft
        }

        struct Columns: Loom.ColumnNamespace {
          let id: LoomCore.ColumnExpression<ID>
          let result: LoomCore.ColumnExpression<Int>
          let qualifier: LoomCore.ColumnExpression<String>
          let index: LoomCore.ColumnExpression<Int>
          let stmt: LoomCore.ColumnExpression<String>
          let value: LoomCore.ColumnExpression<Int?>
          let row: LoomCore.ColumnExpression<Int>
          let draft: LoomCore.ColumnExpression<Int>
          init(qualifier: String) {
            self.id = LoomCore.ColumnExpression("id", of: qualifier)
            self.result = LoomCore.ColumnExpression("result", of: qualifier)
            self.qualifier = LoomCore.ColumnExpression("qualifier", of: qualifier)
            self.index = LoomCore.ColumnExpression("index", of: qualifier)
            self.stmt = LoomCore.ColumnExpression("stmt", of: qualifier)
            self.value = LoomCore.ColumnExpression("value", of: qualifier)
            self.row = LoomCore.ColumnExpression("row", of: qualifier)
            self.draft = LoomCore.ColumnExpression("draft", of: qualifier)
          }
        }

        struct Draft: Loom.DraftProtocol {
          typealias OwningRecord = Names
          var id: ID?
          var result: Int
          var qualifier: String
          var index: Int
          var stmt: String
          var value: Int?
          var row: Int
          var draft: Int
          init(id: ID? = nil, result: Int, qualifier: String, index: Int, stmt: String, value: Int?, row: Int, draft: Int) {
            self.id = id
            self.result = result
            self.qualifier = qualifier
            self.index = index
            self.stmt = stmt
            self.value = value
            self.row = row
            self.draft = draft
          }
          init(_ row: Names) {
            self.init(
              id: row.id,
              result: row.result,
              qualifier: row.qualifier,
              index: row.index,
              stmt: row.stmt,
              value: row.value,
              row: row.row,
              draft: row.draft
            )
          }
        }

        struct Patch: Loom.PatchProtocol {
          typealias OwningRecord = Names
          var result: Loom.Field<Int> = .unset
          var qualifier: Loom.Field<String> = .unset
          var index: Loom.Field<Int> = .unset
          var stmt: Loom.Field<String> = .unset
          var value: Loom.Field<Int?> = .unset
          var row: Loom.Field<Int> = .unset
          var draft: Loom.Field<Int> = .unset
          init() {}
          var assignments: [(column: String, binder: LoomCore.Database.ManagedBinder)] {
            var result: [(column: String, binder: LoomCore.Database.ManagedBinder)] = []
            if case .set(let value) = self.result { result.append(("\"result\"", value.managedBinder)) }
            if case .set(let value) = self.qualifier { result.append(("\"qualifier\"", value.managedBinder)) }
            if case .set(let value) = self.index { result.append(("\"index\"", value.managedBinder)) }
            if case .set(let value) = self.stmt { result.append(("\"stmt\"", value.managedBinder)) }
            if case .set(let value) = self.value { result.append(("\"value\"", value.managedBinder)) }
            if case .set(let value) = self.row { result.append(("\"row\"", value.managedBinder)) }
            if case .set(let value) = self.draft { result.append(("\"draft\"", value.managedBinder)) }
            return result
          }
        }
      }

      extension Names: Loom.Record {
        static let tableName: String = "names"
        static let columnNames: [String] = ["id", "result", "qualifier", "index", "stmt", "value", "row", "draft"]
        static let columns: Columns = Columns(qualifier: "names")
        static let selectList: String =
          #""names"."id", "names"."result", "names"."qualifier", "names"."index", "names"."stmt", "names"."value", "names"."row", "names"."draft""#

        @LoomCore.DatabaseActor
        static func read(from stmt: borrowing LoomCore.StatementHandle, startingAt index: inout LoomCore.ManagedIndex) throws -> Names {
          Names(
            id: try ID.column(of: stmt, at: &index),
            result: try Int.column(of: stmt, at: &index),
            qualifier: try String.column(of: stmt, at: &index),
            index: try Int.column(of: stmt, at: &index),
            stmt: try String.column(of: stmt, at: &index),
            value: try Int?.column(of: stmt, at: &index),
            row: try Int.column(of: stmt, at: &index),
            draft: try Int.column(of: stmt, at: &index)
          )
        }
      }

      extension Names: Loom.Identified {
        static let primaryKeyColumns: [String] = ["id"]
        static let primaryKeyPredicate: String = #""names"."id" = ?"#
        static let primaryKeyIsRowID: Bool = true
        static func rowID(of id: ID) -> Int64? { Int64(id.rawValue) }
        static let selectByIDSQL: String =
          #"SELECT "names"."id", "names"."result", "names"."qualifier", "names"."index", "names"."stmt", "names"."value", "names"."row", "names"."draft" FROM "names" WHERE "names"."id" = ?"#
        static let existsByIDSQL: String = #"SELECT 1 FROM "names" WHERE "names"."id" = ?"#
      }

      extension Names: Loom.TableRecord {
        static let schema: Loom.TableSchema = Loom.TableSchema(
          name: "names",
          formerNames: [],
          columns: [
            Loom.ColumnSchema(name: "id", storage: .strict(ID.defaultSQLStorageType), nullable: false),
            Loom.ColumnSchema(name: "result", storage: .strict(Int.defaultSQLStorageType), nullable: false),
            Loom.ColumnSchema(name: "qualifier", storage: .strict(String.defaultSQLStorageType), nullable: false),
            Loom.ColumnSchema(name: "index", storage: .strict(Int.defaultSQLStorageType), nullable: false),
            Loom.ColumnSchema(name: "stmt", storage: .strict(String.defaultSQLStorageType), nullable: false),
            Loom.ColumnSchema(name: "value", storage: .strict(Int.defaultSQLStorageType), nullable: true),
            Loom.ColumnSchema(name: "row", storage: .strict(Int.defaultSQLStorageType), nullable: false),
            Loom.ColumnSchema(name: "draft", storage: .strict(Int.defaultSQLStorageType), nullable: false),
          ],
          primaryKey: ["id"],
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
          #"INSERT INTO "names" ("id", "result", "qualifier", "index", "stmt", "value", "row", "draft") VALUES (?, ?, ?, ?, ?, ?, ?, ?) RETURNING "names"."id", "names"."result", "names"."qualifier", "names"."index", "names"."stmt", "names"."value", "names"."row", "names"."draft""#
        static let insertIfAbsentSQL: String =
          #"INSERT INTO "names" ("id", "result", "qualifier", "index", "stmt", "value", "row", "draft") VALUES (?, ?, ?, ?, ?, ?, ?, ?) ON CONFLICT DO NOTHING RETURNING "names"."id", "names"."result", "names"."qualifier", "names"."index", "names"."stmt", "names"."value", "names"."row", "names"."draft""#
        static func insertBinder(_ draft: Draft) -> LoomCore.Database.ManagedBinder {
          { stmt, index in
            try ID?.bind(to: stmt, value: draft.id, at: &index)
            try Int.bind(to: stmt, value: draft.result, at: &index)
            try String.bind(to: stmt, value: draft.qualifier, at: &index)
            try Int.bind(to: stmt, value: draft.index, at: &index)
            try String.bind(to: stmt, value: draft.stmt, at: &index)
            try Int?.bind(to: stmt, value: draft.value, at: &index)
            try Int.bind(to: stmt, value: draft.row, at: &index)
            try Int.bind(to: stmt, value: draft.draft, at: &index)
          }
        }
        static func insertBinder(_ row: Names) -> LoomCore.Database.ManagedBinder {
          { stmt, index in
            try ID.bind(to: stmt, value: row.id, at: &index)
            try Int.bind(to: stmt, value: row.result, at: &index)
            try String.bind(to: stmt, value: row.qualifier, at: &index)
            try Int.bind(to: stmt, value: row.index, at: &index)
            try String.bind(to: stmt, value: row.stmt, at: &index)
            try Int?.bind(to: stmt, value: row.value, at: &index)
            try Int.bind(to: stmt, value: row.row, at: &index)
            try Int.bind(to: stmt, value: row.draft, at: &index)
          }
        }
      }

      extension Names: Loom.IdentifiedTableRecord {
        static let versionColumn: String? = nil
        static let deleteByIDSQL: String = #"DELETE FROM "names" WHERE "names"."id" = ? RETURNING 1"#
        static let updateSQL: String =
          #"UPDATE "names" SET "result" = ?, "qualifier" = ?, "index" = ?, "stmt" = ?, "value" = ?, "row" = ?, "draft" = ? WHERE "names"."id" = ? RETURNING "names"."id", "names"."result", "names"."qualifier", "names"."index", "names"."stmt", "names"."value", "names"."row", "names"."draft""#
        static func updateBinder(_ row: Names) -> LoomCore.Database.ManagedBinder {
          { stmt, index in
            try Int.bind(to: stmt, value: row.result, at: &index)
            try String.bind(to: stmt, value: row.qualifier, at: &index)
            try Int.bind(to: stmt, value: row.index, at: &index)
            try String.bind(to: stmt, value: row.stmt, at: &index)
            try Int?.bind(to: stmt, value: row.value, at: &index)
            try Int.bind(to: stmt, value: row.row, at: &index)
            try Int.bind(to: stmt, value: row.draft, at: &index)
            try ID.bind(to: stmt, value: row.id, at: &index)
          }
        }
        static let upsertSQL: String =
          #"INSERT INTO "names" ("id", "result", "qualifier", "index", "stmt", "value", "row", "draft") VALUES (?, ?, ?, ?, ?, ?, ?, ?) ON CONFLICT ("id") DO UPDATE SET "result" = "excluded"."result", "qualifier" = "excluded"."qualifier", "index" = "excluded"."index", "stmt" = "excluded"."stmt", "value" = "excluded"."value", "row" = "excluded"."row", "draft" = "excluded"."draft" RETURNING "names"."id", "names"."result", "names"."qualifier", "names"."index", "names"."stmt", "names"."value", "names"."row", "names"."draft""#
        static let upsertUpdatesOnConflict = true
      }

      extension Names: Equatable {}
      """##
    )
    let expansion = expand(source, allowingDiagnostics: false)
    assertContains(expansion, #"self.qualifier = LoomCore.ColumnExpression("qualifier", of: qualifier)"#)
    assertContains(
      expansion,
      #"if case .set(let value) = self.result { result.append(("\"result\"", value.managedBinder)) }"#
    )
    assertContains(
      expansion,
      #"if case .set(let value) = self.value { result.append(("\"value\"", value.managedBinder)) }"#
    )
    assertContains(expansion, "try Int.bind(to: stmt, value: draft.index, at: &index)")
    assertContains(expansion, "try String.bind(to: stmt, value: row.stmt, at: &index)")
    assertContains(expansion, "try Int.bind(to: stmt, value: row.row, at: &index)")
    assertContains(expansion, "try Int.bind(to: stmt, value: draft.draft, at: &index)")
  }

  /// A name that needs backticks keeps them in declarations and member accesses and loses them in
  /// argument labels, except `inout`, which Swift cannot read as a label (`01` §6.8 rule 5).
  func testEscapedNames() {
    let expansion = expand(
      ##"""
      @Table
      struct Keywords {
        typealias RawID = Int
        var id: ID
        var `default`: Int
        var `inout`: Int
        var file: File?
        var `in`: File.ID
      }
      """##
    )
    assertContains(expansion, "init(id: ID, `default`: Int, `inout`: Int, file: File? = nil, `in`: File.ID) {")
    assertContains(expansion, "self.`default` = `default`")
    assertContains(expansion, #"self.`default` = LoomCore.ColumnExpression("default", of: qualifier)"#)
    assertContains(expansion, "self.init(id: row.id, default: row.`default`, `inout`: row.`inout`, in: row.`in`)")
    assertContains(expansion, "default: try Int.column(of: stmt, at: &index),")
    assertContains(expansion, "`inout`: try Int.column(of: stmt, at: &index),")
    assertContains(expansion, #"&rows, into: \.file, foreignKey: \.`in`, target: File.self, on: database)"#)
    assertContains(expansion, #"static let columnNames: [String] = ["id", "default", "inout", "in"]"#)
    assertContains(expansion, #"keyPath: \Keywords.`in`, nullable: false),"#)
  }

  /// A model nested in another type (`01` §6.4): the extensions use the qualified name, the member
  /// expansion the bare one, and the qualified spelling of the model's own id is a self-reference.
  func testNestedModel() {
    let source = ##"""
      enum Outer {
        @Table
        struct Inner {
          typealias RawID = Int
          var id: ID
          var tagID: Outer.Tag.ID
          var parentID: Outer.Inner.ID?
          var children: [Outer.Inner]
        }
      }
      """##
    assertExpansion(
      source,
      ##"""
      enum Outer {
        struct Inner {
          typealias RawID = Int
          var id: ID
          var tagID: Outer.Tag.ID
          var parentID: Outer.Inner.ID?
          var children: [Outer.Inner]

          typealias ID = Loom.EntityID<Inner, Int>

          typealias Live = Loom.Live<Inner>

          init(id: ID, tagID: Outer.Tag.ID, parentID: Outer.Inner.ID? = nil, children: [Outer.Inner] = []) {
            self.id = id
            self.tagID = tagID
            self.parentID = parentID
            self.children = children
          }

          struct Columns: Loom.ColumnNamespace {
            let id: LoomCore.ColumnExpression<ID>
            let tagID: LoomCore.ColumnExpression<Outer.Tag.ID>
            let parentID: LoomCore.ColumnExpression<Outer.Inner.ID?>
            init(qualifier: String) {
              self.id = LoomCore.ColumnExpression("id", of: qualifier)
              self.tagID = LoomCore.ColumnExpression("tag_id", of: qualifier)
              self.parentID = LoomCore.ColumnExpression("parent_id", of: qualifier)
            }
          }

          struct Draft: Loom.DraftProtocol {
            typealias OwningRecord = Inner
            var id: ID?
            var tagID: Outer.Tag.ID
            var parentID: Outer.Inner.ID?
            init(id: ID? = nil, tagID: Outer.Tag.ID, parentID: Outer.Inner.ID?) {
              self.id = id
              self.tagID = tagID
              self.parentID = parentID
            }
            init(_ row: Inner) {
              self.init(id: row.id, tagID: row.tagID, parentID: row.parentID)
            }
          }

          struct Patch: Loom.PatchProtocol {
            typealias OwningRecord = Inner
            var tagID: Loom.Field<Outer.Tag.ID> = .unset
            var parentID: Loom.Field<Outer.Inner.ID?> = .unset
            init() {}
            var assignments: [(column: String, binder: LoomCore.Database.ManagedBinder)] {
              var result: [(column: String, binder: LoomCore.Database.ManagedBinder)] = []
              if case .set(let value) = self.tagID { result.append(("\"tag_id\"", value.managedBinder)) }
              if case .set(let value) = self.parentID { result.append(("\"parent_id\"", value.managedBinder)) }
              return result
            }
          }
        }
      }

      extension Outer.Inner: Loom.Record {
        static let tableName: String = "inner"
        static let columnNames: [String] = ["id", "tag_id", "parent_id"]
        static let columns: Columns = Columns(qualifier: "inner")
        static let selectList: String = #""inner"."id", "inner"."tag_id", "inner"."parent_id""#
        @LoomCore.DatabaseActor
        static func read(from stmt: borrowing LoomCore.StatementHandle, startingAt index: inout LoomCore.ManagedIndex) throws -> Outer.Inner {
          Outer.Inner(
            id: try ID.column(of: stmt, at: &index),
            tagID: try Outer.Tag.ID.column(of: stmt, at: &index),
            parentID: try Outer.Inner.ID?.column(of: stmt, at: &index),
            children: []
          )
        }

        static let hasRelationships: Bool = true
        @LoomCore.DatabaseActor
        static func loadRelationships(into rows: inout [Outer.Inner], on database: LoomCore.Database) async throws {
          try await Loom.RelationshipLoader.loadToMany(
            &rows, into: \.children, child: Outer.Inner.self, inverse: nil, property: "children", on: database)
        }
      }

      extension Outer.Inner: Loom.Identified {
        static let primaryKeyColumns: [String] = ["id"]
        static let primaryKeyPredicate: String = #""inner"."id" = ?"#
        static let primaryKeyIsRowID: Bool = true
        static func rowID(of id: ID) -> Int64? { Int64(id.rawValue) }
        static let selectByIDSQL: String =
          #"SELECT "inner"."id", "inner"."tag_id", "inner"."parent_id" FROM "inner" WHERE "inner"."id" = ?"#
        static let existsByIDSQL: String = #"SELECT 1 FROM "inner" WHERE "inner"."id" = ?"#
      }

      extension Outer.Inner: Loom.TableRecord {
        static let schema: Loom.TableSchema = Loom.TableSchema(
          name: "inner",
          formerNames: [],
          columns: [
            Loom.ColumnSchema(name: "id", storage: .strict(ID.defaultSQLStorageType), nullable: false),
            Loom.ColumnSchema(name: "tag_id", storage: .strict(Outer.Tag.ID.defaultSQLStorageType), nullable: false),
            Loom.ColumnSchema(name: "parent_id", storage: .strict(Outer.Inner.ID.defaultSQLStorageType), nullable: true),
          ],
          primaryKey: ["id"],
          autoincrement: false,
          foreignKeys: [
            Loom.ForeignKeySchema(columns: ["tag_id"], target: Outer.Tag.self, onDelete: .restrict, onUpdate: .cascade),
            Loom.ForeignKeySchema(columns: ["parent_id"], target: Outer.Inner.self, onDelete: .restrict, onUpdate: .cascade),
          ],
          indexes: [],
          uniques: [],
          checks: [],
          strict: true,
          withoutRowID: false
        )
        static let foreignKeys: [Loom.ForeignKeyDescriptor] = [
          Loom.ForeignKeyDescriptor(column: "tag_id", target: Outer.Tag.self, keyPath: \Outer.Inner.tagID, nullable: false),
          Loom.ForeignKeyDescriptor(column: "parent_id", target: Outer.Inner.self, keyPath: \Outer.Inner.parentID, nullable: true),
        ]

        static let insertSQL: String =
          #"INSERT INTO "inner" ("id", "tag_id", "parent_id") VALUES (?, ?, ?) RETURNING "inner"."id", "inner"."tag_id", "inner"."parent_id""#
        static let insertIfAbsentSQL: String =
          #"INSERT INTO "inner" ("id", "tag_id", "parent_id") VALUES (?, ?, ?) ON CONFLICT DO NOTHING RETURNING "inner"."id", "inner"."tag_id", "inner"."parent_id""#
        static func insertBinder(_ draft: Draft) -> LoomCore.Database.ManagedBinder {
          { stmt, index in
            try ID?.bind(to: stmt, value: draft.id, at: &index)
            try Outer.Tag.ID.bind(to: stmt, value: draft.tagID, at: &index)
            try Outer.Inner.ID?.bind(to: stmt, value: draft.parentID, at: &index)
          }
        }
        static func insertBinder(_ row: Outer.Inner) -> LoomCore.Database.ManagedBinder {
          { stmt, index in
            try ID.bind(to: stmt, value: row.id, at: &index)
            try Outer.Tag.ID.bind(to: stmt, value: row.tagID, at: &index)
            try Outer.Inner.ID?.bind(to: stmt, value: row.parentID, at: &index)
          }
        }
      }

      extension Outer.Inner: Loom.IdentifiedTableRecord {
        static let versionColumn: String? = nil
        static let deleteByIDSQL: String = #"DELETE FROM "inner" WHERE "inner"."id" = ? RETURNING 1"#
        static let updateSQL: String =
          #"UPDATE "inner" SET "tag_id" = ?, "parent_id" = ? WHERE "inner"."id" = ? RETURNING "inner"."id", "inner"."tag_id", "inner"."parent_id""#
        static func updateBinder(_ row: Outer.Inner) -> LoomCore.Database.ManagedBinder {
          { stmt, index in
            try Outer.Tag.ID.bind(to: stmt, value: row.tagID, at: &index)
            try Outer.Inner.ID?.bind(to: stmt, value: row.parentID, at: &index)
            try ID.bind(to: stmt, value: row.id, at: &index)
          }
        }
        static let upsertSQL: String =
          #"INSERT INTO "inner" ("id", "tag_id", "parent_id") VALUES (?, ?, ?) ON CONFLICT ("id") DO UPDATE SET "tag_id" = "excluded"."tag_id", "parent_id" = "excluded"."parent_id" RETURNING "inner"."id", "inner"."tag_id", "inner"."parent_id""#
        static let upsertUpdatesOnConflict = true
      }

      extension Outer.Inner: Equatable {}
      """##
    )
    let expansion = expand(source, allowingDiagnostics: false)
    assertContains(expansion, "typealias ID = Loom.EntityID<Inner, Int>")
    assertContains(expansion, "typealias OwningRecord = Inner")
    assertContains(expansion, "typealias Live = Loom.Live<Inner>")
    assertContains(expansion, "extension Outer.Inner: Loom.Record {")
    assertContains(expansion, "extension Outer.Inner: Loom.Identified {")
    assertContains(expansion, "extension Outer.Inner: Loom.TableRecord {")
    assertContains(expansion, "extension Outer.Inner: Loom.IdentifiedTableRecord {")
    assertContains(expansion, "extension Outer.Inner: Equatable {}")
    assertContains(expansion, "throws -> Outer.Inner {")
    assertContains(
      expansion,
      "static func loadRelationships(into rows: inout [Outer.Inner], on database: LoomCore.Database) async throws {"
    )
    assertContains(
      expansion,
      #"Loom.ForeignKeyDescriptor(column: "tag_id", target: Outer.Tag.self, keyPath: \Outer.Inner.tagID, nullable: false),"#
    )
    assertContains(
      expansion,
      #"Loom.ForeignKeyDescriptor(column: "parent_id", target: Outer.Inner.self, keyPath: \Outer.Inner.parentID, nullable: true),"#
    )
    assertContains(expansion, "static func insertBinder(_ row: Outer.Inner) -> LoomCore.Database.ManagedBinder {")
    assertContains(expansion, "init(_ row: Inner) {")
  }

  /// `modelNamedOwner` (`01` §6.8 rule 7): `Owner` is an ordinary model name.
  func testModelNamedOwnerOwner() {
    let expansion = expand(
      ##"""
      @Table
      struct Owner {
        typealias RawID = Int
        var id: ID
        var name: String
      }
      """##
    )
    assertContains(
      expansion,
      ##"""
      struct Draft: Loom.DraftProtocol {
          typealias OwningRecord = Owner
      """##
    )
    assertContains(
      expansion,
      ##"""
      struct Patch: Loom.PatchProtocol {
          typealias OwningRecord = Owner
      """##
    )
  }

  /// `modelNamedOwner`: a column typed `Owner.ID` next to `owner: Owner?`.
  func testModelNamedOwnerPet() {
    let expansion = expand(
      ##"""
      @Table
      struct Pet {
        typealias RawID = Int
        var id: ID
        var ownerID: Owner.ID
        var owner: Owner?
      }
      """##
    )
    assertContains(
      expansion,
      ##"""
          var id: ID?
          var ownerID: Owner.ID
      """##
    )
    assertContains(expansion, "var ownerID: Loom.Field<Owner.ID> = .unset")
    assertContains(expansion, #"&rows, into: \.owner, foreignKey: \.ownerID, target: Owner.self, on: database)"#)
  }

  /// `schema.indexes` is in source order of the body, and `@Column(unique: true)` adds no entry (`01` §3.6).
  func testIndexOrder() {
    let expansion = expand(
      ##"""
      @Table
      struct Entry {
        typealias RawID = Int
        var id: ID
        var a: Int
        var b: Int
        #Unique<Entry>(\.a, \.b)
        @Column(index: true) var c: Int
        #Index<Entry>(\.b)
        @Column(unique: true) var d: Int
      }
      """##
    )
    assertContains(
      expansion,
      ##"""
          indexes: [
            Loom.IndexSchema(columns: ["a", "b"], unique: true),
            Loom.IndexSchema(columns: ["c"]),
            Loom.IndexSchema(columns: ["b"]),
          ],
      """##
    )
    assertContains(
      expansion,
      #"Loom.ColumnSchema(name: "d", storage: .strict(Int.defaultSQLStorageType), nullable: false, unique: true),"#
    )
  }

  /// With the `#Index` line moved above the `#Unique` line its entry is the first of the three.
  func testIndexOrderMoved() {
    let expansion = expand(
      ##"""
      @Table
      struct Entry {
        typealias RawID = Int
        var id: ID
        var a: Int
        var b: Int
        #Index<Entry>(\.b)
        #Unique<Entry>(\.a, \.b)
        @Column(index: true) var c: Int
        @Column(unique: true) var d: Int
      }
      """##
    )
    assertContains(
      expansion,
      ##"""
          indexes: [
            Loom.IndexSchema(columns: ["b"]),
            Loom.IndexSchema(columns: ["a", "b"], unique: true),
            Loom.IndexSchema(columns: ["c"]),
          ],
      """##
    )
  }

  /// A property with only observers is stored; a getter, a `static` and a `lazy` property are not
  /// columns; `var x: Double, y: Double` is two columns (`01` §6.1).
  func testObserversAreStored() {
    let expansion = expand(
      ##"""
      @Table
      struct Shape {
        var name: String { didSet { } }
        var count: Int = 0 { willSet { } }
        var size: Int
        var total: Int { get { size * count } }
        var doubled: Int { size * 2 }
        var x: Double, y: Double
        static var shared: Int = 0
        lazy var cached: Int = 0
      }
      """##
    )
    assertContains(expansion, #"static let columnNames: [String] = ["name", "count", "size", "x", "y"]"#)
    assertContains(expansion, "init(name: String, count: Int = 0, size: Int, x: Double, y: Double) {")
  }

  /// `@Column(default:)` (`01` §6.9): the `defaultSQL:` arguments and the `Draft` defaults. An initial
  /// value next to `default:` is the memberwise default only (`01` §12 Q7).
  func testDefaultExpansion() {
    let source = ##"""
      @Table
      struct Product {
        typealias RawID = Int
        var id: ID
        @Column(default: .value(0)) var count: Int
        @Column(default: .value(1)) var ratio: Double
        @Column(default: .value(-5)) var offset: Int?
        @Column(as: TextDate.self, default: .value(Defaults.epoch)) var born: Date?
        @Column(default: .sql("CURRENT_TIMESTAMP")) var createdAt: Date
        @Column(default: .value("it's")) var label: String
        @Column(default: .value(Status.draft)) var status: Status = .active
      }
      """##
    assertExpansion(
      source,
      ##"""
      struct Product {
        typealias RawID = Int
        var id: ID
        var count: Int
        var ratio: Double
        var offset: Int?
        var born: Date?
        var createdAt: Date
        var label: String
        var status: Status = .active

        typealias ID = Loom.EntityID<Product, Int>

        typealias Live = Loom.Live<Product>

        init(
          id: ID,
          count: Int,
          ratio: Double,
          offset: Int? = nil,
          born: Date? = nil,
          createdAt: Date,
          label: String,
          status: Status = .active
        ) {
          self.id = id
          self.count = count
          self.ratio = ratio
          self.offset = offset
          self.born = born
          self.createdAt = createdAt
          self.label = label
          self.status = status
        }

        struct Columns: Loom.ColumnNamespace {
          let id: LoomCore.ColumnExpression<ID>
          let count: LoomCore.ColumnExpression<Int>
          let ratio: LoomCore.ColumnExpression<Double>
          let offset: LoomCore.ColumnExpression<Int?>
          let born: LoomCore.ColumnExpression<TextDate?>
          let createdAt: LoomCore.ColumnExpression<Date>
          let label: LoomCore.ColumnExpression<String>
          let status: LoomCore.ColumnExpression<Status>
          init(qualifier: String) {
            self.id = LoomCore.ColumnExpression("id", of: qualifier)
            self.count = LoomCore.ColumnExpression("count", of: qualifier)
            self.ratio = LoomCore.ColumnExpression("ratio", of: qualifier)
            self.offset = LoomCore.ColumnExpression("offset", of: qualifier)
            self.born = LoomCore.ColumnExpression("born", of: qualifier)
            self.createdAt = LoomCore.ColumnExpression("created_at", of: qualifier)
            self.label = LoomCore.ColumnExpression("label", of: qualifier)
            self.status = LoomCore.ColumnExpression("status", of: qualifier)
          }
        }

        struct Draft: Loom.DraftProtocol {
          typealias OwningRecord = Product
          var id: ID?
          var count: Int
          var ratio: Double
          var offset: Int?
          var born: Date?
          var createdAt: Date?
          var label: String
          var status: Status
          init(
            id: ID? = nil,
            count: Int = 0,
            ratio: Double = 1,
            offset: Int? = -5,
            born: Date? = Defaults.epoch,
            createdAt: Date? = nil,
            label: String = "it's",
            status: Status = Status.draft
          ) {
            self.id = id
            self.count = count
            self.ratio = ratio
            self.offset = offset
            self.born = born
            self.createdAt = createdAt
            self.label = label
            self.status = status
          }
          init(_ row: Product) {
            self.init(
              id: row.id,
              count: row.count,
              ratio: row.ratio,
              offset: row.offset,
              born: row.born,
              createdAt: row.createdAt,
              label: row.label,
              status: row.status
            )
          }
        }

        struct Patch: Loom.PatchProtocol {
          typealias OwningRecord = Product
          var count: Loom.Field<Int> = .unset
          var ratio: Loom.Field<Double> = .unset
          var offset: Loom.Field<Int?> = .unset
          var born: Loom.Field<Date?> = .unset
          var createdAt: Loom.Field<Date> = .unset
          var label: Loom.Field<String> = .unset
          var status: Loom.Field<Status> = .unset
          init() {}
          var assignments: [(column: String, binder: LoomCore.Database.ManagedBinder)] {
            var result: [(column: String, binder: LoomCore.Database.ManagedBinder)] = []
            if case .set(let value) = self.count { result.append(("\"count\"", value.managedBinder)) }
            if case .set(let value) = self.ratio { result.append(("\"ratio\"", value.managedBinder)) }
            if case .set(let value) = self.offset { result.append(("\"offset\"", value.managedBinder)) }
            if case .set(let value) = self.born { result.append(("\"born\"", value.map(TextDate.init).managedBinder)) }
            if case .set(let value) = self.createdAt { result.append(("\"created_at\"", value.managedBinder)) }
            if case .set(let value) = self.label { result.append(("\"label\"", value.managedBinder)) }
            if case .set(let value) = self.status { result.append(("\"status\"", value.managedBinder)) }
            return result
          }
        }
      }

      extension Product: Loom.Record {
        static let tableName: String = "product"
        static let columnNames: [String] = ["id", "count", "ratio", "offset", "born", "created_at", "label", "status"]
        static let columns: Columns = Columns(qualifier: "product")
        static let selectList: String =
          #""product"."id", "product"."count", "product"."ratio", "product"."offset", "product"."born", "product"."created_at", "product"."label", "product"."status""#

        @LoomCore.DatabaseActor
        static func read(from stmt: borrowing LoomCore.StatementHandle, startingAt index: inout LoomCore.ManagedIndex) throws -> Product {
          Product(
            id: try ID.column(of: stmt, at: &index),
            count: try Int.column(of: stmt, at: &index),
            ratio: try Double.column(of: stmt, at: &index),
            offset: try Int?.column(of: stmt, at: &index),
            born: try TextDate?.column(of: stmt, at: &index)?.value,
            createdAt: try Date.column(of: stmt, at: &index),
            label: try String.column(of: stmt, at: &index),
            status: try Status.column(of: stmt, at: &index)
          )
        }
      }

      extension Product: Loom.Identified {
        static let primaryKeyColumns: [String] = ["id"]
        static let primaryKeyPredicate: String = #""product"."id" = ?"#
        static let primaryKeyIsRowID: Bool = true
        static func rowID(of id: ID) -> Int64? { Int64(id.rawValue) }
        static let selectByIDSQL: String =
          #"SELECT "product"."id", "product"."count", "product"."ratio", "product"."offset", "product"."born", "product"."created_at", "product"."label", "product"."status" FROM "product" WHERE "product"."id" = ?"#
        static let existsByIDSQL: String = #"SELECT 1 FROM "product" WHERE "product"."id" = ?"#
      }

      extension Product: Loom.TableRecord {
        static let schema: Loom.TableSchema = Loom.TableSchema(
          name: "product",
          formerNames: [],
          columns: [
            Loom.ColumnSchema(name: "id", storage: .strict(ID.defaultSQLStorageType), nullable: false),
            Loom.ColumnSchema(name: "count", storage: .strict(Int.defaultSQLStorageType), nullable: false, defaultSQL: try! (0 as Int).asSQLLiteral()),
            Loom.ColumnSchema(name: "ratio", storage: .strict(Double.defaultSQLStorageType), nullable: false, defaultSQL: try! (1 as Double).asSQLLiteral()),
            Loom.ColumnSchema(name: "offset", storage: .strict(Int.defaultSQLStorageType), nullable: true, defaultSQL: try! (-5 as Int).asSQLLiteral()),
            Loom.ColumnSchema(name: "born", storage: .strict(TextDate.defaultSQLStorageType), nullable: true, defaultSQL: try! TextDate(Defaults.epoch as Date).asSQLLiteral()),
            Loom.ColumnSchema(name: "created_at", storage: .strict(Date.defaultSQLStorageType), nullable: false, defaultSQL: "(CURRENT_TIMESTAMP)"),
            Loom.ColumnSchema(name: "label", storage: .strict(String.defaultSQLStorageType), nullable: false, defaultSQL: try! ("it's" as String).asSQLLiteral()),
            Loom.ColumnSchema(name: "status", storage: .strict(Status.defaultSQLStorageType), nullable: false, defaultSQL: try! (Status.draft as Status).asSQLLiteral()),
          ],
          primaryKey: ["id"],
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
          #"INSERT INTO "product" ("id", "count", "ratio", "offset", "born", "created_at", "label", "status") VALUES (?, ?, ?, ?, ?, COALESCE(?, CURRENT_TIMESTAMP), ?, ?) RETURNING "product"."id", "product"."count", "product"."ratio", "product"."offset", "product"."born", "product"."created_at", "product"."label", "product"."status""#
        static let insertIfAbsentSQL: String =
          #"INSERT INTO "product" ("id", "count", "ratio", "offset", "born", "created_at", "label", "status") VALUES (?, ?, ?, ?, ?, COALESCE(?, CURRENT_TIMESTAMP), ?, ?) ON CONFLICT DO NOTHING RETURNING "product"."id", "product"."count", "product"."ratio", "product"."offset", "product"."born", "product"."created_at", "product"."label", "product"."status""#
        static func insertBinder(_ draft: Draft) -> LoomCore.Database.ManagedBinder {
          { stmt, index in
            try ID?.bind(to: stmt, value: draft.id, at: &index)
            try Int.bind(to: stmt, value: draft.count, at: &index)
            try Double.bind(to: stmt, value: draft.ratio, at: &index)
            try Int?.bind(to: stmt, value: draft.offset, at: &index)
            try TextDate?.bind(to: stmt, value: draft.born.map(TextDate.init), at: &index)
            try Date?.bind(to: stmt, value: draft.createdAt, at: &index)
            try String.bind(to: stmt, value: draft.label, at: &index)
            try Status.bind(to: stmt, value: draft.status, at: &index)
          }
        }
        static func insertBinder(_ row: Product) -> LoomCore.Database.ManagedBinder {
          { stmt, index in
            try ID.bind(to: stmt, value: row.id, at: &index)
            try Int.bind(to: stmt, value: row.count, at: &index)
            try Double.bind(to: stmt, value: row.ratio, at: &index)
            try Int?.bind(to: stmt, value: row.offset, at: &index)
            try TextDate?.bind(to: stmt, value: row.born.map(TextDate.init), at: &index)
            try Date.bind(to: stmt, value: row.createdAt, at: &index)
            try String.bind(to: stmt, value: row.label, at: &index)
            try Status.bind(to: stmt, value: row.status, at: &index)
          }
        }
      }

      extension Product: Loom.IdentifiedTableRecord {
        static let versionColumn: String? = nil
        static let deleteByIDSQL: String = #"DELETE FROM "product" WHERE "product"."id" = ? RETURNING 1"#
        static let updateSQL: String =
          #"UPDATE "product" SET "count" = ?, "ratio" = ?, "offset" = ?, "born" = ?, "created_at" = ?, "label" = ?, "status" = ? WHERE "product"."id" = ? RETURNING "product"."id", "product"."count", "product"."ratio", "product"."offset", "product"."born", "product"."created_at", "product"."label", "product"."status""#
        static func updateBinder(_ row: Product) -> LoomCore.Database.ManagedBinder {
          { stmt, index in
            try Int.bind(to: stmt, value: row.count, at: &index)
            try Double.bind(to: stmt, value: row.ratio, at: &index)
            try Int?.bind(to: stmt, value: row.offset, at: &index)
            try TextDate?.bind(to: stmt, value: row.born.map(TextDate.init), at: &index)
            try Date.bind(to: stmt, value: row.createdAt, at: &index)
            try String.bind(to: stmt, value: row.label, at: &index)
            try Status.bind(to: stmt, value: row.status, at: &index)
            try ID.bind(to: stmt, value: row.id, at: &index)
          }
        }
        static let upsertSQL: String =
          #"INSERT INTO "product" ("id", "count", "ratio", "offset", "born", "created_at", "label", "status") VALUES (?1, ?2, ?3, ?4, ?5, COALESCE(?6, CURRENT_TIMESTAMP), ?7, ?8) ON CONFLICT ("id") DO UPDATE SET "count" = "excluded"."count", "ratio" = "excluded"."ratio", "offset" = "excluded"."offset", "born" = "excluded"."born", "created_at" = ?6, "label" = "excluded"."label", "status" = "excluded"."status" RETURNING "product"."id", "product"."count", "product"."ratio", "product"."offset", "product"."born", "product"."created_at", "product"."label", "product"."status""#
        static let upsertUpdatesOnConflict = true
      }

      extension Product: Equatable {}
      """##
    )
    let expansion = expand(source, allowingDiagnostics: false)
    assertContains(
      expansion,
      #"Loom.ColumnSchema(name: "count", storage: .strict(Int.defaultSQLStorageType), nullable: false, defaultSQL: try! (0 as Int).asSQLLiteral()),"#
    )
    assertContains(expansion, "defaultSQL: try! (1 as Double).asSQLLiteral()),")
    assertContains(expansion, "nullable: true, defaultSQL: try! (-5 as Int).asSQLLiteral()),")
    assertContains(expansion, "defaultSQL: try! TextDate(Defaults.epoch as Date).asSQLLiteral()),")
    assertContains(expansion, #"defaultSQL: "(CURRENT_TIMESTAMP)"),"#)
    assertContains(
      expansion,
      ##"""
            id: ID? = nil,
            count: Int = 0,
            ratio: Double = 1,
            offset: Int? = -5,
            born: Date? = Defaults.epoch,
            createdAt: Date? = nil,
            label: String = "it's",
            status: Status = Status.draft
          ) {
      """##
    )
    assertContains(
      expansion,
      ##"""
      status: Status = .active
        ) {
      """##
    )
    assertContains(expansion, "try Date?.bind(to: stmt, value: draft.createdAt, at: &index)")
    assertContains(expansion, "try Date.bind(to: stmt, value: row.createdAt, at: &index)")
    assertContains(expansion, "VALUES (?, ?, ?, ?, ?, COALESCE(?, CURRENT_TIMESTAMP), ?, ?) RETURNING")
    assertContains(
      expansion,
      #"VALUES (?1, ?2, ?3, ?4, ?5, COALESCE(?6, CURRENT_TIMESTAMP), ?7, ?8) ON CONFLICT ("id") DO UPDATE SET "count" = "excluded"."count", "ratio" = "excluded"."ratio", "offset" = "excluded"."offset", "born" = "excluded"."born", "created_at" = ?6, "label" = "excluded"."label", "status" = "excluded"."status" RETURNING"#
    )
  }

  /// A self-reference column spelled `ID?` (`02` §6.9 rule 1): one descriptor and one schema
  /// foreign key, for `parent_id`, and none for the key `id: Node.ID`; the spelling is kept as written in the
  /// memberwise `init` and the extensions.
  func testNodeParentSpelledBare() {
    let expansion = expand(
      ##"""
      @Table
      struct Node {
        var id: Node.ID
        typealias RawID = Int
        var parentID: ID?
        var children: [Node]
      }
      """##
    )
    assertContains(
      expansion,
      ##"""
          foreignKeys: [
            Loom.ForeignKeySchema(columns: ["parent_id"], target: Node.self, onDelete: .restrict, onUpdate: .cascade),
          ],
      """##
    )
    assertContains(
      expansion,
      ##"""
        static let foreignKeys: [Loom.ForeignKeyDescriptor] = [
          Loom.ForeignKeyDescriptor(column: "parent_id", target: Node.self, keyPath: \Node.parentID, nullable: true),
        ]
      """##
    )
    assertContains(expansion, "  init(id: Node.ID, parentID: ID? = nil, children: [Node] = []) {")
    assertContains(expansion, "parentID: try ID?.column(of: stmt, at: &index),")
    assertContains(
      expansion,
      #"&rows, into: \.children, child: Node.self, inverse: nil, property: "children", on: database)"#
    )
    assertContains(expansion, "try Node.ID?.bind(to: stmt, value: draft.id, at: &index)")
  }

  /// A self-reference column spelled `Self.ID?` (`02` §6.9 rule 1): one descriptor and one schema
  /// foreign key, for `parent_id`, and none for the key `id: Node.ID`; the spelling is kept as written in the
  /// memberwise `init` and the extensions.
  func testNodeParentSpelledSelf() {
    let source = ##"""
      @Table
      struct Node {
        var id: Node.ID
        typealias RawID = Int
        var parentID: Self.ID?
        var children: [Node]
      }
      """##
    assertExpansion(
      source,
      ##"""
      struct Node {
        var id: Node.ID
        typealias RawID = Int
        var parentID: Self.ID?
        var children: [Node]

        typealias ID = Loom.EntityID<Node, Int>

        typealias Live = Loom.Live<Node>

        init(id: Node.ID, parentID: Self.ID? = nil, children: [Node] = []) {
          self.id = id
          self.parentID = parentID
          self.children = children
        }

        struct Columns: Loom.ColumnNamespace {
          let id: LoomCore.ColumnExpression<Node.ID>
          let parentID: LoomCore.ColumnExpression<Node.ID?>
          init(qualifier: String) {
            self.id = LoomCore.ColumnExpression("id", of: qualifier)
            self.parentID = LoomCore.ColumnExpression("parent_id", of: qualifier)
          }
        }

        struct Draft: Loom.DraftProtocol {
          typealias OwningRecord = Node
          var id: Node.ID?
          var parentID: Node.ID?
          init(id: Node.ID? = nil, parentID: Node.ID?) {
            self.id = id
            self.parentID = parentID
          }
          init(_ row: Node) {
            self.init(id: row.id, parentID: row.parentID)
          }
        }

        struct Patch: Loom.PatchProtocol {
          typealias OwningRecord = Node
          var parentID: Loom.Field<Node.ID?> = .unset
          init() {}
          var assignments: [(column: String, binder: LoomCore.Database.ManagedBinder)] {
            var result: [(column: String, binder: LoomCore.Database.ManagedBinder)] = []
            if case .set(let value) = self.parentID { result.append(("\"parent_id\"", value.managedBinder)) }
            return result
          }
        }
      }

      extension Node: Loom.Record {
        static let tableName: String = "node"
        static let columnNames: [String] = ["id", "parent_id"]
        static let columns: Columns = Columns(qualifier: "node")
        static let selectList: String = #""node"."id", "node"."parent_id""#
        @LoomCore.DatabaseActor
        static func read(from stmt: borrowing LoomCore.StatementHandle, startingAt index: inout LoomCore.ManagedIndex) throws -> Node {
          Node(
            id: try Node.ID.column(of: stmt, at: &index),
            parentID: try Self.ID?.column(of: stmt, at: &index),
            children: []
          )
        }

        static let hasRelationships: Bool = true
        @LoomCore.DatabaseActor
        static func loadRelationships(into rows: inout [Node], on database: LoomCore.Database) async throws {
          try await Loom.RelationshipLoader.loadToMany(
            &rows, into: \.children, child: Node.self, inverse: nil, property: "children", on: database)
        }
      }

      extension Node: Loom.Identified {
        static let primaryKeyColumns: [String] = ["id"]
        static let primaryKeyPredicate: String = #""node"."id" = ?"#
        static let primaryKeyIsRowID: Bool = true
        static func rowID(of id: ID) -> Int64? { Int64(id.rawValue) }
        static let selectByIDSQL: String =
          #"SELECT "node"."id", "node"."parent_id" FROM "node" WHERE "node"."id" = ?"#
        static let existsByIDSQL: String = #"SELECT 1 FROM "node" WHERE "node"."id" = ?"#
      }

      extension Node: Loom.TableRecord {
        static let schema: Loom.TableSchema = Loom.TableSchema(
          name: "node",
          formerNames: [],
          columns: [
            Loom.ColumnSchema(name: "id", storage: .strict(Node.ID.defaultSQLStorageType), nullable: false),
            Loom.ColumnSchema(name: "parent_id", storage: .strict(Self.ID.defaultSQLStorageType), nullable: true),
          ],
          primaryKey: ["id"],
          autoincrement: false,
          foreignKeys: [
            Loom.ForeignKeySchema(columns: ["parent_id"], target: Node.self, onDelete: .restrict, onUpdate: .cascade),
          ],
          indexes: [],
          uniques: [],
          checks: [],
          strict: true,
          withoutRowID: false
        )
        static let foreignKeys: [Loom.ForeignKeyDescriptor] = [
          Loom.ForeignKeyDescriptor(column: "parent_id", target: Node.self, keyPath: \Node.parentID, nullable: true),
        ]

        static let insertSQL: String =
          #"INSERT INTO "node" ("id", "parent_id") VALUES (?, ?) RETURNING "node"."id", "node"."parent_id""#
        static let insertIfAbsentSQL: String =
          #"INSERT INTO "node" ("id", "parent_id") VALUES (?, ?) ON CONFLICT DO NOTHING RETURNING "node"."id", "node"."parent_id""#
        static func insertBinder(_ draft: Draft) -> LoomCore.Database.ManagedBinder {
          { stmt, index in
            try Node.ID?.bind(to: stmt, value: draft.id, at: &index)
            try Self.ID?.bind(to: stmt, value: draft.parentID, at: &index)
          }
        }
        static func insertBinder(_ row: Node) -> LoomCore.Database.ManagedBinder {
          { stmt, index in
            try Node.ID.bind(to: stmt, value: row.id, at: &index)
            try Self.ID?.bind(to: stmt, value: row.parentID, at: &index)
          }
        }
      }

      extension Node: Loom.IdentifiedTableRecord {
        static let versionColumn: String? = nil
        static let deleteByIDSQL: String = #"DELETE FROM "node" WHERE "node"."id" = ? RETURNING 1"#
        static let updateSQL: String =
          #"UPDATE "node" SET "parent_id" = ? WHERE "node"."id" = ? RETURNING "node"."id", "node"."parent_id""#
        static func updateBinder(_ row: Node) -> LoomCore.Database.ManagedBinder {
          { stmt, index in
            try Self.ID?.bind(to: stmt, value: row.parentID, at: &index)
            try Node.ID.bind(to: stmt, value: row.id, at: &index)
          }
        }
        static let upsertSQL: String =
          #"INSERT INTO "node" ("id", "parent_id") VALUES (?, ?) ON CONFLICT ("id") DO UPDATE SET "parent_id" = "excluded"."parent_id" RETURNING "node"."id", "node"."parent_id""#
        static let upsertUpdatesOnConflict = true
      }

      extension Node: Equatable {}
      """##
    )
    let expansion = expand(source, allowingDiagnostics: false)
    assertContains(
      expansion,
      ##"""
          foreignKeys: [
            Loom.ForeignKeySchema(columns: ["parent_id"], target: Node.self, onDelete: .restrict, onUpdate: .cascade),
          ],
      """##
    )
    assertContains(
      expansion,
      ##"""
        static let foreignKeys: [Loom.ForeignKeyDescriptor] = [
          Loom.ForeignKeyDescriptor(column: "parent_id", target: Node.self, keyPath: \Node.parentID, nullable: true),
        ]
      """##
    )
    assertContains(expansion, "  init(id: Node.ID, parentID: Self.ID? = nil, children: [Node] = []) {")
    assertContains(expansion, "parentID: try Self.ID?.column(of: stmt, at: &index),")
    assertContains(
      expansion,
      #"&rows, into: \.children, child: Node.self, inverse: nil, property: "children", on: database)"#
    )
    assertContains(expansion, "try Node.ID?.bind(to: stmt, value: draft.id, at: &index)")
  }

  /// A self-reference column spelled `Node.ID?` (`02` §6.9 rule 1): one descriptor and one schema
  /// foreign key, for `parent_id`, and none for the key `id: Node.ID`; the spelling is kept as written in the
  /// memberwise `init` and the extensions.
  func testNodeParentSpelledQualified() {
    let expansion = expand(
      ##"""
      @Table
      struct Node {
        var id: Node.ID
        typealias RawID = Int
        var parentID: Node.ID?
        var children: [Node]
      }
      """##
    )
    assertContains(
      expansion,
      ##"""
          foreignKeys: [
            Loom.ForeignKeySchema(columns: ["parent_id"], target: Node.self, onDelete: .restrict, onUpdate: .cascade),
          ],
      """##
    )
    assertContains(
      expansion,
      ##"""
        static let foreignKeys: [Loom.ForeignKeyDescriptor] = [
          Loom.ForeignKeyDescriptor(column: "parent_id", target: Node.self, keyPath: \Node.parentID, nullable: true),
        ]
      """##
    )
    assertContains(expansion, "  init(id: Node.ID, parentID: Node.ID? = nil, children: [Node] = []) {")
    assertContains(expansion, "parentID: try Node.ID?.column(of: stmt, at: &index),")
    assertContains(
      expansion,
      #"&rows, into: \.children, child: Node.self, inverse: nil, property: "children", on: database)"#
    )
    assertContains(expansion, "try Node.ID?.bind(to: stmt, value: draft.id, at: &index)")
  }

  /// `01` §5 rule 1: an embedded double quote is doubled in SQL text, and escaped where the name is a Swift
  /// string literal.
  func testNamesThatNeedEscaping() {
    let expansion = expand(
      ##"""
      @Table(#"we"ird"#)
      struct Odd {
        var id: Int
        @Column("a\"b") var quoted: String
        @Column("back\\slash") var back: String
      }
      """##
    )
    assertContains(expansion, #"static let tableName: String = "we\"ird""#)
    assertContains(expansion, #"static let columnNames: [String] = ["id", "a\"b", "back\\slash"]"#)
    assertContains(
      expansion,
      #"#"UPDATE "we""ird" SET "a""b" = ?, "back\slash" = ? WHERE "we""ird"."id" = ? RETURNING "we""ird"."id","#
    )
    assertContains(expansion, ##"static let primaryKeyPredicate: String = #""we""ird"."id" = ?"#"##)
    assertContains(expansion, #"self.quoted = LoomCore.ColumnExpression("a\"b", of: qualifier)"#)
    assertContains(expansion, #"result.append(("\"a\"\"b\"", value.managedBinder))"#)
  }

  private static let nodeTemplate = """
    @Table
    struct Node {
      typealias RawID = Int
      var id: ID_SPELLING
      var parentID: PARENT_SPELLING
    }
    """

  private func node(id: String, parent: String) -> String {
    expand(
      Self.nodeTemplate.replacingOccurrences(of: "ID_SPELLING", with: id)
        .replacingOccurrences(of: "PARENT_SPELLING", with: parent)
    )
  }

  /// `Columns`, `Draft` and `Patch` of the `Self.ID` model are character for character those of the
  /// `Node.ID` model, because `Self` is replaced there (`01` §6.8 rule 6, `02` §6.3 rule 2).
  func testSelfSpellingExpandsLikeTheQualifiedOne() {
    let withSelf = node(id: "Self.ID", parent: "Self.ID?")
    let qualified = node(id: "Node.ID", parent: "Node.ID?")
    for head in ["struct Columns", "struct Draft", "struct Patch"] {
      XCTAssertEqual(declaration(head, in: withSelf), declaration(head, in: qualified), head)
    }
    assertContains(withSelf, "let id: LoomCore.ColumnExpression<Node.ID>")
    assertContains(withSelf, "var id: Node.ID?")
    assertContains(withSelf, "var parentID: Loom.Field<Node.ID?> = .unset")
    assertContains(withSelf, "init(id: Self.ID, parentID: Self.ID? = nil) {")
    assertContains(withSelf, "id: try Self.ID.column(of: stmt, at: &index),")
    assertAbsent(declaration("struct Draft", in: withSelf), "Self")
  }

  /// The key property of a `RawID` table is not a foreign key, however its type is spelled
  /// (`02` §11 `ownKeyIsNotAForeignKey`).
  func testOwnKeyIsNotAForeignKey() {
    for spelling in ["ID", "Self.ID", "Node.ID"] {
      let expansion = node(id: spelling, parent: "ID?")
      XCTAssertEqual(expansion.components(separatedBy: "Loom.ForeignKeyDescriptor(").count - 1, 1, spelling)
      XCTAssertEqual(expansion.components(separatedBy: "Loom.ForeignKeySchema(").count - 1, 1, spelling)
      assertAbsent(expansion, #"ForeignKeyDescriptor(column: "id""#)
    }
  }

  /// `#Index<Self>(\.createdAt)` expands like `#Index<Note>(\.createdAt)`.
  func testIndexRootSpelledSelf() {
    func note(_ root: String) -> String {
      expand(
        """
        @Table
        struct Note {
          var createdAt: Date
          #Index<\(root)>(\\.createdAt)
        }
        """
      )
    }
    XCTAssertEqual(note("Self"), note("Note"))
    assertContains(note("Self"), #"Loom.IndexSchema(columns: ["created_at"]),"#)
  }

  /// In every expansion the `IdentifiedTableRecord` extension lists `versionColumn`, `deleteByIDSQL`,
  /// `updateSQL`, `updateBinder`, `upsertSQL`, `upsertUpdatesOnConflict` in that order, and no
  /// expansion contains the words `Hashable` or `Identifiable` (`01` §11).
  func testIdentifiedTableRecordMemberOrder() {
    let sources = [
      "@Table struct User: Identifiable { typealias RawID = Int; var id: ID; var name: String }",
      "@Table struct Favorite { @Column(primaryKey: true) var a: Int; @Column(primaryKey: true) var b: Int }",
      "@Table struct Lock { var id: String; @Column(version: true) var v: Int }",
      "@Table public struct Stamp { public var id: Int; @Column(insert: false) public var tag: String? }",
    ]
    let members = [
      "static let versionColumn: String?", "static let deleteByIDSQL: String", "static let updateSQL: String",
      "static func updateBinder(", "static let upsertSQL: String", "static let upsertUpdatesOnConflict = ",
    ]
    for source in sources {
      let expansion = expand(source)
      let section = declaration("extension", in: expansion.components(separatedBy: "Loom.TableRecord {").last ?? "")
      assertContains(section, "Loom.IdentifiedTableRecord {")
      var position = section.startIndex
      for member in members {
        guard let range = section.range(of: member, range: position..<section.endIndex) else {
          XCTFail("\(member) is missing or out of order in:\n\(section)")
          break
        }
        position = range.upperBound
      }
      assertAbsent(expansion, "Hashable")
      assertAbsent(expansion.replacingOccurrences(of: "struct User: Identifiable", with: ""), "Identifiable")
    }
  }

  /// The expansion of a 40-column table (`13-roadmap.md` Phase 1, `01` §12 Q5): the cost of one
  /// expansion of both roles.
  func testFortyColumnTableExpansionCost() {
    let columns = (1...40).map { "  var column\($0): String" }.joined(separator: "\n")
    let source = "@Table\nstruct Wide {\n  typealias RawID = Int\n  var id: ID\n\(columns)\n}"
    measure {
      let expansion = expand(source)
      XCTAssertTrue(expansion.contains(#""wide"."column40""#))
    }
  }
}
