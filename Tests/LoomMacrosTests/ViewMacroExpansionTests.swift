import XCTest

/// `@View` expansions (`01-models-and-macros.md` §11).
final class ViewMacroExpansionTests: XCTestCase {
  /// The expansion of `01` §4.2, character for character.
  func testCustomerEvent() {
    let source = ##"""
      @View("v_custom_data")
      struct CustomerEvent {
        @Column("other_name") var name: String?
        static let definition: ViewDefinition = .sql(#"SELECT "key" AS "other_name" FROM "attributes""#)
      }
      """##
    assertExpansion(
      source,
      ##"""
      struct CustomerEvent {
        var name: String?
        static let definition: ViewDefinition = .sql(#"SELECT "key" AS "other_name" FROM "attributes""#)

        init(name: String? = nil) {
          self.name = name
        }

        struct Columns: Loom.ColumnNamespace {
          let name: LoomCore.ColumnExpression<String?>
          init(qualifier: String) {
            self.name = LoomCore.ColumnExpression("other_name", of: qualifier)
          }
        }
      }

      extension CustomerEvent: Loom.Record {
        static let tableName: String = "v_custom_data"
        static let columnNames: [String] = ["other_name"]
        static let columns: Columns = Columns(qualifier: "v_custom_data")
        static let selectList: String = #""v_custom_data"."other_name""#
        @LoomCore.DatabaseActor
        static func read(from stmt: borrowing LoomCore.StatementHandle, startingAt index: inout LoomCore.ManagedIndex) throws -> CustomerEvent {
          CustomerEvent(name: try String?.column(of: stmt, at: &index))
        }
      }

      extension CustomerEvent: Loom.ViewRecord {}

      extension CustomerEvent: Equatable {}
      """##
    )
  }

  /// A view with a key (`02` §4.6): `Identified`, `Live` and the by-id statements; no `deleteByIDSQL`,
  /// no `Draft`, no `Patch`, no schema.
  func testKeyedView() {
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
    assertAbsent(expansion, "deleteByIDSQL")
    assertAbsent(expansion, "Loom.TableRecord")
    assertAbsent(expansion, "schema")
  }

  /// Access propagation, a representation, a JSON column and a transient in a view (`05` §11
  /// `viewRefusesRelationships`: `@Column var tags: [String]` in a view is a JSON column).
  func testPublicViewWithRepresentation() {
    let source = ##"""
      @View("v_events")
      public struct Event {
        @Column(as: TextDate.self) public var at: Date
        @Column var tags: [String]
        public var title: String?
        @Transient public var isSelected: Bool = false
        public static let definition: ViewDefinition = .sql("SELECT 1")
      }
      """##
    assertExpansion(
      source,
      ##"""
      public struct Event {
        public var at: Date
        var tags: [String]
        public var title: String?
        public var isSelected: Bool = false
        public static let definition: ViewDefinition = .sql("SELECT 1")

        public init(at: Date, tags: [String], title: String? = nil, isSelected: Bool = false) {
          self.at = at
          self.tags = tags
          self.title = title
          self.isSelected = isSelected
        }

        public struct Columns: Loom.ColumnNamespace {
          public let at: LoomCore.ColumnExpression<TextDate>
          public let tags: LoomCore.ColumnExpression<[String]>
          public let title: LoomCore.ColumnExpression<String?>
          public init(qualifier: String) {
            self.at = LoomCore.ColumnExpression("at", of: qualifier)
            self.tags = LoomCore.ColumnExpression("tags", of: qualifier)
            self.title = LoomCore.ColumnExpression("title", of: qualifier)
          }
        }
      }

      extension Event: Loom.Record {
        public static let tableName: String = "v_events"
        public static let columnNames: [String] = ["at", "tags", "title"]
        public static let columns: Columns = Columns(qualifier: "v_events")
        public static let selectList: String = #""v_events"."at", "v_events"."tags", "v_events"."title""#
        @LoomCore.DatabaseActor
        public static func read(from stmt: borrowing LoomCore.StatementHandle, startingAt index: inout LoomCore.ManagedIndex) throws -> Event {
          Event(
            at: try TextDate.column(of: stmt, at: &index).value,
            tags: try [String].column(of: stmt, at: &index),
            title: try String?.column(of: stmt, at: &index)
          )
        }
      }

      extension Event: Loom.ViewRecord {}

      extension Event: Equatable {}
      """##
    )
  }

  /// A relationship-shaped property → `relation.onView`.
  func testViewRelationshipShapedProperty() {
    let source = ##"""
      @View("v")
      struct Listing {
        var fileID: File.ID
        var file: File?
        static let definition: ViewDefinition = .sql("SELECT 1")
      }
      """##
    assertExpansion(
      source,
      ##"""
      struct Listing {
        var fileID: File.ID
        var file: File?
        static let definition: ViewDefinition = .sql("SELECT 1")
      }
      """##,
      diagnostics: [
        diagnostic(
          "relation.onView",
          "Views do not load relationships. Keep the 'File.ID' column and fetch 'File' separately, or add '@Column' if '[File]' is a JSON column.",
          line: 4,
          column: 7
        )
      ]
    )
  }
}
