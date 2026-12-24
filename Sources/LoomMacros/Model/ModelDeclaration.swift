/// A syntax-independent description of one `@Table` or `@View` struct.
///
/// `ModelParser` builds it from the declaration and reports what the model must not contain;
/// the emitters turn it into text. Nothing here refers to swift-syntax, so an emitter cannot
/// take a decision the parser did not record.
struct ModelDeclaration {
  enum Kind {
    case table
    case view

    var attributeName: String {
      switch self {
      case .table: "@Table"
      case .view: "@View"
      }
    }
  }

  var kind: Kind
  /// The struct's own name, which the member expansion uses.
  var name: String
  /// The name the generated extensions use: `Outer.Inner` for a nested model.
  var qualifiedName: String
  /// `"public "`, `"package "` or `""`: the modifier every generated member carries, with its
  /// trailing space.
  var access: String
  /// Unquoted SQL name of the table or view.
  var tableName: String
  /// `@Table(formerly:)` as its string values.
  var formerNames: [String] = []
  var strict = true
  var withoutRowID = false
  /// `@Table(checks:)` as its string values.
  var checks: [String] = []
  /// Columns, relationships and transients in declaration order.
  var properties: [Property] = []
  var key: Key = .none
  /// `schema.indexes` in source order.
  var indexes: [Index] = []

  var columns: [Column] {
    properties.compactMap { property in
      if case .column(let column) = property.role { column } else { nil }
    }
  }

  var keyColumns: [Column] { columns.filter(\.isPrimaryKey) }

  var hasRelationships: Bool {
    properties.contains { property in
      switch property.role {
      case .toOne, .toMany: true
      case .column, .transient: false
      }
    }
  }

  var versionColumn: Column? { columns.first(where: \.isVersion) }
}

/// Text the macro copies from the source: a written type or an expression.
///
/// `text` is what the memberwise `init` and the extensions get. `nested` is the same text with
/// every `Self` token replaced by the model's name, for the generated nested types, where
/// `Self` would be the nested type (`01` §6.8 rule 6).
struct CopiedText: Equatable {
  var text: String
  var nested: String

  init(_ text: String, nested: String) {
    self.text = text
    self.nested = nested
  }

  init(_ text: String) {
    self.text = text
    self.nested = text
  }

  func map(_ transform: (String) -> String) -> CopiedText {
    CopiedText(transform(text), nested: transform(nested))
  }
}

struct Property {
  enum Role {
    case column(Column)
    /// A to-one relationship loaded through the sibling column `foreignKey` (its Swift name as
    /// written); `target` is the written type with one `?` removed.
    case toOne(target: String, foreignKey: String)
    /// A to-many relationship; `inverse` is the key-path literal of `@Relation(inverse:)`.
    case toMany(element: String, inverse: String?)
    case transient
  }

  /// The name as written, backticks included.
  var name: String
  /// The written type.
  var type: CopiedText
  /// The default argument of the property's parameter in the memberwise `init`.
  var memberwiseDefault: String?
  var role: Role

  /// The name as a call-site argument label.
  var label: String { Naming.argumentLabel(name) }
}

struct Column {
  /// The Swift property name as written.
  var name: String
  /// Unquoted SQL column name.
  var sqlName: String
  var formerNames: [String] = []
  /// The written type of the property.
  var type: CopiedText
  /// The written type with one optional layer removed; equal to `type` for a non-optional column.
  var unwrappedType: CopiedText
  var isOptional: Bool
  /// `@Column(as:)`.
  var representation: Representation?
  var isPrimaryKey = false
  var autoincrement = false
  var unique = false
  /// `@Column(index:)`: `nil` leaves the decision to the schema.
  var index: Bool?
  var defaultValue: Default?
  var isVersion = false
  var foreignKey: ForeignKey?
  var insert = true
  var update = true
  /// The property's initial value, which `Draft.init` copies unless another rule gives the
  /// column a default.
  var initialValue: CopiedText?

  var label: String { Naming.argumentLabel(name) }

  /// The type SQLite sees: the representation, or the unwrapped written type.
  var storageBase: CopiedText { representation?.type ?? unwrappedType }

  /// The type the column is read and bound as, optional layer included.
  var storageType: CopiedText {
    guard let representation else { return type }
    return isOptional ? representation.type.map(Column.optional) : representation.type
  }

  /// `T?` for a written type `T`, with parentheses where the suffix would bind to a part of it.
  static func optional(_ type: String) -> String {
    let needsParentheses =
      type.hasPrefix("any ") || type.hasPrefix("some ") || type.contains("->") || type.contains(" & ")
    return needsParentheses ? "(\(type))?" : "\(type)?"
  }

  enum Default {
    /// `.value(v)`: the payload as written.
    case value(CopiedText)
    /// `.sql("text")`: the text.
    case sql(String)
  }

  enum ForeignKey {
    /// A Loom record, named as the column's type names it; `nil` is the model itself.
    case record(target: String?, onDelete: String, onUpdate: String)
    /// `references: .table(_:column:)`.
    case table(name: String, column: String, onDelete: String, onUpdate: String)
  }

  struct Representation {
    /// The representation type: `TextDate`, `Loom.JSON<[String: String]>`.
    var type: CopiedText
    /// What the generated code calls to wrap a value: `TextDate`, `Loom.JSON`.
    var constructor: CopiedText
  }
}

/// How the model declares its primary key (`02-identifiers.md` §4.1).
enum Key {
  case none
  /// `typealias RawID = <rawType>` with a stored `id`.
  case rawID(rawType: String)
  /// A stored `id` without `RawID`: its type is the `ID`.
  case bareID
  /// One `@Column(primaryKey: true)` property that is not named `id`.
  case single
  /// Two or more `@Column(primaryKey: true)` properties.
  case composite

  var isDeclared: Bool {
    if case .none = self { false } else { true }
  }
}

struct Index {
  /// Unquoted SQL column names.
  var columns: [String]
  var unique: Bool
  var name: String?
}

extension ModelDeclaration {
  private static let integerSpellings: Set<String> = ["Int", "Int32", "Int64"]

  /// `true` when the key is one the macro can see is an integer, on a rowid table
  /// (`02-identifiers.md` §6.4). Always `false` for a view.
  var primaryKeyIsRowID: Bool {
    guard kind == .table, !withoutRowID else { return false }
    switch key {
    case .none, .composite:
      return false
    case .rawID(let rawType):
      return Self.integerSpellings.contains(rawType)
    case .bareID, .single:
      guard let column = keyColumns.first else { return false }
      return Self.integerSpellings.contains(column.type.text)
    }
  }

  /// The default argument of `Draft.init` for a UUID key declared through `RawID`
  /// (`02-identifiers.md` §6.3 rule 5).
  var freshKeyDefault: String? {
    guard case .rawID(let rawType) = key, rawType == "UUID" || rawType == "Foundation.UUID" else { return nil }
    return "ID(\(rawType)())"
  }
}
