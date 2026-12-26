import LoomCore

// The macro declarations of `01-models-and-macros.md` §3.5 and `05-relationships.md` §3. The
// implementations are in the `LoomMacros` plugin. The argument types (`ColumnDefault`,
// `Reference`, `ForeignKeyAction`, `ColumnRepresentation`) are declared with the schema types.
// `@Repository` is the macro of `06-repositories.md` §3.7.

/// Declares a table-backed model.
///
/// - Parameters:
///   - name: SQL table name. Default: snake_case singular of the type name.
///   - formerly: previous table names. Schema validation reads them: a table that is missing
///     under its current name and exists under one of these is reported as a pending rename
///     (`SchemaDifference.missingTable(_:presentAs:)`).
///     Nothing else reads them, and they are never used to alter a database automatically.
///   - strict: emit `STRICT` in `CREATE TABLE`. Default `true`. With `false` the table is an
///     ordinary SQLite table: declared types are affinities, not constraints, and a column whose
///     storage is `.any` (a custom `Bindable` with an unknown type spelling) is rendered without
///     a type name, so SQLite stores its values untouched. The type name `ANY` is not used
///     there: outside `STRICT` tables it has NUMERIC affinity and would turn the text `'00123'`
///     into the integer `123`.
///   - withoutRowID: emit `WITHOUT ROWID`. Default `false`. Loom's change tracking does not see
///     writes to such a table: observers and live objects refetch only after
///     `Database.notifyChanges(tables:)` names it.
///   - checks: `CHECK` constraint bodies, trusted SQL from source, rendered verbatim as
///     `CHECK (<text>)` in declaration order.
@attached(member, names: named(ID), named(id), named(Live), named(Columns), named(Draft), named(Patch), named(init))
@attached(
  extension,
  conformances: Record,
  TableRecord,
  Identified,
  IdentifiedTableRecord,
  Equatable,
  names: arbitrary
)
public macro Table(
  _ name: String? = nil,
  formerly: [String] = [],
  strict: Bool = true,
  withoutRowID: Bool = false,
  checks: [String] = []
) = #externalMacro(module: "LoomMacros", type: "TableMacro")

/// Declares a view-backed, read-only model. `name` is required because views are always created
/// by the migrator from the type's `definition`.
@attached(member, names: named(ID), named(id), named(Live), named(Columns), named(init))
@attached(extension, conformances: Record, ViewRecord, Identified, Equatable, names: arbitrary)
public macro View(_ name: String) = #externalMacro(module: "LoomMacros", type: "ViewMacro")

/// Customises one column. A marker: `TableMacro` reads its arguments; it expands to nothing.
///
/// Swift requires labelled arguments in declaration order, so `as:` comes before `default:`
/// and `default:` before `insert:` at every use.
@attached(peer)
public macro Column(
  _ name: String? = nil,
  formerly: [String] = [],
  as representation: (any ColumnRepresentation.Type)? = nil,
  primaryKey: Bool = false,
  autoincrement: Bool = false,
  unique: Bool = false,
  index: Bool? = nil,
  default: ColumnDefault? = nil,
  version: Bool = false,
  references: Reference = .inferred,
  onDelete: ForeignKeyAction = .restrict,
  onUpdate: ForeignKeyAction = .cascade,
  insert: Bool = true,
  update: Bool = true
) = #externalMacro(module: "LoomMacros", type: "ColumnMacro")

/// Excludes a stored property from the table. The property needs an explicit type, and either
/// an initial value or an optional type.
@attached(peer)
public macro Transient() = #externalMacro(module: "LoomMacros", type: "TransientMacro")

/// Marks a relationship property and resolves ambiguity.
///
/// `via:` names the sibling foreign-key property of a to-one relationship.
/// `inverse:` names the foreign-key property on the child type of a to-many relationship.
/// Both are rooted key-path literals with one component. The macro reads them as syntax:
/// it checks the root, and uses the final component (`via:`) or copies the literal (`inverse:`).
/// The attribute is an error on a property that is not a relationship.
///
/// ```swift
/// @Table
/// struct Revision {
///   typealias RawID = Int
///   var id: ID
///   var fileID: File.ID
///   var previousFileID: File.ID?
///   // Two foreign keys to `File`: each relationship names its own.
///   @Relation(via: \Revision.fileID) var file: File?
///   @Relation(via: \Self.previousFileID) var previous: File?
/// }
///
/// @Table
/// struct Author {
///   typealias RawID = Int
///   var id: ID
///   var name: String
///   // `Document` has two foreign keys to `Author`.
///   @Relation(inverse: \Document.authorID) var authored: [Document]
///   @Relation(inverse: \Document.editorID) var edited: [Document]
/// }
///
/// @Table
/// struct Document {
///   typealias RawID = Int
///   var id: ID
///   var authorID: Author.ID
///   var editorID: Author.ID?
///   var title: String
/// }
/// ```
///
/// A root-less key path (`\.fileID`) does not compile here: the parameter type `AnyKeyPath?`
/// gives the compiler no root to infer.
@attached(peer)
public macro Relation(via: AnyKeyPath? = nil, inverse: AnyKeyPath? = nil) =
  #externalMacro(module: "LoomMacros", type: "RelationMacro")

/// Declares an index over one or more columns of the enclosing `@Table` struct.
///
/// Written in the struct body. `Root` is the enclosing type, spelled by name or as `Self`
/// (`#Index<Self>(\.createdAt)`); each argument is a one-component key path to a column
/// property. A marker: it expands to nothing and `TableMacro` reads it from the member list.
///
/// ```swift
/// @Table
/// struct Tag {
///   typealias RawID = Int
///   var id: ID
///   var ownerID: User.ID
///   var label: String
///   var createdAt: Date
///
///   #Unique<Tag>(\.ownerID, \.label)
///   #Index<Tag>(\.createdAt)
/// }
/// ```
///
/// - Parameters:
///   - columns: key paths to the stored column properties of the index, in index order.
///   - name: index name. Default `idx_<table>_<col1>_<col2>`.
@freestanding(declaration)
public macro Index<Root: TableRecord>(_ columns: PartialKeyPath<Root>..., name: String? = nil) =
  #externalMacro(module: "LoomMacros", type: "IndexMacro")

/// Like `#Index`, but `CREATE UNIQUE INDEX`. Default name `uq_<table>_<col1>_<col2>`.
@freestanding(declaration)
public macro Unique<Root: TableRecord>(_ columns: PartialKeyPath<Root>..., name: String? = nil) =
  #externalMacro(module: "LoomMacros", type: "IndexMacro")

/// Makes a class or struct a repository for `entity`.
///
/// Adds `typealias Entity`, `let database: Database`, `init(database:)` and the `Repository`
/// conformance. Capability protocols are not added; list them in the inheritance clause.
///
/// ```swift
/// @Repository(UserFile.self)
/// final class UserFileRepository: WritableIdentifiedRepository {
///   func large(minSize: Int) async throws -> [UserFile] {
///     try await all().where { $0.size >= minSize }.order(\.size, .desc).fetch()
///   }
/// }
/// ```
///
/// The type must be a `final class` or a `struct` whose stored properties are `Sendable`. A type
/// that declares `database` or `init(database:)` itself keeps its own.
@attached(member, names: named(Entity), named(database), named(init))
@attached(extension, conformances: Repository)
public macro Repository<T: Record>(_ entity: T.Type) =
  #externalMacro(module: "LoomMacros", type: "RepositoryMacro")
