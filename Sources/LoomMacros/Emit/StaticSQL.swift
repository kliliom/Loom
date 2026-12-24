/// The static statements of one model (`01-models-and-macros.md` §5, `02-identifiers.md` §5,
/// `04-writes.md` §5). The text is exact: one space after each comma, none inside parentheses.
///
/// A column a statement reads is table-qualified; a column it names as a target (the `INSERT`
/// column list, the left-hand side of `SET`, the `ON CONFLICT` target) is bare (`01` §5 rule 1).
struct StaticSQL {
  let model: ModelDeclaration

  private var table: String { SourceText.quotedIdentifier(model.tableName) }

  private func bare(_ column: Column) -> String { SourceText.quotedIdentifier(column.sqlName) }

  private func qualified(_ column: Column) -> String { table + "." + bare(column) }

  var selectList: String {
    model.columns.map(qualified).joined(separator: ", ")
  }

  var primaryKeyPredicate: String {
    model.keyColumns.map { qualified($0) + " = ?" }.joined(separator: " AND ")
  }

  var selectByID: String { "SELECT \(selectList) FROM \(table) WHERE \(primaryKeyPredicate)" }

  var existsByID: String { "SELECT 1 FROM \(table) WHERE \(primaryKeyPredicate)" }

  var deleteByID: String { "DELETE FROM \(table) WHERE \(primaryKeyPredicate) RETURNING 1" }

  // MARK: Insert

  /// The columns of every `INSERT` column list: all but `insert: false`.
  var insertColumns: [Column] { model.columns.filter(\.insert) }

  /// `INSERT INTO "t" (…) VALUES (…)`. With `numbered`, the placeholders are `?1 … ?n` in binder
  /// order.
  private func insertHead(numbered: Bool) -> String {
    var position = 0
    let slots = insertColumns.map { column -> String in
      if column.isVersion { return "0" }
      position += 1
      let placeholder = numbered ? "?\(position)" : "?"
      if case .sql(let text) = column.defaultValue { return "COALESCE(\(placeholder), \(text))" }
      return placeholder
    }
    let names = insertColumns.map(bare).joined(separator: ", ")
    return "INSERT INTO \(table) (\(names)) VALUES (\(slots.joined(separator: ", ")))"
  }

  var insert: String { "\(insertHead(numbered: false)) RETURNING \(selectList)" }

  var insertIfAbsent: String { "\(insertHead(numbered: false)) ON CONFLICT DO NOTHING RETURNING \(selectList)" }

  // MARK: Update

  /// The `SET` targets: not a key column, not `update: false`, not the version column.
  var updateColumns: [Column] { model.columns.filter(\.isPatchable) }

  private func versionBump(_ version: Column) -> String { "\(bare(version)) = \(qualified(version)) + 1" }

  /// `true` when `updateSQL` is a real `UPDATE`; otherwise it is the text of `selectByID`
  /// (`01` §5 rule 5).
  var hasUpdate: Bool { !updateColumns.isEmpty || model.versionColumn != nil }

  var update: String {
    guard hasUpdate else { return selectByID }
    var assignments = updateColumns.map { bare($0) + " = ?" }
    var predicate = primaryKeyPredicate
    if let version = model.versionColumn {
      assignments.append(versionBump(version))
      predicate += " AND \(qualified(version)) = ?"
    }
    return "UPDATE \(table) SET \(assignments.joined(separator: ", ")) WHERE \(predicate) RETURNING \(selectList)"
  }

  // MARK: Upsert

  /// The columns of `DO UPDATE SET`: in the insert list and updatable (`01` §5 rule 6).
  private var conflictColumns: [Column] { updateColumns.filter(\.insert) }

  /// `true` when `upsertSQL` ends in `DO UPDATE SET …`, `false` for `DO NOTHING`.
  var upsertUpdatesOnConflict: Bool { !conflictColumns.isEmpty || model.versionColumn != nil }

  var upsert: String {
    // A `.sql` default makes `excluded` hold the COALESCEd value, so its column takes the bound
    // parameter instead, and the statement numbers its placeholders to name it.
    let numbered = insertColumns.contains { column in
      if case .sql = column.defaultValue { !column.isVersion } else { false }
    }
    var positions: [String: Int] = [:]
    var position = 0
    for column in insertColumns where !column.isVersion {
      position += 1
      positions[column.sqlName] = position
    }
    let target = model.keyColumns.map(bare).joined(separator: ", ")
    var statement = "\(insertHead(numbered: numbered)) ON CONFLICT (\(target)) "
    if upsertUpdatesOnConflict {
      var assignments = conflictColumns.map { column -> String in
        if case .sql = column.defaultValue, let position = positions[column.sqlName] {
          return "\(bare(column)) = ?\(position)"
        }
        return "\(bare(column)) = \"excluded\".\(bare(column))"
      }
      if let version = model.versionColumn {
        assignments.append(versionBump(version))
      }
      statement += "DO UPDATE SET \(assignments.joined(separator: ", "))"
    } else {
      statement += "DO NOTHING"
    }
    return statement + " RETURNING \(selectList)"
  }
}
