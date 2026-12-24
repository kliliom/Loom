import LoomCore

/// Shared read side of tables and views.
///
/// A `Record` knows its relation name, its column names in decoding order, a namespace of typed
/// column expressions, a pre-rendered select list, and how to load its relationship properties.
///
/// `RowDecodable` and the `Columns` associated type (`Columns: ColumnNamespace`) are inherited
/// from `JoinedRecord` (`03-query-dsl.md` §3.4), the protocol that a record and, for the
/// nullable side of a left join, an optional record share.
public protocol Record: JoinedRecord, Equatable {
  /// Unquoted SQL name of the table or view.
  static var tableName: String { get }

  /// Unquoted SQL column names, in exactly the order `read(from:startingAt:)` consumes them.
  static var columnNames: [String] { get }

  /// Column expressions qualified by `tableName`.
  static var columns: Columns { get }

  /// Pre-rendered `"table"."a", "table"."b", …` for use in `SELECT` lists. Rendered once.
  static var selectList: String { get }

  /// `true` when the type declares at least one relationship property. Fetch paths read it to
  /// decide whether a fetch needs one transaction around the parent and child statements.
  ///
  /// A protocol requirement, not only an extension member: generic code (`From.hasRelationships`
  /// inside `Query`) must reach the value the macro generated, and a member that exists only in a
  /// protocol extension is dispatched statically to the default.
  static var hasRelationships: Bool { get }

  /// Fills relationship properties of `rows` in place. Default implementation does nothing.
  /// See `05-relationships.md`.
  @DatabaseActor
  static func loadRelationships(into rows: inout [Self], on database: Database) async throws
}

extension Record {
  public static var hasRelationships: Bool { false }
  public static func loadRelationships(into rows: inout [Self], on database: Database) async throws {}
}

/// A record backed by a table. Adds a schema, an insert type, a patch type, and the static
/// insert statements. Write methods live in `04-writes.md`.
public protocol TableRecord: Record {
  /// The insert type: every insertable column, with defaults where the schema has them.
  /// `DraftProtocol` (`04-writes.md` §3.1) names the draft's record as `OwningRecord`, so
  /// `db.insert(draft)` infers the entity.
  associatedtype Draft: DraftProtocol where Draft.OwningRecord == Self
  /// The partial-update type: one `Field` per updatable column, `.unset` or `.set(value)`.
  associatedtype Patch: PatchProtocol where Patch.OwningRecord == Self

  /// Macro-generated schema used for `CREATE TABLE` and validation. See `09-schema-and-migrations.md`.
  static var schema: TableSchema { get }
  /// Foreign keys inferred from typed `EntityID` columns. See `02-identifiers.md` §3.
  static var foreignKeys: [ForeignKeyDescriptor] { get }

  /// `INSERT INTO … VALUES (…) RETURNING <selectList>`.
  static var insertSQL: String { get }
  /// `INSERT INTO … VALUES (…) ON CONFLICT DO NOTHING RETURNING <selectList>`.
  static var insertIfAbsentSQL: String { get }
  /// Binds a draft's columns in `insertSQL` order.
  static func insertBinder(_ draft: Draft) -> Database.ManagedBinder
  /// Binds a full row's columns in `insertSQL` order.
  static func insertBinder(_ row: Self) -> Database.ManagedBinder
}

/// A record backed by a view. Read-only; the migrator creates the view from `definition`.
public protocol ViewRecord: Record {
  static var definition: ViewDefinition { get }
}
