import LoomCore

/// A foreign key of a table that points at another Loom table, as emitted by `@Table` into
/// `static let foreignKeys`.
///
/// Only foreign keys inferred from typed IDs (`@Column(references: .inferred)`, the default)
/// appear here. `.none` and `.table(_:column:)` references have no Loom target type; `.table`
/// is listed in `schema.foreignKeys` only and `.none` nowhere.
///
/// The macro fills `target` from the written column type (`User.ID` → `User.self`). The target's
/// table and key column names are *not* captured at expansion time; they are read from
/// `target.tableName` and `target.schema.primaryKey` when DDL is rendered. Relationship
/// resolution compares `target` and reads `columns` and `keyPath`; it does not read the target's
/// key columns.
public struct ForeignKeyDescriptor: Sendable {
  /// Unquoted referencing column names, in the order of the target's key columns. One element
  /// for every macro-emitted descriptor in 1.0.
  public let columns: [String]

  /// The first (and in 1.0 the only) referencing column.
  public var column: String { columns[0] }

  /// The referenced table record.
  public let target: any TableRecord.Type

  /// Key path from the referencing record to the foreign-key property (`\UserFile.userID`).
  /// Its value type is `Target.ID` or `Target.ID?`.
  ///
  /// The type is `any AnyKeyPath & Sendable` because the descriptor lives in a `static let`; a
  /// plain `AnyKeyPath` is not `Sendable` in the Swift 6 language mode. A key-path literal
  /// without captures converts implicitly. Compare and apply it as `AnyKeyPath`:
  /// `(descriptor.keyPath as AnyKeyPath) == inverse`, `row[keyPath: descriptor.keyPath as AnyKeyPath]`.
  public let keyPath: any AnyKeyPath & Sendable

  /// `true` when the referencing property is optional (`User.ID?`).
  public let nullable: Bool

  /// Creates a descriptor of a single-column foreign key. This is the form `@Table` emits.
  ///
  /// - Parameters:
  ///   - column: the unquoted name of the referencing column.
  ///   - target: the referenced table record.
  ///   - keyPath: the key path from the referencing record to the foreign-key property.
  ///   - nullable: `true` when that property is optional.
  public init(column: String, target: any TableRecord.Type, keyPath: any AnyKeyPath & Sendable, nullable: Bool) {
    self.init(columns: [column], target: target, keyPath: keyPath, nullable: nullable)
  }

  /// Creates a descriptor of a foreign key over one or more columns.
  ///
  /// - Parameters:
  ///   - columns: the unquoted names of the referencing columns, in the order of the target's
  ///     key columns.
  ///   - target: the referenced table record.
  ///   - keyPath: the key path from the referencing record to the foreign-key property.
  ///   - nullable: `true` when that property is optional.
  /// - Precondition: `columns` is not empty.
  public init(columns: [String], target: any TableRecord.Type, keyPath: any AnyKeyPath & Sendable, nullable: Bool) {
    precondition(!columns.isEmpty, "A foreign key has at least one column")
    self.columns = columns
    self.target = target
    self.keyPath = keyPath
    self.nullable = nullable
  }

  /// `target.tableName`.
  public var targetTableName: String { target.tableName }

  /// `target.schema.primaryKey`.
  ///
  /// - Throws: `LoomORMError.unsupported` when the target table has no primary key.
  public func resolvedTargetColumns() throws -> [String] {
    let key = target.schema.primaryKey
    guard !key.isEmpty else {
      // The descriptor does not store its own table; the root of the key path is the record.
      let table = (type(of: keyPath as AnyKeyPath).rootType as? any Record.Type)?.tableName
      throw LoomORMError.unsupported(
        ForeignKeySchema.keylessTargetMessage(table: table, columns: columns, target: target.tableName)
      )
    }
    return key
  }
}
