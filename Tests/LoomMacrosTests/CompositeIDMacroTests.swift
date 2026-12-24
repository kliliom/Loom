import XCTest

/// Composite keys (`02-identifiers.md` §11).
final class CompositeIDMacroTests: XCTestCase {
  /// The exact text of `02` §4.4.
  func testMembershipFullExpansion() {
    let source = ##"""
      @Table
      struct Membership {
        @Column(primaryKey: true) var userID: User.ID
        @Column(primaryKey: true) var groupID: Group.ID
        var role: String
      }
      """##
    assertExpansion(
      source,
      ##"""
      struct Membership {
        var userID: User.ID
        var groupID: Group.ID
        var role: String

        struct ID: Loom.EntityIdentifier {
          var userID: User.ID
          var groupID: Group.ID
          init(userID: User.ID, groupID: Group.ID) {
            self.userID = userID
            self.groupID = groupID
          }
          static let columnCount: Int = 2
          @LoomCore.DatabaseActor
          func bind(to stmt: borrowing LoomCore.StatementHandle, at index: inout LoomCore.ManagedIndex) throws {
            try User.ID.bind(to: stmt, value: self.userID, at: &index)
            try Group.ID.bind(to: stmt, value: self.groupID, at: &index)
          }
          @LoomCore.DatabaseActor
          static func read(from stmt: borrowing LoomCore.StatementHandle, at index: inout LoomCore.ManagedIndex) throws -> ID {
            ID(
              userID: try User.ID.column(of: stmt, at: &index),
              groupID: try Group.ID.column(of: stmt, at: &index)
            )
          }
        }

        var id: ID {
          ID(userID: self.userID, groupID: self.groupID)
        }

        typealias Live = Loom.Live<Membership>

        init(userID: User.ID, groupID: Group.ID, role: String) {
          self.userID = userID
          self.groupID = groupID
          self.role = role
        }

        struct Columns: Loom.ColumnNamespace {
          let userID: LoomCore.ColumnExpression<User.ID>
          let groupID: LoomCore.ColumnExpression<Group.ID>
          let role: LoomCore.ColumnExpression<String>
          init(qualifier: String) {
            self.userID = LoomCore.ColumnExpression("user_id", of: qualifier)
            self.groupID = LoomCore.ColumnExpression("group_id", of: qualifier)
            self.role = LoomCore.ColumnExpression("role", of: qualifier)
          }
        }

        struct Draft: Loom.DraftProtocol {
          typealias OwningRecord = Membership
          var userID: User.ID
          var groupID: Group.ID
          var role: String
          init(userID: User.ID, groupID: Group.ID, role: String) {
            self.userID = userID
            self.groupID = groupID
            self.role = role
          }
          init(_ row: Membership) {
            self.init(userID: row.userID, groupID: row.groupID, role: row.role)
          }
        }

        struct Patch: Loom.PatchProtocol {
          typealias OwningRecord = Membership
          var role: Loom.Field<String> = .unset
          init() {}
          var assignments: [(column: String, binder: LoomCore.Database.ManagedBinder)] {
            var result: [(column: String, binder: LoomCore.Database.ManagedBinder)] = []
            if case .set(let value) = self.role { result.append(("\"role\"", value.managedBinder)) }
            return result
          }
        }
      }

      extension Membership: Loom.Record {
        static let tableName: String = "membership"
        static let columnNames: [String] = ["user_id", "group_id", "role"]
        static let columns: Columns = Columns(qualifier: "membership")
        static let selectList: String =
          #""membership"."user_id", "membership"."group_id", "membership"."role""#

        @LoomCore.DatabaseActor
        static func read(from stmt: borrowing LoomCore.StatementHandle, startingAt index: inout LoomCore.ManagedIndex) throws -> Membership {
          Membership(
            userID: try User.ID.column(of: stmt, at: &index),
            groupID: try Group.ID.column(of: stmt, at: &index),
            role: try String.column(of: stmt, at: &index)
          )
        }
      }

      extension Membership: Loom.Identified {
        static let primaryKeyColumns: [String] = ["user_id", "group_id"]
        static let primaryKeyPredicate: String = #""membership"."user_id" = ? AND "membership"."group_id" = ?"#
        static let primaryKeyIsRowID: Bool = false
        static let selectByIDSQL: String =
          #"SELECT "membership"."user_id", "membership"."group_id", "membership"."role" FROM "membership" WHERE "membership"."user_id" = ? AND "membership"."group_id" = ?"#
        static let existsByIDSQL: String = #"SELECT 1 FROM "membership" WHERE "membership"."user_id" = ? AND "membership"."group_id" = ?"#
      }

      extension Membership: Loom.TableRecord {
        static let schema: Loom.TableSchema = Loom.TableSchema(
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
        static let foreignKeys: [Loom.ForeignKeyDescriptor] = [
          Loom.ForeignKeyDescriptor(column: "user_id", target: User.self, keyPath: \Membership.userID, nullable: false),
          Loom.ForeignKeyDescriptor(column: "group_id", target: Group.self, keyPath: \Membership.groupID, nullable: false),
        ]

        static let insertSQL: String =
          #"INSERT INTO "membership" ("user_id", "group_id", "role") VALUES (?, ?, ?) RETURNING "membership"."user_id", "membership"."group_id", "membership"."role""#
        static let insertIfAbsentSQL: String =
          #"INSERT INTO "membership" ("user_id", "group_id", "role") VALUES (?, ?, ?) ON CONFLICT DO NOTHING RETURNING "membership"."user_id", "membership"."group_id", "membership"."role""#
        static func insertBinder(_ draft: Draft) -> LoomCore.Database.ManagedBinder {
          { stmt, index in
            try User.ID.bind(to: stmt, value: draft.userID, at: &index)
            try Group.ID.bind(to: stmt, value: draft.groupID, at: &index)
            try String.bind(to: stmt, value: draft.role, at: &index)
          }
        }
        static func insertBinder(_ row: Membership) -> LoomCore.Database.ManagedBinder {
          { stmt, index in
            try User.ID.bind(to: stmt, value: row.userID, at: &index)
            try Group.ID.bind(to: stmt, value: row.groupID, at: &index)
            try String.bind(to: stmt, value: row.role, at: &index)
          }
        }
      }

      extension Membership: Loom.IdentifiedTableRecord {
        static let versionColumn: String? = nil
        static let deleteByIDSQL: String = #"DELETE FROM "membership" WHERE "membership"."user_id" = ? AND "membership"."group_id" = ? RETURNING 1"#
        static let updateSQL: String =
          #"UPDATE "membership" SET "role" = ? WHERE "membership"."user_id" = ? AND "membership"."group_id" = ? RETURNING "membership"."user_id", "membership"."group_id", "membership"."role""#
        static func updateBinder(_ row: Membership) -> LoomCore.Database.ManagedBinder {
          { stmt, index in
            try String.bind(to: stmt, value: row.role, at: &index)
            try User.ID.bind(to: stmt, value: row.userID, at: &index)
            try Group.ID.bind(to: stmt, value: row.groupID, at: &index)
          }
        }
        static let upsertSQL: String =
          #"INSERT INTO "membership" ("user_id", "group_id", "role") VALUES (?, ?, ?) ON CONFLICT ("user_id", "group_id") DO UPDATE SET "role" = "excluded"."role" RETURNING "membership"."user_id", "membership"."group_id", "membership"."role""#
        static let upsertUpdatesOnConflict = true
      }

      extension Membership: Equatable {}
      """##
    )
  }

  /// Swapping the two `@Column(primaryKey: true)` lines swaps the key order everywhere.
  func testKeyOrderFollowsDeclaration() {
    let expansion = expand(
      ##"""
      @Table
      struct Membership {
        @Column(primaryKey: true) var groupID: Group.ID
        @Column(primaryKey: true) var userID: User.ID
        var role: String
      }
      """##
    )
    assertContains(expansion, #"static let primaryKeyColumns: [String] = ["group_id", "user_id"]"#)
    assertContains(expansion, #"primaryKey: ["group_id", "user_id"],"#)
    assertContains(expansion, "init(groupID: Group.ID, userID: User.ID) {")
    assertContains(
      expansion,
      ##"""
            try Group.ID.bind(to: stmt, value: self.groupID, at: &index)
            try User.ID.bind(to: stmt, value: self.userID, at: &index)
      """##
    )
    assertContains(
      expansion,
      ##"""
              groupID: try Group.ID.column(of: stmt, at: &index),
              userID: try User.ID.column(of: stmt, at: &index)
      """##
    )
    assertContains(expansion, "ID(groupID: self.groupID, userID: self.userID)")
    assertContains(expansion, ##"#""membership"."group_id" = ? AND "membership"."user_id" = ?"#"##)
    assertContains(expansion, #"ON CONFLICT ("group_id", "user_id") DO UPDATE SET "role" = "excluded"."role""#)
    assertContains(
      expansion,
      #"Loom.ForeignKeySchema(columns: ["group_id"], target: Group.self, onDelete: .restrict, onUpdate: .cascade),"#
    )
  }

  func testKeyColumnsAbsentFromPatchAndUpdateSet() {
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
        struct Patch: Loom.PatchProtocol {
          typealias OwningRecord = Membership
          var role: Loom.Field<String> = .unset
          init() {}
      """##
    )
    assertContains(
      expansion,
      #"#"UPDATE "membership" SET "role" = ? WHERE "membership"."user_id" = ? AND "membership"."group_id" = ?"#
    )
    assertContains(expansion, #"DO UPDATE SET "role" = "excluded"."role" RETURNING"#)
    assertAbsent(expansion, "Loom.Field<User.ID>")
    assertAbsent(expansion, "Loom.Field<Group.ID>")
    assertAbsent(expansion, #"SET "user_id""#)
    assertAbsent(expansion, #"SET "group_id""#)
  }

  func testAccessLevelPropagates() {
    let expansion = expand(
      ##"""
      @Table
      public struct Membership {
        @Column(primaryKey: true) public var userID: User.ID
        @Column(primaryKey: true) public var groupID: Group.ID
        public var role: String
      }
      """##
    )
    assertContains(
      expansion,
      ##"""
        public struct ID: Loom.EntityIdentifier {
          public var userID: User.ID
          public var groupID: Group.ID
          public init(userID: User.ID, groupID: Group.ID) {
      """##
    )
    assertContains(expansion, "    public static let columnCount: Int = 2")
    assertContains(expansion, "    public func bind(to stmt:")
    assertContains(expansion, "    public static func read(from stmt:")
    assertContains(expansion, "  public var id: ID {")
    assertContains(expansion, "  public typealias Live = Loom.Live<Membership>")
  }

  func testThreeColumnKey() {
    let source = ##"""
      @Table
      struct Slot {
        @Column(primaryKey: true) var day: Int
        @Column(primaryKey: true) var room: String
        @Column(primaryKey: true) var hour: Int
        var title: String
      }
      """##
    assertExpansion(
      source,
      ##"""
      struct Slot {
        var day: Int
        var room: String
        var hour: Int
        var title: String

        struct ID: Loom.EntityIdentifier {
          var day: Int
          var room: String
          var hour: Int
          init(day: Int, room: String, hour: Int) {
            self.day = day
            self.room = room
            self.hour = hour
          }
          static let columnCount: Int = 3
          @LoomCore.DatabaseActor
          func bind(to stmt: borrowing LoomCore.StatementHandle, at index: inout LoomCore.ManagedIndex) throws {
            try Int.bind(to: stmt, value: self.day, at: &index)
            try String.bind(to: stmt, value: self.room, at: &index)
            try Int.bind(to: stmt, value: self.hour, at: &index)
          }
          @LoomCore.DatabaseActor
          static func read(from stmt: borrowing LoomCore.StatementHandle, at index: inout LoomCore.ManagedIndex) throws -> ID {
            ID(
              day: try Int.column(of: stmt, at: &index),
              room: try String.column(of: stmt, at: &index),
              hour: try Int.column(of: stmt, at: &index)
            )
          }
        }

        var id: ID {
          ID(day: self.day, room: self.room, hour: self.hour)
        }

        typealias Live = Loom.Live<Slot>

        init(day: Int, room: String, hour: Int, title: String) {
          self.day = day
          self.room = room
          self.hour = hour
          self.title = title
        }

        struct Columns: Loom.ColumnNamespace {
          let day: LoomCore.ColumnExpression<Int>
          let room: LoomCore.ColumnExpression<String>
          let hour: LoomCore.ColumnExpression<Int>
          let title: LoomCore.ColumnExpression<String>
          init(qualifier: String) {
            self.day = LoomCore.ColumnExpression("day", of: qualifier)
            self.room = LoomCore.ColumnExpression("room", of: qualifier)
            self.hour = LoomCore.ColumnExpression("hour", of: qualifier)
            self.title = LoomCore.ColumnExpression("title", of: qualifier)
          }
        }

        struct Draft: Loom.DraftProtocol {
          typealias OwningRecord = Slot
          var day: Int
          var room: String
          var hour: Int
          var title: String
          init(day: Int, room: String, hour: Int, title: String) {
            self.day = day
            self.room = room
            self.hour = hour
            self.title = title
          }
          init(_ row: Slot) {
            self.init(day: row.day, room: row.room, hour: row.hour, title: row.title)
          }
        }

        struct Patch: Loom.PatchProtocol {
          typealias OwningRecord = Slot
          var title: Loom.Field<String> = .unset
          init() {}
          var assignments: [(column: String, binder: LoomCore.Database.ManagedBinder)] {
            var result: [(column: String, binder: LoomCore.Database.ManagedBinder)] = []
            if case .set(let value) = self.title { result.append(("\"title\"", value.managedBinder)) }
            return result
          }
        }
      }

      extension Slot: Loom.Record {
        static let tableName: String = "slot"
        static let columnNames: [String] = ["day", "room", "hour", "title"]
        static let columns: Columns = Columns(qualifier: "slot")
        static let selectList: String = #""slot"."day", "slot"."room", "slot"."hour", "slot"."title""#
        @LoomCore.DatabaseActor
        static func read(from stmt: borrowing LoomCore.StatementHandle, startingAt index: inout LoomCore.ManagedIndex) throws -> Slot {
          Slot(
            day: try Int.column(of: stmt, at: &index),
            room: try String.column(of: stmt, at: &index),
            hour: try Int.column(of: stmt, at: &index),
            title: try String.column(of: stmt, at: &index)
          )
        }
      }

      extension Slot: Loom.Identified {
        static let primaryKeyColumns: [String] = ["day", "room", "hour"]
        static let primaryKeyPredicate: String = #""slot"."day" = ? AND "slot"."room" = ? AND "slot"."hour" = ?"#
        static let primaryKeyIsRowID: Bool = false
        static let selectByIDSQL: String =
          #"SELECT "slot"."day", "slot"."room", "slot"."hour", "slot"."title" FROM "slot" WHERE "slot"."day" = ? AND "slot"."room" = ? AND "slot"."hour" = ?"#
        static let existsByIDSQL: String = #"SELECT 1 FROM "slot" WHERE "slot"."day" = ? AND "slot"."room" = ? AND "slot"."hour" = ?"#
      }

      extension Slot: Loom.TableRecord {
        static let schema: Loom.TableSchema = Loom.TableSchema(
          name: "slot",
          formerNames: [],
          columns: [
            Loom.ColumnSchema(name: "day", storage: .strict(Int.defaultSQLStorageType), nullable: false),
            Loom.ColumnSchema(name: "room", storage: .strict(String.defaultSQLStorageType), nullable: false),
            Loom.ColumnSchema(name: "hour", storage: .strict(Int.defaultSQLStorageType), nullable: false),
            Loom.ColumnSchema(name: "title", storage: .strict(String.defaultSQLStorageType), nullable: false),
          ],
          primaryKey: ["day", "room", "hour"],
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
          #"INSERT INTO "slot" ("day", "room", "hour", "title") VALUES (?, ?, ?, ?) RETURNING "slot"."day", "slot"."room", "slot"."hour", "slot"."title""#
        static let insertIfAbsentSQL: String =
          #"INSERT INTO "slot" ("day", "room", "hour", "title") VALUES (?, ?, ?, ?) ON CONFLICT DO NOTHING RETURNING "slot"."day", "slot"."room", "slot"."hour", "slot"."title""#
        static func insertBinder(_ draft: Draft) -> LoomCore.Database.ManagedBinder {
          { stmt, index in
            try Int.bind(to: stmt, value: draft.day, at: &index)
            try String.bind(to: stmt, value: draft.room, at: &index)
            try Int.bind(to: stmt, value: draft.hour, at: &index)
            try String.bind(to: stmt, value: draft.title, at: &index)
          }
        }
        static func insertBinder(_ row: Slot) -> LoomCore.Database.ManagedBinder {
          { stmt, index in
            try Int.bind(to: stmt, value: row.day, at: &index)
            try String.bind(to: stmt, value: row.room, at: &index)
            try Int.bind(to: stmt, value: row.hour, at: &index)
            try String.bind(to: stmt, value: row.title, at: &index)
          }
        }
      }

      extension Slot: Loom.IdentifiedTableRecord {
        static let versionColumn: String? = nil
        static let deleteByIDSQL: String = #"DELETE FROM "slot" WHERE "slot"."day" = ? AND "slot"."room" = ? AND "slot"."hour" = ? RETURNING 1"#
        static let updateSQL: String =
          #"UPDATE "slot" SET "title" = ? WHERE "slot"."day" = ? AND "slot"."room" = ? AND "slot"."hour" = ? RETURNING "slot"."day", "slot"."room", "slot"."hour", "slot"."title""#
        static func updateBinder(_ row: Slot) -> LoomCore.Database.ManagedBinder {
          { stmt, index in
            try String.bind(to: stmt, value: row.title, at: &index)
            try Int.bind(to: stmt, value: row.day, at: &index)
            try String.bind(to: stmt, value: row.room, at: &index)
            try Int.bind(to: stmt, value: row.hour, at: &index)
          }
        }
        static let upsertSQL: String =
          #"INSERT INTO "slot" ("day", "room", "hour", "title") VALUES (?, ?, ?, ?) ON CONFLICT ("day", "room", "hour") DO UPDATE SET "title" = "excluded"."title" RETURNING "slot"."day", "slot"."room", "slot"."hour", "slot"."title""#
        static let upsertUpdatesOnConflict = true
      }

      extension Slot: Equatable {}
      """##
    )
    let expansion = expand(source, allowingDiagnostics: false)
    assertContains(expansion, "static let columnCount: Int = 3")
    assertContains(
      expansion,
      ##"static let primaryKeyPredicate: String = #""slot"."day" = ? AND "slot"."room" = ? AND "slot"."hour" = ?"#"##
    )
    assertContains(expansion, "ID(day: self.day, room: self.room, hour: self.hour)")
    assertContains(expansion, "static let primaryKeyIsRowID: Bool = false")
  }

  /// `01` §6.8: `ID.bind` and the computed `id` read every member through `self.`.
  func testKeyColumnsNamedLikeBindParameters() {
    let source = ##"""
      @Table
      struct Cell {
        @Column(primaryKey: true) var index: Int
        @Column(primaryKey: true) var stmt: String
        @Column(primaryKey: true) var result: Int
        var value: String
      }
      """##
    assertExpansion(
      source,
      ##"""
      struct Cell {
        var index: Int
        var stmt: String
        var result: Int
        var value: String

        struct ID: Loom.EntityIdentifier {
          var index: Int
          var stmt: String
          var result: Int
          init(index: Int, stmt: String, result: Int) {
            self.index = index
            self.stmt = stmt
            self.result = result
          }
          static let columnCount: Int = 3
          @LoomCore.DatabaseActor
          func bind(to stmt: borrowing LoomCore.StatementHandle, at index: inout LoomCore.ManagedIndex) throws {
            try Int.bind(to: stmt, value: self.index, at: &index)
            try String.bind(to: stmt, value: self.stmt, at: &index)
            try Int.bind(to: stmt, value: self.result, at: &index)
          }
          @LoomCore.DatabaseActor
          static func read(from stmt: borrowing LoomCore.StatementHandle, at index: inout LoomCore.ManagedIndex) throws -> ID {
            ID(
              index: try Int.column(of: stmt, at: &index),
              stmt: try String.column(of: stmt, at: &index),
              result: try Int.column(of: stmt, at: &index)
            )
          }
        }

        var id: ID {
          ID(index: self.index, stmt: self.stmt, result: self.result)
        }

        typealias Live = Loom.Live<Cell>

        init(index: Int, stmt: String, result: Int, value: String) {
          self.index = index
          self.stmt = stmt
          self.result = result
          self.value = value
        }

        struct Columns: Loom.ColumnNamespace {
          let index: LoomCore.ColumnExpression<Int>
          let stmt: LoomCore.ColumnExpression<String>
          let result: LoomCore.ColumnExpression<Int>
          let value: LoomCore.ColumnExpression<String>
          init(qualifier: String) {
            self.index = LoomCore.ColumnExpression("index", of: qualifier)
            self.stmt = LoomCore.ColumnExpression("stmt", of: qualifier)
            self.result = LoomCore.ColumnExpression("result", of: qualifier)
            self.value = LoomCore.ColumnExpression("value", of: qualifier)
          }
        }

        struct Draft: Loom.DraftProtocol {
          typealias OwningRecord = Cell
          var index: Int
          var stmt: String
          var result: Int
          var value: String
          init(index: Int, stmt: String, result: Int, value: String) {
            self.index = index
            self.stmt = stmt
            self.result = result
            self.value = value
          }
          init(_ row: Cell) {
            self.init(index: row.index, stmt: row.stmt, result: row.result, value: row.value)
          }
        }

        struct Patch: Loom.PatchProtocol {
          typealias OwningRecord = Cell
          var value: Loom.Field<String> = .unset
          init() {}
          var assignments: [(column: String, binder: LoomCore.Database.ManagedBinder)] {
            var result: [(column: String, binder: LoomCore.Database.ManagedBinder)] = []
            if case .set(let value) = self.value { result.append(("\"value\"", value.managedBinder)) }
            return result
          }
        }
      }

      extension Cell: Loom.Record {
        static let tableName: String = "cell"
        static let columnNames: [String] = ["index", "stmt", "result", "value"]
        static let columns: Columns = Columns(qualifier: "cell")
        static let selectList: String = #""cell"."index", "cell"."stmt", "cell"."result", "cell"."value""#
        @LoomCore.DatabaseActor
        static func read(from stmt: borrowing LoomCore.StatementHandle, startingAt index: inout LoomCore.ManagedIndex) throws -> Cell {
          Cell(
            index: try Int.column(of: stmt, at: &index),
            stmt: try String.column(of: stmt, at: &index),
            result: try Int.column(of: stmt, at: &index),
            value: try String.column(of: stmt, at: &index)
          )
        }
      }

      extension Cell: Loom.Identified {
        static let primaryKeyColumns: [String] = ["index", "stmt", "result"]
        static let primaryKeyPredicate: String = #""cell"."index" = ? AND "cell"."stmt" = ? AND "cell"."result" = ?"#
        static let primaryKeyIsRowID: Bool = false
        static let selectByIDSQL: String =
          #"SELECT "cell"."index", "cell"."stmt", "cell"."result", "cell"."value" FROM "cell" WHERE "cell"."index" = ? AND "cell"."stmt" = ? AND "cell"."result" = ?"#
        static let existsByIDSQL: String = #"SELECT 1 FROM "cell" WHERE "cell"."index" = ? AND "cell"."stmt" = ? AND "cell"."result" = ?"#
      }

      extension Cell: Loom.TableRecord {
        static let schema: Loom.TableSchema = Loom.TableSchema(
          name: "cell",
          formerNames: [],
          columns: [
            Loom.ColumnSchema(name: "index", storage: .strict(Int.defaultSQLStorageType), nullable: false),
            Loom.ColumnSchema(name: "stmt", storage: .strict(String.defaultSQLStorageType), nullable: false),
            Loom.ColumnSchema(name: "result", storage: .strict(Int.defaultSQLStorageType), nullable: false),
            Loom.ColumnSchema(name: "value", storage: .strict(String.defaultSQLStorageType), nullable: false),
          ],
          primaryKey: ["index", "stmt", "result"],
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
          #"INSERT INTO "cell" ("index", "stmt", "result", "value") VALUES (?, ?, ?, ?) RETURNING "cell"."index", "cell"."stmt", "cell"."result", "cell"."value""#
        static let insertIfAbsentSQL: String =
          #"INSERT INTO "cell" ("index", "stmt", "result", "value") VALUES (?, ?, ?, ?) ON CONFLICT DO NOTHING RETURNING "cell"."index", "cell"."stmt", "cell"."result", "cell"."value""#
        static func insertBinder(_ draft: Draft) -> LoomCore.Database.ManagedBinder {
          { stmt, index in
            try Int.bind(to: stmt, value: draft.index, at: &index)
            try String.bind(to: stmt, value: draft.stmt, at: &index)
            try Int.bind(to: stmt, value: draft.result, at: &index)
            try String.bind(to: stmt, value: draft.value, at: &index)
          }
        }
        static func insertBinder(_ row: Cell) -> LoomCore.Database.ManagedBinder {
          { stmt, index in
            try Int.bind(to: stmt, value: row.index, at: &index)
            try String.bind(to: stmt, value: row.stmt, at: &index)
            try Int.bind(to: stmt, value: row.result, at: &index)
            try String.bind(to: stmt, value: row.value, at: &index)
          }
        }
      }

      extension Cell: Loom.IdentifiedTableRecord {
        static let versionColumn: String? = nil
        static let deleteByIDSQL: String = #"DELETE FROM "cell" WHERE "cell"."index" = ? AND "cell"."stmt" = ? AND "cell"."result" = ? RETURNING 1"#
        static let updateSQL: String =
          #"UPDATE "cell" SET "value" = ? WHERE "cell"."index" = ? AND "cell"."stmt" = ? AND "cell"."result" = ? RETURNING "cell"."index", "cell"."stmt", "cell"."result", "cell"."value""#
        static func updateBinder(_ row: Cell) -> LoomCore.Database.ManagedBinder {
          { stmt, index in
            try String.bind(to: stmt, value: row.value, at: &index)
            try Int.bind(to: stmt, value: row.index, at: &index)
            try String.bind(to: stmt, value: row.stmt, at: &index)
            try Int.bind(to: stmt, value: row.result, at: &index)
          }
        }
        static let upsertSQL: String =
          #"INSERT INTO "cell" ("index", "stmt", "result", "value") VALUES (?, ?, ?, ?) ON CONFLICT ("index", "stmt", "result") DO UPDATE SET "value" = "excluded"."value" RETURNING "cell"."index", "cell"."stmt", "cell"."result", "cell"."value""#
        static let upsertUpdatesOnConflict = true
      }

      extension Cell: Equatable {}
      """##
    )
    let expansion = expand(source, allowingDiagnostics: false)
    assertContains(
      expansion,
      ##"""
            try Int.bind(to: stmt, value: self.index, at: &index)
            try String.bind(to: stmt, value: self.stmt, at: &index)
            try Int.bind(to: stmt, value: self.result, at: &index)
      """##
    )
    assertContains(expansion, "ID(index: self.index, stmt: self.stmt, result: self.result)")
    assertContains(
      expansion,
      ##"""
            self.index = index
            self.stmt = stmt
            self.result = result
      """##
    )
    assertContains(
      expansion,
      ##"""
              index: try Int.column(of: stmt, at: &index),
              stmt: try String.column(of: stmt, at: &index),
              result: try Int.column(of: stmt, at: &index)
      """##
    )
  }

  /// The statements of `02` §5.2.
  func testMembershipStatements() {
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
      #"SELECT "membership"."user_id", "membership"."group_id", "membership"."role" FROM "membership" WHERE "membership"."user_id" = ? AND "membership"."group_id" = ?"#
    )
    assertContains(
      expansion,
      #"SELECT 1 FROM "membership" WHERE "membership"."user_id" = ? AND "membership"."group_id" = ?"#
    )
    assertContains(
      expansion,
      #"DELETE FROM "membership" WHERE "membership"."user_id" = ? AND "membership"."group_id" = ? RETURNING 1"#
    )
  }
}
