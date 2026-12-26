import LoomCore

// DDL rendering (`09-schema-and-migrations.md` §6.1). Pure functions of the schema data.

extension TableSchema {
  /// `CREATE TABLE …` for this table. Throws `LoomORMError.unsupported` when a foreign key
  /// targets a table record that has no primary key. With `strict == false` an
  /// `.any` column is rendered without a type name, because outside `STRICT` tables the name
  /// `ANY` gives a column NUMERIC affinity.
  public func createTableSQL() throws -> String {
    let inlineKey = inlineRowIDKeyColumn
    var lines: [String] = []

    for column in columns {
      var parts = [quotedSQLIdentifier(column.name)]
      // Outside STRICT tables `ANY` has NUMERIC affinity; a column without a type name stores
      // every value as given (rule 7).
      if strict || column.storage != .any {
        parts.append(column.storage.rawValue)
      }
      if let inlineKey, SQLName.equal(inlineKey, column.name) {
        // The rowid alias renders without NOT NULL (rule 2).
        parts.append(autoincrement ? "PRIMARY KEY AUTOINCREMENT" : "PRIMARY KEY")
      } else if !column.nullable || primaryKey.contains(where: { SQLName.equal($0, column.name) }) {
        // Columns of a table-level key are NOT NULL regardless of optionality (rule 2).
        parts.append("NOT NULL")
      }
      if column.unique {
        parts.append("UNIQUE")
      }
      if let defaultSQL = column.defaultSQL {
        parts.append("DEFAULT \(defaultSQL)")
      }
      lines.append(parts.joined(separator: " "))
    }

    if inlineKey == nil, !primaryKey.isEmpty {
      lines.append("PRIMARY KEY (\(Self.quotedList(primaryKey)))")
    }
    for unique in uniques {
      lines.append("UNIQUE (\(Self.quotedList(unique)))")
    }
    for foreignKey in foreignKeys {
      let target = try foreignKey.resolvedTarget(referencingTable: name)
      lines.append(
        "FOREIGN KEY (\(Self.quotedList(foreignKey.columns))) REFERENCES \(quotedSQLIdentifier(target.table)) "
          + "(\(Self.quotedList(target.columns))) ON DELETE \(foreignKey.onDelete.rawValue) "
          + "ON UPDATE \(foreignKey.onUpdate.rawValue)"
      )
    }
    for check in checks {
      lines.append("CHECK (\(check))")
    }

    // Fixed order of the table options: WITHOUT ROWID, STRICT (rule 3).
    var options: [String] = []
    if withoutRowID { options.append("WITHOUT ROWID") }
    if strict { options.append("STRICT") }

    var sql = "CREATE TABLE \(quotedSQLIdentifier(name)) (\n"
    sql += lines.map { "  " + $0 }.joined(separator: ",\n")
    sql += "\n)"
    if !options.isEmpty {
      sql += " " + options.joined(separator: ", ")
    }
    return sql
  }

  /// One `CREATE INDEX` per entry in `indexes`, then one per foreign key whose `index` is true
  /// and whose columns are not the leading columns of the primary key, of a unique constraint
  /// or column, of a declared index or of an index derived for an earlier key.
  public func createIndexSQL() -> [String] {
    var statements: [String] = []
    for index in indexes {
      statements.append(indexSQL(name: indexName(of: index), columns: index.columns, unique: index.unique))
    }
    for columns in derivedForeignKeyIndexColumns() {
      statements.append(
        indexSQL(
          name: Self.defaultIndexName(table: name, columns: columns, unique: false),
          columns: columns,
          unique: false
        )
      )
    }
    return statements
  }

  /// The name an index is created under: its own, or the default built from the table and columns.
  func indexName(of index: IndexSchema) -> String {
    index.name ?? Self.defaultIndexName(table: name, columns: index.columns, unique: index.unique)
  }

  static func defaultIndexName(table: String, columns: [String], unique: Bool) -> String {
    ([unique ? "uq" : "idx", table] + columns).joined(separator: "_")
  }

  /// The column lists of the foreign-key indexes `createIndexSQL()` derives, in the order of
  /// `foreignKeys` (rule 6). A key gets none when its `index` is `false`, or when its columns
  /// are a leading prefix of the primary key, of a `uniques` entry, of a `unique` column or of
  /// a declared index. A key whose columns an index derived for an earlier key already starts
  /// with gets none either: a second index of that name could not be created.
  func derivedForeignKeyIndexColumns() -> [[String]] {
    var covering: [[String]] = []
    if !primaryKey.isEmpty { covering.append(primaryKey) }
    covering += uniques
    covering += columns.filter(\.unique).map { [$0.name] }
    covering += indexes.map(\.columns)

    var derived: [[String]] = []
    for foreignKey in foreignKeys where foreignKey.index && !foreignKey.columns.isEmpty {
      let isCovered = (covering + derived).contains { SQLName.isPrefix(foreignKey.columns, of: $0) }
      if !isCovered {
        derived.append(foreignKey.columns)
      }
    }
    return derived
  }

  /// The key column that renders inline as `INTEGER PRIMARY KEY`: a single-column key whose
  /// column has integer storage. Decided from the storage, not from the model's
  /// `primaryKeyIsRowID` (rule 2).
  var inlineRowIDKeyColumn: String? {
    guard primaryKey.count == 1, let key = primaryKey.first else { return nil }
    guard let column = columns.first(where: { SQLName.equal($0.name, key) }), column.storage == .integer else {
      return nil
    }
    return column.name
  }

  private func indexSQL(name indexName: String, columns: [String], unique: Bool) -> String {
    "CREATE \(unique ? "UNIQUE " : "")INDEX \(quotedSQLIdentifier(indexName)) ON \(quotedSQLIdentifier(name)) "
      + "(\(Self.quotedList(columns)))"
  }

  static func quotedList(_ names: [String]) -> String {
    names.map { quotedSQLIdentifier($0) }.joined(separator: ", ")
  }
}

extension ForeignKeySchema {
  /// The referenced table's name: the explicit one, or the target record's `tableName`.
  var resolvedTargetTable: String? {
    targetTable ?? target?.tableName
  }

  /// The table and columns the constraint references (rule 4).
  ///
  /// - Throws: `LoomORMError.unsupported` when the columns come from a target record that has
  ///   no primary key.
  func resolvedTarget(referencingTable: String) throws -> (table: String, columns: [String]) {
    if let targetTable {
      return (targetTable, targetColumns ?? [])
    }
    guard let target else {
      // Both initializers set one of the two; only a value edited afterwards gets here.
      throw LoomORMError.unsupported(
        "Foreign key \(Self.qualifiedColumns(table: referencingTable, columns: columns)) has no target"
      )
    }
    let resolved = targetColumns ?? target.schema.primaryKey
    guard !resolved.isEmpty else {
      throw LoomORMError.unsupported(
        Self.keylessTargetMessage(table: referencingTable, columns: columns, target: target.tableName)
      )
    }
    return (target.tableName, resolved)
  }

  /// `Foreign key "user_file"."user_id" references "user", which has no primary key`
  /// (`02-identifiers.md` §6.9 rule 3).
  static func keylessTargetMessage(table: String?, columns: [String], target: String) -> String {
    "Foreign key \(qualifiedColumns(table: table, columns: columns)) references "
      + "\(quotedSQLIdentifier(target)), which has no primary key"
  }

  private static func qualifiedColumns(table: String?, columns: [String]) -> String {
    columns.map { column in
      if let table {
        return "\(quotedSQLIdentifier(table)).\(quotedSQLIdentifier(column))"
      }
      return quotedSQLIdentifier(column)
    }.joined(separator: ", ")
  }
}
