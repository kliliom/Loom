import LoomCore

/// Shared read side of tables and views.
///
/// A `Record` knows its relation name, its column names in decoding order, a namespace of typed
/// column expressions, a pre-rendered select list, and how to load its relationship properties.
///
/// `RowDecodable` and the `Columns` associated type (`Columns: ColumnNamespace`) are inherited
/// from `JoinedRecord`, the protocol that a record and, for the nullable side of a left join,
/// an optional record share.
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

  /// Fills relationship properties of `rows` in place. The default implementation does nothing;
  /// `@Table` and `@View` generate one that calls `RelationshipLoader` once per relationship
  /// property. Statements run on `database`, inside the transaction of the calling fetch.
  @DatabaseActor
  static func loadRelationships(into rows: inout [Self], on database: Database) async throws
}

extension Record {
  /// The default for a type without relationship properties: `false`.
  public static var hasRelationships: Bool { false }
  /// The default for a type without relationship properties: does nothing.
  public static func loadRelationships(into rows: inout [Self], on database: Database) async throws {}
}

/// A record backed by a table. Adds a schema, an insert type, a patch type, and the static
/// insert statements. The write methods are extensions of `Database`, such as `insert(_:)`.
public protocol TableRecord: Record {
  /// The insert type: every insertable column, with defaults where the schema has them.
  /// `DraftProtocol` names the draft's record as `OwningRecord`, so `db.insert(draft)` infers
  /// the entity.
  associatedtype Draft: DraftProtocol where Draft.OwningRecord == Self
  /// The partial-update type: one `Field` per updatable column, `.unset` or `.set(value)`.
  associatedtype Patch: PatchProtocol where Patch.OwningRecord == Self

  /// Macro-generated schema used for `CREATE TABLE` and for schema validation.
  static var schema: TableSchema { get }
  /// Foreign keys inferred from typed `EntityID` columns: one descriptor per column whose
  /// written type is a table's `ID` or `ID?` (the table's own key property excepted), unless the
  /// column is declared with `references: .none` or `.table(_:column:)`.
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
  /// The `SELECT` of the view: SQL text or an unbound query.
  static var definition: ViewDefinition { get }
}
